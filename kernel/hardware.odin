package kernel

import "base:intrinsics"
import "kernel:acpi"
import "kernel:arch"
import "kernel:audio"
import "kernel:block"
import "kernel:card"
import "kernel:display"
import "kernel:e1000e"
import "kernel:input"
import "kernel:iwm"
import "kernel:log"
import "kernel:memory"
import "kernel:nvme"
import "kernel:task"
import "kernel:thread"
import "kernel:virtio_console"
import "kernel:virtio_net"
import "lib:ipc"
import "lib:sys"

// The hardware as init sees it: six interfaces, and a seventh if whoever runs the machine
// attached a channel to it. Each is some memory and events. The drivers know nothing of programs, and
// nothing that a program writes there is trusted. Kernel ABI 6

g_system:         ^ipc.System
g_system_wake:    thread.Event
g_system_notify:  thread.Event
g_console_wake:   thread.Event // a key, the mouse, COM1, or a program that wants something put there

g_channels: [ipc.BLOCK_CHANNELS]Channel

Channel :: struct {
	mutex:           thread.Mutex, // held while the disk moves something
	memory:          ^ipc.Block_Channel,
	arrived, notify: thread.Event,
	number:          u64,
	partition:       block.Partition, // the zero one while it is not bound
	writable:        bool,
	system:          bool, // it is what the machine started from, to be replaced
}

// Whole zeroed pages that the kernel shares, and never frees.
shared_new :: proc "contextless" ($T: typeid) -> ^T {
	return (^T)(uintptr(memory.boot_push_pages(int(memory.pages_of(size_of(T))))))
}

// Starts init, and then handles its requests. Runs on the first thread.
hardware_run :: proc "contextless" () -> ! {
	@(static, rodata) init_image := #load("../build/init.exe")
	@(static, rodata) fat_image := #load("../build/fat.exe")

	s := shared_new(ipc.System)
	g_system = s
	init, error := task.create("init", image_region(init_image), memory.g_pages_all)
	if error == .None {
		error = task.share(init, memory.region_open(memory.Phys_Addr(uintptr(s)), size_of(ipc.System) / memory.PAGE_SIZE), {.Read, .Write})
	}
	if error != .None {
		panic("init cannot be started")
	}
	task.g_init = init

	RAISE :: task.Rights{.Write, .Grant}
	s.wake = auto_cast task.grant(init, &g_system_wake, {.Read, .Write, .Grant}) // its programs raise it too
	s.notify = auto_cast task.grant(init, &g_system_notify, RAISE)
	s.telemetry = region_grant(init, telemetry_start(), size_of(ipc.Telemetry), {.Read, .Grant})
	s.telemetry_notify = auto_cast task.grant(init, &g_telemetry_notify, RAISE)
	s.clock = {arch.g_tsc_boot, arch.g_tsc_khz, display.clock_unix_start()}

	s.fat = auto_cast task.grant(init, image_region(fat_image), {.Read})

	for &c, i in g_channels {
		c.memory = shared_new(ipc.Block_Channel)
		block.buffer_allow(u64(uintptr(&c.memory.data)), size_of(ipc.Block_Data))
		s.block[i] = interface(init, c.memory, size_of(ipc.Block_Channel), &c.arrived, &c.notify)
		thread.start("block", block_run)
	}
	if shared := card_start(); shared != nil {
		s.net = interface(init, shared, size_of(ipc.Net_Card), &g_card_arrived, &g_card_wake)
	}
	if g_card_firmware != 0 {
		s.firmware = auto_cast task.grant(init, memory.region_open(g_card_firmware, g_card_firmware_pages), {.Read, .Write})
		s.firmware_pages = g_card_firmware_pages
	}
	if ring := audio.ring(); ring != nil {
		s.audio = interface(init, ring, size_of(ipc.Audio_Ring), &audio.g_writable, &audio.g_queued)
	}
	g_input, g_serial = shared_new(ipc.Input), shared_new(ipc.Serial)
	s.input = interface(init, g_input, size_of(ipc.Input), &g_input_arrived, &g_console_wake)
	s.serial = interface(init, g_serial, size_of(ipc.Serial), &g_serial_arrived, &g_console_wake)
	if channel := host_start(); channel != nil {
		s.host = interface(init, channel, size_of(ipc.Host_Channel), &g_host_arrived, &g_host_wake)
	}
	screen_start(init, s)
	thread.start("console", console_run)

	if task.start(init) != .None {
		panic("init cannot be started")
	}
	events := [4]^thread.Event{&init.ended, &g_system_notify, &g_telemetry_notify, &block.g_changed}
	for {
		switch thread.wait_any(events[:]) {
		case 0: panic("init has ended, and nobody else can start programs")
		case 1: system_request_handle(s)
		case 2: telemetry_fill()
		case 3:
			telemetry_fill()
			thread.raise(&g_system_wake)
		}
	}
}

