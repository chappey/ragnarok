#+private
package xhci

import "../arch"
import "../base"
import "../interrupt"
import "../memory"
import "../usb"

RING_TRBS :: u32(memory.PAGE_SIZE / size_of(TRB))

// Work for the controller. A cycle bit in each entry says whose it is. xHCI 1.2, 4.9.2
Ring :: struct {
	trbs:  [^]TRB,
	at:    u32,
	cycle: u32,
}

ring_init :: proc "contextless" (r: ^Ring) {
	r^ = {trbs = ([^]TRB)(uintptr(memory.boot_push_pages(1))), cycle = 1}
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
ring_place :: proc "contextless" (r: ^Ring) -> u64 {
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
		c.command = {code = code, slot = number}
	case TRB_TRANSFER_EVENT:
		if int(number) >= len(c.slots) {
			return
		}
		slot := &c.slots[number]
		endpoint := (event.control >> 16) & 0x1F
		if endpoint == 1 {
			slot.reply = {code = code}
			return
		}
		pipe := slot.pipes[endpoint]
		if pipe == nil {
			return
		}
		if code != DONE && code != DONE_SHORT {
			base.log_line("WARN", "USB: a device stopped reporting")
			slot.pipes[endpoint] = nil
			return
		}
		usb.report_arrived(pipe, len(pipe.report) - int(event.status & 0xFF_FFFF))
	}
}

// Handles events until the reply is there.
reply_wait :: proc "contextless" (c: ^Controller, reply: ^Reply) -> bool {
	arch.cli()
	defer arch.sti()
	end := arch.tsc_us() + REPLY_MS * 1000
	for {
		for {
			event := event_pop(c) or_break
			event_handle(c, event)
		}
		if !reply.waiting {
			return true
		}
		if arch.tsc_us() >= end {
			base.log_line("WARN", "Timeout: USB reply")
			reply.waiting = false
			return false
		}
		interrupt.wait(end)
	}
}

// Runs one command. xHCI 1.2, 4.6.1
command :: proc "contextless" (c: ^Controller, param: u64, control: u32) -> (slot: u8, ok: bool) {
	c.command = {waiting = true}
	ring_push(&c.commands, param, 0, control)
	doorbell(c, 0, 0)
	ok = reply_wait(c, &c.command) && c.command.code == DONE
	return c.command.slot, ok
}
