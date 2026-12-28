#+vet !unused-procedures
/*
Decompresses Brotli, RFC 7932, which the web and WOFF2 fonts are packed with. As lib:compress/inflate: the caller owns the state,
pulls the output in chunks, and gives the input piece by piece or at once. It also owns the ring, which is as large as
what was unpacked so far, up to the window of the stream: 16 MiB at the most.
*/
package brotli

import "base:intrinsics"

CHUNK_BYTES :: 32768 // our choice: of the output at a time
RING_LEAST  :: 2 * CHUNK_BYTES
RING_MOST   :: 1 << 24 // https://www.rfc-editor.org/rfc/rfc7932.html#section-9.1

Error :: enum u8 {
	None,
	Bad_Data,
	Truncated,
	Too_Long, // more than the limit
	No_Memory, // the ring did not grow
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:      return ""
	case .Bad_Data:  return "the compressed data is damaged"
	case .Truncated: return "the compressed data breaks off"
	case .Too_Long:  return "it unpacks to too much"
	case .No_Memory: return "it takes too much memory to unpack"
	}
	return "an unknown error"
}

// Gives the next piece of the input, which is valid until the next call. An empty one is the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

// Gives a ring of that many bytes that begins with all of the old one, or nil.
Grow :: proc "contextless" (user_ptr: rawptr, ring: []u8, bytes: int) -> []u8

// Literals, insert-and-copy lengths, and distances. https://www.rfc-editor.org/rfc/rfc7932.html#section-6
@(private)
Kind :: enum {Literal, Command, Distance}

@(private)
Blocks :: struct {
	types:            int,
	type, before:     int, // the one now, and that before it
	left:             int, // elements to come of this block
	type_code, count_code: int,
}

@(private)
TYPES_MOST     :: 256
@(private)
COMMANDS       :: 704 // https://www.rfc-editor.org/rfc/rfc7932.html#section-5
@(private)
DISTANCES_MOST :: 16 + 15 << 3 + 48 << 3 // https://www.rfc-editor.org/rfc/rfc7932.html#section-4
@(private)
COUNTS         :: 26

// One stream that is being read. Some 1.2 MiB, as a stream may have that many codes: never on the stack.
Decoder :: struct {
	// For the caller, once there are no more chunks
	error:         Error, // the first thing found wrong; it ends all loops
	written:       int, // bytes of the output
	taken:         int, // bytes of the input; those behind the stream are not in it once it has ended

	stage:         enum u8 {Header, Block, Stored, Command, Literals, Distance, Copy, Word, Ended},
	is_last:       bool, // this block
	limit:         int, // of the output
	window:        int, // how far back a distance reaches
	window_whole:  int, // the power of two that it is just short of
	left:          int, // bytes to come of this block
	inserts:       int, // literals to come of this command
	copies:        int, // and then bytes from further back, or of `word`
	distance:      int,
	repeats:       bool, // the distance is the last one
	last:          [4]int, // distances, the most recent one first
	blocks:        [Kind]Blocks,
	postfix:       uint,
	direct:        int, // distances with a symbol of their own
	literal_trees: int,
	modes:         [TYPES_MOST]u8,
	literal_map:   [TYPES_MOST * 64]u8,
	distance_map:  [TYPES_MOST * 4]u8,
	literal_codes, command_codes, distance_codes: [TYPES_MOST]u32, // places in `pool`
	word:          [WORD_MOST]u8,
	word_count:    int,

	input:         []u8, // the piece that is being read
	at:            int, // in it
	before:        int, // bytes in the pieces before
	read:          Read, // for the next one, or nil if that was all
	grow:          Grow,
	user_ptr:      rawptr,
	bits:          u64,
	bit_count:     uint,
	ring:          []u8,
	pool:          [POOL_COUNT]u16, // see code.odin
	pool_used:     int,
}

/*
Unpacks `input`, and then what `read` gives, to at most `limit` bytes. Whatever `d` was used for before is forgotten.
The ring has a power of two of bytes, and RING_LEAST or more. If it is as large as all of the output, that is in it.

	brotli.decode_begin(&g_decoder, nil, ring, limit, read, grow)
	for chunk in brotli.decode_next(&g_decoder) {}
	if g_decoder.error != .None {} // and then the chunks were no good
*/
decode_begin :: proc "contextless" (d: ^Decoder, input, ring: []u8, limit: int, read: Read = nil, grow: Grow = nil, user_ptr: rawptr = nil) {
	d.error, d.stage, d.is_last = .None, .Header, false
	d.written, d.taken, d.left, d.limit = 0, 0, 0, limit
	d.input, d.at, d.before, d.read, d.grow, d.user_ptr = input, 0, 0, read, grow, user_ptr
	d.bits, d.bit_count = 0, 0
	d.last = {4, 11, 15, 16}
	d.ring = ring
	if len(ring) < RING_LEAST || len(ring) & (len(ring) - 1) != 0 {
		note(d, .No_Memory)
	}
}

