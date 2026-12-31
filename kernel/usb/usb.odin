/*
USB devices, independent of the controller. A controller driver fills in a Host and calls host_add; then main calls start.
Follows USB 2.0, USB 3.2, HID 1.11 and Bulk-Only Transport 1.0. Drivers 2 and 6

ports.odin       detects, attaches and detaches devices
hub.odin         hubs
hid.odin         keyboards, mice and game pads
hid_report.odin  parses report descriptors and reports
hid_pad.odin     maps the buttons and axes of game pads
storage.odin     disks
*/
// [spec:usb-2.0], [spec:usb-3.2], [spec:hid-1.11], [spec:usb-bot-1.0], [doc:drivers#2], [doc:drivers#6]
package usb

import "base:intrinsics"
import "kernel:dsa"
import "kernel:log"
import "kernel:thread"

DEBOUNCE_MS :: u64(100) // [spec:usb-2.0#7.1.7.3] (TATTDB): time for a new connection to settle
RECOVERY_MS :: u64(10) // [spec:usb-2.0#7.1.7.5] (TRSTRCY): a device may ignore us after a reset

HUB_DEPTH_MOST :: 5 // [spec:usb-2.0#4.1.1]

// The values are the port speed IDs of xHCI. [spec:xhci-1.2#7.2.2.1.1]
Speed :: enum u8 {
	None,
	Full,
	Low,
	High,
	Super,
	Super_Plus,
}

// Where a device is plugged in.
Route :: struct {
	port:            u8, // of the controller
	speed:           Speed,
	depth:           u8, // number of hubs in between
	route_string:    u32, // the port number at each hub, 4 bits each. [spec:usb-3.2#8.9]
	translator:      u8, // the high-speed hub whose transaction translator serves this device, or 0
	translator_port: u8,
}

// [spec:usb-2.0#9.3]
Setup :: struct #packed {
	type:    u8,
	request: u8,
	value:   u16,
	index:   u16,
	length:  u16,
}
#assert(size_of(Setup) == 8)

// The interface of a controller driver. `device` is the number that `address` returns.
Host :: struct {
	ports:       u8,
	dma_map:     proc "contextless" (host: ^Host, start, bytes: u64), // lets the controller access these pages
	port_status: proc "contextless" (host: ^Host, port: u8) -> (connected, changed: bool), // changed since the last call
	port_enable: proc "contextless" (host: ^Host, port: u8, reset: bool) -> Speed, // .None on failure
	address:     proc "contextless" (host: ^Host, route: Route, memory: ^dsa.Arena) -> (device: u8, ok: bool), // `device` can be set without ok; release it
	detach:      proc "contextless" (host: ^Host, device: u8), // fails all transfers, and ends reports
	release:     proc "contextless" (host: ^Host, device: u8) -> bool, // after detach. False: the memory is still in use
	packet_size: proc "contextless" (host: ^Host, device: u8, bytes: u16) -> bool,
	hub:         proc "contextless" (host: ^Host, device: u8, ports: u8, think_time: u8) -> bool,
	control:     proc "contextless" (host: ^Host, device: u8, setup: Setup, data: []u8) -> bool,
	pipe_open:   proc "contextless" (host: ^Host, pipe: ^Pipe) -> bool,
	pipe_refill: proc "contextless" (host: ^Host, pipe: ^Pipe),
	bulk_open:   proc "contextless" (host: ^Host, device, address: u8, packet: u16, burst: u8) -> bool,
	bulk:        proc "contextless" (host: ^Host, device, address: u8, data: []u8) -> (moved: int, result: Result), // `data` must not cross a 64 KiB boundary
	bulk_reset:  proc "contextless" (host: ^Host, device, address: u8) -> bool, // needed after any result but Done
}

Result :: enum u8 {
	Done, // possibly with a short packet
	Stalled,
	Failed,
}

// An interrupt IN endpoint
Pipe :: struct {
	host:     ^Host,
	device:   u8,
	endpoint: u8, // its number, without the direction
	interval: u8, // as the descriptor gives it
	packet:   u16,
	burst:    u8, // additional packets per burst
	reports:  [2][]u8, // the buffers, used in turn
	queued:    u32, // report buffers given to the controller, in total
	completed: u32, // reports received, in total
	hid:      ^Hid, // for a HID interface, or
	hub_ports: ^u32, // for a hub: the bitmap of changed ports
	failed:   bool, // a report failed, and the endpoint has stopped
	failures: u8, // in a row
}

