/*
Intel's Wireless-AC 8260 and 8265: the wireless cards of many laptops. Drivers 16

The driver starts the card's firmware and tells it what to do; frames of 802.11 go through as they are. Authentication,
association and encryption are the service's work. The order of everything follows OpenBSD's driver, as Intel publishes
none: sys/dev/pci/if_iwm.c (https://cvsweb.openbsd.org/src/sys/dev/pci/if_iwm.c). Left out: 802.11n and ac with their
aggregation, several streams and wide channels; the card's own encryption; saving power beyond what the firmware does by
itself; the light, but for on and off.
*/
package iwm

import "base:intrinsics"
import "kernel:arch"
import "kernel:card"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

@(private)
PAGE :: 4096
#assert(PAGE == memory.PAGE_SIZE)

@(private)
LOAD_BYTES         :: 128 * 1024 // at a time
@(private)
PAGING_BLOCK_BYTES :: 32 * 1024
@(private)
PAGING_BLOCKS      :: 8 // our choice; the firmware has 5
@(private)
HEAD_BYTES         :: 128

// All that the card reaches, besides the slots
@(private)
Shared :: struct #align (PAGE) {
	load:         [LOAD_BYTES]u8,
	received:     [ENTRIES][PAGE]u8,
	commands:     [ENTRIES]Entry,
	frames:       [ENTRIES]Entry,
	unused:       [ENTRIES]Entry,
	paging:       [PAGING_BLOCKS][PAGING_BLOCK_BYTES]u8,
	paging_proof: [PAGE]u8,
	warm:         [PAGE]u8,
	command:      [PAGE]u8,
	receive_ring: [ENTRIES]u32,
	lengths:      Lengths,
	report:       Receive_Report,
	heads:        [ENTRIES][HEAD_BYTES]u8,
}
#assert(offset_of(Shared, commands) % 256 == 0 && offset_of(Shared, frames) % 256 == 0 && offset_of(Shared, unused) % 256 == 0)
#assert(offset_of(Shared, paging) % PAGE == 0 && offset_of(Shared, paging_proof) % PAGE == 0 && offset_of(Shared, warm) % PAGE == 0)
#assert(offset_of(Shared, receive_ring) % 256 == 0 && offset_of(Shared, lengths) % 1024 == 0 && offset_of(Shared, report) % 16 == 0)

@(private)
CALIBRATION_BYTES :: 64 * 1024 // our choice, for all that the first program finds out

@(private)
Iwm :: struct {
	dev:            ^pci.Device,
	registers:      u64,
	event:          ^thread.Event,
	shared:         ^Shared,
	receive, send:  ^card.Slots,
	radio:          card.Radio,
	link:           bool,
	mac:            [6]u8,
	step:           u32, // of the chip
	file:           []u8,
	firmware:       Firmware,
	failures:       int,
	ready_us:       u64,

	// What the card told us of itself
	is_known:       bool,
	is_regulated:   bool, // the firmware knows the rules of countries
	channels:       [CHANNELS_MOST]u8,
	channel_count:  int,
	calibration:    []u8,
	calibration_bytes: int,

	// Since its last start
	is_dead:        bool, // it has to be started again
	interrupts:     u32,
	accesses:       int,
	is_loaded, is_alive, is_calibrated: bool,
	scheduler_base: u32,
	command_at:     int,
	is_waiting, is_answered, has_failed: bool,
	answer:         [PAGE]u8,
	answer_bytes:   int,
	receive_at:     int,
	about:          Frame_About, // of the next frame
	frame_at, frame_done: int,
	frame_slots:    [ENTRIES]u8,
	sent_us:        u64,
	scan_until_us:  u64, // 0: there is none

	// The network
	has_mac, has_binding, has_station: bool,
	is_joined:      bool,
	has_time_event: bool, // that holds the card on the channel
	time_event:     u32,
	antennas:       struct {send, receive: u32},
	scan_is_over:   bool,
	cool_us:        u64, // it does not start before that
	join:           card.Radio_Request,
	beacon:         Beacon,
	rate:           Rate,

	empty, filled, sent: Slot_List,
}

@(private)
g: Iwm

