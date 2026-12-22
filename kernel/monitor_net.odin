package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:memory"
import "kernel:display"
import "kernel:thread"
import "kernel:virtio_net"
import net_shared "../nuggets/net/shared"

// The network, by way of its nugget. The kernel passes frames and questions on and knows no
// protocol. Drivers 11

#assert(net_shared.SLOTS == virtio_net.SLOTS && net_shared.SLOT_BYTES == virtio_net.SLOT_BYTES)
#assert(net_shared.FRAME_AT == virtio_net.HEADER_BYTES)

NET_US :: u64(60_000_000) // our choice: for one answer
WGET_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen

g_net: ^Nugget
g_net_shared: ^net_shared.Shared
g_net_work, g_net_card, g_net_answered: thread.Event

// Our side of the two rings. The nugget can write what it likes to the shared counts, so ours are here.
g_net_lock: thread.Mutex
g_net_received, g_net_given: u64 // frames passed on, and how many of those slots the card has again
g_net_sent, g_net_done: u64 // frames the card got, and the first it may still be sending
g_net_slots: [net_shared.SLOTS]u32 // of the frames passed on, at their count
g_net_finished: [net_shared.SLOTS]bool // sent, but one before it is not

net_start :: proc "contextless" () {
	@(static, rodata) image := #load("../build/net.exe")
	bytes := ([^]u8)(uintptr(memory.boot_push_pages(size_of(net_shared.Shared) / memory.PAGE_SIZE)))[:size_of(net_shared.Shared)]
	s := (^net_shared.Shared)(raw_data(bytes))
	mac, ok := virtio_net.open(
		(^[virtio_net.SLOTS]virtio_net.Slot)(&s.received_data.slots), (^[virtio_net.SLOTS]virtio_net.Slot)(&s.sent_data.slots), &g_net_card,
	)
	if !ok {
		return
	}
	g_net_shared = s
	s.mac = mac
	s.clock_start, s.clock_khz = arch.g_tsc_boot, arch.g_tsc_khz
	s.unix_start = display.clock_unix_start()
	for slot in u32(0) ..< net_shared.SLOTS {
		virtio_net.give(.Receive, slot)
	}
	virtio_net.notify(.Receive)
	handles := [4]^thread.Event {
		net_shared.WORK     = &g_net_work,
		net_shared.CARD     = &g_net_card,
		net_shared.ANSWERED = &g_net_answered,
	}
	g_net = nugget_start("net", image, handles[:], {bytes, {.Read, .Write}})
	thread.start("card", net_card_run)
}

net_card_run :: proc "contextless" () -> ! {
	for {
		thread.wait(&g_net_card)
		thread.mutex_lock(&g_net_lock)
		if net_frames_move(g_net_shared) {
			thread.raise(&g_net_work)
		}
		thread.mutex_unlock(&g_net_lock)
	}
}

// Moves what can be moved in both directions. True if there is news for the nugget.
net_frames_move :: proc "contextless" (s: ^net_shared.Shared) -> (news: bool) {
	MASK :: net_shared.SLOTS - 1

	// A count that is not between ours is a lie, and changes nothing.
	read := intrinsics.atomic_load_explicit(&s.received_read.count, .Acquire)
	if back := read - g_net_given; back != 0 && back <= g_net_received - g_net_given {
		for _ in 0 ..< back {
			virtio_net.give(.Receive, g_net_slots[g_net_given & MASK])
			g_net_given += 1
		}
		virtio_net.notify(.Receive)
	}
	for {
		slot, length := virtio_net.take(.Receive) or_break
		g_net_slots[g_net_received & MASK] = slot
		s.received_list[g_net_received & MASK] = {slot, length}
		g_net_received += 1
		news = true
	}
	intrinsics.atomic_store_explicit(&s.received.count, g_net_received, .Release)

	for {
		slot, _ := virtio_net.take(.Send) or_break
		g_net_finished[slot] = true
	}
	sent := intrinsics.atomic_load_explicit(&s.sent.count, .Acquire)
	if more := sent - g_net_sent; more != 0 && more <= net_shared.SLOTS - (g_net_sent - g_net_done) {
		for _ in 0 ..< more {
			slot := g_net_sent & MASK
			length := intrinsics.volatile_load(&s.sent_lengths[slot])
			if length >= virtio_net.FRAME_BYTES_LEAST && length <= virtio_net.FRAME_BYTES_MOST {
				virtio_net.give(.Send, u32(slot), length)
			} else {
				g_net_finished[slot] = true
			}
			g_net_sent += 1
		}
		virtio_net.notify(.Send)
	}
	for g_net_done != g_net_sent && g_net_finished[g_net_done & MASK] {
		g_net_finished[g_net_done & MASK] = false
		g_net_done += 1
		news = true
	}
	intrinsics.atomic_store_explicit(&s.sent_read.count, g_net_done, .Release)
	return
}

// Asks for the next answer. False, and says why, without one.
net_ask :: proc "contextless" (step: net_shared.Step) -> bool {
	s := g_net_shared
	intrinsics.atomic_store(&s.step, step)
	end := arch.tsc_us() + NET_US
	thread.raise(&g_net_work)
	if thread.wait(&g_net_answered, end) && !nugget_has_ended(g_net) && intrinsics.atomic_load(&s.step) == .Done {
		return true
	}
	nugget_stop(g_net)
	thread.mutex_lock(&g_net_lock)
	// A new one starts from the counts it finds, so they have to be right.
	g_net_work, g_net_answered = {}, {}
	s.received.count, s.received_read.count = g_net_received, g_net_received
	s.sent.count, s.sent_read.count = g_net_sent, g_net_done
	s.step = .None
	nugget_restart(g_net)
	thread.mutex_unlock(&g_net_lock)
	return complain("The network nugget failed and was started again\n")
}

// Asks, and prints all that comes back. What is only said about a page is not part of it.
net_print :: proc "contextless" (step: net_shared.Step, text: string) {
	if g_net == nil {
		complain("No network card\n")
		return
	}
	s := g_net_shared
	s.text_count = u32(copy(s.text[:], text))
	next := step
	out := display.g_out
	defer display.g_out = out
	printed := 0
	for !tools_over() && net_ask(next) {
		next = .More
		answer := intrinsics.volatile_load(&s.answer)
		data := s.data[:min(intrinsics.volatile_load(&s.data_count), net_shared.DATA_BYTES)]
		display.g_out = out if answer == .Body || step != .Get else nil
		if answer == .End {
			return
		}
		if answer == .Body && out == nil {
			data = data[:min(len(data), WGET_BYTES_MOST - printed)]
			printed += len(data)
		}
		put_text(data)
		if answer != .Body && len(data) > 0 && data[len(data) - 1] != '\n' {
			display.out_putc('\n')
		}
		if answer == .Failed {
			g_failed = true
			return
		}
		if printed == WGET_BYTES_MOST {
			display.out_puts("\n(stopped at 64 KiB)\n")
			return
		}
		display.con_flush()
	}
}

monitor_net :: proc "contextless" (_: []string) {
	net_print(.Status, "")
}

monitor_ping :: proc "contextless" (args: []string) {
	net_print(.Ping, args[0])
}

monitor_wget :: proc "contextless" (args: []string) {
	net_print(.Get, args[0])
}