// A program that is part of the kernel, in whole pages.
image_region :: proc "contextless" (image: []u8) -> ^memory.Region {
	pages := memory.pages_of(u64(len(image)))
	start := memory.boot_push_pages(int(pages))
	arch.bytes_copy(([^]u8)(uintptr(start))[:len(image)], image)
	return memory.region_open(memory.Phys_Addr(start), pages)
}

region_grant :: proc "contextless" (init: ^task.Task, start: rawptr, bytes: int, rights: task.Rights) -> sys.Handle {
	r := memory.region_open(memory.Phys_Addr(uintptr(start)), memory.pages_of(u64(bytes)))
	return auto_cast task.grant(init, r, rights)
}

interface :: proc "contextless" (init: ^task.Task, start: rawptr, bytes: int, arrived, notify: ^thread.Event) -> ipc.Interface {
	return {
		region  = region_grant(init, start, bytes, {.Read, .Write, .Grant}),
		arrived = auto_cast task.grant(init, arrived, {.Read, .Grant}),
		notify  = auto_cast task.grant(init, notify, {.Write, .Grant}),
		pages   = memory.pages_of(u64(bytes)),
	}
}

system_request_handle :: proc "contextless" (s: ^ipc.System) {
	if intrinsics.atomic_load(&s.turn) != .Requested {
		return
	}
	s.ok = false
	switch intrinsics.volatile_load(&s.op) {
	case .None:
	case .Reboot:
		nvme.stop()
		acpi.reboot()
	case .Halt:
		nvme.stop()
		acpi.poweroff()
		panic("the machine does not power off; hold its power button")
	case .Firmware:
		bytes := u64(intrinsics.volatile_load(&s.firmware_bytes))
		if g_card_firmware != 0 && bytes <= g_card_firmware_pages * memory.PAGE_SIZE {
			s.ok = b32(g_card_radio.radio.firmware_take(([^]u8)(uintptr(g_card_firmware))[:bytes]))
		}
	case .Bind:
		channel := intrinsics.volatile_load(&s.channel)
		if channel < ipc.BLOCK_CHANNELS {
			s.ok = b32(channel_bind(&g_channels[channel], u64(intrinsics.volatile_load(&s.partition)), bool(s.writable), bool(s.system)))
		}
	}
	intrinsics.atomic_store(&s.turn, .Responded)
	thread.raise(&g_system_wake)
}

// -- block --

// Points a channel at another partition, once the disk is done with the last one. False if there is none.
channel_bind :: proc "contextless" (c: ^Channel, number: u64, writable, system: bool) -> (there: bool) {
	thread.mutex_lock(&c.mutex)
	defer thread.mutex_unlock(&c.mutex)
	c.partition, there = block.partition_at(number)
	c.number = number
	c.writable = there && writable && block.is_writable(c.partition, system)
	c.system = system
	c.memory.turn = .Idle
	c.memory.block_size = c.partition.block_size
	c.memory.blocks = c.partition.last_block - c.partition.first_block + 1 if there else 0
	return
}

block_run :: proc "contextless" () -> ! {
	@(static) started: int
	number := intrinsics.atomic_add(&started, 1)
	c := &g_channels[number]
	for {
		thread.wait(&c.notify)
		if intrinsics.atomic_load(&c.memory.turn) != .Requested {
			continue
		}
		thread.mutex_lock(&c.mutex)
		m, p := c.memory, c.partition
		op := intrinsics.volatile_load(&m.op)
		first := intrinsics.volatile_load(&m.first)
		count := intrinsics.volatile_load(&m.count)
		at := intrinsics.volatile_load(&m.at)
		size := p.last_block - p.first_block + 1
		ok := false
		if p.disk != {} && first < size && u64(count) <= size - first && at % 512 == 0 &&
		   u64(at) + u64(count) * u64(p.block_size) <= ipc.BLOCK_BYTES {
			to := &([^]u8)(&m.data)[at]
			switch op {
			case .Read:  ok = block.read(p.disk, p.first_block + first, count, to)
			case .Write: ok = c.writable && block.write(c.number, p, first, count, to, c.system)
			}
		}
		m.ok = b32(ok)
		intrinsics.atomic_store(&m.turn, .Responded)
		thread.mutex_unlock(&c.mutex)
		thread.raise(&c.arrived)
	}
}