// Finds the first card, and leaves it alone until its firmware comes. `arrived` is raised by interrupts.
open :: proc "contextless" (receive, send: ^card.Slots, arrived: ^thread.Event) -> (c: card.Card, ok: bool) {
	for &dev in pci.g_devs {
		if dev.vendor_id != 0x8086 || dev.device_id != 0x24FD && dev.device_id != 0x24F3 && dev.device_id != 0x24F4 {
			continue
		}
		registers := pci.bar_map(&dev, 0)
		if registers == 0 || !memory.is_mapped(registers, 0x2000) {
			continue
		}
		g.dev, g.registers, g.event, g.receive, g.send = &dev, registers, arrived, receive, send
		pci.enable_mmio_dma(&dev, "iwm")
		// A register of its own among those of PCI: retries without an end
		arch.config_write32(dev.config + 0x40, arch.config_read32(dev.config + 0x40) &~ 0xFF00)
		start := pci.dma_push(&dev, size_of(Shared) / PAGE)
		slots := [2]u64{u64(uintptr(receive)), u64(uintptr(send))}
		HIGHEST :: 1 << 36 // what its addresses can say
		if start + size_of(Shared) > HIGHEST || max(slots[0], slots[1]) + size_of(card.Slots) > HIGHEST {
			log.line("WARN", "[iwm] The memory is out of the card's reach")
			pci.dma_forbid(&dev)
			continue
		}
		pci.dma_allow(&dev, slots[1], size_of(card.Slots)) // it never writes into slots itself
		if !pci.msi_enable(&dev, thread.vector_claim("iwm", arrived)) {
			log.line("WARN", "[iwm] The card cannot send messages")
			pci.dma_forbid(&dev)
			continue
		}
		g.shared = (^Shared)(uintptr(start))
		g.calibration = memory.boot_push(u8, CALIBRATION_BYTES)
		g.radio = {state = .Waiting, firmware_most = FIRMWARE_BYTES_MOST, firmware_take = firmware_take, ask = ask}
		POLL_US :: 1_000_000 // our choice: to see that nothing hangs, whose limits are 5 s and more
		return {link = &g.link, poll_us = POLL_US, submit = submit, notify = notify, reap = reap, hear = hear, close = close, reopen = reopen, radio = &g.radio}, true
	}
	return
}

// For another card to take over. If it has its firmware, it starts anew when it is heard the next time.
@(private)
close :: proc "contextless" () {
	#partial switch intrinsics.atomic_load(&g.radio.state) {
	case .Starting, .Ready, .Blocked:
		halt()
		g.interrupts = 0
		write(INT_MASK, 0)
		intrinsics.atomic_store(&g.radio.state, .Starting)
	}
}

@(private)
reopen :: proc "contextless" () -> bool {
	g.empty, g.filled, g.sent = {}, {}, {}
	return true
}

// Another thread calls it, once.
@(private)
firmware_take :: proc "contextless" (file: []u8) -> bool {
	if intrinsics.atomic_load(&g.radio.state) != .Waiting {
		return false
	}
	f, error := firmware_read(file)
	reasons := [Firmware_Error]string{
		.None         = "",
		.Not_Firmware = "it is none, or damaged",
		.Another_Kind = "another kind or revision than 36",
		.Too_Large    = "it is too large",
	}
	if error != .None {
		log.line("WARN", "[iwm] The firmware cannot be used: ", reasons[error])
		return false
	}
	g.file, g.firmware = file, f
	intrinsics.atomic_store(&g.radio.state, .Starting)
	thread.raise(g.event)
	return true
}

@(private)
hear :: proc "contextless" () {
	FAILURES_MOST :: 5 // our choice, in a row
	SENDING_US    :: 5_000_000 // our choice: how long a frame may take
	STABLE_US     :: 60_000_000 // our choice: after that it counts as well
	now := arch.tsc_us()
	switch intrinsics.atomic_load(&g.radio.state) {
	case .None, .Waiting, .Failed:
	case .Starting:
		if now < g.cool_us {
			return
		}
		if start() {
			g.ready_us = arch.tsc_us()
			g.radio.mac = g.mac
			g.radio.starts += 1
			intrinsics.atomic_store(&g.radio.state, .Ready)
			return
		}
		is_blocked := !is_radio_on()
		halt()
		state := card.Radio_State.Starting
		if is_blocked {
			state = .Blocked
			log.line("INFO", "[iwm] The radio is switched off")
		} else {
			g.failures += 1
			if g.failures == FAILURES_MOST {
				state = .Failed
				log.line("WARN", "[iwm] The card does not start")
			}
		}
		intrinsics.atomic_store(&g.radio.state, state)
	case .Blocked:
		if is_radio_on() {
			intrinsics.atomic_store(&g.radio.state, .Starting)
			thread.raise(g.event)
		}
	case .Ready:
		look()
		if g.scan_until_us != 0 && now > g.scan_until_us {
			scan_stop()
		}
		if g.rate.is_new && g.is_joined {
			rate_table_send()
		}
		if g.frame_done != g.frame_at && now > g.sent_us + SENDING_US {
			g.is_dead = true
		}
		if g.is_dead || !is_radio_on() {
			log.line("INFO", "[iwm] Starting the card again")
			halt()
			intrinsics.atomic_store(&g.radio.state, .Starting)
			thread.raise(g.event)
		} else if now > g.ready_us + STABLE_US {
			g.failures = 0
		}
	}
}

