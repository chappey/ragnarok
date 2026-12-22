#+private
package usb

import "../base"
import "../input"
import "../memory"

PIPES_MOST :: 4 // of one device; a gaming keyboard or a receiver has two or three

// Starts every boot keyboard and boot mouse a device has. HID 1.11, 4.2 and 4.3
hid_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	pipes: [PIPES_MOST]^Pipe
	interfaces: [PIPES_MOST]u8
	count := 0

	wanted := false
	kind: Report_Kind
	interface: u8
	r := base.Reader{data = configuration}
	for r.at < len(r.data) && count < PIPES_MOST {
		start := r.at
		length := int(base.reader_read(&r, u8))
		type := base.reader_read(&r, u8)
		if length < 2 || !base.reader_skip(&r, length - 2) {
			break
		}
		body := base.Reader{data = configuration[start:][:length], at = 2}
		switch type {
		case DESCRIPTOR_INTERFACE: // USB 2.0, 9.6.5
			interface = base.reader_read(&body, u8)
			alternate := base.reader_read(&body, u8)
			base.reader_skip(&body, 1)
			class := base.reader_read(&body, u8)
			subclass := base.reader_read(&body, u8)
			protocol := base.reader_read(&body, u8)
			wanted = !body.failed && alternate == 0 && class == CLASS_HID && subclass == 1 && (protocol == 1 || protocol == 2)
			kind = .Keyboard if protocol == 1 else .Mouse
		case DESCRIPTOR_ENDPOINT: // USB 2.0, 9.6.6
			address := base.reader_read(&body, u8)
			attributes := base.reader_read(&body, u8)
			packet := base.reader_read(&body, u16)
			interval := base.reader_read(&body, u8)
			size := int(packet & 0x7FF)
			// We want interrupt endpoints that send. One is enough for an interface.
			if !wanted || body.failed || address & 0x80 == 0 || attributes & 3 != 3 || size == 0 || d.used + size > len(d.buffer) {
				continue
			}
			wanted = false
			pipe := &memory.boot_push(Pipe, 1)[0]
			pipe^ = {
				host     = d.host,
				device   = d.number,
				endpoint = address & 0xF,
				interval = interval,
				packet   = u16(size),
				burst    = u8(packet >> 11) & 3,
				report   = d.buffer[d.used:][:size],
				kind     = kind,
			}
			d.used += (size + 63) &~ 63
			if pipe.endpoint != 0 && d.host.pipe_open(d.host, pipe) {
				pipes[count], interfaces[count] = pipe, interface
				count += 1
			}
		}
	}
	if count == 0 {
		return
	}

	if !configuration_set(d, configuration) {
		attach_failed(d.place, "the device does not start")
		return
	}
	for pipe, i in pipes[:count] {
		// Reports in the fixed boot format, and only on a change. A mouse may refuse the second.
		if !request(d, 0x21, SET_PROTOCOL, 0, u16(interfaces[i])) {
			attach_failed(d.place, "no boot protocol")
			continue
		}
		request(d, 0x21, SET_IDLE, 0, u16(interfaces[i]))
		g_keyboards += int(pipe.kind == .Keyboard)
		d.host.pipe_ask(d.host, pipe)
	}
}

// HID 1.11, B.1: a byte of modifiers, one reserved, then up to six keys that are down.
keyboard_report :: proc "contextless" (pipe: ^Pipe, report: []u8) {
	if len(report) < 8 || report[2] == 1 { // more keys are down than fit
		return
	}
	changed := pipe.last[0] ~ report[0]
	for i in u8(0) ..< 8 {
		if changed & (1 << i) != 0 {
			input.push(input.Key{usage = 0xE0 + i, down = report[0] & (1 << i) != 0})
		}
	}
	for key in pipe.last[2:] {
		if key > 3 && !contains(report[2:8], key) {
			input.push(input.Key{usage = key, down = false})
		}
	}
	for key in report[2:8] {
		if key > 3 && !contains(pipe.last[2:], key) {
			input.push(input.Key{usage = key, down = true})
		}
	}
	copy(pipe.last[:], report[:8])
}

// HID 1.11, B.2: a byte of buttons, then motion right and down.
mouse_report :: proc "contextless" (pipe: ^Pipe, report: []u8) {
	if len(report) < 3 {
		return
	}
	changed := pipe.last[0] ~ report[0]
	for i in u8(0) ..< 3 {
		if changed & (1 << i) != 0 {
			input.push(input.Button{number = i + 1, down = report[0] & (1 << i) != 0})
		}
	}
	if report[1] != 0 || report[2] != 0 {
		input.push(input.Motion{x = i16(i8(report[1])), y = i16(i8(report[2]))})
	}
	pipe.last[0] = report[0]
}

contains :: proc "contextless" (bytes: []u8, wanted: u8) -> bool {
	for b in bytes {
		if b == wanted {
			return true
		}
	}
	return false
}