// -- input, and COM1 --

g_input:          ^ipc.Input
g_serial:         ^ipc.Serial
g_input_arrived:  thread.Event
g_serial_arrived: thread.Event

console_run :: proc "contextless" () -> ! {
	typed, put := u64(0), u64(0)
	for {
		thread.wait(&g_console_wake)
		news := false
		for event in input.pop() {
			ipc.event_push(&g_input.events, input_event(event))
			news = true
		}
		if news {
			thread.raise(&g_input_arrived)
		}

		s := g_serial
		news = false
		for {
			byte := log.serial_poll_char() or_break
			if typed - intrinsics.atomic_load(&s.typed_read.count) < ipc.SERIAL_BYTES { // or it is lost
				s.typed_bytes[typed % ipc.SERIAL_BYTES] = byte
				typed += 1
				news = true
			}
		}
		if news {
			intrinsics.atomic_store(&s.typed.count, typed)
			thread.raise(&g_serial_arrived)
		}
		if ready := intrinsics.atomic_load(&s.put.count) - put; ready > ipc.SERIAL_BYTES {
			put += ready // that cannot be: begin anew from there
		} else {
			for _ in 0 ..< ready {
				log.serial_putc(s.put_bytes[put % ipc.SERIAL_BYTES])
				put += 1
			}
			if ready > 0 {
				intrinsics.atomic_store(&s.put_read.count, put)
				thread.raise(&g_serial_arrived)
			}
		}
	}
}

#assert(len(ipc.Pad_Button) == len(input.Pad_Button) && u8(ipc.Pad_Button.Pad_Right) == u8(input.Pad_Button.Pad_Right))

input_event :: proc "contextless" (event: input.Event) -> ipc.Event {
	switch e in event {
	case input.Key:    return {kind = .Key, code = e.usage, down = e.down}
	case input.Button: return {kind = .Button, code = e.number, down = e.down}
	case input.Motion: return {kind = .Motion, x = e.x, y = e.y}
	case input.Wheel:  return {kind = .Wheel, y = e.lines}
	case input.Pad:    return {kind = .Pad, code = u8(e.button), down = e.down}
	case input.Stick:  return {kind = .Stick, code = e.number, x = e.x, y = e.y}
	}
	return {}
}

// -- net: frames in both directions, and no protocol. Drivers 11 --

#assert(ipc.SLOTS == card.SLOTS && ipc.SLOT_BYTES == card.SLOT_BYTES && ipc.FRAME_AT == card.HEADER_BYTES)

g_card:         ^ipc.Net_Card
g_card_driver:  card.Card
g_card_radio:   card.Card // if there is one without a cable
g_card_is_chosen: bool // between that and another
g_card_firmware: memory.Phys_Addr // where init puts that of the radio, which stays there for each new start; or 0
g_card_firmware_pages: u64
g_card_wake:    thread.Event // by the card, or the service
g_card_arrived: thread.Event // for the service

// Our side of the two rings. The service can write what it likes to the shared counts, so ours are here.
g_received, g_given: u64 // frames passed on, and how many of those slots the card has again
g_sent, g_done:      u64 // frames the card got, and the first it may still be sending
g_card_slots:        [ipc.SLOTS]u32 // of the frames passed on, at their count
g_finished:          [ipc.SLOTS]bool // sent, but one before it is not

card_start :: proc "contextless" () -> ^ipc.Net_Card {
	n := shared_new(ipc.Net_Card)
	receive, send := (^card.Slots)(&n.received_data.slots), (^card.Slots)(&n.sent_data.slots)
	wired, radio: bool
	g_card_driver, wired = virtio_net.open(receive, send, &g_card_wake)
	if !wired {
		g_card_driver, wired = e1000e.open(receive, send, &g_card_wake)
	}
	g_card_radio, radio = iwm.open(receive, send, &g_card_wake)
	if !wired && !radio {
		return nil
	}
	if radio {
		g_card_firmware_pages = memory.pages_of(u64(g_card_radio.radio.firmware_most))
		g_card_firmware = memory.Phys_Addr(memory.boot_push_pages(int(g_card_firmware_pages)))
	}
	g_card = n
	if !radio || !wired { // or the thread finds out which it will be
		card_choose(radio)
	}
	thread.start("card", card_run)
	return n
}

