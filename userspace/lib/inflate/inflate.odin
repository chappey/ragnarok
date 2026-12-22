#+vet !unused-procedures
/*
Decompresses what was packed with DEFLATE, RFC 1951, by itself or within zlib (RFC 1950) and gzip (gzip.odin).
The input may come piece by piece, and the output is handed on in chunks, as all of it may be more than a
task can hold. It owns the state of the one stream that is being read.
*/
package inflate

import "base:intrinsics"

RING_BYTES  :: 65536
CHUNK_BYTES :: RING_BYTES / 2 // handed on at a time, and as far back as a distance reaches
FAST_BITS   :: 9
TABLES_MOST :: 100_000 // our choice: each costs time, and a file could have millions of empty blocks
BAD_LENGTHS :: "bad code lengths"
UNPACKED_BYTES_MOST :: 1 << 30 // our choice, for callers who do not know how much it will be: a small file can hold far more

// Gives the next piece of the input, which is valid until the next call. An empty one is the end.
More :: proc "contextless" () -> []u8

// Takes the next chunk of the output, which is valid until it returns. A text ends the stream.
Take :: proc "contextless" (chunk: []u8) -> string

// A canonical Huffman code, RFC 1951, 3.2.2. Short codes are also in a table, for speed.
@(private)
Huffman :: struct {
	count:  [16]u16,
	symbol: [288]u16,
	fast:   [1 << FAST_BITS]u16, // symbol << 4 | length, or 0 for a longer code
}

@(private)
Stream :: struct {
	input:            []u8, // the piece that is being read
	at:               int, // in it
	more:             More, // for the next one, or nil if that was all
	taken:            int, // bytes of the input, with those in `bits`
	written, handed:  int, // bytes of the output, and those that `take` has got
	start:            int, // where the member of a gzip file begins in the output
	limit:            int, // of the output
	over:             string, // what is wrong when there is more
	take:             Take,
	bits:             u64,
	bit_count:        uint,
	check:            enum u8 {Adler_32, Crc_32},
	adler_1, adler_2: u32,
	crc:              u32,
	tables:           int, // read so far
	trouble:          string, // the first thing found wrong; it ends all loops
}

@(private)
g_stream: Stream
@(private)
g_ring: [RING_BYTES]u8
@(private)
g_literals, g_distances, g_length_code, g_fixed_literals, g_fixed_distances: Huffman

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
note :: proc "contextless" (s: ^Stream, what: string) {
	if s.trouble == "" {
		s.trouble = what
	}
}

// Hands exactly `limit` bytes to `take`, or as many as there are before an error. Returns the error, or "".
zlib_inflate :: proc "contextless" (input: []u8, limit: int, take: Take) -> string {
	g_stream = {input = input, limit = limit, take = take, adler_1 = 1, over = "more data than the picture needs"}
	s := &g_stream
	// RFC 1950, 2.2
	method, flags := bits_read(s, 8), bits_read(s, 8)
	if method & 15 != 8 || method >> 4 > 7 || (method << 8 | flags) % 31 != 0 || flags & 32 != 0 {
		return "not a zlib stream"
	}
	blocks_inflate(s)
	hand_on(s)
	if s.written != s.limit {
		note(s, "too little data for the picture")
	}
	bits_read(s, s.bit_count % 8)
	stored: u32
	for _ in 0 ..< 4 {
		stored = stored << 8 | bits_read(s, 8)
	}
	if stored != s.adler_2 << 16 | s.adler_1 {
		note(s, "wrong Adler-32")
	}
	return s.trouble
}

@(private)
hand_on :: proc "contextless" (s: ^Stream) {
	start := s.handed & (RING_BYTES - 1)
	chunk := g_ring[start:start + s.written - s.handed] // never across a multiple of CHUNK_BYTES
	if len(chunk) == 0 {
		return
	}
	s.handed = s.written
	defer note(s, s.take(chunk))
	if s.check == .Crc_32 {
		s.crc = crc_32(chunk, s.crc)
		return
	}
	// RFC 1950, 2.2; 64 bits hold the sums of a whole chunk, so one modulo each is enough
	a, b := u64(s.adler_1), u64(s.adler_2)
	for x in chunk {
		a, b = a + u64(x), b + a + u64(x)
	}
	s.adler_1, s.adler_2 = u32(a % 65521), u32(b % 65521)
}

