#+private
package usb

// HID report descriptors: where keys, buttons and axes are in a report. Drivers 7

import "kernel:klib"

REPORT_BYTES_MOST :: 1024 // our choice: a field that ends further in is dropped
FIELDS_MOST :: 32 // our choice, for one interface; a keyboard with a mouse has under ten
REPORT_IDS_MOST :: 8 // our choice: reports of one interface with something we understand
USAGE_RANGES_MOST :: 32 // our choice, for one item
PUSH_MOST :: 4 // our choice

// HID Usage Tables 1.7, 3; usages from 4.1 to 4.3 and from 10
PAGE_DESKTOP  :: u16(0x01)
PAGE_KEYBOARD :: u16(0x07)
PAGE_BUTTON   :: u16(0x09)

USAGE_POINTER  :: u16(0x01)
USAGE_MOUSE    :: u16(0x02)
USAGE_X        :: u16(0x30)
USAGE_Y        :: u16(0x31)
USAGE_WHEEL    :: u16(0x38)
USAGE_ROLLOVER :: u16(0x01) // more keys are down than the keyboard can tell

// Some elements of one main item: their usages run from first to last.
Field :: struct {
	at:          u32, // in bits, after the report ID
	count:       u32,
	size:        u8, // in bits, 1 to 32
	report:      u8, // its row in Layout.reports
	array:       bool, // an element names a usage, instead of being its value
	relative:    bool,
	page:        u16,
	first, last: u16,
	low, high:   i64, // the logical range. In an array, low stands for `first`
}

// What a report descriptor says, as far as we understand it.
Layout :: struct {
	fields:       [FIELDS_MOST]Field,
	field_count:  int,
	ids:          [REPORT_IDS_MOST]u8,
	report_count: int,
	numbered:     bool, // every report begins with its ID
	longest:      int, // bytes of the longest input report, with the ID
}

Key_Set :: [4]u64 // one bit for each usage of the keyboard page up to 255

// What one report says.
Values :: struct {
	report:        int, // which of Layout.ids
	keys:          Key_Set,
	buttons:       u32, // button 1 in the lowest bit
	keys_valid:    bool, // the report tells all about its keys
	buttons_valid: bool,
	x, y, wheel:   i16,
}

// Global items. HID 1.11, 6.2.2.7
@(private="file")
Globals :: struct {
	page:                   u16,
	id:                     u8,
	size, count:            u32,
	low, high, high_unsigned: i64,
}

@(private="file")
Usage_Range :: struct {
	page:        u16, // 0 is the page in force at the main item
	first, last: u16,
}

// Local items, gone after each main item. HID 1.11, 6.2.2.8
@(private="file")
Locals :: struct {
	ranges:       [USAGE_RANGES_MOST]Usage_Range,
	count:        int,
	minimum:      u32,
	maximum:      u32,
	has_minimum:  bool,
	has_maximum:  bool,
	extended:     bool, // the minimum had a page of its own
	delimited:    bool,
	chosen:       bool, // the delimited set has given its usage
}

