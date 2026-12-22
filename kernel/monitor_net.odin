package kernel

import "base:intrinsics"
import "arch"
import "memory"
import "nugget"
import "screen"
import "thread"
import "virtio_net"
import net_shared "../nuggets/net/shared"

// The network, by way of its nugget. The kernel passes frames and questions on and knows no
// protocol. Drivers 11

#assert(net_shared.SLOTS == virtio_net.SLOTS && net_shared.SLOT_BYTES == virtio_net.SLOT_BYTES)
#assert(net_shared.FRAME_AT == virtio_net.HEADER_BYTES)

NET_US :: u64(60_000_000) // our choice: for one answer
WGET_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen

g_net: ^nugget.Nugget
g_net_shared: ^net_shared.Shared
g_net_work, g_net_card, g_net_answered: thread.Signal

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
	s.unix_start = screen.clock_unix_start()
	for slot in u32(0) ..< net_shared.SLOTS {
		virtio_net.give(.Receive, slot)
	}
	virtio_net.notify(.Receive)
	handles := [3]^thread.Signal {
		net_shared.WORK     = &g_net_work,
		net_shared.CARD     = &g_net_card,
		net_shared.ANSWERED = &g_net_answered,
	}
	g_net = nugget.start("net", image, handles[:], {bytes, .Write})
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
	if thread.wait(&g_net_answered, end) && !nugget.has_ended(g_net) && intrinsics.atomic_load(&s.step) == .Done {
		return true
	}
	nugget.stop(g_net)
	thread.mutex_lock(&g_net_lock)
	// A new one starts from the counts it finds, so they have to be right.
	g_net_work, g_net_answered = {}, {}
	s.received.count, s.received_read.count = g_net_received, g_net_received
	s.sent.count, s.sent_read.count = g_net_sent, g_net_done
	s.step = .None
	nugget.restart(g_net)
	thread.mutex_unlock(&g_net_lock)
	screen.out_puts("The network nugget failed and was started again\n")
	return false
}

// Asks, and prints all that comes back, or adds the body to the file that is being saved. True if
// nothing failed.
net_print :: proc "contextless" (step: net_shared.Step, text: string, save := false) -> bool {
	if g_net == nil {
		screen.out_puts("No network card\n")
		return false
	}
	s := g_net_shared
	s.text_count = u32(copy(s.text[:], text))
	step := step
	printed := 0
	for net_ask(step) {
		step = .More
		answer := intrinsics.volatile_load(&s.answer)
		if answer == .End {
			return true
		}
		data := s.data[:min(intrinsics.volatile_load(&s.data_count), net_shared.DATA_BYTES)]
		if answer == .Body && save {
			save_add(data) or_return
			continue
		}
		if answer == .Body {
			data = data[:min(len(data), WGET_BYTES_MOST - printed)]
			printed += len(data)
		}
		last := u8('\n')
		for c in data {
			if c == '\r' {
				continue
			}
			last = c if c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E) else '.'
			screen.out_putc(last)
		}
		if answer != .Body && last != '\n' {
			screen.out_putc('\n')
		}
		if answer == .Failed {
			return false
		}
		if printed == WGET_BYTES_MOST {
			screen.out_puts("\n(stopped at 64 KiB)\n")
			return true
		}
		screen.con_flush()
	}
	return false
}

monitor_net :: proc "contextless" (_: []string) {
	net_print(.Status, "")
}

monitor_ping :: proc "contextless" (args: []string) {
	if len(args) != 1 {
		screen.out_puts("Usage: ping <host>\n")
		return
	}
	net_print(.Ping, args[0])
}

monitor_wget :: proc "contextless" (args: []string) {
	if len(args) != 1 && len(args) != 3 {
		screen.out_puts("Usage: wget <url> [<partition> <path>], with * for a space\n")
		return
	}
	if len(args) == 1 {
		net_print(.Get, args[0])
		return
	}
	thread.mutex_lock(&g_files_mutex)
	defer thread.mutex_unlock(&g_files_mutex)
	if !partition_choose(args[1]) || !files_good(save_begin(g_partition, g_number, args[2])) {
		return
	}
	got := net_print(.Get, args[0], save = true)
	if files_good(save_end(got)) && got {
		screen.out_puts("Saved\n")
	}
}
