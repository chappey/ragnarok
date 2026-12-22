#+private
package usb

import "../base"
import "../input"
import "../memory"

INTERFACES_MOST :: 8 // HID interfaces of one device; a gaming keyboard or a receiver has two or three
REPORT_DESCRIPTOR_MOST :: 1536 // our choice: twice what an elaborate receiver sends

// What one interface's reports mean, and what was down at the last of them.
Hid :: struct {
	layout:  Layout,
	keys:    [REPORT_IDS_MOST]Key_Set, // by report ID, so that one report does not release
	buttons: [REPORT_IDS_MOST]u32, // what another holds down
}

// One HID interface with an interrupt IN endpoint, as the configuration tells of it.
Interface :: struct {
	number:     u8,
	boot:       u8, // 1 a boot keyboard, 2 a boot mouse. HID 1.11, 4.2 and 4.3
	descriptor: u16, // bytes of its report descriptor
	address:    u8,
	interval:   u8,
	packet:     u16, // wMaxPacketSize
	pipe:       ^Pipe,
}

// HID 1.11, B.1 and B.2: the reports of the boot protocol, as report descriptors.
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

// Starts every HID interface of a device whose reports we understand.
hid_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	found: [INTERFACES_MOST]Interface
	count := 0

	current: ^Interface
	r := base.Reader{data = configuration}
	for r.at < len(r.data) {
		start := r.at
		length := int(base.reader_read(&r, u8))
		type := base.reader_read(&r, u8)
		if length < 2 || !base.reader_skip(&r, length - 2) {
			break
		}
		body := base.Reader{data = configuration[start:][:length], at = 2}
		switch type {
		case DESCRIPTOR_INTERFACE: // USB 2.0, 9.6.5
			number := base.reader_read(&body, u8)
			alternate := base.reader_read(&body, u8)
			base.reader_skip(&body, 1)
			class := base.reader_read(&body, u8)
			subclass := base.reader_read(&body, u8)
			protocol := base.reader_read(&body, u8)
			current = nil
			if !body.failed && alternate == 0 && class == CLASS_HID && count < INTERFACES_MOST {
				current = &found[count]
				count += 1
				current.number = number
				current.boot = protocol if subclass == 1 && protocol <= 2 else 0
			}
		case DESCRIPTOR_HID: // HID 1.11, 6.2.1
			base.reader_skip(&body, 3)
			for _ in 0 ..< base.reader_read(&body, u8) {
				kind := base.reader_read(&body, u8)
				bytes := base.reader_read(&body, u16)
				if current != nil && !body.failed && kind == DESCRIPTOR_REPORT {
					current.descriptor = bytes
					break
				}
			}
		case DESCRIPTOR_ENDPOINT: // USB 2.0, 9.6.6
			address := base.reader_read(&body, u8)
			attributes := base.reader_read(&body, u8)
			packet := base.reader_read(&body, u16)
			interval := base.reader_read(&body, u8)
			// We want interrupt endpoints that send. One is enough for an interface.
			if current == nil || current.address != 0 || body.failed || address & 0x80 == 0 || attributes & 3 != 3 ||
			   address & 0xF == 0 || packet & 0x7FF == 0 {
				continue
			}
			current.address, current.packet, current.interval = address, packet, interval
		}
	}

	opened := 0
	for &interface in found[:count] {
		if interface.address == 0 {
			continue
		}
		pipe := &memory.boot_push(Pipe, 1)[0]
		pipe^ = {
			host     = d.host,
			device   = d.number,
			endpoint = interface.address & 0xF,
			interval = interface.interval,
			packet   = interface.packet & 0x7FF,
			burst    = u8(interface.packet >> 11) & 3,
		}
		if d.host.pipe_open(d.host, pipe) {
			interface.pipe = pipe
			opened += 1
		}
	}
	if opened == 0 {
		return
	}

	if !configuration_set(d, configuration) {
		attach_failed(d.place, "the device does not start")
		return
	}
	for interface in found[:count] {
		if interface.pipe != nil {
			interface_start(d, interface)
		}
	}
}

// Finds out what an interface reports, and asks for the first report.
interface_start :: proc "contextless" (d: ^Device, interface: Interface) {
	pipe, number := interface.pipe, u16(interface.number)
	// The descriptor is read where the reports will go, which leaves the configuration whole.
	free := d.buffer[d.used:]
	layout: Layout
	usable := false
	bytes := int(interface.descriptor)
	if bytes > 0 && bytes <= min(REPORT_DESCRIPTOR_MOST, len(free)) {
		data := free[:bytes]
		for &b in data {
			b = 0
		}
		// HID 1.11, 7.1.1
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
	// A report longer than a packet must be asked for whole. HID 1.11, 8.4
	size := max(int(pipe.packet), layout.longest)
	if !usable || size > len(free) {
		return
	}

	// Only boot devices have two protocols, and one that stays in the wrong one is no use
	// to the boot format; a mouse may refuse to be told what it does anyway. HID 1.11, 7.2.6
	if interface.boot != 0 && !request(d, 0x21, SET_PROTOCOL, u16(!boot), number) && boot {
		attach_failed(d.place, "no boot protocol")
		return
	}
	request(d, 0x21, SET_IDLE, 0, number) // reports only on a change. HID 1.11, 7.2.4

	pipe.hid = &memory.boot_push(Hid, 1)[0]
	pipe.hid.layout = layout
	pipe.report = free[:size]
	d.used = min(d.used + (size + 63) &~ 63, len(d.buffer))
	for field in layout.fields[:layout.field_count] {
		if field.page == PAGE_KEYBOARD {
			g_keyboards += 1
			break
		}
	}
	d.host.pipe_ask(d.host, pipe)
}

// Pushes what a report changed: modifiers first, then keys let go, then keys pressed.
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
	for usage in 0xE0 ..= 0xE7 { // HID Usage Tables 1.7, 10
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
