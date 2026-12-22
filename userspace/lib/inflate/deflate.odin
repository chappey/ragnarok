#+vet !unused-procedures
package inflate

// Compresses with DEFLATE, in one block with the fixed codes: RFC 1951, 3.2.6. It owns the state of the one
// stream that is being written. The data is given piece by piece, so it need not be in memory at once.

@(private)
WINDOW :: 32768 // as far back as a distance reaches. RFC 1951, 2
@(private)
MATCH_MOST :: 258
@(private)
HASH_BITS :: 14

// Takes the next bytes that come out, which are valid until it returns. False ends the writing.
Put :: proc "contextless" (bytes: []u8) -> bool

@(private)
g_put: Put
@(private)
g_failed: bool
@(private)
g_packed_bytes: [4096]u8 // not yet handed to g_put
@(private)
g_packed_count: int
@(private)
g_bits: u32 // not yet in there, the first in the low bit
@(private)
g_bit_count: uint
@(private)
g_plain: [2 * WINDOW]u8 // what was packed last, and what is still to be packed
@(private)
g_plain_count, g_packed: int
@(private)
g_heads: [1 << HASH_BITS]i32 // where in g_plain three bytes with that hash were last, plus one; 0: nowhere

deflate_begin :: proc "contextless" (put: Put) {
	g_put, g_failed = put, false
	g_packed_count, g_bits, g_bit_count, g_plain_count, g_packed = 0, 0, 0, 0, 0
	g_heads = {}
	bits_put(1, 1) // the last block, with fixed codes. RFC 1951, 3.2.3
	bits_put(1, 2)
}

deflate_put :: proc "contextless" (data: []u8) {
	for rest := data; len(rest) > 0; {
		if g_plain_count == len(g_plain) {
			plain_pack(last = false)
		}
		n := copy(g_plain[g_plain_count:], rest)
		g_plain_count += n
		rest = rest[n:]
	}
}

// False if any of it could not be written.
deflate_end :: proc "contextless" () -> bool {
	plain_pack(last = true)
	literal_put(256)
	bits_put(0, 7) // fills the last byte
	packed_send()
	return !g_failed
}

@(private)
packed_put :: proc "contextless" (b: u8) {
	g_packed_bytes[g_packed_count] = b
	g_packed_count += 1
	if g_packed_count == len(g_packed_bytes) {
		packed_send()
	}
}

@(private)
packed_send :: proc "contextless" () {
	g_failed = g_failed || !g_put(g_packed_bytes[:g_packed_count])
	g_packed_count = 0
}

// Packs what is there, and then keeps as much of it as a distance reaches back. Unless it is the `last`,
// the end waits, as it may be the start of a longer match.
@(private)
plain_pack :: proc "contextless" (last: bool) {
	end := g_plain_count if last else g_plain_count - MATCH_MOST
	at := g_packed
	for at < end {
		length, distance := match_find(at)
		if length == 0 {
			literal_put(int(g_plain[at]))
			at += 1
		} else {
			match_put(length, distance)
			at += length
		}
	}
	g_packed = at
	if last {
		return
	}
	gone := at - WINDOW
	copy(g_plain[:], g_plain[gone:g_plain_count])
	g_plain_count -= gone
	g_packed -= gone
	for &head in g_heads {
		head = max(head - i32(gone), 0)
	}
}

// The last place with the same three bytes, if there is one within reach: how far it is the same.
@(private)
match_find :: proc "contextless" (at: int) -> (length, distance: int) {
	if at + 3 > g_plain_count {
		return
	}
	now := g_plain[at:min(at + MATCH_MOST, g_plain_count)]
	hash := (u32(now[0]) << 16 | u32(now[1]) << 8 | u32(now[2])) * 0x9E3779B1 >> (32 - HASH_BITS)
	from := int(g_heads[hash]) - 1
	g_heads[hash] = i32(at + 1)
	distance = at - from
	if from < 0 || distance > WINDOW {
		return
	}
	before := g_plain[from:]
	for length < len(now) && before[length] == now[length] {
		length += 1
	}
	return length if length >= 3 else 0, distance
}

@(private)
bits_put :: proc "contextless" (value: u32, count: uint) {
	g_bits |= value << g_bit_count
	g_bit_count += count
	for g_bit_count >= 8 {
		packed_put(u8(g_bits))
		g_bits >>= 8
		g_bit_count -= 8
	}
}

// Codes go in from their highest bit on. RFC 1951, 3.1.1
@(private)
code_put :: proc "contextless" (code: u32, count: uint) {
	for i := int(count) - 1; i >= 0; i -= 1 {
		bits_put(code >> uint(i) & 1, 1)
	}
}

// A byte, the end of the block (256), or the start of a match. RFC 1951, 3.2.6
@(private)
literal_put :: proc "contextless" (symbol: int) {
	s := u32(symbol)
	switch {
	case s < 144: code_put(0x30 + s, 8)
	case s < 256: code_put(0x190 + s - 144, 9)
	case s < 280: code_put(s - 256, 7)
	case:         code_put(0xC0 + s - 280, 8)
	}
}

// RFC 1951, 3.2.5. In both tables each code but the first ones covers twice as many values as those a few
// before it: four codes for the same count of extra bits with lengths, and two with distances.
@(private)
match_put :: proc "contextless" (length, distance: int) {
	if length == MATCH_MOST {
		literal_put(285)
	} else {
		rest := u32(length - 3)
		extra := extra_bits(rest, 2)
		literal_put(int(257 + u32(extra) * 4 + rest >> extra))
		bits_put(rest & (1 << extra - 1), extra)
	}
	rest := u32(distance - 1)
	extra := extra_bits(rest, 1)
	code_put(u32(extra) * 2 + rest >> extra, 5)
	bits_put(rest & (1 << extra - 1), extra)
}

// How many of the low bits of a value follow its code, if the code has the highest one and `kept` more.
@(private)
extra_bits :: proc "contextless" (value: u32, kept: uint) -> (extra: uint) {
	for value >> extra >= 2 << kept {
		extra += 1
	}
	return
}
