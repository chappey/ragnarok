#+private
package usb

// Parses HID report descriptors, which say where keys, buttons and axes are in a report. [doc:drivers#7]
// Follows [spec:hid-1.11] and [spec:hid-usage-1.7]

import "kernel:dsa"

REPORT_BYTES_MOST :: 1024 // our choice: fields that end beyond this are ignored
FIELDS_MOST :: 32 // our choice, for one interface; a keyboard with a mouse has under ten
REPORT_IDS_MOST :: 8 // our choice: supported reports of one interface
USAGE_RANGES_MOST :: 32 // our choice, for one item
PUSH_MOST :: 4 // our choice

// [spec:hid-usage-1.7#p18] (3); usages from [spec:hid-usage-1.7#p37] (4.1) to [spec:hid-usage-1.7#p40] (4.3),
// [spec:hid-usage-1.7#p63] (5.3) and [spec:hid-usage-1.7#p90] (10)
PAGE_DESKTOP    :: u16(0x01)
PAGE_SIMULATION :: u16(0x02)
PAGE_KEYBOARD   :: u16(0x07)
PAGE_BUTTON     :: u16(0x09)

USAGE_POINTER  :: u16(0x01)
USAGE_MOUSE    :: u16(0x02)
USAGE_JOYSTICK :: u16(0x04)
USAGE_PAD      :: u16(0x05)
USAGE_X        :: u16(0x30)
USAGE_Y        :: u16(0x31)
USAGE_RZ       :: u16(0x35) // Z, Rx and Ry are in between
USAGE_WHEEL    :: u16(0x38)
USAGE_HAT      :: u16(0x39)

USAGE_ACCELERATOR :: u16(0xC4)
USAGE_BRAKE       :: u16(0xC5)
USAGE_ROLLOVER :: u16(0x01) // more keys are down than the keyboard can report

// Consecutive elements of one main item, with usages from first to last
Field :: struct {
	at:          u32, // in bits, after the report ID
	count:       u32,
	size:        u8, // in bits, 1 to 32
	report:      u8, // its row in Layout.reports
	array:       bool, // each element holds a usage, not a value
	relative:    bool,
	pad:         bool, // belongs to a game pad, see hid_pad.odin
	page:        u16,
	first, last: u16,
	low, high:   i64, // the logical range. In an array, low stands for `first`
}

// The supported contents of a report descriptor
Layout :: struct {
	fields:       [FIELDS_MOST]Field,
	field_count:  int,
	ids:          [REPORT_IDS_MOST]u8,
	report_count: int,
	numbered:     bool, // every report begins with its ID
	longest:      int, // bytes of the longest input report, with the ID
	kind:         Pad_Kind, // for a game pad
}

Key_Set :: [4]u64 // one bit for each usage of the keyboard page up to 255

// The state in one report
Values :: struct {
	report:        int, // which of Layout.ids
	keys:          Key_Set,
	buttons:       u32, // button 1 in the lowest bit
	keys_valid:    bool, // the report has complete key state
	buttons_valid: bool,
	x, y, wheel:   i16,
	pad:           Pad_Values,
}

// Global items. [spec:hid-1.11#p45] (6.2.2.7)
@(private="file")
Globals :: struct {
	page:                   u16,
	id:                     u8,
	size, count:            u32,
	low, high, high_unsigned: i64,
}

@(private="file")
Usage_Range :: struct {
	page:        u16, // 0: use the global page at the main item
	first, last: u16,
}

// Local items, reset after each main item. [spec:hid-1.11#p49] (6.2.2.8)
@(private="file")
Locals :: struct {
	ranges:       [USAGE_RANGES_MOST]Usage_Range,
	count:        int,
	minimum:      u32,
	maximum:      u32,
	has_minimum:  bool,
	has_maximum:  bool,
	extended:     bool, // the minimum included a usage page
	delimited:    bool,
	chosen:       bool, // a usage of the delimited set was already used
}

// One item of a descriptor. [spec:hid-1.11#p36] (6.2.2.2)
@(private="file")
Item :: struct {
	tag:    u8, // with its type, as in the prefix
	size:   int, // of its data: 0, 1, 2 or 4 bytes
	data:   u32,
	signed: i64, // the same data as a signed number
}

@(private="file")
Parser :: struct {
	layout:  ^Layout,
	globals: Globals,
	pushed:  [PUSH_MOST]Globals,
	pushes:  int,
	locals:  Locals,
	bits:    [256]u32, // the current size of the input report of each ID
	depth:   int, // of collections
	pointer: bool, // inside an application collection of a mouse or a pointer
	pad:     bool, // inside one of a game pad or a joystick
}

