#+vet !unused-procedures
/*
Decompresses what was packed with DEFLATE, RFC 1951, by itself or within zlib (RFC 1950) or gzip (gzip.odin).
The caller owns the state, pulls the output in chunks, and gives the input piece by piece or at once.
*/
package inflate

import "../../checksum"
import "base:intrinsics"

RING_BYTES  :: 65536
CHUNK_BYTES :: RING_BYTES / 2 // of the output at a time, and as far back as a distance reaches
FAST_BITS   :: 10
UNPACKED_BYTES_MOST :: 1 << 30 // our choice, for callers who do not know how much it will be: a small file can hold far more

Error :: enum u8 {
	None,
	Not_Gzip,
	Bad_Header,
	Bad_Data,
	Truncated,
	Too_Long, // more than the limit
	Bad_Checksum,
	Bad_Length,
	Trailing_Data,
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:          return ""
	case .Not_Gzip:      return "not a gzip file"
	case .Bad_Header:    return "a bad or unknown header"
	case .Bad_Data:      return "the compressed data is damaged"
	case .Truncated:     return "the compressed data breaks off"
	case .Too_Long:      return "it unpacks to too much"
	case .Bad_Checksum:  return "a wrong checksum"
	case .Bad_Length:    return "a wrong length"
	case .Trailing_Data: return "something else behind the end of the gzip file"
	}
	return "an unknown error"
}

Format :: enum u8 {Raw, Zlib, Gzip}

// Gives the next piece of the input, which is valid until the next call. An empty one is the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

// A canonical Huffman code, RFC 1951, 3.2.2. Short codes are also in a table, for speed.
Huffman :: struct {
	count:  [16]u16,
	symbol: [288]u16,
	fast:   [1 << FAST_BITS]u16, // symbol << 4 | length, or 0 for a longer code
}

// One stream that is being read. Some 70 KiB: a global, or memory of its own, and never on the stack.
Decoder :: struct {
	// For the caller, once there are no more chunks
	error:               Error, // the first thing found wrong; it ends all loops
	written:             int, // bytes of the output
	taken:               int, // bytes of the input; those behind the stream are not in it once it has ended
	checksum:            u32, // Adler-32 for zlib, or else CRC-32

	stage:               enum u8 {Header, Block, Stored, Coded, Trailer, Ended},
	format:              Format,
	is_last:             bool, // this block, or the one before if none has begun
	is_fixed:            bool, // it has the fixed codes
	limit:               int, // of the output
	start:               int, // where the member of a gzip file begins in the output
	summed:              int, // bytes of the output that are in `checksum`
	left:                int, // bytes to come of a stored block, or of a match
	distance:            int, // of that match
	input:               []u8, // the piece that is being read
	at:                  int, // in it
	read:                Read, // for the next one, or nil if that was all
	user_ptr:            rawptr,
	bits:                u64,
	bit_count:           uint,
	literals, distances: Huffman, // of the block
	ring:                [RING_BYTES]u8,
}

@(private)
g_fixed_literals, g_fixed_distances: Huffman // the same for all, and built once

/*
Unpacks `input`, and then what `read` gives, to at most `limit` bytes. Whatever `d` was used for before is forgotten.

	inflate.decode_begin(&g_decoder, .Gzip, nil, limit, read)
	for chunk in inflate.decode_next(&g_decoder) {}
	if g_decoder.error != .None {} // and then the chunks were no good
*/
decode_begin :: proc "contextless" (d: ^Decoder, format: Format, input: []u8, limit: int, read: Read = nil, user_ptr: rawptr = nil) {
	// Field by field, as a literal of the whole would be built on the stack.
	d.error, d.stage, d.format, d.is_last = .None, .Header, format, false
	d.written, d.taken, d.start, d.summed, d.left, d.limit = 0, 0, 0, 0, 0, limit
	d.input, d.at, d.read, d.user_ptr = input, 0, read, user_ptr
	d.bits, d.bit_count = 0, 0
}

// The next chunk of the output, valid until the next call. False once there are no more: look at `d.error` then.
// All but the last have CHUNK_BYTES, and what was good before an error still comes.
decode_next :: proc "contextless" (d: ^Decoder) -> (chunk: []u8, ok: bool) {
	from := d.written
	end := from + CHUNK_BYTES
	for d.error == .None && d.stage != .Ended && d.written < end {
		switch d.stage {
		case .Header:  header_read(d)
		case .Block:   block_begin(d)
		case .Stored:  stored_read(d, end)
		case .Coded:   coded_read(d, end)
		case .Trailer: trailer_read(d)
		case .Ended:
		}
	}
	checksum_update(d)
	at := from & (RING_BYTES - 1)
	return d.ring[at:at + d.written - from], d.written > from
}

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
note :: proc "contextless" (d: ^Decoder, error: Error) {
	if d.error == .None {
		d.error = error
	}
}