// -- Registers --

@(private)
read :: proc "contextless" (at: u64) -> u32 {
	return arch.mmio_read32(g.registers + at)
}

@(private)
write :: proc "contextless" (at: u64, value: u32) {
	arch.mmio_write32(g.registers + at, value)
}

@(private)
set :: proc "contextless" (at: u64, bits: u32) {
	write(at, read(at) | bits)
}

@(private)
clear :: proc "contextless" (at: u64, bits: u32) {
	write(at, read(at) &~ bits)
}

@(private)
pause_us :: proc "contextless" (us: u64) {
	if us >= 1000 {
		thread.sleep_ms((us + 999) / 1000)
		return
	}
	for end := arch.tsc_us() + us; arch.tsc_us() < end; {
		arch.pause()
	}
}

// Whether the masked bits become `want`.
@(private)
poll :: proc "contextless" (at: u64, mask, want: u32, us: u64) -> bool {
	SPIN_US :: 200 // our choice: after that others may run
	begin := arch.tsc_us()
	for {
		passed := arch.tsc_us() - begin
		if read(at) & mask == want {
			return true
		}
		if passed > us {
			return false
		}
		pause_us(1000 if passed > SPIN_US else 5)
	}
}

// What is behind the window sleeps, unless we ask it not to. Several may ask at once.
@(private)
access_take :: proc "contextless" () -> bool {
	if g.accesses == 0 {
		set(CONTROL, CONTROL_ACCESS)
		pause_us(2)
		if !poll(CONTROL, CONTROL_CLOCK_READY | CONTROL_SLEEPS, CONTROL_CLOCK_READY, 150_000) {
			clear(CONTROL, CONTROL_ACCESS)
			log.line("WARN", "[iwm] The card does not wake up")
			g.is_dead = true
			return false
		}
	}
	g.accesses += 1
	return true
}

@(private)
access_drop :: proc "contextless" () {
	g.accesses -= 1
	if g.accesses == 0 {
		clear(CONTROL, CONTROL_ACCESS)
	}
}

@(private)
inner_read :: proc "contextless" (at: u32) -> u32 {
	write(INNER_READ_AT, at & 0xFFFFF | INNER_WORD)
	return read(INNER_READ)
}

@(private)
inner_write :: proc "contextless" (at, value: u32) {
	write(INNER_WRITE_AT, at & 0xFFFFF | INNER_WORD)
	write(INNER_WRITE, value)
}

@(private)
is_radio_on :: proc "contextless" () -> bool {
	return read(CONTROL) & CONTROL_RADIO_ON != 0
}

// -- Power --

// The management engine of the machine may own the card; this asks for it.
@(private)
card_prepare :: proc "contextless" () -> bool {
	is_ready :: proc "contextless" () -> bool {
		set(CONFIG, CONFIG_READY)
		if !poll(CONFIG, CONFIG_READY, CONFIG_READY, 50) {
			return false
		}
		set(MAILBOX_SET, MAILBOX_ALIVE)
		return true
	}
	if is_ready() {
		return true
	}
	set(LINK_POWER, LINK_POWER_OFF)
	pause_us(1000)
	for _ in 0 ..< 10 {
		set(CONFIG, CONFIG_PREPARE)
		for end := arch.tsc_us() + 150_000; arch.tsc_us() < end; {
			if is_ready() {
				return true
			}
			pause_us(200)
		}
		pause_us(25_000)
	}
	log.line("WARN", "[iwm] Something else holds the card")
	return false
}

