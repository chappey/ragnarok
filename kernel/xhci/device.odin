#+private
package xhci

import "base:intrinsics"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"
import "kernel:thread"
import "kernel:usb"

// Implements usb.Host. [doc:drivers#2] (2.1)

// Returns a doubleword of an input context. `part` 0 is the control context, 1 the slot, then the endpoints.
// [spec:xhci-1.2#6.2.5]
input_word :: proc "contextless" (c: ^Controller, slot: ^Slot, part: u32, word: u64) -> ^u32 {
	return (^u32)(uintptr(slot.input + u64(part) * c.context_size + word * 4))
}

// Starts a new input context that adds the given parts. [spec:xhci-1.2#6.2.5.1]
input_begin :: proc "contextless" (c: ^Controller, slot: ^Slot, parts: u32) {
	intrinsics.mem_zero(rawptr(uintptr(slot.input)), memory.PAGE_SIZE)
	input_word(c, slot, 0, 1)^ = parts
}

// Copies the output slot context, with Context Entries set for the endpoints in use.
input_slot :: proc "contextless" (c: ^Controller, slot: ^Slot) {
	known := ([^]u32)(uintptr(slot.output))
	input_word(c, slot, 1, 0)^ = known[0] & 0x07FF_FFFF | slot.last << 27
	input_word(c, slot, 1, 1)^ = known[1]
	input_word(c, slot, 1, 2)^ = known[2]
}

// [spec:xhci-1.2#6.2.3]: three tries, a type, a packet size, and the ring.
input_endpoint :: proc "contextless" (c: ^Controller, slot: ^Slot, endpoint, type, packet, burst: u32, ring: ^Ring) {
	dequeue := ring_dequeue(ring)
	input_word(c, slot, endpoint + 1, 1)^ = 3 << 1 | type << 3 | burst << 8 | packet << 16
	input_word(c, slot, endpoint + 1, 2)^ = u32(dequeue)
	input_word(c, slot, endpoint + 1, 3)^ = u32(dequeue >> 32)
}

// [spec:xhci-1.2#4.3.2] to [spec:xhci-1.2#4.3.4], and [spec:xhci-1.2#6.2.2] for the slot
device_address :: proc "contextless" (host: ^usb.Host, route: usb.Route, storage: ^dsa.Arena) -> (device: u8, ok: bool) {
	c := (^Controller)(host)
	pages := dsa.arena_push(storage, 3 * memory.PAGE_SIZE, memory.PAGE_SIZE)
	if pages == nil {
		return
	}
	number := command(c, 0, TRB_ENABLE_SLOT) or_return
	if number == 0 || int(number) >= len(c.slots) || c.contexts[number] != 0 { // invalid, or already in use
		return
	}
	slot := &c.slots[number]
	slot^ = {
		route   = route,
		storage = storage,
		input   = u64(uintptr(raw_data(pages))),
		output  = u64(uintptr(raw_data(pages))) + memory.PAGE_SIZE,
		last    = 1,
	}
	ring_init(&slot.control, slot.output + memory.PAGE_SIZE)
	c.contexts[number] = slot.output

	packet := u32(8)
	#partial switch route.speed {
	case .High:               packet = 64
	case .Super, .Super_Plus: packet = 512
	}
	input_begin(c, slot, 1 << 0 | 1 << 1)
	input_word(c, slot, 1, 0)^ = 1 << 27 | u32(route.speed) << 20 | route.route_string
	input_word(c, slot, 1, 1)^ = u32(route.port) << 16
	input_word(c, slot, 1, 2)^ = u32(route.translator) | u32(route.translator_port) << 8
	input_endpoint(c, slot, 1, 4, packet, 0, &slot.control)
	input_word(c, slot, 2, 4)^ = 8 // the usual length of a transfer
	_, ok = command(c, slot.input, TRB_ADDRESS_DEVICE | u32(number) << 24)
	return number, ok
}

// The event thread closes the pipes, so that no pipe is used by two threads.
device_detach :: proc "contextless" (host: ^usb.Host, device: u8) {
	c := (^Controller)(host)
	slot := &c.slots[device]
	intrinsics.atomic_store(&slot.gone, true)
	intrinsics.atomic_store(&slot.detaching, true)
	intrinsics.atomic_store(&c.detaching, true)
	thread.raise(&g_arrived)
	thread.wait(&slot.detached)
}