@(private)
header_read :: proc "contextless" (d: ^Decoder) {
	switch d.format {
	case .Raw:
	case .Zlib: // RFC 1950, 2.2
		method, flags := bits_read(d, 8), bits_read(d, 8)
		if method & 15 != 8 || method >> 4 > 7 || (method << 8 | flags) % 31 != 0 || flags & 32 != 0 {
			note(d, .Bad_Header)
		}
	case .Gzip:
		gzip_header_read(d)
	}
	d.checksum = 1 if d.format == .Zlib else 0
	d.start, d.is_last, d.stage = d.written, false, .Block
}

@(private)
trailer_read :: proc "contextless" (d: ^Decoder) {
	checksum_update(d)
	d.stage = .Ended
	switch d.format {
	case .Raw:
	case .Zlib:
		bits_read(d, d.bit_count % 8)
		stored := u32(0)
		for _ in 0 ..< 4 {
			stored = stored << 8 | bits_read(d, 8)
		}
		if stored != d.checksum {
			note(d, .Bad_Checksum)
		}
	case .Gzip: // RFC 1952, 2.3.1
		bits_read(d, d.bit_count % 8)
		if number_read(d, 4) != d.checksum {
			note(d, .Bad_Checksum)
		}
		if number_read(d, 4) != u32(d.written - d.start) {
			note(d, .Bad_Length)
		}
		bits_read(d, 0)
		if d.bit_count > 0 { // another member
			d.stage = .Header
		}
	}
	if d.stage == .Ended {
		d.taken -= int(d.bit_count / 8)
	}
}

// What is new never crosses a multiple of CHUNK_BYTES.
@(private)
checksum_update :: proc "contextless" (d: ^Decoder) {
	at := d.summed & (RING_BYTES - 1)
	bytes := d.ring[at:at + d.written - d.summed]
	d.checksum = checksum.adler32(bytes, d.checksum) if d.format == .Zlib else checksum.crc32(bytes, d.checksum)
	d.summed = d.written
}

@(private)
byte_put :: proc "contextless" (d: ^Decoder, value: u8) {
	if d.written >= d.limit {
		note(d, .Too_Long)
		return
	}
	d.ring[d.written & (RING_BYTES - 1)] = value
	d.written += 1
}

// Bits fill each byte from its least significant end (RFC 1951, 3.1.1). A count of 0 only refills.
@(private)
bits_read :: proc "contextless" (d: ^Decoder, count: uint) -> u32 {
	for d.bit_count <= 56 {
		if d.at == len(d.input) {
			if d.read == nil {
				break
			}
			d.input, d.at = d.read(d.user_ptr), 0
			if len(d.input) == 0 {
				d.read = nil
				break
			}
		}
		d.bits |= u64(d.input[d.at]) << d.bit_count
		d.at += 1
		d.taken += 1
		d.bit_count += 8
	}
	if count > d.bit_count {
		note(d, .Truncated)
		return 0
	}
	value := u32(d.bits & (1 << count - 1))
	bits_drop(d, count)
	return value
}