// The next chunk of the output, valid until the next call. False once there are no more: look at `d.error` then.
// All but the last have CHUNK_BYTES, and what was good before an error still comes.
decode_next :: proc "contextless" (d: ^Decoder) -> (chunk: []u8, ok: bool) {
	from := d.written
	// All is still at its own place in a ring that was never full, so it can become larger.
	if d.error == .None && d.stage != .Ended && from == len(d.ring) && from < d.window_whole {
		ring: []u8
		if d.grow != nil {
			ring = d.grow(d.user_ptr, d.ring, 2 * from)
		}
		if len(ring) != 2 * from {
			note(d, .No_Memory)
			return
		}
		d.ring = ring
	}
	end := min(from + CHUNK_BYTES, d.limit)
	for d.error == .None && d.stage != .Ended && d.written < from + CHUNK_BYTES {
		if d.written == d.limit && d.left > 0 {
			note(d, .Too_Long)
			break
		}
		switch d.stage {
		case .Header:   header_read(d)
		case .Block:    block_begin(d)
		case .Stored:   stored_read(d, end)
		case .Command:  command_read(d)
		case .Literals: literals_read(d, end)
		case .Distance: distance_read(d)
		case .Copy:     copy_far(d, end)
		case .Word:     copy_word(d, end)
		case .Ended:
		}
	}
	d.taken = d.before + d.at - int(d.bit_count / 8)
	at := from & (len(d.ring) - 1)
	return d.ring[at:at + d.written - from], d.written > from
}

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
note :: proc "contextless" (d: ^Decoder, error: Error) {
	if d.error == .None {
		d.error = error
	}
}

// Has 56 bits at hand, or all that are left. The first bit is the least of its byte: 1.5.1 of the RFC.
@(private)
bits_fill :: #force_inline proc "contextless" (d: ^Decoder) {
	if len(d.input) - d.at >= 8 {
		d.bits |= u64(intrinsics.unaligned_load((^u64le)(&d.input[d.at]))) << d.bit_count
		d.at += int(63 - d.bit_count) / 8
		d.bit_count |= 56
		return
	}
	bits_fill_slow(d)
}

@(private)
bits_fill_slow :: #force_no_inline proc "contextless" (d: ^Decoder) {
	// The fast way leaves the start of the next byte above those that count.
	d.bits &= 1 << d.bit_count - 1
	for d.bit_count <= 55 {
		if d.at == len(d.input) {
			if d.read == nil {
				return
			}
			d.before += len(d.input)
			d.input, d.at = d.read(d.user_ptr), 0
			if len(d.input) == 0 {
				d.read = nil
				return
			}
		}
		d.bits |= u64(d.input[d.at]) << d.bit_count
		d.at += 1
		d.bit_count += 8
	}
}

// At most 24
@(private)
bits_read :: #force_inline proc "contextless" (d: ^Decoder, count: uint) -> int {
	if d.bit_count < count {
		bits_fill(d)
		if d.bit_count < count {
			note(d, .Truncated)
			return 0
		}
	}
	value := int(d.bits & (1 << count - 1))
	bits_drop(d, count)
	return value
}

@(private)
bits_drop :: #force_inline proc "contextless" (d: ^Decoder, count: uint) {
	d.bits >>= count
	d.bit_count -= count
}

// To the next byte. What is skipped has to be 0.
@(private)
bits_align :: proc "contextless" (d: ^Decoder) {
	if bits_read(d, d.bit_count % 8) != 0 {
		note(d, .Bad_Data)
	}
}

// https://www.rfc-editor.org/rfc/rfc7932.html#section-9.1
@(private)
header_read :: proc "contextless" (d: ^Decoder) {
	bits := uint(16)
	if bits_read(d, 1) == 1 {
		bits = 17 + uint(bits_read(d, 3))
		if bits == 17 {
			switch more := uint(bits_read(d, 3)); more {
			case 0:
			case 1:
				note(d, .Bad_Data)
			case:
				bits = 8 + more
			}
		}
	}
	d.window_whole = 1 << bits
	d.window = d.window_whole - 16
	d.stage = .Block
}

// 1 to 256, for how many there are of something. https://www.rfc-editor.org/rfc/rfc7932.html#section-9.2
@(private)
number_read :: proc "contextless" (d: ^Decoder) -> int {
	if bits_read(d, 1) == 0 {
		return 1
	}
	bits := uint(bits_read(d, 3))
	return 1 + 1 << bits + bits_read(d, bits)
}