@(private)
clocks_start :: proc "contextless" () -> bool {
	set(CHICKEN, CHICKEN_NO_L0S)
	set(HPET, 0xFFFF_0000)
	set(CONFIG, CONFIG_WAKE_L1A)
	// PCI Express Link Control, bit 1: the link may sleep deeply
	link_sleeps := false
	if capability, ok := pci.capability_find(g.dev, 0x10); ok {
		link_sleeps = arch.config_read32(g.dev.config + capability + 0x10) & 2 != 0
	}
	if link_sleeps {
		set(LINK_STATE, LINK_NO_L0S)
	} else {
		clear(LINK_STATE, LINK_NO_L0S)
	}
	set(CONTROL, CONTROL_INIT_DONE)
	if !poll(CONTROL, CONTROL_CLOCK_READY, CONTROL_CLOCK_READY, 25_000) {
		log.line("WARN", "[iwm] The card's clock does not start")
		return false
	}
	return true
}

@(private)
power_up :: proc "contextless" () -> bool {
	g.is_dead = false
	card_prepare() or_return
	write(RESET, RESET_ALL)
	pause_us(5000)
	clocks_start() or_return
	g.interrupts = INT_RADIO_SWITCH
	write(INT_MASK, g.interrupts)
	return true
}

// Stops everything the card does, above all to our memory.
@(private)
halt :: proc "contextless" () {
	g.interrupts = 0
	write(INT_MASK, 0)
	write(INT, 0xFFFF_FFFF)
	write(INT_DMA, 0xFFFF_FFFF)
	g.accesses = 0
	if access_take() {
		inner_write(INNER_SCHEDULER_ON, 0)
		for channel in u64(0) ..< SEND_CHANNELS {
			write(SEND_CHANNEL + channel * 0x20, 0)
			idle := u32(1) << (16 + channel)
			poll(SEND_STATUS, idle, idle, 4000)
		}
		receive_stop()
		access_drop()
	}
	clear(CONTROL, CONTROL_ACCESS)

	set(LINK_POWER, LINK_POWER_OFF)
	set(CONFIG, CONFIG_PREPARE | CONFIG_WAKE_EVENTS)
	pause_us(1000)
	clear(LINK_POWER, LINK_POWER_OFF)
	pause_us(5000)
	set(RESET, RESET_MASTER_STOP)
	if !poll(RESET, RESET_MASTER_IS_OFF, RESET_MASTER_IS_OFF, 100) {
		log.line("WARN", "[iwm] The card may still use memory")
	}
	clear(CONTROL, CONTROL_INIT_DONE)
	write(RESET, RESET_ALL)
	pause_us(5000)

	frames_drop()
	g.link = false
	g.is_joined, g.has_mac, g.has_binding, g.has_station, g.has_time_event = false, false, false, false, false
	g.join, g.beacon = {}, {}
	scan_ended()
	g.interrupts = INT_RADIO_SWITCH
	write(INT_MASK, g.interrupts)
	card_prepare()
}

@(private)
receive_stop :: proc "contextless" () {
	write(RECEIVE_CONFIG, 0)
	poll(RECEIVE_STATUS, RECEIVE_IDLE, RECEIVE_IDLE, 10_000)
}

// -- Starting a program of the firmware --

@(private)
engine_start :: proc "contextless" () -> bool {
	clocks_start() or_return
	kind := g.firmware.kind
	config := g.step << 2 | (kind & 3) << 10 | (kind >> 4 & 3) << 12 | (kind >> 2 & 3) << 14
	write(CONFIG, read(CONFIG) &~ CONFIG_KIND_MASK | config)

	s := g.shared
	access_take() or_return
	defer access_drop()
	receive_stop()
	s.report = {}
	g.receive_at = 0
	for &entry, i in s.receive_ring {
		(^u32)(&s.received[i])^ = MESSAGE_NONE
		entry = u32(u64(uintptr(&s.received[i])) >> 8)
	}
	write(RECEIVE_WRITE_0, 0)
	write(RECEIVE_FLUSH, 0)
	write(RECEIVE_READ, 0)
	write(RECEIVE_WRITE, 0)
	write(RECEIVE_BUFFERS, u32(u64(uintptr(&s.receive_ring)) >> 8))
	write(RECEIVE_REPORT, u32(u64(uintptr(&s.report)) >> 4))
	write(RECEIVE_CONFIG, RECEIVE_ON)
	arch.mmio_write8(g.registers + INT_COALESCE, 0x40)
	write(RECEIVE_WRITE, 8)

	inner_write(INNER_SCHEDULER_ON, 0)
	write(WARM_BASE, u32(u64(uintptr(&s.warm)) >> 4))
	g.command_at, g.frame_at, g.frame_done = 0, 0, 0
	for queue in u64(0) ..< QUEUES {
		entries := &s.unused
		switch queue {
		case QUEUE_COMMANDS: entries = &s.commands
		case QUEUE_FRAMES:   entries = &s.frames
		}
		at: u64
		switch {
		case queue < 16: at = QUEUE_BASES + 4 * queue
		case queue < 20: at = QUEUE_BASES_16 + 4 * (queue - 16)
		case:            at = QUEUE_BASES_20 + 4 * (queue - 20)
		}
		write(at, u32(u64(uintptr(entries)) >> 8))
	}
	inner_write(INNER_SCHEDULER_CONTROL, inner_read(INNER_SCHEDULER_CONTROL) | 1 << 18 | 1 << 0)
	set(SHADOW, 0x800F_FFFF)
	return true
}