// Only one of two is used, for as long as the machine runs.
card_choose :: proc "contextless" (radio: bool) {
	if radio {
		if g_card_driver.close != nil { // or it would go on to wake us, and to look for slots
			g_card_driver.close()
		}
		g_card_driver = g_card_radio
	}
	c := &g_card_driver
	g_card.is_radio = b32(radio)
	if !radio {
		g_card.mac = c.mac
	}
	for slot in u32(0) ..< ipc.SLOTS {
		c.submit(.Receive, slot)
	}
	c.notify(.Receive)
	intrinsics.atomic_store(&g_card.is_ready, b32(!radio))
	g_card_is_chosen = true
}

card_run :: proc "contextless" () -> ! {
	CABLE_US :: 4_000_000 // our choice: a link takes up to three seconds to come up
	if !g_card_is_chosen {
		end := arch.tsc_us() + CABLE_US
		has_cable := g_card_driver.link == nil || g_card_driver.link^
		for !has_cable && arch.tsc_us() < end {
			thread.wait(&g_card_wake, arch.tsc_us() + 100_000)
			if g_card_driver.hear != nil {
				g_card_driver.hear()
			}
			has_cable = g_card_driver.link^
		}
		card_choose(!has_cable)
		thread.raise(&g_card_arrived)
	}
	poll_us := g_card_driver.poll_us
	for {
		thread.wait(&g_card_wake, arch.tsc_us() + poll_us if poll_us != 0 else 0)
		if g_card_driver.hear != nil {
			g_card_driver.hear()
		}
		news := frames_move(g_card) // first, so that a radio says its last words before it leaves
		if g_card_driver.radio != nil && radio_tell(g_card, g_card_driver.radio) {
			news = true
			frames_move(g_card)
		}
		if news {
			thread.raise(&g_card_arrived)
		}
	}
}

#assert(u32(max(ipc.Radio_State)) == u32(max(card.Radio_State)) && u32(ipc.Radio_State.Ready) == u32(card.Radio_State.Ready))
#assert(u32(max(ipc.Radio_Op)) == u32(max(card.Radio_Op)) && u32(ipc.Radio_Op.Associated) == u32(card.Radio_Op.Associated))
#assert(ipc.RADIO_FRAME_BYTES_MOST == card.RADIO_FRAME_BYTES_MOST)

