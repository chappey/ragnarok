#+vet !unused-procedures
package lib_pdf

import "lib:dsa"
import "lib:strings"

/*
Where each object is: by the tables and streams that the file has for it, 7.5.4 to 7.5.8, or, if they are wrong,
by a search through all of the file. An object is only believed if its own number stands in front of it.
*/

Entry :: struct {
	at:    u32, // Plain: the offset in the file. Packed: the number of the object stream
	index: u16, // Packed: which one there
	kind:  Entry_Kind,
	marks: bit_set[Mark; u8],
}
#assert(size_of(Entry) == 8)

@(private)
Entry_Kind :: enum u8 {
	Missing,
	Free,
	Plain,
	Packed,
}

// Seen already, so that no tree is walked around for ever.
@(private)
Mark :: enum u8 {
	Node, // of the tree of pages
	Outline,
}

SECTIONS_MOST :: 4096 // our choice: updates of one file

@(private)
xref_read :: proc "contextless" (d: ^Document) -> Error {
	// Behind the last startxref. 7.5.5
	at, found := 0, false
	for i := len(d.bytes) - 9; i >= max(len(d.bytes) - 4096, 0); i -= 1 {
		if begins_with(d.bytes, i, "startxref") {
			i += 9
			at, found = digits_read(d.bytes, &i)
			break
		}
	}
	if !found {
		return .Damaged
	}
	for number in 0 ..< SECTIONS_MOST {
		trailer, ok := section_read(d, at, number == 0)
		if !ok {
			return .Too_Large if d.entries == nil && d.trailer.kind != .None else .Damaged
		}
		before := find(d, trailer, "Prev")
		if before.kind != .Integer {
			return .None
		}
		at = integer(before)
	}
	return .Damaged
}

// Reads a table with its trailer, or a stream that is both. What newer sections said stays.
@(private)
section_read :: proc "contextless" (d: ^Document, offset: int, is_newest: bool) -> (trailer: Value, ok: bool) {
	first := clamp(d.start + offset, 0, len(d.bytes))
	at := blanks_skip(d.bytes, first)
	if !charge(d, at - first) {
		return
	}
	if begins_with(d.bytes, at, "xref") {
		if is_newest {
			trailer = table_read(d, at + 4, only_trailer = true) or_return
			entries_make(d, trailer) or_return
		}
		trailer = table_read(d, at + 4, only_trailer = false) or_return
		// Objects that are hidden from older readers. 7.5.8.4
		if hidden := find(d, trailer, "XRefStm"); hidden.kind == .Integer {
			xref_stream_read(d, d.start + integer(hidden), false)
		}
		return trailer, true
	}
	return xref_stream_read(d, at, is_newest)
}

@(private)
entries_make :: proc "contextless" (d: ^Document, trailer: Value) -> bool {
	d.trailer = trailer
	return entries_new(d, integer(find(d, trailer, "Size")))
}

@(private)
entries_new :: proc "contextless" (d: ^Document, wanted: int) -> bool {
	count := clamp(wanted, 1, OBJECTS_MOST)
	bytes := count * size_of(Entry)
	if bytes > len(d.arena.memory) / 3 {
		return false
	}
	d.entries = ([^]Entry)(raw_data(dsa.arena_push(&d.arena, bytes, 16)))[:count]
	return true
}

@(private)
entry_set :: proc "contextless" (d: ^Document, number: int, e: Entry) {
	if number >= 0 && number < len(d.entries) && d.entries[number].kind == .Missing {
		d.entries[number] = e
	}
}

@(private)
table_read :: proc "contextless" (d: ^Document, from: int, only_trailer: bool) -> (trailer: Value, ok: bool) {
	at := blanks_skip(d.bytes, from)
	start := at
	for !begins_with(d.bytes, at, "trailer") {
		first := digits_read(d.bytes, &at) or_return
		count := digits_read(d.bytes, &at) or_return
		for i in 0 ..< count {
			offset := digits_read(d.bytes, &at) or_return
			generation := digits_read(d.bytes, &at) or_return
			at = blanks_skip(d.bytes, at)
			if at >= len(d.bytes) || (d.bytes[at] != 'n' && d.bytes[at] != 'f') {
				return
			}
			is_free := d.bytes[at] == 'f'
			at += 1
			if i == 0 && first == 1 && is_free && generation == 65535 {
				first = 0 // some count from the wrong number
			}
			if !only_trailer && first + i < len(d.entries) {
				if is_free {
					entry_set(d, first + i, {kind = .Free})
				} else if offset > 0 && offset <= BYTES_MOST {
					entry_set(d, first + i, {kind = .Plain, at = u32(offset)})
				}
			}
		}
		at = blanks_skip(d.bytes, at)
		if !charge(d, at - start) {
			return
		}
		start = at
	}
	trailer, at, _ = value_read(d.bytes, at + len("trailer"))
	return trailer, charge(d, at - start) && trailer.kind == .Dict
}