// Every endpoint must have stopped before its slot is disabled. [spec:xhci-1.2#4.6.4]
device_release :: proc "contextless" (host: ^usb.Host, device: u8) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	for endpoint in 1 ..= slot.last {
		if endpoint == 1 || slot.rings[endpoint].trbs != nil {
			command(c, 0, TRB_STOP_ENDPOINT | endpoint << 16 | u32(device) << 24) // refused if it has stopped
		}
	}
	// The second try finds the slot disabled if only the first completion was lost. [spec:xhci-1.2#4.6.4]
	control := TRB_DISABLE_SLOT | u32(device) << 24
	if _, ok := command(c, 0, control); !ok {
		if _, ok = command(c, 0, control); !ok && c.command.code != NOT_ENABLED {
			return false
		}
	}
	c.contexts[device] = 0
	slot^ = {}
	return true
}

// Waits for the transfer that was just started. On a timeout it stops the endpoint. A late transfer event arrives
// before the completion of that command. [spec:xhci-1.2#4.6.9] and [spec:xhci-1.2#4.6.10]
transfer_wait :: proc "contextless" (c: ^Controller, slot: ^Slot, device, endpoint: u32, ring: ^Ring) -> bool {
	doorbell(c, device, endpoint)
	if reply_wait(&slot.reply) {
		return slot.reply.code != GONE
	}
	command(c, 0, TRB_STOP_ENDPOINT | endpoint << 16 | device << 24)
	endpoint_reset(c, slot, device, endpoint, ring)
	thread.wait(&slot.reply.event, 1) // clears the event
	return false
}

// [spec:xhci-1.2#6.2.3.3]
device_packet_size :: proc "contextless" (host: ^usb.Host, device: u8, bytes: u16) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	input_begin(c, slot, 1 << 1)
	input_word(c, slot, 2, 1)^ = u32(bytes) << 16
	_, ok := command(c, slot.input, TRB_EVALUATE | u32(device) << 24)
	return ok
}

// [spec:xhci-1.2#6.2.2.2] and [spec:xhci-1.2#6.2.2]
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

// [spec:xhci-1.2#4.11.2.2] and [spec:xhci-1.2#6.4.1.2]
device_control :: proc "contextless" (host: ^usb.Host, device: u8, setup: usb.Setup, data: []u8) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[device]
	reads := setup.type & 0x80 != 0
	stage := u32(0)
	if len(data) > 0 {
		stage = 3 if reads else 2
	}
	if intrinsics.atomic_load(&slot.gone) {
		return false
	}
	ring_push(&slot.control, transmute(u64)setup, 8, TRB_SETUP | TRB_IMMEDIATE | stage << 16)
	if len(data) > 0 {
		ring_push(&slot.control, u64(uintptr(raw_data(data))), u32(len(data)), TRB_DATA | (TRB_IN if reads else 0))
	}
	// The status stage has the opposite direction of the data stage.
	ring_push(&slot.control, 0, 0, TRB_STATUS | TRB_INTERRUPT | (0 if reads && len(data) > 0 else TRB_IN))
	if !transfer_wait(c, slot, u32(device), 1, &slot.control) {
		return false
	}
	if slot.reply.code == DONE || slot.reply.code == DONE_SHORT {
		return true
	}
	endpoint_reset(c, slot, u32(device), 1, &slot.control) // a stalled request halts the endpoint
	return false
}

// Restarts a halted endpoint after the failed transfer. [spec:xhci-1.2#4.6.8] and [spec:xhci-1.2#4.6.10]
endpoint_reset :: proc "contextless" (c: ^Controller, slot: ^Slot, device, endpoint: u32, ring: ^Ring) -> bool {
	command(c, 0, TRB_RESET_ENDPOINT | endpoint << 16 | device << 24)
	_, ok := command(c, ring_dequeue(ring), TRB_SET_DEQUEUE | endpoint << 16 | device << 24)
	return ok
}

// [spec:xhci-1.2#4.6.6] and [spec:xhci-1.2#6.2.3]
endpoint_open :: proc "contextless" (c: ^Controller, device, endpoint, type, packet, burst, first_word, last_word: u32) -> bool {
	slot := &c.slots[device]
	if endpoint < 2 || slot.rings[endpoint].trbs != nil {
		return false
	}
	page := dsa.arena_push(slot.storage, memory.PAGE_SIZE, memory.PAGE_SIZE)
	if page == nil {
		return false
	}
	ring_init(&slot.rings[endpoint], u64(uintptr(raw_data(page))))
	slot.last = max(slot.last, endpoint)
	input_begin(c, slot, 1 << 0 | 1 << endpoint)
	input_slot(c, slot)
	input_endpoint(c, slot, endpoint, type, packet, burst, &slot.rings[endpoint])
	input_word(c, slot, endpoint + 1, 0)^ = first_word
	input_word(c, slot, endpoint + 1, 4)^ = last_word
	_, ok := command(c, slot.input, TRB_CONFIGURE | device << 24)
	if !ok {
		log.line("WARN", "USB: the controller refuses an endpoint")
	}
	return ok
}

