#+private
package xhci

import "base:intrinsics"
import "../base"
import "../memory"
import "../usb"

// The procedures of usb.Host. Drivers 2.1

// One doubleword of an input context: the control context, the slot, then each endpoint.
// xHCI 1.2, 6.2.5
input_word :: proc "contextless" (c: ^Controller, slot: ^Slot, part: u32, word: u64) -> ^u32 {
	return (^u32)(uintptr(slot.input + u64(part) * c.context_size + word * 4))
}

// Starts a new input context that adds the given parts. xHCI 1.2, 6.2.5.1
input_begin :: proc "contextless" (c: ^Controller, slot: ^Slot, parts: u32) {
	intrinsics.mem_zero(rawptr(uintptr(slot.input)), memory.PAGE_SIZE)
	input_word(c, slot, 0, 1)^ = parts
}

// Copies the slot as the controller knows it, with room for the endpoints in use.
input_slot :: proc "contextless" (c: ^Controller, slot: ^Slot) {
	known := ([^]u32)(uintptr(slot.output))
	input_word(c, slot, 1, 0)^ = known[0] & 0x07FF_FFFF | slot.last << 27
	input_word(c, slot, 1, 1)^ = known[1]
	input_word(c, slot, 1, 2)^ = known[2]
}

// xHCI 1.2, 6.2.3: three tries, a type, a packet size, and the ring.
input_endpoint :: proc "contextless" (c: ^Controller, slot: ^Slot, endpoint, type, packet, burst: u32, ring: ^Ring) {
	place := ring_place(ring)
	input_word(c, slot, endpoint + 1, 1)^ = 3 << 1 | type << 3 | burst << 8 | packet << 16
	input_word(c, slot, endpoint + 1, 2)^ = u32(place)
	input_word(c, slot, endpoint + 1, 3)^ = u32(place >> 32)
}

// xHCI 1.2, 4.3.2 to 4.3.4, and 6.2.2 for the slot
device_address :: proc "contextless" (host: ^usb.Host, place: usb.Place) -> (device: u8, ok: bool) {
	c := (^Controller)(host)
	number := command(c, 0, TRB_ENABLE_SLOT) or_return
	if number == 0 || int(number) >= len(c.slots) {
		return
	}
	slot := &c.slots[number]
	slot^ = {
		place  = place,
		input  = memory.boot_push_pages(1),
		output = memory.boot_push_pages(1),
		last   = 1,
	}
	ring_init(&slot.control)
	c.contexts[number] = slot.output

	packet := u32(8)
	#partial switch place.speed {
	case .High:               packet = 64
	case .Super, .Super_Plus: packet = 512
	}
	input_begin(c, slot, 1 << 0 | 1 << 1)
	input_word(c, slot, 1, 0)^ = 1 << 27 | u32(place.speed) << 20 | place.route
	input_word(c, slot, 1, 1)^ = u32(place.port) << 16
	input_word(c, slot, 1, 2)^ = u32(place.translator) | u32(place.translator_port) << 8
	input_endpoint(c, slot, 1, 4, packet, 0, &slot.control)
	input_word(c, slot, 2, 4)^ = 8 // the usual length of a transfer
	command(c, slot.input, TRB_ADDRESS_DEVICE | u32(number) << 24) or_return
	return number, true
}

// xHCI 1.2, 6.2.3.3
device_packet_size :: proc "contextless" (host: ^usb.Host, device: u8, bytes: u16) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	input_begin(c, slot, 1 << 1)
	input_word(c, slot, 2, 1)^ = u32(bytes) << 16
	_, ok := command(c, slot.input, TRB_EVALUATE | u32(device) << 24)
	return ok
}

// xHCI 1.2, 6.2.2.2 and 6.2.2
device_hub :: proc "contextless" (host: ^usb.Host, device: u8, ports: u8, think_time: u8) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	input_begin(c, slot, 1 << 0)
	input_slot(c, slot)
	input_word(c, slot, 1, 0)^ |= 1 << 26
	input_word(c, slot, 1, 1)^ |= u32(ports) << 24
	input_word(c, slot, 1, 2)^ |= u32(think_time) << 16
	_, ok := command(c, slot.input, TRB_CONFIGURE | u32(device) << 24)
	return ok
}

