#+vet !unused-procedures
package h2

import "base:intrinsics"

/*
How HTTP/2 packs the fields of a header: HPACK, RFC 7541. Both sides keep the fields that were sent last in a table, and
name them by number after that. So whatever is read has to be read in order, and to its end, even if nobody wants it.
https://www.rfc-editor.org/rfc/rfc7541.html
*/

TABLE_BYTES_MOST :: 4096 // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.5.2: what counts if nothing is said
ENTRY_BYTES      :: 32 // https://www.rfc-editor.org/rfc/rfc7541.html#section-4.1: what an entry counts beside its text
ENTRIES_MOST     :: TABLE_BYTES_MOST / ENTRY_BYTES
CODE_BITS_MOST   :: 30

Field :: struct {
	name, value: string,
}

// The dynamic table. The zero value is not useful: table_begin sets how much it can hold.
Table :: struct {
	most:    int, // what the entries may count together
	size:    int, // and what they do
	entries: [ENTRIES_MOST]Entry, // a ring
	first:   int, // the oldest
	count:   int,
	end:     int, // of the text in `bytes`
	bytes:   [2 * TABLE_BYTES_MOST]u8, // twice as much, so that it is seldom moved to the front
}

Entry :: struct {
	at, name, value: u16, // where the name begins, with the value right behind it, and how long both are
}

table_begin :: proc "contextless" (t: ^Table) {
	t.most, t.size, t.first, t.count, t.end = TABLE_BYTES_MOST, 0, 0, 0, 0
}

// The first of the dynamic entries is the one that came last. https://www.rfc-editor.org/rfc/rfc7541.html#section-2.3.3
table_get :: proc "contextless" (t: ^Table, index: int) -> (f: Field, ok: bool) {
	if index >= 1 && index <= len(STATIC) {
		return STATIC[index - 1], true
	}
	back := index - len(STATIC)
	if back < 1 || back > t.count {
		return
	}
	e := t.entries[(t.first + t.count - back) % ENTRIES_MOST]
	text := t.bytes[e.at:]
	return {string(text[:e.name]), string(text[e.name:][:e.value])}, true
}

// https://www.rfc-editor.org/rfc/rfc7541.html#section-4.3
table_limit :: proc "contextless" (t: ^Table, most: int) {
	t.most = min(most, TABLE_BYTES_MOST)
	table_evict(t, t.most)
}

@(private="file")
table_evict :: proc "contextless" (t: ^Table, most: int) {
	for t.size > most {
		e := t.entries[t.first]
		t.size -= int(e.name) + int(e.value) + ENTRY_BYTES
		t.first = (t.first + 1) % ENTRIES_MOST
		t.count -= 1
	}
}

// The name can be one of the table itself, but not of an entry that has to go for this one: see field_next.
// https://www.rfc-editor.org/rfc/rfc7541.html#section-4.4
table_add :: proc "contextless" (t: ^Table, f: Field) {
	size := len(f.name) + len(f.value) + ENTRY_BYTES
	table_evict(t, max(t.most - size, 0))
	if size > t.most {
		return // and all others are gone. That is no mistake
	}
	if t.end + size > len(t.bytes) {
		from := int(t.entries[t.first].at) if t.count > 0 else t.end
		copy(t.bytes[:], t.bytes[from:t.end])
		t.end -= from
		for i in 0 ..< t.count {
			t.entries[(t.first + i) % ENTRIES_MOST].at -= u16(from)
		}
	}
	t.entries[(t.first + t.count) % ENTRIES_MOST] = {u16(t.end), u16(len(f.name)), u16(len(f.value))}
	t.end += copy(t.bytes[t.end:], f.name)
	t.end += copy(t.bytes[t.end:], f.value)
	t.count += 1
	t.size += size
}

// -- Reading --

// Reads one field block. The caller sets `data`, `table` and `text`, and takes one field after the other.
Decoder :: struct {
	table:  ^Table,
	data:   []u8, // what is left
	text:   []u8, // room for one field
	begun:  bool, // there was a field, so the size of the table cannot change any more
	failed: bool, // it makes no sense, and with that the whole connection
}

// The next field, whose text is there until the next call. Not ok at the end, or if it `failed`.
field_next :: proc "contextless" (d: ^Decoder) -> (f: Field, ok: bool) {
	for len(d.data) > 0 && !d.failed {
		first := d.data[0]
		if first & 0xE0 == 0x20 { // https://www.rfc-editor.org/rfc/rfc7541.html#section-6.3
			size := integer_read(d, 5)
			if d.begun || size > TABLE_BYTES_MOST {
				d.failed = true
			}
			if !d.failed {
				table_limit(d.table, size)
			}
			continue
		}
		d.begun = true
		if first & 0x80 != 0 { // https://www.rfc-editor.org/rfc/rfc7541.html#section-6.1
			f, ok = table_get(d.table, integer_read(d, 7))
			d.failed ||= !ok
			return f, !d.failed
		}
		// https://www.rfc-editor.org/rfc/rfc7541.html#section-6.2
		adds := first & 0x40 != 0
		index := integer_read(d, 6 if adds else 4)
		used := 0
		if index != 0 {
			named, found := table_get(d.table, index)
			d.failed ||= !found
			// A copy, as adding this field can push out the one that has the name.
			f.name = text_keep(d, &used, named.name)
		} else {
			f.name = string_read(d, &used)
		}
		f.value = string_read(d, &used)
		if d.failed {
			return {}, false
		}
		if adds {
			table_add(d.table, f)
		}
		return f, true
	}
	return {}, false
}