@(private)
program_start :: proc "contextless" (program: Program) -> bool {
	p := &g.firmware.programs[program]
	write(INT, 0xFFFF_FFFF)
	engine_start() or_return
	write(RADIO_OFF_CLEAR, 2)
	write(RADIO_OFF_CLEAR, 4)
	write(INT, 0xFFFF_FFFF)
	g.interrupts = INT_LOADED
	write(INT_MASK, g.interrupts)
	write(RADIO_OFF_CLEAR, 2)
	write(RADIO_OFF_CLEAR, 2)
	g.is_alive, g.is_calibrated = false, false

	access_take() or_return
	inner_write(INNER_CPU_RESET, INNER_CPU_RELEASE)
	access_drop()
	parts_load(p.parts[:p.first], 0, 0xFFFF) or_return
	parts_load(p.parts[p.first + 1:p.second], 16, 0xFFFF_FFFF) or_return
	g.interrupts = INT_ALL
	write(INT_MASK, g.interrupts)
	if !wait(&g.is_alive, 1000) {
		log.line("WARN", "[iwm] The firmware does not start. Is it the one for this card?")
		return false
	}
	scheduler_start() or_return
	return program == .Init || paging_send(p) // the first one is whole in the card
}

@(private)
parts_load :: proc "contextless" (parts: []Part, shift: uint, all: u32) -> bool {
	for part, i in parts {
		for at := u32(0); at < part.size; at += LOAD_BYTES {
			piece := g.file[part.at + at:][:min(part.size - at, LOAD_BYTES)]
			piece_load(part.target + at, piece) or_return
		}
		access_take() or_return
		set(LOAD_PROGRESS, (1 << uint(i + 1) - 1) << shift)
		access_drop()
	}
	access_take() or_return
	write(LOAD_PROGRESS, all)
	access_drop()
	return true
}

@(private)
piece_load :: proc "contextless" (target: u32, piece: []u8) -> bool {
	is_wide := target >= 0x40000 && target <= 0x57FFF
	copy(g.shared.load[:], piece)
	from := u64(uintptr(&g.shared.load))
	access_take() or_return
	if is_wide {
		inner_write(INNER_WIDE_ADDRESS, inner_read(INNER_WIDE_ADDRESS) | 1)
	}
	g.is_loaded = false
	arch.mfence()
	CONTROL_AT :: SEND_CHANNEL + LOAD_CHANNEL * 0x20
	write(CONTROL_AT, 0)
	write(LOAD_TARGET, target)
	write(LOAD_FROM, u32(from))
	write(LOAD_SIZE, u32(from >> 32) << 28 | u32(len(piece)))
	write(LOAD_STATE, LOAD_STATE_ONE)
	write(CONTROL_AT, SEND_ON | SEND_INTERRUPTS)
	access_drop()
	if !wait(&g.is_loaded, 1000) {
		log.line("WARN", "[iwm] The card does not take its firmware")
		return false
	}
	if is_wide {
		access_take() or_return
		inner_write(INNER_WIDE_ADDRESS, inner_read(INNER_WIDE_ADDRESS) &~ 1)
		access_drop()
	}
	return true
}

