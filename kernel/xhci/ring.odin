#+private
package xhci

import "kernel:arch"
import "kernel:klib"
import "kernel:thread"
import "kernel:memory"
import "kernel:usb"

RING_TRBS :: u32(memory.PAGE_SIZE / size_of(TRB))

// Work for the controller. A cycle bit in each entry says whose it is. xHCI 1.2, 4.9.2
Ring :: struct {
	trbs:  [^]TRB,
	at:    u32,
	cycle: u32,
}

// On a page of zeroes.
ring_init :: proc "contextless" (r: ^Ring, page: u64) {
	r^ = {trbs = ([^]TRB)(uintptr(page)), cycle = 1}
}

ring_push :: proc "contextless" (r: ^Ring, param: u64, status, control: u32) {
	entry := &r.trbs[r.at]
	entry.param, entry.status = param, status
	arch.mfence() // the cycle bit hands the entry over, so it goes last
	entry.control = control | r.cycle
	r.at += 1
	if r.at == RING_TRBS - 1 { // the last entry leads back to the first
		link := &r.trbs[r.at]
		link.param, link.status = u64(uintptr(r.trbs)), 0
		arch.mfence()
		link.control = TRB_LINK | TRB_TOGGLE | r.cycle
		r.at = 0
		r.cycle ~= 1
	}
}

// Where the controller would find the next entry.
ring_dequeue :: proc "contextless" (r: ^Ring) -> u64 {
	return u64(uintptr(&r.trbs[r.at])) | u64(r.cycle)
}

// xHCI 1.2, 5.6
doorbell :: proc "contextless" (c: ^Controller, slot, endpoint: u32) {
	arch.mfence()
	arch.mmio_write32(c.doorbells + u64(slot) * 4, endpoint)
}

// xHCI 1.2, 4.9.4 and 5.5.2.3.3
event_pop :: proc "contextless" (c: ^Controller) -> (event: TRB, ok: bool) {
	arch.mfence()
	event = c.events[c.event_at]
	if event.control & TRB_CYCLE != c.event_cycle {
		return {}, false
	}
	c.event_at += 1
	if c.event_at == RING_TRBS {
		c.event_at = 0
		c.event_cycle ~= 1
	}
	arch.mmio_write64(c.runtime + ERDP, u64(uintptr(&c.events[c.event_at])) | 1 << 3)
	return event, true
}

// Gives an event to whoever it is for, waiting or not. xHCI 1.2, 6.4.2.1 and 6.4.2.2
event_handle :: proc "contextless" (c: ^Controller, event: TRB) {
	code, number := u8(event.status >> 24), u8(event.control >> 24)
	switch event.control & TRB_TYPE {
	case TRB_COMMAND_EVENT:
		reply_give(&c.command, code, number, 0)
	case TRB_PORT_EVENT: // xHCI 1.2, 6.4.2.3
		port_event(c, u8(event.param >> 24))
	case TRB_TRANSFER_EVENT:
		if int(number) >= len(c.slots) {
			return
		}
		slot := &c.slots[number]
		endpoint := (event.control >> 16) & 0x1F
		pipe := slot.pipes[endpoint]
		if pipe == nil {
			reply_give(&slot.reply, code, number, event.status & 0xFF_FFFF)
			return
		}
		if code != DONE && code != DONE_SHORT {
			usb.report_failed(pipe)
			return
		}
		usb.report_arrived(pipe, len(pipe.report) - int(event.status & 0xFF_FFFF))
	}
}

reply_give :: proc "contextless" (reply: ^Reply, code, slot: u8, left: u32) {
	reply.code, reply.slot, reply.left = code, slot, left
	thread.raise(&reply.event)
}

// Waits for the one answer that is due.
reply_wait :: proc "contextless" (reply: ^Reply) -> bool {
	if thread.wait(&reply.event, arch.tsc_us() + REPLY_MS * 1000) {
		return true
	}
	klib.log_line("WARN", "Timeout: USB reply")
	return false
}

// Runs one command. An answer that never came might still come and pass for the next, so after that
// there are no more. xHCI 1.2, 4.6.1
command :: proc "contextless" (c: ^Controller, param: u64, control: u32) -> (slot: u8, ok: bool) {
	thread.mutex_lock(&c.mutex)
	defer thread.mutex_unlock(&c.mutex)
	if c.lost {
		return
	}
	ring_push(&c.commands, param, 0, control)
	doorbell(c, 0, 0)
	c.lost = !reply_wait(&c.command)
	return c.command.slot, !c.lost && c.command.code == DONE
}