// Does what the service asks of a radio, and says how that is. True if there is news.
radio_tell :: proc "contextless" (n: ^ipc.Net_Card, r: ^card.Radio) -> (news: bool) {
	if asked := intrinsics.atomic_load_explicit(&n.asked, .Acquire); asked != n.radio.answered {
		q := intrinsics.volatile_load(&n.request)
		request := card.Radio_Request{
			op             = card.Radio_Op(q.op) if q.op <= max(ipc.Radio_Op) else .None,
			bssid          = q.bssid,
			channel        = q.channel,
			dtim           = q.dtim,
			interval       = q.interval,
			rates          = q.rates,
			rates_basic    = q.rates_basic,
			id             = q.id,
			short_preamble = bool(q.short_preamble),
			short_slot     = bool(q.short_slot),
			name_count     = q.name_count,
			name           = q.name,
		}
		n.radio.ok = b32(r.ask(&request))
		intrinsics.atomic_store_explicit(&n.radio.answered, asked, .Release)
		news = true
	}
	state := ipc.Radio_State(intrinsics.atomic_load(&r.state))
	if n.radio.state != state || n.radio.starts != r.starts || n.radio.scans != r.scans || n.radio.losses != r.losses {
		news = true
	}
	n.mac = r.mac
	n.radio.starts, n.radio.scans, n.radio.losses = r.starts, r.scans, r.losses
	intrinsics.atomic_store(&n.radio.state, state)
	intrinsics.atomic_store(&n.is_ready, b32(r.starts > 0))
	return
}
// Moves what can be moved in both directions. True if there is news for the service.
frames_move :: proc "contextless" (n: ^ipc.Net_Card) -> (news: bool) {
	MASK :: ipc.SLOTS - 1
	c := &g_card_driver
	bytes_most := u32(card.FRAME_BYTES_MOST if c.radio == nil else card.RADIO_FRAME_BYTES_MOST)

	// A count that is not between ours is a lie, and changes nothing.
	read := intrinsics.atomic_load_explicit(&n.received_read.count, .Acquire)
	if back := read - g_given; back != 0 && back <= g_received - g_given {
		for _ in 0 ..< back {
			c.submit(.Receive, g_card_slots[g_given & MASK])
			g_given += 1
		}
		c.notify(.Receive)
	}
	for {
		slot, length := c.reap(.Receive) or_break
		g_card_slots[g_received & MASK] = slot
		heard := c.radio.heard[slot] if c.radio != nil else {}
		n.received_list[g_received & MASK] = {slot, length, heard.channel, heard.signal}
		g_received += 1
		news = true
	}
	intrinsics.atomic_store_explicit(&n.received.count, g_received, .Release)

	for {
		slot, _ := c.reap(.Send) or_break
		g_finished[slot] = true
	}
	sent := intrinsics.atomic_load_explicit(&n.sent.count, .Acquire)
	if more := sent - g_sent; more != 0 && more <= ipc.SLOTS - (g_sent - g_done) {
		for _ in 0 ..< more {
			slot := g_sent & MASK
			length := intrinsics.volatile_load(&n.sent_lengths[slot])
			if length >= card.FRAME_BYTES_LEAST && length <= bytes_most {
				c.submit(.Send, u32(slot), length)
			} else {
				g_finished[slot] = true
			}
			g_sent += 1
		}
		c.notify(.Send)
	}
	for g_done != g_sent && g_finished[g_done & MASK] {
		g_finished[g_done & MASK] = false
		g_done += 1
		news = true
	}
	intrinsics.atomic_store_explicit(&n.sent_seen.count, g_sent, .Release)
	intrinsics.atomic_store_explicit(&n.sent_read.count, g_done, .Release)
	return
}

// -- host: bytes in both directions, and no protocol. Drivers 14 --

g_host:         ^ipc.Host_Channel
g_host_wake:    thread.Event // by the device, or the program
g_host_arrived: thread.Event // for the program

// Our side of the two rings, for the same reason as those of the card.
g_host_received, g_host_read: u64 // bytes passed on, and how many of those were read
g_host_sent:                  u64 // bytes the device is done with

host_start :: proc "contextless" () -> ^ipc.Host_Channel {
	if !virtio_console.is_there() {
		return nil
	}
	h := shared_new(ipc.Host_Channel)
	if !virtio_console.open(h.received_data.bytes[:], h.sent_data.bytes[:], &g_host_wake) {
		return nil
	}
	g_host = h
	bytes_move(h)
	thread.start("host", host_run)
	return h
}

host_run :: proc "contextless" () -> ! {
	for {
		thread.wait(&g_host_wake)
		if bytes_move(g_host) {
			thread.raise(&g_host_arrived)
		}
	}
}

// Moves what can be moved in both directions. True if there is news for the program.
bytes_move :: proc "contextless" (h: ^ipc.Host_Channel) -> (news: bool) {
	SIZE :: ipc.HOST_BYTES

	// A count that is not between ours is a lie, and changes nothing.
	read := intrinsics.atomic_load_explicit(&h.received_read.count, .Acquire)
	if read - g_host_read <= g_host_received - g_host_read {
		g_host_read = read
	}
	for bytes in virtio_console.reap(.Receive) {
		g_host_received += bytes
		news = true
	}
	intrinsics.atomic_store_explicit(&h.received.count, g_host_received, .Release)
	if free := SIZE - (g_host_received - g_host_read); free > 0 && !virtio_console.is_lent(.Receive) {
		at := g_host_received % SIZE
		virtio_console.submit(.Receive, at, min(free, SIZE - at))
	}

	for bytes in virtio_console.reap(.Send) {
		g_host_sent += bytes
		news = true
	}
	intrinsics.atomic_store_explicit(&h.sent_read.count, g_host_sent, .Release)
	sent := intrinsics.atomic_load_explicit(&h.sent.count, .Acquire)
	if more := sent - g_host_sent; more > 0 && more <= SIZE && !virtio_console.is_lent(.Send) {
		at := g_host_sent % SIZE
		virtio_console.submit(.Send, at, min(more, SIZE - at))
	}
	return
}