// Once a program runs: the queue for commands. Commands open the others.
@(private)
scheduler_start :: proc "contextless" () -> bool {
	WINDOW :: 64
	access_take() or_return
	defer access_drop()
	write(MEMORY_WRITE_AT, g.scheduler_base + SCHEDULER_CONTEXTS)
	for _ in 0 ..< (SCHEDULER_END - SCHEDULER_CONTEXTS) / 4 {
		write(MEMORY_WRITE, 0)
	}
	inner_write(INNER_SCHEDULER_BASE, u32(u64(uintptr(&g.shared.lengths)) >> 10))
	inner_write(INNER_QUEUE_CHAIN, 0)

	STATE_CHANGE :: 0x017F_0000
	q := u32(QUEUE_COMMANDS)
	write(DOORBELL, q << 8)
	inner_write(INNER_QUEUE_STATE + 4 * q, 1 << 19)
	inner_write(INNER_QUEUE_AGGREGATES, inner_read(INNER_QUEUE_AGGREGATES) &~ (1 << q))
	inner_write(INNER_QUEUE_READ + 4 * q, 0)
	write(MEMORY_WRITE_AT, g.scheduler_base + SCHEDULER_CONTEXTS + 8 * q)
	write(MEMORY_WRITE, 0)
	write(MEMORY_WRITE, WINDOW | WINDOW << 16)
	inner_write(INNER_QUEUE_STATE + 4 * q, 1 << 3 | FIFO_COMMANDS | 1 << 4 | STATE_CHANGE)
	inner_write(INNER_QUEUE_ENABLE, inner_read(INNER_QUEUE_ENABLE) | 1 << q)

	inner_write(INNER_SCHEDULER_ON, 0xFF)
	for channel in u64(0) ..< SEND_CHANNELS {
		write(SEND_CHANNEL + channel * 0x20, SEND_ON | SEND_CREDIT)
	}
	set(SEND_CHICKEN, 2)
	return true
}

// Part of the program stays in our memory, and the card fetches what it needs of it.
@(private)
paging_send :: proc "contextless" (p: ^Parts) -> bool {
	PAGES_IN_BLOCK :: PAGING_BLOCK_BYTES / PAGE
	s := g.shared
	proof, image := p.parts[p.second + 1], p.parts[p.second + 2]
	copy(s.paging_proof[:], g.file[proof.at:][:proof.size])
	copy(([^]u8)(&s.paging)[:size_of(s.paging)], g.file[image.at:][:g.firmware.paging_bytes])
	pages := g.firmware.paging_bytes / PAGE
	blocks := (pages + PAGES_IN_BLOCK - 1) / PAGES_IN_BLOCK
	c := Paging_Command{
		flags      = PAGING_FLAGS | pages - (blocks - 1) * PAGES_IN_BLOCK,
		block_size = 15,
		blocks     = blocks,
	}
	c.pages[0] = u32(u64(uintptr(&s.paging_proof)) / PAGE)
	for i in 0 ..< blocks {
		c.pages[1 + i] = u32(u64(uintptr(&s.paging[i])) / PAGE)
	}
	arch.mfence()
	return tell(PAGING, &c)
}

// -- From power to ready --

@(private)
start :: proc "contextless" () -> bool {
	if !g.is_known {
		power_up() or_return
		revision_read() or_return
		program_start(.Init) or_return
		storage_read() or_return
		g.is_known = true
		halt()
	}
	power_up() or_return
	if !is_radio_on() {
		return false
	}
	program_start(.Init) or_return
	calibrate() or_return
	halt()
	power_up() or_return
	program_start(.Regular) or_return
	return regular_configure()
}

@(private)
revision_read :: proc "contextless" () -> bool {
	STEP_C :: 2
	g.step = read(REVISION) & 3
	access_take() or_return
	defer access_drop()
	inner_write(INNER_CLOCKS, inner_read(INNER_CLOCKS) | 1 << 31)
	if inner_read(INNER_REVISION) >> 24 & 0xF == 3 {
		g.step = STEP_C
	}
	return true
}

@(private)
storage_part_read :: proc "contextless" (type: u16, into: []u8) -> (bytes: int) {
	for bytes < len(into) {
		c := Storage_Command{type = type, offset = u16(bytes), length = STORAGE_BYTES}
		answer, ok := command(STORAGE_ACCESS, ([^]u8)(&c)[:size_of(c)])
		if !ok || len(answer) < size_of(Storage_Answer) {
			return
		}
		a := (^Storage_Answer)(raw_data(answer))^
		data := answer[size_of(Storage_Answer):]
		if a.status != 0 || int(a.offset) != bytes || int(a.length) > min(len(data), STORAGE_BYTES) {
			return
		}
		bytes += copy(into[bytes:], data[:a.length])
		if a.length < STORAGE_BYTES {
			return
		}
	}
	return
}