// 7.5.8
@(private)
xref_stream_read :: proc "contextless" (d: ^Document, at: int, is_newest: bool) -> (v: Value, ok: bool) {
	v = object_at(d, at, 0) or_return
	v.owner = {} // it is never encrypted, and neither is what a trailer says. 7.5.8.2
	if !name_is(find(d, v, "Type"), "XRef") {
		return
	}
	if is_newest && !entries_make(d, v) {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	widths: [3]f64
	if numbers_get(d, find(d, v, "W"), widths[:]) != 3 {
		return
	}
	for w in widths {
		if w < 0 || w > 8 {
			return
		}
	}
	if int(widths[0]) + int(widths[1]) + int(widths[2]) == 0 { // then there could be any number of entries
		return
	}
	stream := stream_open(d, v) or_return
	in_ := Input{source = stream.source, document = d}
	index := find(d, v, "Index")
	index_at := 0
	for section := 0; ; section += 1 {
		first, count: int
		if index.kind == .Array {
			a := item_next(d, index, &index_at) or_break
			b := item_next(d, index, &index_at) or_break
			first, count = integer(a, -1), integer(b, -1)
		} else if section == 0 {
			count = integer(find(d, v, "Size"))
		} else {
			break
		}
		if first < 0 || count < 0 {
			return
		}
		for i in 0 ..< count {
			fields := [3]int{1, 0, 0}
			for w, k in widths {
				value := u64(0)
				for _ in 0 ..< int(w) {
					byte, more := input_byte(&in_)
					if !more {
						return v, true // what there was counts
					}
					value = value << 8 | u64(byte)
				}
				if w > 0 {
					fields[k] = int(min(value, 1 << 52))
				}
			}
			if first + i >= len(d.entries) {
				continue
			}
			switch fields[0] {
			case 0: entry_set(d, first + i, {kind = .Free})
			case 1:
				if fields[1] > 0 && fields[1] <= BYTES_MOST {
					entry_set(d, first + i, {kind = .Plain, at = u32(fields[1])})
				}
			case 2:
				if fields[1] < len(d.entries) && fields[2] <= int(max(u16)) {
					entry_set(d, first + i, {kind = .Packed, at = u32(fields[1]), index = u16(fields[2])})
				}
			}
		}
	}
	return v, true
}

// -- One object --

NESTING_MOST :: 6 // our choice: an object in a stream whose length is another object is 3 deep

// The object with that number, or None. 7.3.10
object_load :: proc "contextless" (d: ^Document, number: u32) -> (v: Value) {
	if d.nesting >= NESTING_MOST || !charge(d, 16) {
		return
	}
	d.nesting += 1
	defer d.nesting -= 1
	for {
		if int(number) >= len(d.entries) {
			return
		}
		e := d.entries[number]
		ok := true
		switch e.kind {
		case .Missing, .Free:
		case .Plain:
			v, ok = object_at(d, d.start + int(e.at), number)
			if !ok && d.start > 0 {
				v, ok = object_at(d, int(e.at), number) // whoever put something in front did not count it
			}
		case .Packed: v, ok = packed_load(d, e, number)
		}
		if ok || d.is_rebuilt || d.is_building || d.work <= 0 {
			v.object = number
			return v if ok else {}
		}
		if d.pages == nil { // a table made here would go with the temporary memory of whoever asks, so `open` does it
			d.is_wrong = true
			return {}
		}
		rebuild(d)
	}
}

// Reads the object that is at an offset. Not ok if there is none, or, unless it is 0, one with another number.
@(private)
object_at :: proc "contextless" (d: ^Document, offset: int, number: u32) -> (v: Value, ok: bool) {
	if offset < 0 || offset >= len(d.bytes) {
		return
	}
	at := offset
	defer charge(d, at - offset) // also if there is none, as blanks can be long
	found := digits_read(d.bytes, &at) or_return
	generation := digits_read(d.bytes, &at) or_return
	at = blanks_skip(d.bytes, at)
	if (number != 0 && found != int(number)) || !begins_with(d.bytes, at, "obj") {
		return
	}
	v, at, _ = value_read(d.bytes, at + 3)
	if v.kind == .Dict {
		at = blanks_skip(d.bytes, at)
		if begins_with(d.bytes, at, "stream") {
			at += 6
			if begins_with(d.bytes, at, "\r\n") {
				at += 2
			} else if at < len(d.bytes) && (d.bytes[at] == '\n' || d.bytes[at] == '\r') {
				at += 1
			}
			v.kind, v.body = .Stream, at
		}
	}
	if v.kind == .Word {
		v = {} // "endobj": nothing is in it
	}
	v.object = u32(min(found, OBJECTS_MOST))
	v.owner = {v.object, u16(min(generation, int(max(u16))))}
	return v, true
}

// -- Object streams, 7.5.7 --

SLOTS :: 64 // our choice

/*
What came out of object streams, one behind the other in a ring. One that was read again only counts as there as
long as it is in the newer half, or else gets a new copy. So whoever has a value from it can read some more
megabytes before that place is used again.
*/
@(private)
Cache :: struct {
	memory: []u8,
	put:    int, // all bytes that were ever put in
	next:   int, // slot
	slots:  [SLOTS]struct {
		stream: u32, // 0: nothing is there
		at:     int, // as `put` counts
		count:  int,
		first:  int, // where the objects begin
		number: int, // of objects
	},
}

@(private)
packed_open :: proc "contextless" (d: ^Document, stream: u32) -> (slot: int, bytes: []u8, ok: bool) {
	c := &d.cache
	size := len(c.memory)
	for s, i in c.slots {
		if s.stream == stream && s.at + size / 2 >= c.put {
			return i, c.memory[s.at % size:][:s.count], true
		}
	}
	if int(stream) >= len(d.entries) || d.entries[stream].kind != .Plain {
		return
	}
	v := object_load(d, stream)
	first, number := integer(get(d, v, "First"), -1), integer(get(d, v, "N"), -1)
	if first < 0 || number < 0 {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	source := stream_open(d, v) or_return
	most := size / 4
	if size - c.put % size < most {
		c.put += size - c.put % size
	}
	into := c.memory[c.put % size:][:most]
	count, _ := stream_load(d, &source, into) // of one that is too large there is the front part
	slot = c.next
	c.next = (slot + 1) % SLOTS
	c.slots[slot] = {stream, c.put, count, first, number}
	c.put += count
	return slot, into[:count], true
}

@(private)
packed_load :: proc "contextless" (d: ^Document, e: Entry, number: u32) -> (v: Value, ok: bool) {
	slot, bytes := packed_open(d, e.at) or_return
	s := &d.cache.slots[slot]
	at, offset := 0, -1
	for i in 0 ..< s.number {
		n := digits_read(bytes, &at) or_break
		o := digits_read(bytes, &at) or_break
		if n == int(number) {
			offset = o
			if i >= int(e.index) { // the same number can be there twice
				break
			}
		}
	}
	charge(d, at)
	if offset < 0 || s.first + offset >= len(bytes) {
		return
	}
	end: int
	v, end, _ = value_read(bytes, s.first + offset)
	charge(d, end - s.first - offset)
	return v, v.kind != .Word
}

// -- Without tables --

/*
Goes through the file for everything that looks like the beginning of an object. The last one with a number counts,
as in a file with updates. Makes new entries while the file is opened, and afterwards fills in those there are.
*/
@(private)
rebuild :: proc "contextless" (d: ^Document) -> Error {
	d.is_building = true
	defer d.is_building = false
	d.is_rebuilt = true
	is_open := d.pages != nil
	d.work = max(d.work, 0) + 2 * len(d.bytes)
	if !is_open {
		most, at := 0, 0
		for number in object_next(d, &at) {
			most = max(most, number)
		}
		if most >= OBJECTS_MOST {
			most = OBJECTS_MOST - 1
		}
		if !entries_new(d, most + 1) {
			return .Too_Large
		}
	}
	for &s in d.cache.slots {
		s.stream = 0
	}
	for &e in d.entries {
		e.kind = .Missing
	}
	root: Value
	trailer: Value
	at := 0
	for {
		number, offset, ok := object_next(d, &at)
		if !ok {
			break
		}
		if number == 0 || number >= len(d.entries) {
			continue
		}
		v := object_at(d, offset, 0) or_continue
		v.owner = {}
		at = max(at, offset + 1)
		d.entries[number] = {kind = .Plain, at = u32(offset - d.start), marks = d.entries[number].marks}
		type := find(d, v, "Type")
		if name_is(type, "Catalog") {
			root = {kind = .Reference, number = f64(number)}
		} else if name_is(type, "XRef") && find(d, v, "Root").kind == .Reference {
			trailer = v
		}
		if v.kind == .Stream && find(d, v, "Length").kind == .Integer {
			if bytes := stream_bytes(d, v); v.body + len(bytes) > at && len(bytes) > 0 {
				at = v.body + len(bytes) // what is in there is none of ours
			}
		}
	}
	for at = bytes_find(d.bytes, 0, "trailer"); at >= 0; at = bytes_find(d.bytes, at + 7, "trailer") {
		v, end, _ := value_read(d.bytes, at + 7)
		if !charge(d, end - at) { // one that is never closed goes up to the end of the file, and so do all behind it
			break
		}
		if v.kind == .Dict && find(d, v, "Root").kind == .Reference {
			trailer = v
		}
	}
	if !is_open {
		if error := crypt_open(d, trailer); error != .None {
			return error
		}
	}
	// What is packed can only be found once all streams are. A newer one of a number may be hidden by that.
	for i in 0 ..< len(d.entries) {
		if d.entries[i].kind == .Plain && name_is(find(d, object_load(d, u32(i)), "Type"), "ObjStm") {
			packed_list(d, u32(i))
		}
	}
	if is_open {
		return .None
	}
	if trailer.kind == .None || !has_entries(get(d, trailer, "Root")) {
		if root.kind == .None { // it may be packed
			for i in 0 ..< len(d.entries) {
				if d.entries[i].kind == .Packed && name_is(find(d, object_load(d, u32(i)), "Type"), "Catalog") {
					root = {kind = .Reference, number = f64(i)}
				}
			}
		}
		if root.kind == .None {
			return .Damaged
		}
		trailer = {kind = .Dict, data = root_text(d, u32(root.number))}
	}
	d.trailer = trailer
	return .None
}

// The least that a trailer has to say.
@(private)
root_text :: proc "contextless" (d: ^Document, number: u32) -> []u8 {
	text := dsa.arena_reserve(&d.arena, 32, 1)
	count := copy(text, "/Root ")
	digits: [10]u8
	at, n := len(digits), number
	for at > 0 && (n > 0 || at == len(digits)) {
		at -= 1
		digits[at] = '0' + u8(n % 10)
		n /= 10
	}
	count += copy(text[count:], digits[at:])
	count += copy(text[count:], " 0 R")
	return text[:count]
}

@(private)
packed_list :: proc "contextless" (d: ^Document, stream: u32) {
	slot, bytes, ok := packed_open(d, stream)
	if !ok {
		return
	}
	at := 0
	for i in 0 ..< min(d.cache.slots[slot].number, int(max(u16))) {
		number := digits_read(bytes, &at) or_break
		digits_read(bytes, &at) or_break
		if number > 0 && number < len(d.entries) && d.entries[number].kind != .Plain {
			d.entries[number] = {kind = .Packed, at = stream, index = u16(i), marks = d.entries[number].marks}
		}
	}
	charge(d, at)
}

// Finds the next "12 0 obj" from `at` on, and goes on behind it.
@(private)
object_next :: proc "contextless" (d: ^Document, at: ^int) -> (number, offset: int, ok: bool) {
	before := at^
	for {
		i := bytes_find(d.bytes, at^, "obj")
		if i < 0 {
			charge(d, len(d.bytes) - before)
			return
		}
		at^ = i + 3
		generation := number_before(d.bytes, i) or_continue
		if generation == 0 || !is_blank(d.bytes[generation - 1]) {
			continue
		}
		offset = number_before(d.bytes, generation) or_continue
		if offset < d.start {
			continue
		}
		from := offset
		number, _ = digits_read(d.bytes, &from)
		return number, offset, charge(d, at^ - before)
	}
}

// Where the number begins that ends in front of a place, or of blanks there.
@(private)
number_before :: proc "contextless" (bytes: []u8, end: int) -> (at: int, ok: bool) {
	at = end
	for at > 0 && is_blank(bytes[at - 1]) {
		at -= 1
	}
	last := at
	for at > 0 && strings.is_digit(bytes[at - 1]) && last - at < 10 {
		at -= 1
	}
	return at, at < last
}