@(private)
bits_drop :: proc "contextless" (d: ^Decoder, count: uint) {
	d.bits >>= count
	d.bit_count -= count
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
symbol_read :: proc "contextless" (d: ^Decoder, h: ^Huffman, most: int) -> int {
	bits_read(d, 0)
	entry := h.fast[d.bits & (1 << FAST_BITS - 1)]
	if length := uint(entry & 15); length != 0 && length <= d.bit_count && int(entry >> 4) < most {
		bits_drop(d, length)
		return int(entry >> 4)
	}
	symbol, length := symbol_long(h, d.bits)
	if length == 0 || length > d.bit_count {
		note(d, .Truncated if d.bit_count < 15 else .Bad_Data) // that few are left only at the end
		return 0
	}
	if symbol >= most {
		note(d, .Bad_Data)
		return 0
	}
	bits_drop(d, length)
	return symbol
}

// The symbol that `bits` begin with, one bit after the other, and how many it takes. 0 if there is none.
@(private)
symbol_long :: proc "contextless" (h: ^Huffman, bits: u64) -> (symbol: int, taken: uint) {
	code, first, index := 0, 0, 0
	for length in 1 ..= uint(15) {
		code |= int(bits >> (length - 1) & 1)
		count := int(h.count[length])
		if code - first < count {
			return int(h.symbol[index + code - first]), length
		}
		index, first, code = index + count, (first + count) << 1, code << 1
	}
	return 0, 0
}

// RFC 1951, 3.2.3
@(private)
block_begin :: proc "contextless" (d: ^Decoder) {
	if d.is_last {
		d.stage = .Trailer
		return
	}
	d.is_last = bits_read(d, 1) == 1
	switch bits_read(d, 2) {
	case 0: // 3.2.4
		bits_read(d, d.bit_count % 8)
		count, check := bits_read(d, 16), bits_read(d, 16)
		if count ~ check != 0xFFFF {
			note(d, .Bad_Data)
		}
		d.stage, d.left = .Stored, int(count)
	case 1:
		fixed_codes_build()
		d.stage, d.is_fixed = .Coded, true
	case 2:
		codes_read(d)
		d.stage, d.is_fixed = .Coded, false
	case:
		note(d, .Bad_Data)
	}
}

// Up to `end` in the output. RFC 1951, 3.2.4
@(private)
stored_read :: proc "contextless" (d: ^Decoder, end: int) {
	for d.left > 0 && d.written < end && d.error == .None {
		if d.bit_count == 0 && d.at < len(d.input) && d.written < d.limit { // all that is there at once
			n := min(d.left, end - d.written, d.limit - d.written, len(d.input) - d.at)
			copy(d.ring[d.written & (RING_BYTES - 1):][:n], d.input[d.at:])
			d.at += n
			d.taken += n
			d.written += n
			d.left -= n
			continue
		}
		value: u32
		if d.bit_count >= 8 { // without bits_read, which would take more from the input
			value = u32(d.bits & 255)
			bits_drop(d, 8)
		} else {
			value = bits_read(d, 8)
		}
		if d.error == .None {
			byte_put(d, u8(value))
			d.left -= 1
		}
	}
	if d.left == 0 {
		d.stage = .Block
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
codes_read :: proc "contextless" (d: ^Decoder) {
	@(static, rodata) ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}
	literals := int(bits_read(d, 5)) + 257
	total := literals + int(bits_read(d, 5)) + 1
	short: [19]u8
	short_count := int(bits_read(d, 4)) + 4 // a bound in the loop would be read each time
	for i in 0 ..< short_count {
		short[ORDER[i]] = u8(bits_read(d, 3))
	}
	length_code := &d.distances // which come last, when this one is no longer needed
	if literals > 286 || !huffman_build(length_code, short[:]) {
		note(d, .Bad_Data)
		return
	}
	// Both alphabets are one sequence, so a repeat may cross from one into the other.
	lengths: [286 + 32]u8
	for at := 0; at < total && d.error == .None; {
		symbol := symbol_read(d, length_code, 19)
		value, repeat := u8(symbol), 1
		switch symbol {
		case 16: value, repeat = lengths[max(at - 1, 0)], 3 + int(bits_read(d, 2))
		case 17: value, repeat = 0, 3 + int(bits_read(d, 3))
		case 18: value, repeat = 0, 11 + int(bits_read(d, 7))
		}
		if repeat > total - at || symbol == 16 && at == 0 {
			note(d, .Bad_Data)
			return
		}
		for i in at ..< at + repeat {
			lengths[i] = value
		}
		at += repeat
	}
	// 256 ends the block, so a code without it could not end.
	if lengths[256] == 0 || !huffman_build(&d.literals, lengths[:literals]) ||
	   !huffman_build(&d.distances, lengths[literals:total]) {
		note(d, .Bad_Data)
	}
}

// 3.2.5
@(rodata)
@(private)
LENGTH_BASE := [29]u16{
	3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
	35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
}
@(rodata)
@(private)
LENGTH_EXTRA := [29]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
	3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
}
@(rodata)
@(private)
DISTANCE_BASE := [30]u16{
	1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
	1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
}
@(rodata)
@(private)
DISTANCE_EXTRA := [30]u8{
	0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
	9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
}

// Up to `end` in the output, or to that of the block. RFC 1951, 3.2.5
@(private)
coded_read :: proc "contextless" (d: ^Decoder, end: int) {
	literals := &g_fixed_literals if d.is_fixed else &d.literals
	distances := &g_fixed_distances if d.is_fixed else &d.distances
	for {
		// The rest of a match. Byte by byte, since it may overlap what it writes (3.2.3).
		for ; d.left > 0 && d.written < end && d.error == .None; d.left -= 1 {
			byte_put(d, d.ring[(d.written - d.distance) & (RING_BYTES - 1)])
		}
		if d.written >= end || d.error != .None {
			return
		}
		if len(d.input) - d.at >= FAST_INPUT && min(end, d.limit) - d.written >= FAST_OUTPUT {
			coded_read_fast(d, literals, distances, min(end, d.limit))
			if d.stage != .Coded || d.error != .None {
				return
			}
		}
		symbol := symbol_read(d, literals, 286)
		if d.error != .None {
			return
		}
		if symbol < 256 {
			byte_put(d, u8(symbol))
			continue
		}
		if symbol == 256 {
			d.stage = .Block
			return
		}
		d.left = int(LENGTH_BASE[symbol - 257]) + int(bits_read(d, uint(LENGTH_EXTRA[symbol - 257])))
		code := symbol_read(d, distances, 30)
		d.distance = int(DISTANCE_BASE[code]) + int(bits_read(d, uint(DISTANCE_EXTRA[code])))
		if d.distance > d.written - d.start {
			note(d, .Bad_Data)
		}
	}
}

@(private)
FAST_INPUT :: 8 // bytes that are read at once
@(private)
FAST_OUTPUT :: 258 + 8 // the longest match, and what copying eight bytes at a time writes behind it

/*
The same for as long as there is so much input and room that nothing can run out within a symbol. The bits are kept in
registers, and 48 are enough for a match: 15 + 5 for the length, and 15 + 13 for the distance. A match may write too
much, as that place comes next anyway, and nothing looks as far back as what was there.
*/
@(private)
coded_read_fast :: proc "contextless" (d: ^Decoder, literals, distances: ^Huffman, end: int) {
	input, ring := raw_data(d.input), ([^]u8)(&d.ring)
	bits, count, at, written := d.bits, d.bit_count, d.at, d.written
	input_end, output_end := len(d.input) - FAST_INPUT, end - FAST_OUTPUT
	defer {
		d.bits, d.bit_count, d.written = bits & (1 << count - 1), count, written
		d.taken += at - d.at
		d.at = at
	}
	for written <= output_end {
		if count < 48 {
			if at > input_end {
				return
			}
			bits |= u64(intrinsics.unaligned_load((^u64le)(&input[at]))) << count
			at += int(63 - count) / 8
			count |= 56
		}
		symbol, length: int
		if entry := literals.fast[bits & (1 << FAST_BITS - 1)]; entry != 0 {
			symbol, length = int(entry >> 4), int(entry & 15)
		} else {
			n: uint
			symbol, n = symbol_long(literals, bits)
			length = int(n)
		}
		if length == 0 || symbol >= 286 {
			note(d, .Bad_Data)
			return
		}
		bits >>= uint(length)
		count -= uint(length)
		if symbol < 256 {
			ring[written & (RING_BYTES - 1)] = u8(symbol)
			written += 1
			continue
		}
		if symbol == 256 {
			d.stage = .Block
			return
		}
		extra := uint(LENGTH_EXTRA[symbol - 257])
		size := int(LENGTH_BASE[symbol - 257]) + int(bits & (1 << extra - 1))
		bits >>= extra
		count -= extra

		if entry := distances.fast[bits & (1 << FAST_BITS - 1)]; entry != 0 {
			symbol, length = int(entry >> 4), int(entry & 15)
		} else {
			n: uint
			symbol, n = symbol_long(distances, bits)
			length = int(n)
		}
		if length == 0 || symbol >= 30 {
			note(d, .Bad_Data)
			return
		}
		bits >>= uint(length)
		extra = uint(DISTANCE_EXTRA[symbol])
		distance := int(DISTANCE_BASE[symbol]) + int(bits & (1 << extra - 1))
		bits >>= extra
		count -= uint(length) + extra
		if distance > written - d.start {
			note(d, .Bad_Data)
			return
		}

		to := ring[written & (RING_BYTES - 1):]
		from_at := (written - distance) & (RING_BYTES - 1)
		written += size
		if from_at > RING_BYTES - FAST_OUTPUT { // it goes on at the start of the ring
			for i in 0 ..< size {
				to[i] = ring[(from_at + i) & (RING_BYTES - 1)]
			}
			continue
		}
		from := ring[from_at:]
		done := 0
		if distance < 8 { // what is copied overlaps, so it repeats. 3.2.3
			for i in 0 ..< 8 {
				to[i] = from[i]
			}
			done = 8
			// Behind eight bytes it also repeats after the first multiple of the distance that is no less than those.
			from = to[-((7 + distance) / distance * distance):]
		}
		for ; done < size; done += 8 {
			intrinsics.unaligned_store((^u64)(&to[done]), intrinsics.unaligned_load((^u64)(&from[done])))
		}
	}
}