// Reads a report descriptor. False if nothing in it is of use. HID 1.11, 6.2.2
report_parse :: proc "contextless" (descriptor: []u8, layout: ^Layout) -> bool {
	layout^ = {}
	globals: Globals
	stack: [PUSH_MOST]Globals
	pushed := 0
	locals: Locals
	bits: [256]u32 // taken so far by the input report of each ID
	depth := 0
	pointer := false // inside an application collection of a mouse or a pointer

	r := klib.Reader{data = descriptor}
	for r.at < len(r.data) {
		prefix := klib.reader_read(&r, u8)
		if prefix == 0xFE { // a long item, of which none are defined. HID 1.11, 6.2.2.3
			size := int(klib.reader_read(&r, u8))
			klib.reader_skip(&r, 1 + size)
			continue
		}
		// HID 1.11, 6.2.2.2
		data: u32
		signed: i64
		size := int(prefix & 3)
		switch size {
		case 1:
			data = u32(klib.reader_read(&r, u8))
			signed = i64(i8(data))
		case 2:
			data = u32(klib.reader_read(&r, u16))
			signed = i64(i16(data))
		case 3:
			data = klib.reader_read(&r, u32)
			signed = i64(i32(data))
		}
		if r.failed {
			break
		}

		switch prefix & 0xFC {
		case 0x80: // Input. HID 1.11, 6.2.2.5
			input_item(layout, &globals, &locals, &bits[globals.id], data, pointer)
		case 0xA0: // Collection. HID 1.11, 6.2.2.6
			if depth == 0 && data == 1 && locals.count > 0 {
				first := locals.ranges[0]
				page := first.page if first.page != 0 else globals.page
				pointer = page == PAGE_DESKTOP && (first.first == USAGE_POINTER || first.first == USAGE_MOUSE)
			}
			depth += 1
		case 0xC0: // End Collection
			depth = max(depth - 1, 0)
			pointer &&= depth > 0

		case 0x04: globals.page = u16(data)
		case 0x14: globals.low = signed
		case 0x24: globals.high, globals.high_unsigned = signed, i64(data)
		case 0x74: globals.size = data
		case 0x94: globals.count = data
		case 0x84:
			if data > 0 && data <= 0xFF {
				globals.id = u8(data)
				layout.numbered = true
			}
		case 0xA4:
			if pushed == PUSH_MOST {
				return false
			}
			stack[pushed] = globals
			pushed += 1
		case 0xB4:
			if pushed > 0 {
				pushed -= 1
				globals = stack[pushed]
			}

		case 0x08: // Usage; four bytes carry the page as well
			page := u16(data >> 16) if size == 3 else 0
			if !locals.delimited || !locals.chosen {
				usage_add(&locals, page, u16(data), u16(data))
				locals.chosen = locals.delimited
			}
		case 0x18:
			locals.minimum, locals.has_minimum, locals.extended = data, true, size == 3
			range_add(&locals)
		case 0x28:
			locals.maximum, locals.has_maximum = data, true
			range_add(&locals)
		case 0xA8: // Delimiter: of the usages that follow, the first is preferred
			locals.delimited, locals.chosen = data == 1, false
		}
		if prefix & 0x0C == 0 { // any main item
			locals = {}
		}
	}

	longest := u32(0)
	for b in bits {
		longest = max(longest, b)
	}
	layout.longest = int((longest + 7) / 8) + int(layout.numbered)
	return layout.field_count > 0
}

@(private="file")
usage_add :: proc "contextless" (locals: ^Locals, page, first, last: u16) {
	if locals.count > 0 {
		before := &locals.ranges[locals.count - 1]
		if before.page == page && int(before.last) + 1 == int(first) {
			before.last = last
			return
		}
	}
	if locals.count < USAGE_RANGES_MOST {
		locals.ranges[locals.count] = {page, first, last}
		locals.count += 1
	}
}

// Takes a Usage Minimum and Maximum once both are there, in either order.
@(private="file")
range_add :: proc "contextless" (locals: ^Locals) {
	if !locals.has_minimum || !locals.has_maximum {
		return
	}
	locals.has_minimum, locals.has_maximum = false, false
	page := u16(locals.minimum >> 16) if locals.extended else 0
	first, last := u16(locals.minimum), u16(locals.maximum)
	if first <= last {
		usage_add(locals, page, first, last)
	}
}

// Moves past the data of an Input item, and notes the parts of it we understand.
@(private="file")
input_item :: proc "contextless" (layout: ^Layout, globals: ^Globals, locals: ^Locals, bits: ^u32, flags: u32, pointer: bool) {
	// Far beyond any report we read, and far from overflowing.
	BITS_MOST :: u64(1) << 20
	at := u64(bits^)
	size, count := u64(globals.size), u64(globals.count)
	bits^ = u32(min(at + min(size, BITS_MOST) * min(count, BITS_MOST), BITS_MOST))

	constant, variable := flags & 1 != 0, flags & 2 != 0
	if constant || size == 0 || size > 32 || at >= REPORT_BYTES_MOST * 8 {
		return
	}
	// The ID takes the first byte of the longest report.
	count = min(count, ((REPORT_BYTES_MOST - 1) * 8 - min(at, (REPORT_BYTES_MOST - 1) * 8)) / size)

	// A maximum such as 255 written in one byte reads as -1. HID 1.11, 6.2.2.7
	high := globals.high
	if globals.low >= 0 && high < globals.low {
		high = globals.high_unsigned
	}

	before := u64(0) // usages of the ranges gone by
	for range, i in locals.ranges[:locals.count] {
		length := u64(range.last - range.first) + 1
		field := Field {
			size     = u8(size),
			array    = !variable,
			relative = flags & 4 != 0,
			page     = range.page if range.page != 0 else globals.page,
			first    = range.first,
			last     = range.last,
			low      = globals.low,
			high     = high,
		}
		if variable {
			// One element for each usage, and the rest go with the last one.
			if before >= count {
				break
			}
			elements := count - before if i == locals.count - 1 else min(length, count - before)
			field.at, field.count = u32(at + before * size), u32(elements)
		} else {
			field.at, field.count = u32(at), u32(count)
			field.low += i64(before)
		}
		before += length
		if field.count > 0 && field_understood(field, pointer) {
			field_add(layout, field, globals.id)
		}
	}
}