// Parses a report descriptor. False if it has no supported field. [spec:hid-1.11#p33] (6.2.2)
report_parse :: proc "contextless" (descriptor: []u8, layout: ^Layout) -> bool {
	layout^ = {}
	p := Parser{layout = layout}
	r := dsa.Reader{data = descriptor}
	for r.at < len(r.data) {
		item := item_read(&r) or_break
		switch item.tag & 0x0C {
		case 0x00:
			main_item(&p, item)
			p.locals = {}
		case 0x04:
			if !global_item(&p, item) {
				return false
			}
		case 0x08:
			local_item(&p, item)
		}
	}
	longest := u32(0)
	for b in p.bits {
		longest = max(longest, b)
	}
	layout.longest = int((longest + 7) / 8) + int(layout.numbered)
	layout.kind = pad_kind(layout)
	return layout.field_count > 0
}

@(private="file")
item_read :: proc "contextless" (r: ^dsa.Reader) -> (item: Item, ok: bool) {
	prefix := dsa.reader_read(r, u8)
	if prefix == 0xFE { // a long item, of which none are defined. [spec:hid-1.11#p37] (6.2.2.3)
		size := int(dsa.reader_read(r, u8))
		dsa.reader_skip(r, 1 + size)
		return {tag = 0x0C}, !r.failed // of the reserved type
	}
	item.tag = prefix & 0xFC
	switch prefix & 3 {
	case 1:
		item.size = 1
		item.data = u32(dsa.reader_read(r, u8))
		item.signed = i64(i8(item.data))
	case 2:
		item.size = 2
		item.data = u32(dsa.reader_read(r, u16))
		item.signed = i64(i16(item.data))
	case 3:
		item.size = 4
		item.data = dsa.reader_read(r, u32)
		item.signed = i64(i32(item.data))
	}
	return item, !r.failed
}

@(private="file")
main_item :: proc "contextless" (p: ^Parser, item: Item) {
	switch item.tag {
	case 0x80: // Input. [spec:hid-1.11#p39] (6.2.2.5)
		input_item(p, item.data)
	case 0xA0: // Collection. [spec:hid-1.11#p43] (6.2.2.6)
		if p.depth == 0 && item.data == 1 && p.locals.count > 0 {
			first := p.locals.ranges[0]
			page := first.page if first.page != 0 else p.globals.page
			p.pointer = page == PAGE_DESKTOP && (first.first == USAGE_POINTER || first.first == USAGE_MOUSE)
			p.pad = page == PAGE_DESKTOP && (first.first == USAGE_JOYSTICK || first.first == USAGE_PAD)
		}
		p.depth += 1
	case 0xC0: // End Collection
		p.depth = max(p.depth - 1, 0)
		p.pointer &&= p.depth > 0
		p.pad &&= p.depth > 0
	}
}

// False if the stack of pushed items overflows. [spec:hid-1.11#p45] (6.2.2.7)
@(private="file")
global_item :: proc "contextless" (p: ^Parser, item: Item) -> bool {
	g := &p.globals
	switch item.tag {
	case 0x04: g.page = u16(item.data)
	case 0x14: g.low = item.signed
	case 0x24: g.high, g.high_unsigned = item.signed, i64(item.data)
	case 0x74: g.size = item.data
	case 0x94: g.count = item.data
	case 0x84: // Report ID
		if item.data > 0 && item.data <= 0xFF {
			g.id = u8(item.data)
			p.layout.numbered = true
		}
	case 0xA4: // Push
		if p.pushes == PUSH_MOST {
			return false
		}
		p.pushed[p.pushes] = g^
		p.pushes += 1
	case 0xB4: // Pop
		if p.pushes > 0 {
			p.pushes -= 1
			g^ = p.pushed[p.pushes]
		}
	}
	return true
}