// xHCI 1.2, 4.11.2.2 and 6.4.1.2
device_control :: proc "contextless" (host: ^usb.Host, device: u8, setup: usb.Setup, data: []u8) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	reads := setup.type & 0x80 != 0
	stage := u32(0)
	if len(data) > 0 {
		stage = 3 if reads else 2
	}
	slot.reply = {waiting = true}
	ring_push(&slot.control, transmute(u64)setup, 8, TRB_SETUP | TRB_IMMEDIATE | stage << 16)
	if len(data) > 0 {
		ring_push(&slot.control, u64(uintptr(raw_data(data))), u32(len(data)), TRB_DATA | (TRB_IN if reads else 0))
	}
	// The status goes the other way than the data did.
	ring_push(&slot.control, 0, 0, TRB_STATUS | TRB_INTERRUPT | (0 if reads && len(data) > 0 else TRB_IN))
	doorbell(c, u32(device), 1)
	if !reply_wait(c, &slot.reply) {
		return false
	}
	if slot.reply.code == DONE || slot.reply.code == DONE_SHORT {
		return true
	}
	// A device that refuses a request halts the endpoint; get it going again for the next one.
	// xHCI 1.2, 4.6.8 and 4.6.10
	command(c, 0, TRB_RESET_ENDPOINT | 1 << 16 | u32(device) << 24)
	command(c, ring_place(&slot.control), TRB_SET_DEQUEUE | 1 << 16 | u32(device) << 24)
	return false
}

// xHCI 1.2, 4.6.6 and 6.2.3
pipe_open :: proc "contextless" (host: ^usb.Host, pipe: ^usb.Pipe) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[pipe.device]
	endpoint := u32(pipe.endpoint) * 2 + 1
	if slot.pipes[endpoint] != nil {
		return false
	}
	ring_init(&slot.rings[endpoint])
	slot.last = max(slot.last, endpoint)
	input_begin(c, slot, 1 << 0 | 1 << endpoint)
	input_slot(c, slot)
	input_endpoint(c, slot, endpoint, 7, u32(pipe.packet), u32(pipe.burst), &slot.rings[endpoint])
	input_word(c, slot, endpoint + 1, 0)^ = interval(slot.place.speed, pipe.interval) << 16
	bytes := u32(pipe.packet) * (u32(pipe.burst) + 1)
	input_word(c, slot, endpoint + 1, 4)^ = bytes << 16 | u32(pipe.packet)
	if _, ok := command(c, slot.input, TRB_CONFIGURE | u32(pipe.device) << 24); !ok {
		base.log_line("WARN", "USB: the controller refuses an endpoint")
		return false
	}
	slot.pipes[endpoint] = pipe
	return true
}

// xHCI 1.2, 6.4.1.1
pipe_ask :: proc "contextless" (host: ^usb.Host, pipe: ^usb.Pipe) {
	c := (^Controller)(host)
	endpoint := u32(pipe.endpoint) * 2 + 1
	ring := &c.slots[pipe.device].rings[endpoint]
	ring_push(ring, u64(uintptr(raw_data(pipe.report))), u32(len(pipe.report)), TRB_NORMAL | TRB_INTERRUPT | TRB_SHORT)
	doorbell(c, u32(pipe.device), endpoint)
}

// The interval is 2^n * 125 us. Low and full speed devices count in milliseconds and are rounded
// down; faster ones already give the exponent, plus one. xHCI 1.2, 6.2.3.6
interval :: proc "contextless" (speed: usb.Speed, given: u8) -> u32 {
	if speed >= .High {
		return u32(clamp(given, 1, 16)) - 1
	}
	n := u32(3) // 1 ms
	for n < 10 && u32(1) << (n - 2) <= u32(given) {
		n += 1
	}
	return n
}