// Who the card is, and what it may do: the address, the bands, the channels.
@(private)
storage_read :: proc "contextless" () -> bool {
	@(static) data: [2 * STORAGE_BYTES]u8 // too large for the stack
	kind: [8]u8
	storage_part_read(STORAGE_KIND, kind[:])
	// Nothing said means all that the firmware can do.
	g.antennas = {u32(kind[3] & 3), u32(kind[3] >> 4 & 3)}
	g.antennas.send = ANTENNAS_BOTH if g.antennas.send == 0 else g.antennas.send
	g.antennas.receive = ANTENNAS_BOTH if g.antennas.receive == 0 else g.antennas.receive
	bands := kind[4] & 3 // 2.4 GHz and 5 GHz
	if g.is_dead {
		return false
	}

	bytes := storage_part_read(STORAGE_CHANNELS, data[:])
	CHANNEL_ALLOWED :: 1
	g.channel_count = 0
	index := 0
	channel_add :: proc "contextless" (channel: int, list: []u8, index: ^int, band: bool) {
		at := 2 * index^
		if band && at < len(list) && list[at] & CHANNEL_ALLOWED != 0 && g.channel_count < CHANNELS_MOST {
			g.channels[g.channel_count] = u8(channel)
			g.channel_count += 1
		}
		index^ += 1
	}
	for channel in 1 ..= 14 {
		channel_add(channel, data[:bytes], &index, bands & 1 != 0)
	}
	for channel := 36; channel <= 144; channel += 4 {
		channel_add(channel, data[:bytes], &index, bands & 2 != 0)
	}
	for channel := 149; channel <= 181; channel += 4 {
		channel_add(channel, data[:bytes], &index, bands & 2 != 0)
	}
	version: [2]u8
	storage_part_read(STORAGE_VERSION, version[:])
	regulated_at := 2 * (0x4C7 if int(version[0]) | int(version[1]) << 8 < 0xE39 else 0x507)
	g.is_regulated = bytes > regulated_at && data[regulated_at] & 7 != 0

	// The address that somebody gave it counts before that of the factory.
	RESERVED :: [6]u8{0x02, 0xCC, 0xAA, 0xFF, 0xEE, 0x00}
	override: [8]u8
	given := storage_part_read(STORAGE_MAC, override[:]) == len(override)
	g.mac = (^[6]u8)(&override[2])^
	if !given || !mac_is_right(g.mac) || g.mac == RESERVED {
		access_take() or_return
		addresses := INNER_MAC
		high, low := inner_read(addresses[0]), inner_read(addresses[1])
		access_drop()
		g.mac = {u8(high >> 24), u8(high >> 16), u8(high >> 8), u8(high), u8(low >> 8), u8(low)}
	}
	if !mac_is_right(g.mac) || g.channel_count == 0 {
		log.line("WARN", "[iwm] The card does not know its address or channels")
		return false
	}
	return !g.is_dead
}

@(private)
mac_is_right :: proc "contextless" (mac: [6]u8) -> bool {
	return mac != {} && mac[0] & 1 == 0
}

@(private)
phy_config :: proc "contextless" (program: Program) -> bool {
	c := g.firmware.programs[program].calibrations
	p := Phy_Config{g.firmware.kind, c[0], c[1]}
	return tell(PHY_CONFIG, &p)
}

@(private)
antennas :: proc "contextless" () -> bool {
	send := g.antennas.send
	return tell(ANTENNAS, &send)
}

// The first program measures the radio, and tells the results for us to give them to the second.
@(private)
calibrate :: proc "contextless" () -> bool {
	g.calibration_bytes = 0
	smart_fifo(SMART_FIFO_OFF) or_return
	antennas() or_return
	phy_config(.Init) or_return
	if !wait(&g.is_calibrated, 2000) || g.calibration_bytes == 0 {
		log.line("WARN", "[iwm] The radio cannot be calibrated")
		return false
	}
	return true
}

