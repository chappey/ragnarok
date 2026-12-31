#+private
package usb

import "kernel:dsa"
import "kernel:input"

INTERFACES_MOST :: 8 // HID interfaces of one device; a gaming keyboard or a receiver has two or three
REPORT_DESCRIPTOR_MOST :: 1536 // our choice: twice what an elaborate receiver sends

// The report layout of an interface, and the keys and buttons down in its last reports
Hid :: struct {
	layout:  Layout,
	keys:    [REPORT_IDS_MOST]Key_Set, // by report ID, so that one report does not release what
	buttons: [REPORT_IDS_MOST]u32, // another still holds down
	pad:     Pad_State,
	vendor:  u16, // for a game pad
}

// One HID interface in the configuration
Interface :: struct {
	number:     u8,
	boot:       u8, // 1 a boot keyboard, 2 a boot mouse. [spec:hid-1.11#p18] (4.2) and [spec:hid-1.11#p19] (4.3)
	descriptor: u16, // bytes of its report descriptor
	endpoint:   Endpoint_Descriptor, // zero without an interrupt IN endpoint
	pipe:       ^Pipe,
}

// [spec:hid-1.11#p69] (B.1) and [spec:hid-1.11#p71] (B.2): the reports of the boot protocol, as report descriptors.
@(rodata)
BOOT_KEYBOARD := [?]u8 {
	0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01,
	0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08, 0x81, 0x01, 0x95, 0x06, 0x26, 0xFF,
	0x00, 0x19, 0x00, 0x2A, 0xFF, 0x00, 0x81, 0x00, 0xC0,
}
@(rodata)
BOOT_MOUSE := [?]u8 {
	0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
	0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05, 0x81, 0x01, 0x05, 0x01, 0x09, 0x30,
	0x09, 0x31, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06, 0xC0,
}

// Starts every HID interface of a device that has a supported report.
hid_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	found: [INTERFACES_MOST]Interface
	count := interfaces_find(configuration, &found)
	for &interface in found[:count] {
		if interface.endpoint != {} {
			interface.pipe = device_pipe(d, interface.endpoint)
		}
	}
	for interface in found[:count] {
		if interface.pipe != nil {
			interface_start(d, interface)
		}
	}
}

interfaces_find :: proc "contextless" (configuration: []u8, found: ^[INTERFACES_MOST]Interface) -> (count: int) {
	current: ^Interface
	r := dsa.Reader{data = configuration}
	for r.at < len(r.data) {
		type, body := descriptor_next(&r) or_break
		switch type {
		case DESCRIPTOR_INTERFACE:
			current = nil
			interface, ok := interface_read(body)
			if ok && interface.alternate == 0 && interface.class == CLASS_HID && count < INTERFACES_MOST {
				current = &found[count]
				count += 1
				current.number = interface.number
				current.boot = interface.protocol if interface.subclass == 1 && interface.protocol <= 2 else 0
			}
		case DESCRIPTOR_HID: // [spec:hid-1.11#p32] (6.2.1)
			dsa.reader_skip(&body, 3)
			for _ in 0 ..< dsa.reader_read(&body, u8) {
				kind := dsa.reader_read(&body, u8)
				bytes := dsa.reader_read(&body, u16)
				if current != nil && !body.failed && kind == DESCRIPTOR_REPORT {
					current.descriptor = bytes
					break
				}
			}
		case DESCRIPTOR_ENDPOINT:
			endpoint, ok := endpoint_read(body)
			if ok && endpoint_reports(endpoint) && current != nil && current.endpoint == {} { // use only the first
				current.endpoint = endpoint
			}
		}
	}
	return
}