// Configures a device that has just been reset. May block for seconds. False if a retry may help.
@(private)
attach :: proc "contextless" (d: ^Device) -> bool {
	host, route := d.host, d.route
	ok: bool
	d.number, ok = host.address(host, route, &d.memory)
	if !ok {
		attach_warn(route, "no address")
		return false
	}
	number := d.number
	thread.sleep_ms(ADDRESS_MS)
	d.buffer = dsa.arena_push(&d.memory, 4096, 4096)
	if d.buffer == nil {
		return true
	}
	d.taken = CONFIGURATION_BYTES_MOST

	// The first 8 bytes fit in any packet size, and the last of them is the actual one.
	// [spec:usb-2.0#5.5.3] and [spec:usb-2.0#9.6.1]
	head := descriptor_read(d, DESCRIPTOR_DEVICE, 8) or_else nil
	if len(head) < 8 || head[1] != DESCRIPTOR_DEVICE {
		attach_warn(route, "no device descriptor")
		return false
	}
	class, packet := head[4], u16(head[7])
	if route.speed == .Full && packet != 8 {
		if (packet != 16 && packet != 32 && packet != 64) || !host.packet_size(host, number, packet) {
			attach_warn(route, "bad packet size")
			return false
		}
	}

	if whole := descriptor_read(d, DESCRIPTOR_DEVICE, 18) or_else nil; len(whole) == 18 { // only for display
		d.vendor = u16(whole[8]) | u16(whole[9]) << 8
		d.product = u16(whole[10]) | u16(whole[11]) << 8
	}

	configuration := configuration_read(d)
	if configuration == nil {
		attach_warn(route, "bad configuration")
		return false
	}
	if class == CLASS_HUB {
		hub_start(d, configuration)
		return !d.refused
	}
	// A composite device may be both a disk and a keyboard.
	if !configuration_set(d, configuration) {
		attach_warn(route, "cannot configure the device")
		return false
	}
	storage_start(d, configuration)
	hid_start(d, configuration)
	return !d.refused
}

// Handles a completed report. They complete in order. [doc:drivers#2] (2.4)
report_arrived :: proc "contextless" (pipe: ^Pipe, bytes: int) {
	report := pipe.reports[pipe.completed % len(pipe.reports)]
	report = report[:clamp(bytes, 0, len(report))]
	pipe.failures = 0
	if pipe.hub_ports != nil { // [spec:usb-2.0#11.12.4]
		ports := u32(0)
		for b, i in report[:min(len(report), 2)] {
			ports |= u32(b) << (8 * uint(i))
		}
		intrinsics.atomic_or(pipe.hub_ports, ports)
		intrinsics.atomic_store(&pipe.completed, pipe.completed + 1)
		ports_changed() // ports_explore refills the pipe
		return
	}
	hid_report(pipe.hid, report)
	intrinsics.atomic_store(&pipe.completed, pipe.completed + 1)
	pipe.host.pipe_refill(pipe.host, pipe)
}

// Handles a failed report. The endpoint has stopped.
report_failed :: proc "contextless" (pipe: ^Pipe) {
	intrinsics.atomic_store(&pipe.failed, true)
	ports_changed()
}

// Handles the end of a pipe whose device was removed: releases all keys and buttons.
pipe_closed :: proc "contextless" (pipe: ^Pipe) {
	if pipe.hid != nil {
		hid_release(pipe.hid)
	}
}

@(private)
attach_warn :: proc "contextless" (route: Route, why: string) {
	log.line("WARN", "USB: port ", u64(route.port), " route ", log.Hex(route.route_string), ": ", why)
}

@(private)
request :: proc "contextless" (d: ^Device, type, code: u8, value, index: u16, data: []u8 = nil) -> bool {
	return d.host.control(d.host, d.number, {type, code, value, index, u16(len(data))}, data)
}

// Reads the first `bytes` of a descriptor. Bytes that the device does not send are zero.
@(private)
descriptor_read :: proc "contextless" (d: ^Device, kind: u8, bytes: int, type := u8(0x80)) -> (data: []u8, ok: bool) {
	data = d.buffer[:bytes]
	for &b in data {
		b = 0
	}
	return data, request(d, type, GET_DESCRIPTOR, u16(kind) << 8, 0, data)
}

// Reads the first configuration with its interfaces and endpoints, or returns nil. [spec:usb-2.0#9.6.3]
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