@(private)
calibration_keep :: proc "contextless" (body: []u8) {
	if len(body) < size_of(Calibration) {
		return
	}
	c := (^Calibration)(raw_data(body))^
	bytes := size_of(Calibration) + int(c.length)
	if bytes > len(body) || bytes > len(g.calibration) - g.calibration_bytes {
		return
	}
	kept := g.calibration[g.calibration_bytes:][:bytes]
	copy(kept, body)
	(^Calibration)(raw_data(kept))^ = c // the length that was checked, as the card can still write there
	g.calibration_bytes += bytes
}

// The last result of a kind. Two of the kinds have one for each group of channels, whose number comes first.
@(private)
calibration_find :: proc "contextless" (type: u16, group: int) -> (found: []u8) {
	for rest := g.calibration[:g.calibration_bytes]; len(rest) >= size_of(Calibration); {
		c := (^Calibration)(raw_data(rest))^
		this := rest[:size_of(Calibration) + int(c.length)]
		if c.type == type && (group < 0 || c.length >= 2 && int(this[4]) | int(this[5]) << 8 == group) {
			found = this
		}
		rest = rest[len(this):]
	}
	return
}

@(private)
calibration_send :: proc "contextless" (type: u16, group := -1) -> bool {
	if found := calibration_find(type, group); found != nil {
		command(CALIBRATION, found) or_return
		pause_us(1000)
	}
	return true
}

@(private)
regular_configure :: proc "contextless" () -> bool {
	antennas() or_return
	calibration_send(CALIBRATION_BASE) or_return
	calibration_send(CALIBRATION_COMMON) or_return
	for type in ([2]u16{CALIBRATION_POWER, CALIBRATION_SEND}) {
		for group in 0 ..< CALIBRATION_GROUPS {
			calibration_send(type, group) or_return
		}
	}
	phy_config(.Regular) or_return
	bluetooth := [2]u32{3, 1 << 4} // it shares the antennas, and 5 GHz is ours alone
	tell(BLUETOOTH, &bluetooth) or_return
	command_queue := u32(QUEUE_COMMANDS)
	tell(COMMAND_QUEUE, &command_queue) or_return

	queue_open(QUEUE_SCAN, SCAN_STATION, FIFO_GROUPS, FRAME_KIND_NONE) or_return
	scanner := Station_Command{
		station        = SCAN_STATION,
		type           = STATION_TYPE_SCAN,
		mac            = SCAN_MAC,
		aggregates_off = 0xFFFF,
		queues         = 1 << QUEUE_SCAN,
	}
	station_send(&scanner) or_return
	for id in u32(0) ..< 3 {
		phy_context(id, ACTION_ADD, g.channels[0]) or_return // any channel will do until we join
	}
	// PCI Express Device Control 2, bit 10: the link tells how long it may sleep
	if capability, ok := pci.capability_find(g.dev, 0x10); ok && arch.config_read32(g.dev.config + capability + 0x28) & (1 << 10) != 0 {
		latency := [8]u32{0 = 1}
		tell(LATENCY, &latency) // it can also do without
		if g.is_dead {
			return false
		}
	}
	heat: [5]u32 // the firmware knows best
	tell(HEAT_LIMITS, &heat) or_return
	device_power() or_return
	if g.is_regulated {
		country := Country{code = COUNTRY_WORLD, source = COUNTRY_SOURCE}
		tell(COUNTRY, &country) or_return
	}
	s := Scan_Config{
		flags          = SCAN_CONFIG_FLAGS | u32(g.channel_count) << 26,
		send_chains    = g.antennas.send,
		receive_chains = g.antennas.receive,
		rates          = SCAN_RATES,
		dwell          = {10, 110, 44, 90},
		mac            = g.mac,
		station        = SCAN_STATION,
		channels       = g.channels,
	}
	tell(SCAN_CONFIG, &s) or_return
	queue_open(QUEUE_FRAMES, OUR_STATION, FIFO_BEST_EFFORT, 0) or_return
	beacons: [11]u32 // we want to hear all of them
	return tell(BEACON_FILTER, &beacons)
}

@(private)
queue_open :: proc "contextless" (queue, station, fifo, kind: u8) -> bool {
	write(DOORBELL, u32(queue) << 8)
	c := Queue_Config{station = station, kind = kind, queue = queue, enable = 1, fifo = fifo, window = 64}
	return tell(QUEUE_CONFIG, &c)
}
