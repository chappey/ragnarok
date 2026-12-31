#+private
package xhci

import "base:intrinsics"
import "kernel:arch"
import "kernel:log"
import "kernel:memory"
import "kernel:thread"
import "kernel:usb"

RING_TRBS :: u32(memory.PAGE_SIZE / size_of(TRB))

// A command or transfer ring. The cycle bit of an entry says whether the controller owns it. [spec:xhci-1.2#4.9.2]
Ring :: struct {
	trbs:  [^]TRB,
	at:    u32,
	cycle: u32,
}

// Initializes a ring on a zeroed page.
ring_init :: proc "contextless" (r: ^Ring, page: u64) {
	r^ = {trbs = ([^]TRB)(uintptr(page)), cycle = 1}
}

ring_push :: proc "contextless" (r: ^Ring, param: u64, status, control: u32) {
	entry := &r.trbs[r.at]
	entry.param, entry.status = param, status
	arch.mfence() // write the cycle bit last, as it passes the entry to the controller
	entry.control = control | r.cycle
	r.at += 1
	if r.at == RING_TRBS - 1 { // the last entry is a link to the first
		link := &r.trbs[r.at]
		link.param, link.status = u64(uintptr(r.trbs)), 0
		arch.mfence()
		link.control = TRB_LINK | TRB_TOGGLE | r.cycle
		r.at = 0
		r.cycle ~= 1
	}
}

// The address of the next entry, with its cycle bit
ring_dequeue :: proc "contextless" (r: ^Ring) -> u64 {
	return u64(uintptr(&r.trbs[r.at])) | u64(r.cycle)
}

// [spec:xhci-1.2#5.6]
doorbell :: proc "contextless" (c: ^Controller, slot, endpoint: u32) {
	arch.mfence()
	arch.mmio_write32(c.doorbells + u64(slot) * 4, endpoint)
}

// [spec:xhci-1.2#4.9.4] and [spec:xhci-1.2#5.5.2.3.3]
event_pop :: proc "contextless" (c: ^Controller) -> (event: TRB, ok: bool) {
	entry := &c.events[c.event_at]
	// The controller writes the cycle bit last, so read the rest after it.
	if intrinsics.atomic_load_explicit((^u32)(uintptr(entry) + offset_of(TRB, control)), .Acquire) & TRB_CYCLE != c.event_cycle {
		return
	}
	event = entry^
	c.event_at += 1
	if c.event_at == RING_TRBS {
		c.event_at = 0
		c.event_cycle ~= 1
	}
	arch.mmio_write64(c.runtime + ERDP, u64(uintptr(&c.events[c.event_at])) | 1 << 3)
	return event, true
}

// Dispatches an event. [spec:xhci-1.2#6.4.2.1] and [spec:xhci-1.2#6.4.2.2]
event_handle :: proc "contextless" (c: ^Controller, event: TRB) {
	code, number := u8(event.status >> 24), u8(event.control >> 24)
	switch event.control & TRB_TYPE {
	case TRB_COMMAND_EVENT:
		// Ignore commands that timed out, and the Command Ring Stopped event, which has the address of the next command.
		if code != RING_STOPPED && event.param == intrinsics.atomic_load(&c.command.trb) {
			reply_complete(&c.command, code, number, 0)
		}
	case TRB_PORT_EVENT: // [spec:xhci-1.2#6.4.2.3]
		port_event(c, u8(event.param >> 24))
	case TRB_TRANSFER_EVENT:
		if int(number) >= len(c.slots) {
			return
		}
		slot := &c.slots[number]
		endpoint := (event.control >> 16) & 0x1F
		pipe := slot.pipes[endpoint]
		if pipe == nil {
			reply_complete(&slot.reply, code, number, event.status & 0xFF_FFFF)
			return
		}
		if code != DONE && code != DONE_SHORT {
			usb.report_failed(pipe)
			return
		}
		// The ring only has reports, so the entry gives the index of this one. If it is not the next, the events of
		// the reports before it were lost, but their data has arrived.
		at := u32(event.param - u64(uintptr(slot.rings[endpoint].trbs))) / size_of(TRB)
		taken := pipe.completed
		skipped := (at + (RING_TRBS - 1) - taken % (RING_TRBS - 1)) % (RING_TRBS - 1)
		if skipped >= intrinsics.atomic_load(&pipe.queued) - taken {
			return // not one that is pending
		}
		for _ in 0 ..< skipped {
			usb.report_arrived(pipe, len(pipe.reports[0]))
		}
		usb.report_arrived(pipe, len(pipe.reports[0]) - int(event.status & 0xFF_FFFF))
	}
}

reply_complete :: proc "contextless" (reply: ^Reply, code, slot: u8, left: u32) {
	reply.code, reply.slot, reply.remaining = code, slot, left
	thread.raise(&reply.event)
}

// Waits for the pending completion.
reply_wait :: proc "contextless" (reply: ^Reply) -> bool {
	if thread.wait(&reply.event, arch.tsc_us() + REPLY_MS * 1000) {
		return true
	}
	log.line("WARN", "Timeout: USB reply")
	return false
}

// Runs one command. [spec:xhci-1.2#4.6.1]
command :: proc "contextless" (c: ^Controller, param: u64, control: u32) -> (slot: u8, ok: bool) {
	thread.mutex_lock(&c.mutex)
	defer thread.mutex_unlock(&c.mutex)
	if c.lost {
		return
	}
	intrinsics.atomic_store(&c.command.trb, u64(uintptr(&c.commands.trbs[c.commands.at])))
	ring_push(&c.commands, param, 0, control)
	doorbell(c, 0, 0)
	ok = reply_wait(&c.command) || command_abort(c)
	intrinsics.atomic_store(&c.command.trb, 0)
	return c.command.slot, ok && c.command.code == DONE
}

// Aborts a command that timed out, or whose completion was lost. The next doorbell restarts the ring after it. True if
// the completion arrived after all.
// [spec:xhci-1.2#4.6.1.2]
command_abort :: proc "contextless" (c: ^Controller) -> bool {
	if arch.mmio_read32(c.operational + CRCR) & COMMAND_RUNNING != 0 {
		arch.mmio_write64(c.operational + CRCR, u64(COMMAND_ABORT))
		if !log.mmio_wait32("USB command ring", c.operational + CRCR, COMMAND_RUNNING, 0, REPLY_MS) {
			c.lost = true // only a reset of the controller and all its devices would help
			return false
		}
	}
	return thread.wait(&c.command.event, arch.tsc_us() + ABORT_MS * 1000)
}