// https://www.rfc-editor.org/rfc/rfc7541.html#section-5.1. Nothing here is longer than 2^28.
integer_read :: proc "contextless" (d: ^Decoder, bits: uint) -> (n: int) {
	if d.failed || len(d.data) == 0 {
		d.failed = true
		return 0
	}
	most := 1 << bits - 1
	n = int(d.data[0]) & most
	d.data = d.data[1:]
	if n < most {
		return
	}
	for shift := uint(0); shift < 28; shift += 7 {
		if len(d.data) == 0 {
			break
		}
		b := d.data[0]
		d.data = d.data[1:]
		n += int(b & 127) << shift
		if b & 128 == 0 {
			return
		}
	}
	d.failed = true
	return 0
}

@(private="file")
text_keep :: proc "contextless" (d: ^Decoder, used: ^int, text: string) -> string {
	if len(text) > len(d.text) - used^ {
		d.failed = true
		return ""
	}
	into := d.text[used^:][:len(text)]
	used^ += copy(into, text)
	return string(into)
}

// https://www.rfc-editor.org/rfc/rfc7541.html#section-5.2
@(private="file")
string_read :: proc "contextless" (d: ^Decoder, used: ^int) -> string {
	packed := len(d.data) > 0 && d.data[0] & 0x80 != 0
	length := integer_read(d, 7)
	if d.failed || length > len(d.data) {
		d.failed = true
		return ""
	}
	bytes := d.data[:length]
	d.data = d.data[length:]
	if !packed {
		return text_keep(d, used, string(bytes))
	}
	count, ok := huffman_read(d.text[used^:], bytes)
	if !ok {
		d.failed = true
		return ""
	}
	text := d.text[used^:][:count]
	used^ += count
	return string(text)
}

// -- Writing --

// How a field goes into the table of the other side
Keep :: enum u8 {
	Yes,
	No, // it is different each time
	Never, // it is a secret that is short enough to be guessed. https://www.rfc-editor.org/rfc/rfc7541.html#section-7.1.3
}

Encoder :: struct {
	table:   Table,
	resized: bool, // the other side has to hear of a new size first
	least:   int, // the smallest since then. https://www.rfc-editor.org/rfc/rfc7541.html#section-4.2
}

// The other side only wants to remember that much.
encoder_limit :: proc "contextless" (e: ^Encoder, most: int) {
	size := min(most, TABLE_BYTES_MOST)
	if size == e.table.most {
		return
	}
	e.least = min(e.least, size) if e.resized else min(size, e.table.most)
	e.resized = true
	table_limit(&e.table, size)
}

// Where text goes that may not all fit
Writer :: struct {
	bytes: []u8,
	count: int,
	cut:   bool,
}

byte_write :: proc "contextless" (w: ^Writer, b: u8) {
	if w.count == len(w.bytes) {
		w.cut = true
		return
	}
	w.bytes[w.count] = b
	w.count += 1
}

// Has to come before the first field of each block.
block_begin :: proc "contextless" (e: ^Encoder, w: ^Writer) {
	if !e.resized {
		return
	}
	if e.least < e.table.most {
		integer_write(w, 0x20, 5, e.least)
	}
	integer_write(w, 0x20, 5, e.table.most)
	e.resized = false
}

// The name has to be in small letters.
field_write :: proc "contextless" (e: ^Encoder, w: ^Writer, f: Field, keep: Keep) {
	named := 0
	for i in 1 ..= len(STATIC) + e.table.count {
		have, _ := table_get(&e.table, i)
		if have.name != f.name {
			continue
		}
		if have.value == f.value && keep != .Never {
			integer_write(w, 0x80, 7, i)
			return
		}
		if named == 0 {
			named = i
		}
	}
	keep := keep
	if keep == .Yes && len(f.name) + len(f.value) + ENTRY_BYTES > e.table.most / 2 { // it would push out all others
		keep = .No
	}
	switch keep {
	case .Yes:   integer_write(w, 0x40, 6, named)
	case .No:    integer_write(w, 0x00, 4, named)
	case .Never: integer_write(w, 0x10, 4, named)
	}
	if named == 0 {
		string_write(w, f.name)
	}
	string_write(w, f.value)
	if keep == .Yes {
		table_add(&e.table, f)
	}
}