// Drivers 7.3
@(private="file")
field_understood :: proc "contextless" (field: Field, pointer: bool) -> bool {
	switch field.page {
	case PAGE_KEYBOARD:
		return true
	case PAGE_BUTTON: // a game pad's buttons are not a mouse's
		return pointer && field.first <= 32 && field.last >= 1
	case PAGE_DESKTOP:
		has_axis := field.first <= USAGE_Y && field.last >= USAGE_X
		has_wheel := field.first <= USAGE_WHEEL && field.last >= USAGE_WHEEL
		return pointer && !field.array && field.relative && (has_axis || has_wheel)
	}
	return false
}

@(private="file")
field_add :: proc "contextless" (layout: ^Layout, field: Field, id: u8) {
	if layout.field_count == FIELDS_MOST {
		return
	}
	report := 0
	for report < layout.report_count && layout.ids[report] != id {
		report += 1
	}
	if report == REPORT_IDS_MOST {
		return
	}
	if report == layout.report_count {
		layout.ids[report] = id
		layout.report_count += 1
	}
	layout.fields[layout.field_count] = field
	layout.fields[layout.field_count].report = u8(report)
	layout.field_count += 1
}

// Walks one report. False if it is none that we understand. HID 1.11, 8
report_decode :: proc "contextless" (layout: ^Layout, report: []u8) -> (values: Values, ok: bool) {
	data := report
	id := u8(0)
	if layout.numbered {
		if len(report) == 0 {
			return
		}
		id, data = report[0], report[1:]
	}
	for values.report < layout.report_count && layout.ids[values.report] != id {
		values.report += 1
	}
	if values.report == layout.report_count || len(data) == 0 {
		return
	}

	has_keys, has_buttons, keys_cut, buttons_cut, rollover: bool
	x, y, wheel: i64
	for &field in layout.fields[:layout.field_count] {
		if int(field.report) != values.report {
			continue
		}
		has_keys ||= field.page == PAGE_KEYBOARD
		has_buttons ||= field.page == PAGE_BUTTON
		size := int(field.size)
		for i in 0 ..< int(field.count) {
			at := int(field.at) + i * size
			if at + size > len(data) * 8 { // the report is shorter than it should be
				keys_cut ||= field.page == PAGE_KEYBOARD
				buttons_cut ||= field.page == PAGE_BUTTON
				break
			}
			value := bits_read(data, at, size)
			if field.low < 0 && value >= 1 << uint(size - 1) {
				value -= 1 << uint(size)
			}
			usage: i64
			if field.array {
				usage = i64(field.first) + value - field.low
				if value < field.low || value > field.high || usage > i64(field.last) {
					continue // no control. HID 1.11, 6.2.2.5
				}
			} else {
				usage = min(i64(field.first) + i64(i), i64(field.last))
			}
			on := field.array || value != 0
			switch field.page {
			case PAGE_KEYBOARD:
				if on && usage == i64(USAGE_ROLLOVER) {
					rollover = true
				} else if on && usage > 3 && usage < 256 {
					values.keys[usage / 64] |= 1 << uint(usage % 64)
				}
			case PAGE_BUTTON:
				if on && usage >= 1 && usage <= 32 {
					values.buttons |= 1 << uint(usage - 1)
				}
			case PAGE_DESKTOP:
				switch u16(usage) {
				case USAGE_X:     x = clamp(x + value, -0x8000, 0x7FFF)
				case USAGE_Y:     y = clamp(y + value, -0x8000, 0x7FFF)
				case USAGE_WHEEL: wheel = clamp(wheel + value, -0x8000, 0x7FFF)
				}
			}
		}
	}
	values.keys_valid = has_keys && !keys_cut && !rollover
	values.buttons_valid = has_buttons && !buttons_cut
	values.x, values.y, values.wheel = i16(x), i16(y), i16(wheel)
	return values, true
}

// The unsigned number in `size` bits from bit `at` on, which lie inside data. HID 1.11, 5.8
@(private="file")
bits_read :: proc "contextless" (data: []u8, at, size: int) -> i64 {
	gathered := u64(0)
	for i in 0 ..< (at % 8 + size + 7) / 8 {
		gathered |= u64(data[at / 8 + i]) << uint(8 * i)
	}
	return i64(gathered >> uint(at % 8) & (1 << uint(size) - 1))
}