@(private)
byte_put :: proc "contextless" (s: ^Stream, value: u8) {
	if s.written >= s.limit {
		note(s, s.over)
		return
	}
	g_ring[s.written & (RING_BYTES - 1)] = value
	s.written += 1
	if s.written & (CHUNK_BYTES - 1) == 0 {
		hand_on(s)
	}
}

// Bits fill each byte from its least significant end (RFC 1951, 3.1.1). A count of 0 only refills.
@(private)
bits_read :: proc "contextless" (s: ^Stream, count: uint) -> u32 {
	for s.bit_count <= 56 {
		if s.at == len(s.input) {
			if s.more == nil {
				break
			}
			s.input, s.at = s.more(), 0
			if len(s.input) == 0 {
				s.more = nil
				break
			}
		}
		s.bits |= u64(s.input[s.at]) << s.bit_count
		s.at += 1
		s.taken += 1
		s.bit_count += 8
	}
	if count > s.bit_count {
		note(s, "the compressed data breaks off")
		return 0
	}
	value := u32(s.bits & (1 << count - 1))
	bits_drop(s, count)
	return value
}

@(private)
bits_drop :: proc "contextless" (s: ^Stream, count: uint) {
	s.bits >>= count
	s.bit_count -= count
}

// From the lengths (3.2.2). Only a code of at most one symbol may be incomplete (3.2.7).
@(private)
huffman_build :: proc "contextless" (h: ^Huffman, lengths: []u8) -> bool {
	h.count, h.fast = {}, {}
	for length in lengths {
		h.count[length] += 1
	}
	used := len(lengths) - int(h.count[0])
	h.count[0] = 0
	next, offset: [16]int
	left, code, total := 1, 0, 0
	for length in 1 ..= 15 {
		left = left * 2 - int(h.count[length])
		if left < 0 {
			return false
		}
		code = (code + int(h.count[length - 1])) << 1
		next[length], offset[length] = code, total
		total += int(h.count[length])
	}
	if left > 0 && (used > 1 || used != int(h.count[1])) {
		return false
	}
	for length, symbol in lengths {
		if length == 0 {
			continue
		}
		h.symbol[offset[length]] = u16(symbol)
		offset[length] += 1
		value := next[length]
		next[length] += 1
		if length > FAST_BITS {
			continue
		}
		// Codes are packed from their most significant bit, so the index is reversed.
		reversed := int(intrinsics.reverse_bits(u16(value)) >> (16 - uint(length)))
		for i := reversed; i < len(h.fast); i += 1 << uint(length) {
			h.fast[i] = u16(symbol << 4) | u16(length)
		}
	}
	return true
}

// The next symbol, which must be below `most`; 0 if something is wrong.
@(private)
symbol_read :: proc "contextless" (s: ^Stream, h: ^Huffman, most: int) -> int {
	bits_read(s, 0)
	entry := h.fast[s.bits & (1 << FAST_BITS - 1)]
	if length := uint(entry & 15); length != 0 && length <= s.bit_count && int(entry >> 4) < most {
		bits_drop(s, length)
		return int(entry >> 4)
	}
	symbol, code, first, index := -1, 0, 0, 0
	for length := 1; length <= 15 && symbol < 0; length += 1 {
		code |= int(bits_read(s, 1))
		count := int(h.count[length])
		if code - first < count {
			symbol = int(h.symbol[index + code - first])
		}
		index, first, code = index + count, (first + count) << 1, code << 1
	}
	if symbol >= 0 && symbol < most {
		return symbol
	}
	note(s, "a bad Huffman code")
	return 0
}

// RFC 1951, 3.2.3
@(private)
blocks_inflate :: proc "contextless" (s: ^Stream) {
	for final := false; !final && s.trouble == ""; {
		final = bits_read(s, 1) == 1
		switch bits_read(s, 2) {
		case 0:
			block_stored(s)
		case 1:
			fixed_codes_build()
			block_coded(s, &g_fixed_literals, &g_fixed_distances)
		case 2:
			s.tables += 1
			if s.tables > TABLES_MOST {
				note(s, "too many blocks")
			}
			codes_read(s)
			block_coded(s, &g_literals, &g_distances)
		case:
			note(s, "a reserved block type")
		}
	}
}

