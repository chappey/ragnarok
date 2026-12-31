#+vet !unused-procedures
/*
DEFLATE, RFC 1951, in both directions, and the zlib (RFC 1950) and gzip (RFC 1952) formats around it. The caller provides
the memory for a Decoder or Encoder. Input and output are streams, so neither has to fit into memory.

  inflate.odin  decompression
  gzip.odin     the gzip header
  deflate.odin  compression: finding matches, and writing blocks
  huffman.odin  building the Huffman codes for compression
*/
// [spec:rfc-1951] [spec:rfc-1950] [spec:rfc-1952]
package inflate

import "../../checksum"
import "base:intrinsics"

RING_BYTES  :: 65536
CHUNK_BYTES :: RING_BYTES / 2 // of output per call of decode_next. Also the greatest distance of a match
FAST_BITS   :: 10 // our choice: codes up to this length are decoded with one table lookup
UNPACKED_BYTES_MOST :: 1 << 30 // our choice: a `limit` for callers who do not know the size, against decompression bombs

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

// Returns the next piece of the input, which has to stay valid until the next call. An empty one means the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

// A canonical Huffman code for decoding. [spec:rfc-1951#3.2.2]
Huffman :: struct {
	count:  [16]u16, // codes of each length
	symbol: [288]u16, // in the order of their codes
	fast:   [1 << FAST_BITS]u16, // by the next bits of input: symbol << 4 | length, or 0 if the code is longer than FAST_BITS
}

// The state of decompressing one stream. About 70 KiB, so keep it in a global or allocate it: it is too large for the stack.
Decoder :: struct {
	// Results, valid once decode_next has returned false
	error:               Error, // the first error found
	written:             int, // bytes of output
	taken:               int, // bytes of input up to the end of the stream, without any data that follows it
	checksum:            u32, // of the output: Adler-32 for zlib, CRC-32 for raw and gzip

	stage:               enum u8 {Header, Block, Stored, Coded, Trailer, Ended},
	format:              Format,
	is_last:             bool, // the current block is the last one
	is_fixed:            bool, // the block uses the fixed codes instead of `literals` and `distances`
	limit:               int, // the most bytes of output
	start:               int, // where the current gzip member begins in the output. Matches cannot reach further back
	summed:              int, // bytes of output that `checksum` covers so far
	left:                int, // bytes left of a stored block, or of a match
	distance:            int, // of that match
	input:               []u8, // the current piece
	at:                  int, // the next byte of it
	read:                Read, // returns the next piece. nil after the end
	user_ptr:            rawptr,
	bits:                u64, // read ahead from the input, the next one lowest
	bit_count:           uint,
	literals, distances: Huffman, // of the block
	ring:                [RING_BYTES]u8, // the last output: chunks for the caller, and the source of matches
}

@(private)
g_fixed_literals, g_fixed_distances: Huffman // built by the first use, see fixed_codes_build

/*
Starts to decompress `input`, followed by all pieces that `read` returns. More than `limit` bytes of output are an error.
A Decoder can be reused at any time.

	inflate.decode_begin(&g_decoder, .Gzip, nil, limit, read)
	for chunk in inflate.decode_next(&g_decoder) {}
	if g_decoder.error != .None {} // then the chunks before cannot be trusted either
*/
decode_begin :: proc "contextless" (d: ^Decoder, format: Format, input: []u8, limit: int, read: Read = nil, user_ptr: rawptr = nil) {
	// Field by field, as `d^ = {...}` would build the whole struct on the stack.
	d.error, d.stage, d.format, d.is_last = .None, .Header, format, false
	d.written, d.taken, d.start, d.summed, d.left, d.limit = 0, 0, 0, 0, 0, limit
	d.input, d.at, d.read, d.user_ptr = input, 0, read, user_ptr
	d.bits, d.bit_count = 0, 0
}

// Returns the next chunk of output, valid until the next call. Not ok at the end or after an error: check `d.error` then.
// All chunks but the last have CHUNK_BYTES. Output from before an error is still returned.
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

// Keeps only the first error, as later ones are usually consequences of it.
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
	case .Zlib: // [spec:rfc-1950#2.2]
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
	case .Gzip: // [spec:rfc-1952#2.3.1]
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

// The output since the last call is contiguous in the ring, as decode_next stops at each multiple of CHUNK_BYTES.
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

// Reads up to 32 bits, the least significant bit of each byte first: [spec:rfc-1951#3.1.1]. A count of 0 only refills
// `d.bits`.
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

// Builds a code from the length of each symbol's code, 0 for an unused symbol: 3.2.2. False if the lengths are impossible or
// leave codes unused, which is only allowed with at most one symbol: 3.2.7.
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
		// Codes are stored with the most significant bit first, unlike all other numbers, so the index is bit-reversed.
		reversed := int(intrinsics.reverse_bits(u16(value)) >> (16 - uint(length)))
		for i := reversed; i < len(h.fast); i += 1 << uint(length) {
			h.fast[i] = u16(symbol << 4) | u16(length)
		}
	}
	return true
}

