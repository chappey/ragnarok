package kernel

import "base:intrinsics"
import "kernel:acpi"
import "kernel:arch"
import "kernel:audio"
import "kernel:block"
import "kernel:display"
import "kernel:input"
import "kernel:klib"
import "kernel:memory"
import "kernel:task"
import "kernel:thread"
import "kernel:virtio_net"
import "lib:proto"

// The hardware as init sees it: six interfaces, each some memory and events. The drivers know nothing
// of programs, and nothing that a program writes there is trusted. Kernel ABI 6

g_system:         ^proto.System
g_system_wake:    thread.Event
g_system_notify:  thread.Event
g_console_wake:   thread.Event // a key, the mouse, COM1, or a program that wants something put there

g_channels: [proto.BLOCK_CHANNELS]struct {
	mutex:           thread.Mutex, // held while the disk moves something
	memory:          ^proto.Block_Channel,
	arrived, notify: thread.Event,
	number:          u64,
	partition:       block.Partition, // the zero one while it is not bound
	writable:        bool,
}

// Whole zeroed pages that the kernel shares, and never frees.
shared_new :: proc "contextless" ($T: typeid) -> ^T {
	return (^T)(uintptr(memory.boot_push_pages((size_of(T) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)))
}

// Starts init, and then answers its requests. Runs on the first thread.
hardware_run :: proc "contextless" () -> ! {
	@(static, rodata) init_image := #load("../build/init.exe")
	@(static, rodata) fat_image := #load("../build/fat.exe")

	s := shared_new(proto.System)
	g_system = s
	init, error := task.create("init", image_region(init_image), memory.g_pages_all)
	if error == .None {
		error = task.share(init, memory.region_open(u64(uintptr(s)), size_of(proto.System) / memory.PAGE_SIZE), {.Read, .Write})
	}
	if error != .None {
		panic("init cannot be started")
	}
	task.g_init = init

	RAISE :: task.Rights{.Write, .Grant}
	s.wake = auto_cast task.grant(init, &g_system_wake, {.Read, .Write, .Grant}) // its programs raise it too
	s.notify = auto_cast task.grant(init, &g_system_notify, RAISE)
	s.telemetry = region_grant(init, telemetry_start(), size_of(proto.Telemetry), {.Read, .Grant})
	s.telemetry_notify = auto_cast task.grant(init, &g_telemetry_notify, RAISE)
	s.clock = {arch.g_tsc_boot, arch.g_tsc_khz, display.clock_unix_start()}

	fat := image_region(fat_image)
	s.fat_pages = fat.pages
	s.fat = auto_cast task.grant(init, fat, {.Read})

	for &c, i in g_channels {
		c.memory = shared_new(proto.Block_Channel)
		block.buffer_allow(u64(uintptr(&c.memory.data)), size_of(proto.Block_Data))
		s.block[i] = interface(init, c.memory, size_of(proto.Block_Channel), {.Read, .Write, .Grant}, &c.arrived, &c.notify)
		thread.start("block", block_run)
	}
	if card := card_start(); card != nil {
		s.net = interface(init, card, size_of(proto.Net_Card), {.Read, .Write, .Grant}, &g_card_arrived, &g_card_wake)
	}
	if ring := audio.ring(); ring != nil {
		s.audio = interface(init, ring, size_of(proto.Audio_Ring), {.Read, .Write, .Grant}, &audio.g_writable, &audio.g_queued)
	}
	g_input, g_serial = shared_new(proto.Input), shared_new(proto.Serial)
	s.input = interface(init, g_input, size_of(proto.Input), {.Read, .Write, .Grant}, &g_input_arrived, &g_console_wake)
	s.serial = interface(init, g_serial, size_of(proto.Serial), {.Read, .Write, .Grant}, &g_serial_arrived, &g_console_wake)
	if fb := g_framebuffer; fb.pixels != nil && fb.pitch >= fb.width && u64(uintptr(fb.pixels)) % memory.PAGE_SIZE == 0 {
		@(static) unused: thread.Event // whoever draws here is seen at once. A card with page flips waits for it
		s.display = interface(init, fb.pixels, int(fb.pitch) * int(fb.height) * size_of(u32), {.Write_Combining, .Grant}, &unused, &unused)
		s.screen = {fb.width, fb.height, fb.pitch, b32(fb.red_first)}
	}
	thread.start("console", console_run)

	if task.start(init) != .None {
		panic("init cannot be started")
	}
	events := [4]^thread.Event{&init.ended, &g_system_notify, &g_telemetry_notify, &block.g_changed}
	for {
		switch thread.wait_any(events[:]) {
		case 0: panic("init has ended, and nobody else can start programs")
		case 1: system_answer(s)
		case 2: telemetry_fill()
		case 3:
			telemetry_fill()
			thread.raise(&g_system_wake)
		}
	}
}

// A program that is part of the kernel, in whole pages.
image_region :: proc "contextless" (image: []u8) -> ^memory.Region {
	pages := (len(image) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE
	start := memory.boot_push_pages(pages)
	copy(([^]u8)(uintptr(start))[:len(image)], image)
	return memory.region_open(start, u64(pages))
}

region_grant :: proc "contextless" (init: ^task.Task, start: rawptr, bytes: int, rights: task.Rights) -> (handle: type_of(proto.System{}.wake)) {
	r := memory.region_open(u64(uintptr(start)), u64(bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
	return auto_cast task.grant(init, r, rights)
}

interface :: proc "contextless" (init: ^task.Task, start: rawptr, bytes: int, rights: task.Rights, arrived, notify: ^thread.Event) -> proto.Interface {
	return {
		region  = region_grant(init, start, bytes, rights),
		arrived = auto_cast task.grant(init, arrived, {.Read, .Grant}),
		notify  = auto_cast task.grant(init, notify, {.Write, .Grant}),
		pages   = u64(bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE,
	}
}

system_answer :: proc "contextless" (s: ^proto.System) {
	if intrinsics.atomic_load(&s.turn) != .Requested {
		return
	}
	s.ok = false
	switch intrinsics.volatile_load(&s.op) {
	case .None:
	case .Reboot: arch.reboot()
	case .Halt:   acpi.poweroff()
	case .Bind:
		channel, number := intrinsics.volatile_load(&s.channel), u64(intrinsics.volatile_load(&s.partition))
		if channel < proto.BLOCK_CHANNELS {
			c := &g_channels[channel]
			thread.mutex_lock(&c.mutex)
			there: bool
			c.partition, there = block.partition_at(number)
			c.number = number
			c.writable = there && bool(s.writable) && block.is_writable(c.partition)
			c.memory.turn = .Idle
			c.memory.block_size = c.partition.block_size
			c.memory.blocks = c.partition.last_block - c.partition.first_block + 1 if there else 0
			thread.mutex_unlock(&c.mutex)
			s.ok = b32(there)
		}
	}
	intrinsics.atomic_store(&s.turn, .Answered)
	thread.raise(&g_system_wake)
}

// -- block --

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
		op, first, count, at := intrinsics.volatile_load(&m.op), intrinsics.volatile_load(&m.first), intrinsics.volatile_load(&m.count), intrinsics.volatile_load(&m.at)
		size := p.last_block - p.first_block + 1
		ok := false
		if p.disk != {} && first < size && u64(count) <= size - first && at % 512 == 0 &&
		   u64(at) + u64(count) * u64(p.block_size) <= proto.BLOCK_BYTES {
			to := &([^]u8)(&m.data)[at]
			switch op {
			case .Read:  ok = block.read(p.disk, p.first_block + first, count, to)
			case .Write: ok = c.writable && block.write(c.number, p, first, count, to)
			}
		}
		m.ok = b32(ok)
		intrinsics.atomic_store(&m.turn, .Answered)
		thread.mutex_unlock(&c.mutex)
		thread.raise(&c.arrived)
	}
}

// -- input, and COM1 --

g_input:          ^proto.Input
g_serial:         ^proto.Serial
g_input_arrived:  thread.Event
g_serial_arrived: thread.Event

console_run :: proc "contextless" () -> ! {
	typed, put := u64(0), u64(0)
	for {
		thread.wait(&g_console_wake)
		news := false
		for event in input.pop() {
			proto.event_push(&g_input.events, input_event(event))
			news = true
		}
		if news {
			thread.raise(&g_input_arrived)
		}

		s := g_serial
		news = false
		for {
			byte := klib.serial_poll_char() or_break
			if typed - intrinsics.atomic_load(&s.typed_read.count) < proto.SERIAL_BYTES { // or it is lost
				s.typed_bytes[typed % proto.SERIAL_BYTES] = byte
				typed += 1
				news = true
			}
		}
		if news {
			intrinsics.atomic_store(&s.typed.count, typed)
			thread.raise(&g_serial_arrived)
		}
		if ready := intrinsics.atomic_load(&s.put.count) - put; ready > proto.SERIAL_BYTES {
			put += ready // that cannot be: begin anew from there
		} else {
			for _ in 0 ..< ready {
				klib.serial_putc(s.put_bytes[put % proto.SERIAL_BYTES])
				put += 1
			}
			if ready > 0 {
				intrinsics.atomic_store(&s.put_read.count, put)
				thread.raise(&g_serial_arrived)
			}
		}
	}
}

input_event :: proc "contextless" (event: input.Event) -> proto.Event {
	switch e in event {
	case input.Key:    return {kind = .Key, code = e.usage, down = e.down}
	case input.Button: return {kind = .Button, code = e.number, down = e.down}
	case input.Motion: return {kind = .Motion, x = e.x, y = e.y}
	case input.Wheel:  return {kind = .Wheel, y = e.lines}
	}
	return {}
}

// -- net: frames in both directions, and no protocol. Drivers 11 --

#assert(proto.SLOTS == virtio_net.SLOTS && proto.SLOT_BYTES == virtio_net.SLOT_BYTES)
#assert(proto.FRAME_AT == virtio_net.HEADER_BYTES)

g_card:         ^proto.Net_Card
g_card_wake:    thread.Event // by the card, or the service
g_card_arrived: thread.Event // for the service

// Our side of the two rings. The service can write what it likes to the shared counts, so ours are here.
g_received, g_given: u64 // frames passed on, and how many of those slots the card has again
g_sent, g_done:      u64 // frames the card got, and the first it may still be sending
g_card_slots:        [proto.SLOTS]u32 // of the frames passed on, at their count
g_finished:          [proto.SLOTS]bool // sent, but one before it is not

card_start :: proc "contextless" () -> ^proto.Net_Card {
	n := shared_new(proto.Net_Card)
	mac, ok := virtio_net.open((^[virtio_net.SLOTS]virtio_net.Slot)(&n.received_data.slots), (^[virtio_net.SLOTS]virtio_net.Slot)(&n.sent_data.slots), &g_card_wake)
	if !ok {
		return nil
	}
	n.mac = mac
	for slot in u32(0) ..< proto.SLOTS {
		virtio_net.submit(.Receive, slot)
	}
	virtio_net.notify(.Receive)
	g_card = n
	thread.start("card", card_run)
	return n
}

card_run :: proc "contextless" () -> ! {
	for {
		thread.wait(&g_card_wake)
		if frames_move(g_card) {
			thread.raise(&g_card_arrived)
		}
	}
}

// Moves what can be moved in both directions. True if there is news for the service.
frames_move :: proc "contextless" (n: ^proto.Net_Card) -> (news: bool) {
	MASK :: proto.SLOTS - 1

	// A count that is not between ours is a lie, and changes nothing.
	read := intrinsics.atomic_load_explicit(&n.received_read.count, .Acquire)
	if back := read - g_given; back != 0 && back <= g_received - g_given {
		for _ in 0 ..< back {
			virtio_net.submit(.Receive, g_card_slots[g_given & MASK])
			g_given += 1
		}
		virtio_net.notify(.Receive)
	}
	for {
		slot, length := virtio_net.reap(.Receive) or_break
		g_card_slots[g_received & MASK] = slot
		n.received_list[g_received & MASK] = {slot, length}
		g_received += 1
		news = true
	}
	intrinsics.atomic_store_explicit(&n.received.count, g_received, .Release)

	for {
		slot, _ := virtio_net.reap(.Send) or_break
		g_finished[slot] = true
	}
	sent := intrinsics.atomic_load_explicit(&n.sent.count, .Acquire)
	if more := sent - g_sent; more != 0 && more <= proto.SLOTS - (g_sent - g_done) {
		for _ in 0 ..< more {
			slot := g_sent & MASK
			length := intrinsics.volatile_load(&n.sent_lengths[slot])
			if length >= virtio_net.FRAME_BYTES_LEAST && length <= virtio_net.FRAME_BYTES_MOST {
				virtio_net.submit(.Send, u32(slot), length)
			} else {
				g_finished[slot] = true
			}
			g_sent += 1
		}
		virtio_net.notify(.Send)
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