// https://www.rfc-editor.org/rfc/rfc7932.html#section-9.2
@(private)
block_begin :: proc "contextless" (d: ^Decoder) {
	if d.is_last {
		bits_align(d)
		d.stage = .Ended
		return
	}
	d.is_last = bits_read(d, 1) == 1
	if d.is_last && bits_read(d, 1) == 1 {
		return // and it is empty
	}
	nibbles := uint(bits_read(d, 2)) + 4
	if nibbles == 7 { // nothing for the output
		if bits_read(d, 1) != 0 {
			note(d, .Bad_Data)
		}
		bytes := uint(bits_read(d, 2))
		skips := bits_read(d, 8 * bytes)
		if bytes > 1 && skips >> (8 * (bytes - 1)) == 0 {
			note(d, .Bad_Data)
		}
		bits_align(d)
		if bytes > 0 {
			skips += 1
		}
		for ; skips > 0 && d.error == .None; skips -= 1 {
			bits_read(d, 8)
		}
		return
	}
	size := bits_read(d, 4 * nibbles)
	if nibbles > 4 && size >> (4 * (nibbles - 1)) == 0 {
		note(d, .Bad_Data)
	}
	if !d.is_last && bits_read(d, 1) == 1 {
		bits_align(d)
		d.left, d.stage = size + 1, .Stored
		return
	}
	d.pool_used = 0
	for kind in Kind {
		blocks_open(d, &d.blocks[kind])
	}
	d.postfix = uint(bits_read(d, 2))
	d.direct = bits_read(d, 4) << d.postfix
	for i in 0 ..< d.blocks[.Literal].types {
		d.modes[i] = u8(bits_read(d, 2))
	}
	d.literal_trees = map_read(d, d.literal_map[:64 * d.blocks[.Literal].types])
	distance_trees := map_read(d, d.distance_map[:4 * d.blocks[.Distance].types])
	for i in 0 ..< d.literal_trees {
		d.literal_codes[i] = u32(code_read(d, 256))
	}
	for i in 0 ..< d.blocks[.Command].types {
		d.command_codes[i] = u32(code_read(d, COMMANDS))
	}
	for i in 0 ..< distance_trees {
		d.distance_codes[i] = u32(code_read(d, 16 + d.direct + 48 << d.postfix))
	}
	d.left, d.stage = size + 1, .Command
}

// Behind the last byte of a block or of a command
@(private)
command_end :: #force_inline proc "contextless" (d: ^Decoder) {
	d.stage = .Block if d.left == 0 else .Command
}

@(private)
stored_read :: proc "contextless" (d: ^Decoder, end: int) {
	mask := len(d.ring) - 1
	for d.left > 0 && d.written < end && d.error == .None {
		if d.bit_count == 0 && d.at < len(d.input) { // all that is there at once
			n := min(d.left, end - d.written, len(d.input) - d.at)
			copy(d.ring[d.written & mask:][:n], d.input[d.at:])
			d.at += n
			d.written += n
			d.left -= n
			d.bits = 0
			continue
		}
		value: int
		if d.bit_count >= 8 { // without bits_read, which would take more from the input
			value = int(d.bits & 255)
			bits_drop(d, 8)
		} else {
			value = bits_read(d, 8)
		}
		if d.error == .None {
			d.ring[d.written & mask] = u8(value)
			d.written += 1
			d.left -= 1
		}
	}
	if d.left == 0 {
		d.stage = .Block
	}
}