// [spec:hid-1.11#p49] (6.2.2.8)
@(private="file")
local_item :: proc "contextless" (p: ^Parser, item: Item) {
	l := &p.locals
	switch item.tag {
	case 0x08: // Usage. Four bytes include the page
		page := u16(item.data >> 16) if item.size == 4 else 0
		if !l.delimited || !l.chosen {
			usage_add(l, page, u16(item.data), u16(item.data))
			l.chosen = l.delimited
		}
	case 0x18:
		l.minimum, l.has_minimum, l.extended = item.data, true, item.size == 4
		range_add(l)
	case 0x28:
		l.maximum, l.has_maximum = item.data, true
		range_add(l)
	case 0xA8: // Delimiter: of the usages that follow, the first is preferred
		l.delimited, l.chosen = item.data == 1, false
	}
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

// Adds a usage range once both the minimum and the maximum are known, in either order.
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

// Records the supported fields of an Input item, and advances past its data.
@(private="file")
input_item :: proc "contextless" (p: ^Parser, flags: u32) {
	globals, locals := &p.globals, &p.locals
	bits := &p.bits[globals.id]
	// Far above any supported report, and far below an overflow
	BITS_MOST :: u64(1) << 20
	at := u64(bits^)
	size, count := u64(globals.size), u64(globals.count)
	bits^ = u32(min(at + min(size, BITS_MOST) * min(count, BITS_MOST), BITS_MOST))

	constant, variable := flags & 1 != 0, flags & 2 != 0
	if constant || size == 0 || size > 32 || at >= REPORT_BYTES_MOST * 8 {
		return
	}
	// The report ID adds a byte.
	count = min(count, ((REPORT_BYTES_MOST - 1) * 8 - min(at, (REPORT_BYTES_MOST - 1) * 8)) / size)

	// A maximum such as 255 written in one byte reads as -1. [spec:hid-1.11#p45] (6.2.2.7)
	high := globals.high
	if globals.low >= 0 && high < globals.low {
		high = globals.high_unsigned
	}

	before := u64(0) // usages in the previous ranges
	for range, i in locals.ranges[:locals.count] {
		length := u64(range.last - range.first) + 1
		field := Field {
			size     = u8(size),
			array    = !variable,
			relative = flags & 4 != 0,
			pad      = p.pad,
			page     = range.page if range.page != 0 else globals.page,
			first    = range.first,
			last     = range.last,
			low      = globals.low,
			high     = high,
		}
		if variable {
			// One usage for each element. Further elements use the last usage.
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
		if field.count > 0 && field_is_supported(field, p.pointer, p.pad) {
			field_add(p.layout, field, globals.id)
		}
	}
}

// [doc:drivers#7] (7.3)
@(private="file")
field_is_supported :: proc "contextless" (field: Field, pointer, pad: bool) -> bool {
	switch field.page {
	case PAGE_KEYBOARD:
		return true
	case PAGE_BUTTON:
		return (pointer || pad) && field.first <= 32 && field.last >= 1
	case PAGE_SIMULATION:
		return pad && !field.array && field.first <= USAGE_BRAKE && field.last >= USAGE_ACCELERATOR
	case PAGE_DESKTOP:
		if pad {
			has_axis := field.first <= USAGE_RZ && field.last >= USAGE_X
			has_hat := field.first <= USAGE_HAT && field.last >= USAGE_HAT
			return !field.array && !field.relative && (has_axis || has_hat)
		}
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

// Parses one report. False if it is not a supported one. [spec:hid-1.11#p65] (8)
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

	has_keys, has_buttons, keys_cut, buttons_cut, pad_cut, rollover: bool
	x, y, wheel: i64
	for &field in layout.fields[:layout.field_count] {
		if int(field.report) != values.report {
			continue
		}
		has_keys ||= field.page == PAGE_KEYBOARD
		has_buttons ||= field.page == PAGE_BUTTON && !field.pad
		size := int(field.size)
		for i in 0 ..< int(field.count) {
			at := int(field.at) + i * size
			if at + size > len(data) * 8 { // the report is too short
				keys_cut ||= field.page == PAGE_KEYBOARD
				buttons_cut ||= field.page == PAGE_BUTTON
				pad_cut ||= field.pad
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
					continue // a null value. [spec:hid-1.11#p39] (6.2.2.5)
				}
			} else {
				usage = min(i64(field.first) + i64(i), i64(field.last))
			}
			if field.pad && field.page != PAGE_KEYBOARD {
				pad_value(&values.pad, &field, usage, value)
				continue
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
	values.pad.valid &&= !pad_cut
	values.x, values.y, values.wheel = i16(x), i16(y), i16(wheel)
	return values, true
}

// Reads `size` bits at bit `at` as an unsigned number. The caller checks the bounds. [spec:hid-1.11#p29] (5.8)
@(private="file")
bits_read :: proc "contextless" (data: []u8, at, size: int) -> i64 {
	gathered := u64(0)
	for i in 0 ..< (at % 8 + size + 7) / 8 {
		gathered |= u64(data[at / 8 + i]) << uint(8 * i)
	}
	return i64(gathered >> uint(at % 8) & (1 << uint(size) - 1))
}