// Reads the report descriptor of an interface and opens its pipe.
interface_start :: proc "contextless" (d: ^Device, interface: Interface) {
	pipe, number := interface.pipe, u16(interface.number)
	// Reads the descriptor into the report buffers, so that it does not overwrite the configuration.
	free := d.buffer[d.taken:]
	layout: Layout
	usable := false
	bytes := int(interface.descriptor)
	if bytes > 0 && bytes <= min(REPORT_DESCRIPTOR_MOST, len(free)) {
		data := free[:bytes]
		for &b in data {
			b = 0
		}
		// [spec:hid-1.11#p59] (7.1.1)
		usable = request(d, 0x81, GET_DESCRIPTOR, u16(DESCRIPTOR_REPORT) << 8, number, data) && report_parse(data, &layout) &&
		         layout.longest <= len(free)
	}
	boot := !usable
	if boot {
		switch interface.boot {
		case 1: usable = report_parse(BOOT_KEYBOARD[:], &layout)
		case 2: usable = report_parse(BOOT_MOUSE[:], &layout)
		}
	}
	// The buffer must hold a whole report, even if it is longer than a packet. [spec:hid-1.11#p67] (8.4)
	size := max(int(pipe.packet), layout.longest)
	if !usable || size > len(free) {
		return
	}

	// Only boot devices have two protocols. With the boot layout, a failure means that the reports cannot be parsed. A
	// mouse may refuse the request for the protocol that it already uses. [spec:hid-1.11#p64] (7.2.6)
	if interface.boot != 0 && !request(d, 0x21, SET_PROTOCOL, u16(!boot), number) && boot {
		attach_warn(d.route, "no boot protocol")
		return
	}
	request(d, 0x21, SET_IDLE, 0, number) // reports only on a change. [spec:hid-1.11#p62] (7.2.4)

	vendor := u16(0)
	if layout.kind.right != {} && len(free) >= 18 { // [spec:usb-2.0#9.6.1]
		head := free[:18]
		for &b in head {
			b = 0
		}
		if request(d, 0x80, GET_DESCRIPTOR, u16(DESCRIPTOR_DEVICE) << 8, 0, head) {
			vendor = u16(head[8]) | u16(head[9]) << 8
		}
	}

	second := dsa.arena_push(&d.memory, size, 64)
	pipe.hid = device_push(d, Hid)
	if pipe.hid == nil || second == nil {
		return
	}
	pipe.hid.layout, pipe.hid.vendor = layout, vendor
	pipe.reports = {free[:size], second}
	d.taken = min(d.taken + (size + 63) &~ 63, len(d.buffer))
	d.host.pipe_refill(d.host, pipe)
}

// Pushes the changes in a report: modifiers first, then released keys, then pressed keys.
hid_report :: proc "contextless" (hid: ^Hid, report: []u8) {
	values, ok := report_decode(&hid.layout, report)
	if !ok {
		return
	}

	before := keys_down(hid)
	if values.keys_valid {
		hid.keys[values.report] = values.keys
	}
	after := keys_down(hid)
	for usage in 0xE0 ..= 0xE7 { // [spec:hid-usage-1.7#p90] (10)
		if down := key_in(after, usage); down != key_in(before, usage) {
			input.push(input.Key{usage = u8(usage), down = down})
		}
	}
	for down in ([2]bool{false, true}) {
		for usage in 0 ..< 256 {
			if (usage < 0xE0 || usage > 0xE7) && key_in(after, usage) == down && key_in(before, usage) != down {
				input.push(input.Key{usage = u8(usage), down = down})
			}
		}
	}

	held := buttons_down(hid)
	if values.buttons_valid {
		hid.buttons[values.report] = values.buttons
	}
	now := buttons_down(hid)
	for i in u8(0) ..< 32 {
		if (held ~ now) & (1 << i) != 0 {
			input.push(input.Button{number = i + 1, down = now & (1 << i) != 0})
		}
	}
	if values.x != 0 || values.y != 0 {
		input.push(input.Motion{x = values.x, y = values.y})
	}
	if values.wheel != 0 {
		input.push(input.Wheel{lines = values.wheel})
	}
	if values.pad.valid {
		pad_report(&hid.pad, pad_state(values.pad, hid.layout.kind, hid.vendor))
	}
}

hid_release :: proc "contextless" (hid: ^Hid) {
	keys, buttons := keys_down(hid), buttons_down(hid)
	for usage in 0 ..< 256 {
		if key_in(keys, usage) {
			input.push(input.Key{usage = u8(usage)})
		}
	}
	for i in u8(0) ..< 32 {
		if buttons & (1 << i) != 0 {
			input.push(input.Button{number = i + 1})
		}
	}
	pad_report(&hid.pad, {})
}

keys_down :: proc "contextless" (hid: ^Hid) -> (all: Key_Set) {
	for keys in hid.keys {
		for word, i in keys {
			all[i] |= word
		}
	}
	return
}

buttons_down :: proc "contextless" (hid: ^Hid) -> (all: u32) {
	for buttons in hid.buttons {
		all |= buttons
	}
	return
}

key_in :: proc "contextless" (keys: Key_Set, usage: int) -> bool {
	return keys[usage / 64] & (1 << uint(usage % 64)) != 0
}