// Reads the next symbol. One of `most` or above is an error, and then this returns 0.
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
		note(d, .Truncated if d.bit_count < 15 else .Bad_Data) // bits_read has refilled, so fewer than 15 bits mean the end of the input
		return 0
	}
	if symbol >= most {
		note(d, .Bad_Data)
		return 0
	}
	bits_drop(d, length)
	return symbol
}

// Decodes the symbol at the start of `bits` one bit at a time, for codes longer than FAST_BITS. `taken` is the length of its
// code, or 0 if no code matches.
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

// [spec:rfc-1951#3.2.3]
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

// Copies a stored block, until `written` reaches `end`. [spec:rfc-1951#3.2.4]
@(private)
stored_read :: proc "contextless" (d: ^Decoder, end: int) {
	for d.left > 0 && d.written < end && d.error == .None {
		if d.bit_count == 0 && d.at < len(d.input) && d.written < d.limit { // copy as much as possible at once
			n := min(d.left, end - d.written, d.limit - d.written, len(d.input) - d.at)
			copy(d.ring[d.written & (RING_BYTES - 1):][:n], d.input[d.at:])
			d.at += n
			d.taken += n
			d.written += n
			d.left -= n
			continue
		}
		value: u32
		if d.bit_count >= 8 { // not with bits_read: it would refill, and bit_count would never get to 0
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

// [spec:rfc-1951#3.2.6]. Only the first call builds them: a malicious file can have millions of empty blocks.
@(private)
fixed_codes_build :: proc "contextless" () {
	if g_fixed_literals.count[8] != 0 {
		return
	}
	lengths: [LITERALS]u8
	for &length, symbol in lengths {
		length = fixed_length(symbol)
	}
	huffman_build(&g_fixed_literals, lengths[:])
	lengths = 5
	huffman_build(&g_fixed_distances, lengths[:DISTANCES])
}

// Reads the two codes at the start of a block with dynamic codes. [spec:rfc-1951#3.2.7]
@(private)
codes_read :: proc "contextless" (d: ^Decoder) {
	literals := int(bits_read(d, 5)) + 257
	total := literals + int(bits_read(d, 5)) + 1
	short: [19]u8
	short_count := int(bits_read(d, 4)) + 4 // not in the loop's range, which is evaluated on each iteration
	for i in 0 ..< short_count {
		short[LENGTH_ORDER[i]] = u8(bits_read(d, 3))
	}
	length_code := &d.distances // reuses its memory, as the distance code is built last
	if literals > 286 || !huffman_build(length_code, short[:]) {
		note(d, .Bad_Data)
		return
	}
	// The lengths of both codes are one sequence, and a repeat may cross from one into the other.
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
	// Without a code for END_OF_BLOCK the block could never end.
	if lengths[END_OF_BLOCK] == 0 || !huffman_build(&d.literals, lengths[:literals]) ||
	   !huffman_build(&d.distances, lengths[literals:total]) {
		note(d, .Bad_Data)
	}
}

// Lengths and distances: the base value of each symbol, and the number of extra bits to add to it. 3.2.5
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

// Decodes a block with Huffman codes, until its end or until `written` reaches `end`. [spec:rfc-1951#3.2.5]
@(private)
coded_read :: proc "contextless" (d: ^Decoder, end: int) {
	literals := &g_fixed_literals if d.is_fixed else &d.literals
	distances := &g_fixed_distances if d.is_fixed else &d.distances
	for {
		// The rest of a match. Byte by byte, as its source may overlap the output (3.2.3).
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
FAST_INPUT :: 8 // bytes that a refill reads at once
@(private)
FAST_OUTPUT :: 258 + 8 // the longest match, and how far the copy in steps of 8 bytes can write past its end

/*
The fast path of coded_read. It runs while at least FAST_INPUT bytes of input and FAST_OUTPUT bytes of room are left, so it
need not check for either within a symbol. It has no bounds checks: `ring` is a raw pointer.

48 bits are enough for one match: 15 + 5 for its length, and 15 + 13 for its distance. A copy may write up to 8 bytes past
the end of the match. The next symbols overwrite those, and what was there before is too old to be the source of a match.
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
		if from_at > RING_BYTES - FAST_OUTPUT { // the source may wrap around the end of the ring
			for i in 0 ..< size {
				to[i] = ring[(from_at + i) & (RING_BYTES - 1)]
			}
			continue
		}
		from := ring[from_at:]
		done := 0
		if distance < 8 { // the source overlaps the output, so the output repeats with a period of `distance`. 3.2.3
			for i in 0 ..< 8 {
				to[i] = from[i]
			}
			done = 8
			// Any multiple of the distance is a period too. Go on with the smallest one that is at least 8.
			from = to[-((7 + distance) / distance * distance):]
		}
		for ; done < size; done += 8 {
			intrinsics.unaligned_store((^u64)(&to[done]), intrinsics.unaligned_load((^u64)(&from[done])))
		}
	}
}