pipe_open :: proc "contextless" (host: ^usb.Host, pipe: ^usb.Pipe) -> bool {
	c := (^Controller)(host)
	slot := &c.slots[pipe.device]
	endpoint := u32(pipe.endpoint) * 2 + 1
	packet, burst := u32(pipe.packet), u32(pipe.burst)
	first := interval(slot.route.speed, pipe.interval) << 16
	if !endpoint_open(c, u32(pipe.device), endpoint, 7, packet, burst, first, packet * (burst + 1) << 16 | packet) {
		return false
	}
	slot.pipes[endpoint] = pipe
	return true
}

// Converts an endpoint address, whose top bit is set for IN, to the endpoint's device context index. [spec:xhci-1.2#4.5.1]
endpoint_index :: proc "contextless" (address: u8) -> u32 {
	return u32(address & 0xF) * 2 + u32(address >> 7)
}

bulk_open :: proc "contextless" (host: ^usb.Host, device, address: u8, packet: u16, burst: u8) -> bool {
	type := u32(6) if address & 0x80 != 0 else 2
	return endpoint_open((^Controller)(host), u32(device), endpoint_index(address), type, u32(packet), u32(burst), 0, 4096)
}

// [spec:xhci-1.2#6.4.1.1]
bulk :: proc "contextless" (host: ^usb.Host, device, address: u8, data: []u8) -> (moved: int, result: usb.Result) {
	c := (^Controller)(host)
	slot := &c.slots[device]
	endpoint := endpoint_index(address)
	start := u64(uintptr(raw_data(data)))
	if intrinsics.atomic_load(&slot.gone) || len(data) == 0 || start >> 16 != (start + u64(len(data)) - 1) >> 16 {
		return 0, .Failed
	}
	ring_push(&slot.rings[endpoint], start, u32(len(data)), TRB_NORMAL | TRB_INTERRUPT | TRB_SHORT)
	if !transfer_wait(c, slot, u32(device), endpoint, &slot.rings[endpoint]) {
		return 0, .Failed
	}
	moved = len(data) - min(int(slot.reply.remaining), len(data))
	switch slot.reply.code {
	case DONE, DONE_SHORT: return moved, .Done
	case STALLED:          return moved, .Stalled
	}
	return moved, .Failed
}

bulk_reset :: proc "contextless" (host: ^usb.Host, device, address: u8) -> bool {
	c := (^Controller)(host)
	slot, endpoint := &c.slots[device], endpoint_index(address)
	known := ([^]u32)(uintptr(slot.output + u64(endpoint) * c.context_size))
	if known[0] & 7 == ENDPOINT_HALTED {
		return endpoint_reset(c, slot, u32(device), endpoint, &slot.rings[endpoint])
	}
	// The data toggle of an endpoint that is not halted is only reset by dropping and adding the
	// endpoint. [spec:xhci-1.2#4.6.8]
	command(c, 0, TRB_STOP_ENDPOINT | endpoint << 16 | u32(device) << 24) // refused if it has stopped
	input_begin(c, slot, 1 << 0 | 1 << endpoint)
	input_word(c, slot, 0, 0)^ = 1 << endpoint
	input_slot(c, slot)
	for word in u64(0) ..< 5 {
		input_word(c, slot, endpoint + 1, word)^ = known[word]
	}
	dequeue := ring_dequeue(&slot.rings[endpoint])
	input_word(c, slot, endpoint + 1, 0)^ &~= 7
	input_word(c, slot, endpoint + 1, 2)^ = u32(dequeue)
	input_word(c, slot, endpoint + 1, 3)^ = u32(dequeue >> 32)
	_, ok := command(c, slot.input, TRB_CONFIGURE | u32(device) << 24)
	return ok
}

// Queues all free report buffers. With at least two, a lost event is noticed when the next report arrives, and the
// device keeps working. [spec:xhci-1.2#6.4.1.1]
pipe_refill :: proc "contextless" (host: ^usb.Host, pipe: ^usb.Pipe) {
	c := (^Controller)(host)
	endpoint := u32(pipe.endpoint) * 2 + 1
	ring := &c.slots[pipe.device].rings[endpoint]
	for pipe.queued - intrinsics.atomic_load(&pipe.completed) < len(pipe.reports) {
		report := pipe.reports[pipe.queued % len(pipe.reports)]
		ring_push(ring, u64(uintptr(raw_data(report))), u32(len(report)), TRB_NORMAL | TRB_INTERRUPT | TRB_SHORT)
		intrinsics.atomic_store(&pipe.queued, pipe.queued + 1)
	}
	doorbell(c, u32(pipe.device), endpoint)
}

// The interval is 2^n * 125 us. Low and full speed devices count in milliseconds and are rounded
// down; faster ones already give the exponent, plus one. [spec:xhci-1.2#6.2.3.6]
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