integer_write :: proc "contextless" (w: ^Writer, mark: u8, bits: uint, value: int) {
	most := 1 << bits - 1
	if value < most {
		byte_write(w, mark | u8(value))
		return
	}
	byte_write(w, mark | u8(most))
	rest := value - most
	for rest >= 128 {
		byte_write(w, u8(rest & 127) | 128)
		rest >>= 7
	}
	byte_write(w, u8(rest))
}

@(private="file")
string_write :: proc "contextless" (w: ^Writer, text: string) {
	bits := 0
	for c in transmute([]u8)text {
		bits += int(CODE_BITS[c])
	}
	if packed := (bits + 7) / 8; packed < len(text) {
		integer_write(w, 0x80, 7, packed)
		huffman_write(w, text)
		return
	}
	integer_write(w, 0, 7, len(text))
	for c in transmute([]u8)text {
		byte_write(w, c)
	}
}

// -- The Huffman code --

@(private="file")
g_huffman: struct {
	ready: bool,
	codes: [257]u32,
	// The codes of each length are in a row, and so are their symbols in `order`.
	first: [CODE_BITS_MOST + 1]u32,
	at:    [CODE_BITS_MOST + 1]u16,
	count: [CODE_BITS_MOST + 1]u16,
	order: [257]u16,
	short: [256]Short, // what begins with these 8 bits, if that is a whole code
}

@(private="file")
Short :: struct {
	symbol, bits: u8,
}

// E. S. Schwartz and B. Kallick, "Generating a canonical prefix encoding", which RFC 7541 names: codes of one length
// follow each other, and those of the next go on behind them.
@(private="file")
huffman_begin :: proc "contextless" () {
	h := &g_huffman
	if h.ready {
		return
	}
	code, at := u32(0), u16(0)
	for bits in 1 ..= CODE_BITS_MOST {
		code <<= 1
		h.first[bits], h.at[bits] = code, at
		for have, symbol in CODE_BITS {
			if int(have) != bits {
				continue
			}
			h.codes[symbol] = code
			h.order[at] = u16(symbol)
			if bits <= 8 {
				from := code << uint(8 - bits)
				for i in from ..< from + 1 << uint(8 - bits) {
					h.short[i] = {u8(symbol), u8(bits)}
				}
			}
			code += 1
			at += 1
		}
		h.count[bits] = at - h.at[bits]
	}
	h.ready = true
}

huffman_write :: proc "contextless" (w: ^Writer, text: string) {
	huffman_begin()
	hold, bits := u64(0), uint(0)
	for c in transmute([]u8)text {
		length := uint(CODE_BITS[c])
		hold = hold << length | u64(g_huffman.codes[c])
		bits += length
		for bits >= 8 {
			bits -= 8
			byte_write(w, u8(hold >> bits))
		}
	}
	if bits > 0 { // the rest is the start of EOS, which is all ones
		byte_write(w, u8(hold << (8 - bits)) | u8(0xFF >> bits))
	}
}

// https://www.rfc-editor.org/rfc/rfc7541.html#section-5.2
huffman_read :: proc "contextless" (into, bytes: []u8) -> (count: int, ok: bool) {
	huffman_begin()
	h := &g_huffman
	hold, have := u64(0), uint(0) // the bits that are not used yet, at the bottom
	at := 0
	for {
		for have <= 56 && at < len(bytes) {
			hold = hold << 8 | u64(bytes[at])
			at += 1
			have += 8
		}
		if have == 0 {
			return count, true
		}
		// The next bits at the top of 32, with ones behind the end as if EOS came
		next := u32(hold >> (have - 32)) if have >= 32 else u32(hold << (32 - have)) | (1 << (32 - have) - 1)
		symbol, length := u16(0), uint(0)
		if short := h.short[next >> 24]; short.bits != 0 {
			symbol, length = u16(short.symbol), uint(short.bits)
		} else {
			for bits in uint(9) ..= CODE_BITS_MOST {
				if back := next >> (32 - bits) - h.first[bits]; back < u32(h.count[bits]) {
					symbol, length = h.order[u32(h.at[bits]) + back], bits
					break
				}
			}
		}
		if length == 0 || length > have || symbol == 256 { // only the end can be no whole code
			left := hold & (1 << have - 1)
			return count, at == len(bytes) && have < 8 && left == 1 << have - 1
		}
		if count == len(into) {
			return
		}
		into[count] = u8(symbol)
		count += 1
		have -= length
	}
}

// A name in small letters, as every one has to be here
@(private)
name_lower :: proc "contextless" (into: []u8, name: string) -> string {
	count := copy(into, name)
	for &c in into[:count] {
		if c >= 'A' && c <= 'Z' {
			c |= 0x20
		}
	}
	return string(into[:count])
}

@(private)
number_get :: proc "contextless" (at: []u8) -> u32 {
	return u32(intrinsics.unaligned_load((^u32be)(raw_data(at))))
}