// RFC 1951, 3.2.4
@(private)
block_stored :: proc "contextless" (s: ^Stream) {
	bits_read(s, s.bit_count % 8)
	count, check := bits_read(s, 16), bits_read(s, 16)
	if count ~ check != 0xFFFF {
		note(s, "a bad length of a stored block")
	}
	for i := u32(0); i < count && s.trouble == ""; i += 1 {
		value := bits_read(s, 8)
		if s.trouble == "" {
			byte_put(s, u8(value))
		}
	}
}

// RFC 1951, 3.2.6. Built once, as a file can have millions of empty blocks.
@(private)
fixed_codes_build :: proc "contextless" () {
	if g_fixed_literals.count[8] != 0 {
		return
	}
	lengths: [320]u8 // of 288 literals and 32 distances
	for &length, i in lengths {
		switch i {
		case 0 ..< 144:   length = 8
		case 144 ..< 256: length = 9
		case 256 ..< 280: length = 7
		case 280 ..< 288: length = 8
		case:             length = 5
		}
	}
	huffman_build(&g_fixed_literals, lengths[:288])
	huffman_build(&g_fixed_distances, lengths[288:])
}

// RFC 1951, 3.2.7
@(private)
codes_read :: proc "contextless" (s: ^Stream) {
	@(static, rodata) ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}
	literals := int(bits_read(s, 5)) + 257
	total := literals + int(bits_read(s, 5)) + 1
	short: [19]u8
	short_count := int(bits_read(s, 4)) + 4 // a bound in the loop would be read each time
	for i in 0 ..< short_count {
		short[ORDER[i]] = u8(bits_read(s, 3))
	}
	if literals > 286 || !huffman_build(&g_length_code, short[:]) {
		note(s, BAD_LENGTHS)
	}
	// Both alphabets are one sequence, so a repeat may cross from one into the other.
	lengths: [286 + 32]u8
	for at := 0; at < total && s.trouble == ""; {
		symbol := symbol_read(s, &g_length_code, 19)
		value, repeat := u8(symbol), 1
		switch symbol {
		case 16: value, repeat = lengths[max(at - 1, 0)], 3 + int(bits_read(s, 2))
		case 17: value, repeat = 0, 3 + int(bits_read(s, 3))
		case 18: value, repeat = 0, 11 + int(bits_read(s, 7))
		}
		if repeat > total - at || symbol == 16 && at == 0 {
			note(s, BAD_LENGTHS)
			return
		}
		for i in at ..< at + repeat {
			lengths[i] = value
		}
		at += repeat
	}
	// 256 ends the block, so a code without it could not end.
	if lengths[256] == 0 || !huffman_build(&g_literals, lengths[:literals]) ||
	   !huffman_build(&g_distances, lengths[literals:total]) {
		note(s, BAD_LENGTHS)
	}
}

// RFC 1951, 3.2.5
@(private)
block_coded :: proc "contextless" (s: ^Stream, literals, distances: ^Huffman) {
	@(static, rodata) LENGTH_BASE := [29]u16{
		3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
		35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
	}
	@(static, rodata) LENGTH_EXTRA := [29]u8{
		0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
		3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
	}
	@(static, rodata) DISTANCE_BASE := [30]u16{
		1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
		1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
	}
	@(static, rodata) DISTANCE_EXTRA := [30]u8{
		0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
		9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
	}
	for s.trouble == "" {
		symbol := symbol_read(s, literals, 286)
		if symbol == 256 || s.trouble != "" {
			return
		}
		if symbol < 256 {
			byte_put(s, u8(symbol))
			continue
		}
		length := int(LENGTH_BASE[symbol - 257]) + int(bits_read(s, uint(LENGTH_EXTRA[symbol - 257])))
		code := symbol_read(s, distances, 30)
		distance := int(DISTANCE_BASE[code]) + int(bits_read(s, uint(DISTANCE_EXTRA[code])))
		if distance > s.written - s.start {
			note(s, "a distance before the start of the data")
		}
		// Byte by byte, since the copy may overlap what it writes (3.2.3).
		for i := 0; i < length && s.trouble == ""; i += 1 {
			byte_put(s, g_ring[(s.written - distance) & (RING_BYTES - 1)])
		}
	}
}
