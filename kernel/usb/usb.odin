/*
USB devices, over any controller: descriptors, hubs, keyboards, mice and disks.
Controller drivers fill in a Host, then call attach and report_arrived.
Follows USB 2.0, USB 3.2, HID 1.11 and Bulk-Only Transport 1.0. Drivers 2 and 6
*/
package usb

import "../base"
import "../thread"
import "../memory"

DEBOUNCE_MS :: u64(100) // USB 2.0, 7.1.7.3 (TATTDB): a new connection settles
RECOVERY_MS :: u64(10) // USB 2.0, 7.1.7.5 (TRSTRCY): a device may ignore us after a reset

HUBS_DEEP_MOST :: 5 // USB 2.0, 4.1.1

// Numbered as xHCI numbers them. xHCI 1.2, 7.2.2.1.1
Speed :: enum u8 {
	None,
	Full,
	Low,
	High,
	Super,
	Super_Plus,
}

// Where a device is plugged in.
Place :: struct {
	port:            u8, // of the controller
	speed:           Speed,
	depth:           u8, // hubs in between
	route:           u32, // the port taken at each of them, 4 bits each. USB 3.2, 8.9
	translator:      u8, // the high speed hub that slows down for this device, or 0
	translator_port: u8,
}

// USB 2.0, 9.3
Setup :: struct #packed {
	type:    u8,
	request: u8,
	value:   u16,
	index:   u16,
	length:  u16,
}
#assert(size_of(Setup) == 8)

// One controller, as its driver fills it in. Devices go by the number that address returns.
Host :: struct {
	address:     proc "contextless" (host: ^Host, place: Place) -> (device: u8, ok: bool),
	packet_size: proc "contextless" (host: ^Host, device: u8, bytes: u16) -> bool,
	hub:         proc "contextless" (host: ^Host, device: u8, ports: u8, think_time: u8) -> bool,
	control:     proc "contextless" (host: ^Host, device: u8, setup: Setup, data: []u8) -> bool,
	pipe_open:   proc "contextless" (host: ^Host, pipe: ^Pipe) -> bool,
	pipe_ask:    proc "contextless" (host: ^Host, pipe: ^Pipe),
	bulk_open:   proc "contextless" (host: ^Host, device, address: u8, packet: u16, burst: u8) -> bool,
	bulk:        proc "contextless" (host: ^Host, device, address: u8, data: []u8) -> (moved: int, result: Result), // data in one 64 KiB block
	bulk_reset:  proc "contextless" (host: ^Host, device, address: u8) -> bool, // after anything but Done
}

Result :: enum u8 {
	Done, // perhaps with less than asked for
	Stalled,
	Failed,
}

// An endpoint that sends reports.
Pipe :: struct {
	host:     ^Host,
	device:   u8,
	endpoint: u8, // its number, without the direction
	interval: u8, // as the descriptor gives it
	packet:   u16,
	burst:    u8, // further packets in the same turn
	report:   []u8, // where the next one goes
	hid:      ^Hid, // what its reports mean
}

g_keyboards: int

@(private)
Device :: struct {
	host:   ^Host,
	number: u8,
	place:  Place,
	buffer: []u8, // one page: control data first, then a report for each pipe
	used:   int, // bytes of the buffer that are taken
}

// Starts the device at a place, and whatever is behind it. It may wait for seconds.
attach :: proc "contextless" (host: ^Host, place: Place) {
	number, ok := host.address(host, place)
	if !ok {
		attach_failed(place, "no address")
		return
	}
	thread.sleep_ms(ADDRESS_MS)
	page := memory.boot_push_pages(1)
	d := Device {
		host   = host,
		number = number,
		place  = place,
		buffer = ([^]u8)(uintptr(page))[:memory.PAGE_SIZE],
		used   = CONFIGURATION_BYTES_MOST,
	}

	// The first 8 bytes fit any packet, and the last of them is the real packet size.
	// USB 2.0, 5.5.3 and 9.6.1
	head := descriptor_read(&d, DESCRIPTOR_DEVICE, 8) or_else nil
	if len(head) < 8 || head[1] != DESCRIPTOR_DEVICE {
		attach_failed(place, "no device descriptor")
		return
	}
	class, packet := head[4], u16(head[7])
	if place.speed == .Full && packet != 8 {
		if (packet != 16 && packet != 32 && packet != 64) || !host.packet_size(host, number, packet) {
			attach_failed(place, "bad packet size")
			return
		}
	}

	configuration := configuration_read(&d)
	if configuration == nil {
		attach_failed(place, "bad configuration")
		return
	}
	if class == CLASS_HUB {
		hub_start(&d, configuration)
		return
	}
	// A device may be a disk and a keyboard at once, so both drivers look at it.
	if !configuration_set(&d, configuration) {
		attach_failed(place, "the device does not start")
		return
	}
	storage_start(&d, configuration)
	hid_start(&d, configuration)
}

// Takes a finished report. Drivers 2.4
report_arrived :: proc "contextless" (pipe: ^Pipe, bytes: int) {
	report := pipe.report[:clamp(bytes, 0, len(pipe.report))]
	hid_report(pipe.hid, report)
	pipe.host.pipe_ask(pipe.host, pipe)
}

@(private)
attach_failed :: proc "contextless" (place: Place, why: string) {
	base.log_prefix("WARN")
	base.log_puts("USB: port ")
	base.log_put_u64(u64(place.port))
	base.log_puts(" route ")
	base.log_put_hex(u64(place.route))
	base.log_puts(": ")
	base.log_puts(why)
	base.log_putc('\n')
}

@(private)
request :: proc "contextless" (d: ^Device, type, code: u8, value, index: u16, data: []u8 = nil) -> bool {
	return d.host.control(d.host, d.number, {type, code, value, index, u16(len(data))}, data)
}

// Reads the start of a descriptor. What the device did not send stays zero.
@(private)
descriptor_read :: proc "contextless" (d: ^Device, kind: u8, bytes: int, type := u8(0x80)) -> (data: []u8, ok: bool) {
	data = d.buffer[:bytes]
	for &b in data {
		b = 0
	}
	return data, request(d, type, GET_DESCRIPTOR, u16(kind) << 8, 0, data)
}

// Reads the first configuration with all that belongs to it, or returns nil. USB 2.0, 9.6.3
@(private)
configuration_read :: proc "contextless" (d: ^Device) -> []u8 {
	head := descriptor_read(d, DESCRIPTOR_CONFIGURATION, 9) or_else nil
	if len(head) < 9 || head[1] != DESCRIPTOR_CONFIGURATION {
		return nil
	}
	total := int(head[2]) | int(head[3]) << 8
	if total < 9 || total > CONFIGURATION_BYTES_MOST {
		return nil
	}
	return descriptor_read(d, DESCRIPTOR_CONFIGURATION, total) or_else nil
}

@(private)
configuration_set :: proc "contextless" (d: ^Device, configuration: []u8) -> bool {
	return request(d, 0x00, SET_CONFIGURATION, u16(configuration[5]), 0)
}
