#+vet !unused-procedures
package inflate

import "base:intrinsics"

// Compresses with DEFLATE, in one block with the fixed codes: RFC 1951, 3.2.6. The data is given piece
// by piece, so it need not be in memory at once.

@(private)
WINDOW :: 32768 // as far back as a distance reaches. RFC 1951, 2
@(private)
MATCH_MOST :: 258
@(private)
HASH_BITS :: 14

// Takes the next bytes that come out, which are valid until it returns. False ends the writing.
Write :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

// One stream that is being written. Some 130 KiB: a global, or memory of its own, and never on the stack.
Encoder :: struct {
	write:        Write,
	user_ptr:     rawptr,
	failed:       bool,
	packed_bytes: [4096]u8, // not yet handed to `write`
	packed_count: int,
	bits:         u32, // not yet in there, the first in the low bit
	bit_count:    uint,
	plain:        [2 * WINDOW]u8, // what was packed last, and what is still to be packed
	plain_count:  int,
	packed:       int,
	heads:        [1 << HASH_BITS]i32, // where in `plain` three bytes with that hash were last, plus one; 0: nowhere
}

// Whatever `e` was used for before is forgotten.
encode_begin :: proc "contextless" (e: ^Encoder, write: Write, user_ptr: rawptr = nil) {
	e.write, e.user_ptr, e.failed = write, user_ptr, false
	e.packed_count, e.bits, e.bit_count, e.plain_count, e.packed = 0, 0, 0, 0, 0
	intrinsics.mem_zero(&e.heads, size_of(e.heads))
	bits_put(e, 1, 1) // the last block, with fixed codes. RFC 1951, 3.2.3
	bits_put(e, 1, 2)
}

encode_put :: proc "contextless" (e: ^Encoder, data: []u8) {
	for rest := data; len(rest) > 0; {
		if e.plain_count == len(e.plain) {
			plain_pack(e, last = false)
		}
		n := copy(e.plain[e.plain_count:], rest)
		e.plain_count += n
		rest = rest[n:]
	}
}

// False if any of it could not be written.
encode_end :: proc "contextless" (e: ^Encoder) -> bool {
	plain_pack(e, last = true)
	literal_put(e, 256)
	bits_put(e, 0, 7) // fills the last byte
	packed_send(e)
	return !e.failed
}

@(private)
packed_put :: proc "contextless" (e: ^Encoder, b: u8) {
	e.packed_bytes[e.packed_count] = b
	e.packed_count += 1
	if e.packed_count == len(e.packed_bytes) {
		packed_send(e)
	}
}

@(private)
packed_send :: proc "contextless" (e: ^Encoder) {
	e.failed = e.failed || !e.write(e.user_ptr, e.packed_bytes[:e.packed_count])
	e.packed_count = 0
}

// Packs what is there, and then keeps as much of it as a distance reaches back. Unless it is the `last`,
// the end waits, as it may be the start of a longer match.
@(private)
plain_pack :: proc "contextless" (e: ^Encoder, last: bool) {
	end := e.plain_count if last else e.plain_count - MATCH_MOST
	at := e.packed
	for at < end {
		length, distance := match_find(e, at)
		if length == 0 {
			literal_put(e, int(e.plain[at]))
			at += 1
		} else {
			match_put(e, length, distance)
			at += length
		}
	}
	e.packed = at
	if last {
		return
	}
	gone := at - WINDOW
	copy(e.plain[:], e.plain[gone:e.plain_count])
	e.plain_count -= gone
	e.packed -= gone
	for &head in e.heads {
		head = max(head - i32(gone), 0)
	}
}

// The last place with the same three bytes, if there is one within reach: how far it is the same.
@(private)
match_find :: proc "contextless" (e: ^Encoder, at: int) -> (length, distance: int) {
	if at + 3 > e.plain_count {
		return
	}
	now := e.plain[at:min(at + MATCH_MOST, e.plain_count)]
	hash := (u32(now[0]) << 16 | u32(now[1]) << 8 | u32(now[2])) * 0x9E3779B1 >> (32 - HASH_BITS)
	from := int(e.heads[hash]) - 1
	e.heads[hash] = i32(at + 1)
	distance = at - from
	if from < 0 || distance > WINDOW {
		return
	}
	before := e.plain[from:]
	for length < len(now) && before[length] == now[length] {
		length += 1
	}
	return length if length >= 3 else 0, distance
}

@(private)
bits_put :: proc "contextless" (e: ^Encoder, value: u32, count: uint) {
	e.bits |= value << e.bit_count
	e.bit_count += count
	for e.bit_count >= 8 {
		packed_put(e, u8(e.bits))
		e.bits >>= 8
		e.bit_count -= 8
	}
}

// Codes go in from their highest bit on. RFC 1951, 3.1.1
@(private)
code_put :: proc "contextless" (e: ^Encoder, code: u32, count: uint) {
	for i := int(count) - 1; i >= 0; i -= 1 {
		bits_put(e, code >> uint(i) & 1, 1)
	}
}

// A byte, the end of the block (256), or the start of a match. RFC 1951, 3.2.6
@(private)
literal_put :: proc "contextless" (e: ^Encoder, symbol: int) {
	s := u32(symbol)
	switch {
	case s < 144: code_put(e, 0x30 + s, 8)
	case s < 256: code_put(e, 0x190 + s - 144, 9)
	case s < 280: code_put(e, s - 256, 7)
	case:         code_put(e, 0xC0 + s - 280, 8)
	}
}

// RFC 1951, 3.2.5. In both tables each code but the first ones covers twice as many values as those a few
// before it: four codes for the same count of extra bits with lengths, and two with distances.
@(private)
match_put :: proc "contextless" (e: ^Encoder, length, distance: int) {
	if length == MATCH_MOST {
		literal_put(e, 285)
	} else {
		rest := u32(length - 3)
		extra := extra_bits(rest, 2)
		literal_put(e, int(257 + u32(extra) * 4 + rest >> extra))
		bits_put(e, rest & (1 << extra - 1), extra)
	}
	rest := u32(distance - 1)
	extra := extra_bits(rest, 1)
	code_put(e, u32(extra) * 2 + rest >> extra, 5)
	bits_put(e, rest & (1 << extra - 1), extra)
}

// How many of the low bits of a value follow its code, if the code has the highest one and `kept` more.
@(private)
extra_bits :: proc "contextless" (value: u32, kept: uint) -> (extra: uint) {
	for value >> extra >= 2 << kept {
		extra += 1
	}
	return
}
