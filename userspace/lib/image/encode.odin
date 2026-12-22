#+vet !unused-procedures
package image

// Writes a PNG picture: 8 bit RGB, no filter, no interlace. It is compressed in one block with the fixed
// codes: RFC 1950, and RFC 1951, 3.2.6. The picture is given row by row, so it need not be in memory twice.

@(private)
WINDOW :: 32768 // as far back as a distance reaches. RFC 1951, 2
@(private)
MATCH_MOST :: 258
@(private)
DATA_BYTES :: 32768 // our choice: in one IDAT
@(private)
HASH_BITS :: 14

// Takes the next bytes of the file, which are valid until it returns. False ends the writing.
Put :: proc "contextless" (bytes: []u8) -> bool

@(private)
g_put: Put
@(private)
g_failed: bool
@(private)
g_chunk: [DATA_BYTES + 12]u8 // length, name, data and CRC. RFC 2083, 3.2
@(private)
g_chunk_count: int // of the data
@(private)
g_bits: u32 // not yet in the chunk, the first in the low bit
@(private)
g_bit_count: uint
@(private)
g_plain: [2 * WINDOW]u8 // what was packed last, and what is still to be packed
@(private)
g_plain_count, g_packed: int
@(private)
g_heads: [1 << HASH_BITS]i32 // where in g_plain three bytes with that hash were last, plus one; 0: nowhere
@(private)
g_adler: [2]u32
@(private)
g_width: int

png_begin :: proc "contextless" (width, height: int, put: Put) {
	g_put, g_failed, g_width = put, false, width
	g_chunk_count, g_bits, g_bit_count, g_plain_count, g_packed = 0, 0, 0, 0, 0
	g_heads, g_adler = {}, {1, 0}
	send(transmute([]u8)string(SIGNATURE))
	number_put(u32(width)) // RFC 2083, 4.1.1
	number_put(u32(height))
	for b in ([5]u8{8, 2, 0, 0, 0}) {
		byte_put(b)
	}
	chunk_send("IHDR")
	byte_put(0x78) // RFC 1950, 2.2: deflate with a window of 32 KiB
	byte_put(0x01)
	bits_put(1, 1) // the last block, with fixed codes. RFC 1951, 3.2.3
	bits_put(1, 2)
}

// `row` has a pixel in each word, as 0x00RRGGBB.
png_row :: proc "contextless" (row: []u32) {
	plain_put(0) // no filter. RFC 2083, 6.1
	for pixel in row[:g_width] {
		plain_put(u8(pixel >> 16))
		plain_put(u8(pixel >> 8))
		plain_put(u8(pixel))
	}
}

// False if any of it could not be written.
png_end :: proc "contextless" () -> bool {
	plain_pack(last = true)
	literal_put(256)
	bits_put(0, 7) // fills the last byte
	g_bits, g_bit_count = 0, 0
	number_put(g_adler[1] << 16 | g_adler[0])
	if g_chunk_count > 0 {
		chunk_send("IDAT")
	}
	chunk_send("IEND")
	return !g_failed
}

@(private)
send :: proc "contextless" (bytes: []u8) {
	g_failed = g_failed || !g_put(bytes)
}

@(private)
chunk_send :: proc "contextless" (name: string) {
	count := g_chunk_count
	(^u32be)(raw_data(g_chunk[:4]))^ = u32be(count)
	copy(g_chunk[4:8], name)
	(^u32be)(raw_data(g_chunk[8 + count:][:4]))^ = u32be(crc(g_chunk[4:8 + count]))
	send(g_chunk[:12 + count])
	g_chunk_count = 0
}

@(private)
byte_put :: proc "contextless" (b: u8) {
	g_chunk[8 + g_chunk_count] = b
	g_chunk_count += 1
	if g_chunk_count == DATA_BYTES {
		chunk_send("IDAT")
	}
}

@(private)
number_put :: proc "contextless" (value: u32) {
	for shift := 24; shift >= 0; shift -= 8 {
		byte_put(u8(value >> uint(shift)))
	}
}

// -- Compression --

@(private)
plain_put :: proc "contextless" (b: u8) {
	if g_plain_count == len(g_plain) {
		plain_pack(last = false)
	}
	g_plain[g_plain_count] = b
	g_plain_count += 1
	g_adler[0] = (g_adler[0] + u32(b)) % 65521
	g_adler[1] = (g_adler[1] + g_adler[0]) % 65521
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
		byte_put(u8(g_bits))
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