// https://www.rfc-editor.org/rfc/rfc7932.html#section-5
@(private)
Extra :: struct {
	base: u32,
	bits: u8,
}
@(rodata)
@(private)
INSERTS := [24]Extra{
	{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {5, 0}, {6, 1}, {8, 1}, {10, 2}, {14, 2}, {18, 3}, {26, 3},
	{34, 4}, {50, 4}, {66, 5}, {98, 5}, {130, 6}, {194, 7}, {322, 8}, {578, 9}, {1090, 10}, {2114, 12}, {6210, 14}, {22594, 24},
}
@(rodata)
@(private)
COPIES := [24]Extra{
	{2, 0}, {3, 0}, {4, 0}, {5, 0}, {6, 0}, {7, 0}, {8, 0}, {9, 0}, {10, 1}, {12, 1}, {14, 2}, {18, 2},
	{22, 3}, {30, 3}, {38, 4}, {54, 4}, {70, 5}, {102, 5}, {134, 6}, {198, 7}, {326, 8}, {582, 9}, {1094, 10}, {2118, 24},
}
// The first insert and copy code of each 64 symbols
@(rodata)
@(private)
CELLS := [11][2]u8{{0, 0}, {0, 8}, {0, 0}, {0, 8}, {8, 0}, {8, 8}, {0, 16}, {16, 0}, {8, 16}, {16, 8}, {16, 16}}
#assert(len(CELLS) * 64 == COMMANDS)

@(private)
command_read :: proc "contextless" (d: ^Decoder) {
	b := &d.blocks[.Command]
	if b.left == 0 {
		block_switch(d, b)
	}
	b.left -= 1
	symbol := symbol_read(d, int(d.command_codes[b.type]))
	cell := CELLS[symbol >> 6]
	inserts, copies := INSERTS[int(cell[0]) + symbol >> 3 & 7], COPIES[int(cell[1]) + symbol & 7]
	d.inserts = int(inserts.base) + bits_read(d, uint(inserts.bits))
	d.copies = int(copies.base) + bits_read(d, uint(copies.bits))
	d.repeats = symbol < 128
	if d.inserts > d.left {
		note(d, .Bad_Data)
	}
	d.stage = .Literals
}

@(private)
literals_read :: proc "contextless" (d: ^Decoder, end: int) {
	b := &d.blocks[.Literal]
	mask := len(d.ring) - 1
	one := d.ring[(d.written - 1) & mask] if d.written > 0 else 0
	two := d.ring[(d.written - 2) & mask] if d.written > 1 else 0
	for d.inserts > 0 && d.written < end && d.error == .None {
		if b.left == 0 {
			block_switch(d, b)
		}
		n := min(d.inserts, end - d.written, b.left)
		d.inserts -= n
		d.left -= n
		b.left -= n
		to := d.ring[d.written & mask:][:n] // a chunk never goes over the end of the ring
		d.written += n
		if d.literal_trees == 1 {
			code := int(d.literal_codes[0])
			for &value in to {
				value = u8(symbol_read(d, code))
			}
			if n > 1 {
				two = to[n - 2]
			} else {
				two = one
			}
			one = to[n - 1]
			continue
		}
		trees, mode := d.literal_map[64 * b.type:][:64], d.modes[b.type]
		for &value in to {
			value = u8(symbol_read(d, int(d.literal_codes[trees[context_of(mode, one, two)]])))
			two, one = one, value
		}
	}
	if d.inserts == 0 {
		d.stage = .Block if d.left == 0 else .Distance
	}
}

// https://www.rfc-editor.org/rfc/rfc7932.html#section-4
@(private)
distance_read :: proc "contextless" (d: ^Decoder) {
	symbol := 0
	if !d.repeats {
		b := &d.blocks[.Distance]
		if b.left == 0 {
			block_switch(d, b)
		}
		b.left -= 1
		symbol = symbol_read(d, int(d.distance_codes[d.distance_map[4 * b.type + min(d.copies - 2, 3)]]))
	}
	switch {
	case symbol < 4:
		d.distance = d.last[symbol]
	case symbol < 16:
		by := (symbol - 4) % 6 / 2 + 1
		d.distance = d.last[(symbol - 4) / 6] + (by if symbol & 1 == 1 else -by)
		if d.distance <= 0 {
			note(d, .Bad_Data)
		}
	case symbol < 16 + d.direct:
		d.distance = symbol - 15
	case:
		code := symbol - 16 - d.direct
		bits := 1 + uint(code) >> (d.postfix + 1)
		high, low := code >> d.postfix, code & (1 << d.postfix - 1)
		offset := (2 + high & 1) << bits - 4 + bits_read(d, bits)
		d.distance = offset << d.postfix + low + d.direct + 1
	}
	if d.error != .None {
		return
	}
	if most := min(d.window, d.written); d.distance > most {
		if !word_make(d, d.copies, d.distance - most - 1) || d.word_count > d.left {
			note(d, .Bad_Data)
		}
		d.copies, d.stage = d.word_count, .Word
		return
	}
	if d.copies > d.left {
		note(d, .Bad_Data)
	}
	if symbol != 0 {
		d.last = {d.distance, d.last[0], d.last[1], d.last[2]}
	}
	d.stage = .Copy
}

@(private)
copy_far :: proc "contextless" (d: ^Decoder, end: int) {
	n := min(d.copies, end - d.written)
	at, from := d.written & (len(d.ring) - 1), (d.written - d.distance) & (len(d.ring) - 1)
	if from + n <= len(d.ring) && d.distance >= n {
		copy(d.ring[at:][:n], d.ring[from:][:n])
	} else { // it may overlap what it writes, which then repeats
		for i in 0 ..< n {
			d.ring[at + i] = d.ring[(from + i) & (len(d.ring) - 1)]
		}
	}
	d.written += n
	d.left -= n
	d.copies -= n
	if d.copies == 0 {
		command_end(d)
	}
}

@(private)
copy_word :: proc "contextless" (d: ^Decoder, end: int) {
	n := min(d.copies, end - d.written)
	copy(d.ring[d.written & (len(d.ring) - 1):][:n], d.word[d.word_count - d.copies:])
	d.written += n
	d.left -= n
	d.copies -= n
	if d.copies == 0 {
		command_end(d)
	}
}
