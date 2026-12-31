#+vet !unused-procedures
package inflate

import "base:intrinsics"

/*
Compresses with DEFLATE: https://www.rfc-editor.org/rfc/rfc1951.html. Matches are found as its section 4 suggests: hash chains
link the positions whose next three bytes have the same hash, and a match is only taken if the next byte does not start a
longer one ("lazy matching"). Each block is written in the shortest of three forms: stored, with the fixed Huffman codes, or
with codes of its own.
*/
// [spec:rfc-1951] [spec:rfc-1951#4]

@(private)
WINDOW :: 32768 // the greatest distance of a match. [spec:rfc-1951#2]
@(private)
MATCH_LEAST :: 3 // 3.2.5
@(private)
MATCH_MOST :: 258
@(private)
HASH_BITS :: 15
@(private)
SYMBOLS_MOST :: 16384 // our choice: symbols per block
@(private)
FAR :: 4096 // our choice: from this distance on, a match of three bytes usually takes more bits than the bytes themselves
@(private)
ENOUGH :: 8 // our choice: after a match of this length, the search at the next byte only makes a quarter of the tries
@(private)
STORED_MOST :: 65535 // bytes in a stored block. 3.2.4

// Receives the next bytes of compressed output, valid only during the call. Returning false ends the compression.
Write :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

// How long to search for matches
Effort :: enum u8 {
	Normal,
	Fast, // for images, where a longer search gains little
}

@(private)
Search :: struct {
	tries: int, // positions of a hash chain to compare
	good:  int, // a match of this length is taken without a search at the next byte
	great: int, // a match of this length ends the search in the chain
}

@(rodata)
@(private)
SEARCHES := [Effort]Search { // our choice, by measuring
	.Normal = {tries = 24, good = 16, great = 66},
	.Fast   = {tries = 6, good = 0, great = 32},
}

// The state of compressing one stream. About 330 KiB, so keep it in a global or allocate it: it is too large for the stack.
Encoder :: struct {
	write:           Write,
	user_ptr:        rawptr,
	failed:          bool,
	effort:          Effort,
	packed_bytes:    [4096]u8, // output not yet passed to `write`
	packed_count:    int,
	bits:            u64, // output not yet in packed_bytes, the first bit lowest
	bit_count:       uint, // less than 32
	plain:           [2 * WINDOW]u8, // input: the last WINDOW bytes already compressed, then those still to compress
	plain_count:     int,
	packed:          int, // the first byte of `plain` that is not yet compressed
	hashed:          int, // the first byte of `plain` that is not yet in `heads` and `links`
	base:            u32, // index in `plain` + base = position in the whole input. Only positions survive when `plain` moves
	heads:           [1 << HASH_BITS]u32, // the last position with each hash
	links:           [WINDOW]u16, // for each position modulo WINDOW: how far back the previous one with the same hash is, or 0
	// The current block
	block_from:      int, // where it begins in `plain`. Negative if those bytes are gone, so that it cannot be stored
	symbols:         [SYMBOLS_MOST]u32, // a byte, or a distance << 16 | length
	symbol_count:    int,
	literal_counts:  [LITERALS]u32,
	distance_counts: [DISTANCES]u32,
}

// Starts a raw DEFLATE stream: the caller writes the header and checksum of zlib or gzip. An Encoder can be reused at any
// time.
encode_begin :: proc "contextless" (e: ^Encoder, write: Write, user_ptr: rawptr = nil, effort := Effort.Normal) {
	e.write, e.user_ptr, e.failed, e.effort = write, user_ptr, false, effort
	e.packed_count, e.bits, e.bit_count, e.plain_count, e.packed, e.hashed = 0, 0, 0, 0, 0, 0
	e.base = WINDOW + 1 // so that an empty head, 0, is always out of reach
	intrinsics.mem_zero(&e.heads, size_of(e.heads))
	block_clear(e)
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

// Compresses the rest. False if any call of `write` failed.
encode_end :: proc "contextless" (e: ^Encoder) -> bool {
	plain_pack(e, last = true)
	block_put(e, last = true)
	for i := uint(0); i < e.bit_count; i += 8 {
		packed_put(e, {u8(e.bits >> i)})
	}
	packed_send(e)
	return !e.failed
}

@(private)
packed_put :: proc "contextless" (e: ^Encoder, bytes: []u8) {
	for rest := bytes; len(rest) > 0; {
		n := copy(e.packed_bytes[e.packed_count:], rest)
		e.packed_count += n
		rest = rest[n:]
		if e.packed_count == len(e.packed_bytes) {
			packed_send(e)
		}
	}
}

@(private)
packed_send :: proc "contextless" (e: ^Encoder) {
	e.failed = e.failed || !e.write(e.user_ptr, e.packed_bytes[:e.packed_count])
	e.packed_count = 0
}

// Compresses the bytes in `plain`, and then moves the last WINDOW of them to its start, to make room. Except for the `last`
// call, it leaves the final bytes for the next time, as a match there could go on in the next input.
@(private)
plain_pack :: proc "contextless" (e: ^Encoder, last: bool) {
	end := e.plain_count if last else e.plain_count - MATCH_MOST - 1
	search := SEARCHES[e.effort]
	at := e.packed
	for at < end {
		length, distance := match_find(e, at, MATCH_LEAST - 1, search)
		for length > 0 && length < search.good && at + 1 < end {
			longer, there := match_find(e, at + 1, length, search)
			if longer == 0 {
				break
			}
			symbol_add(e, u32(e.plain[at]), at + 1)
			at += 1
			length, distance = longer, there
		}
		if length == 0 {
			symbol_add(e, u32(e.plain[at]), at + 1)
			at += 1
		} else {
			at += length
			symbol_add(e, u32(distance) << 16 | u32(length), at)
		}
	}
	e.packed = at
	if last {
		return
	}
	hash_up_to(e, at)
	gone := at - WINDOW
	copy(e.plain[:], e.plain[gone:e.plain_count])
	e.plain_count -= gone
	e.packed -= gone
	e.hashed -= gone
	e.block_from -= gone
	e.base += u32(gone)
}

@(private)
hash_at :: #force_inline proc "contextless" (e: ^Encoder, at: int) -> u32 {
	three := u32(e.plain[at]) | u32(e.plain[at + 1]) << 8 | u32(e.plain[at + 2]) << 16
	return three * 0x9E3779B1 >> (32 - HASH_BITS)
}

// Adds all bytes before `at` to the hash chains.
@(private)
hash_up_to :: #force_inline proc "contextless" (e: ^Encoder, at: int) {
	for ; e.hashed < min(at, e.plain_count - MATCH_LEAST + 1); e.hashed += 1 {
		place := u32(e.hashed) + e.base
		head := &e.heads[hash_at(e, e.hashed)]
		back := place - head^ // can be wrong once positions wrap at 4 GiB, but match_find compares the bytes anyway
		e.links[place % WINDOW] = u16(back) if back <= WINDOW else 0
		head^ = place
	}
}

// Finds the longest match for the bytes at `at`, and the nearest of several. A length of 0 if none is longer than `least`
@(private)
match_find :: proc "contextless" (e: ^Encoder, at, least: int, search: Search) -> (length, distance: int) {
	hash_up_to(e, at)
	most := min(MATCH_MOST, e.plain_count - at)
	if most <= least || most < MATCH_LEAST {
		return
	}
	place := u32(at) + e.base
	best := least
	back := int(place - e.heads[hash_at(e, at)])
	now := ([^]u8)(&e.plain[at])
	tries := search.tries if least < ENOUGH else search.tries / 4
	for _ in 0 ..< tries {
		if back > min(at, WINDOW) || back == 0 {
			break
		}
		before := ([^]u8)(&e.plain[at - back])
		if before[best] == now[best] && before[0] == now[0] {
			if same := same_count(before, now, most); same > best {
				best = same
				length, distance = same, back
				if same >= min(search.great, most) {
					break
				}
			}
		}
		link := int(e.links[(place - u32(back)) % WINDOW])
		if link == 0 {
			break
		}
		back += link
	}
	if length == MATCH_LEAST && distance > FAR {
		return 0, 0
	}
	return
}

@(private)
same_count :: #force_inline proc "contextless" (a, b: [^]u8, most: int) -> (count: int) {
	for ; count + 8 <= most; count += 8 {
		differs := intrinsics.unaligned_load((^u64le)(&a[count])) ~ intrinsics.unaligned_load((^u64le)(&b[count]))
		if differs != 0 {
			return count + int(intrinsics.count_trailing_zeros(u64(differs)) / 8)
		}
	}
	for count < most && a[count] == b[count] {
		count += 1
	}
	return
}

@(private)
bits_put :: #force_inline proc "contextless" (e: ^Encoder, value: u32, count: uint) {
	e.bits |= u64(value) << e.bit_count
	e.bit_count += count
	if e.bit_count >= 32 {
		word := transmute([4]u8)u32le(e.bits)
		if e.packed_count <= len(e.packed_bytes) - 8 {
			intrinsics.unaligned_store((^[4]u8)(&e.packed_bytes[e.packed_count]), word)
			e.packed_count += 4
		} else {
			packed_put(e, word[:])
		}
		e.bits >>= 32
		e.bit_count -= 32
	}
}

// -- Blocks (3.2.3) --

@(private)
block_clear :: proc "contextless" (e: ^Encoder) {
	e.symbol_count, e.literal_counts, e.distance_counts = 0, {}, {}
	e.literal_counts[END_OF_BLOCK] = 1
	e.block_from = e.packed
}

// `behind` is the index in `plain` after the bytes that the symbol stands for.
@(private)
symbol_add :: #force_inline proc "contextless" (e: ^Encoder, symbol: u32, behind: int) {
	e.symbols[e.symbol_count] = symbol
	e.symbol_count += 1
	if distance := symbol >> 16; distance == 0 {
		e.literal_counts[symbol] += 1
	} else {
		length_code, _, _ := length_split(symbol & 0xFFFF)
		distance_code, _, _ := distance_split(distance)
		e.literal_counts[length_code] += 1
		e.distance_counts[distance_code] += 1
	}
	if e.symbol_count == SYMBOLS_MOST {
		e.packed = behind
		block_put(e, last = false)
	}
}

// Splits a length or distance into its symbol and the extra bits: 3.2.5. This computes the tables there: after the first few
// symbols, the number of extra bits grows by one every four symbols for lengths, and every two for distances.
@(private)
length_split :: #force_inline proc "contextless" (length: u32) -> (code, more: u32, extra: uint) {
	if length == MATCH_MOST {
		return 285, 0, 0
	}
	rest := length - 3
	extra = 29 - uint(intrinsics.count_leading_zeros(rest | 4))
	return 257 + u32(extra) * 4 + rest >> extra, rest & (1 << extra - 1), extra
}

@(private)
distance_split :: #force_inline proc "contextless" (distance: u32) -> (code, more: u32, extra: uint) {
	rest := distance - 1
	extra = 30 - uint(intrinsics.count_leading_zeros(rest | 2))
	return u32(extra) * 2 + rest >> extra, rest & (1 << extra - 1), extra
}

// Writes the current block in the shortest of the three forms, and begins the next one.
@(private)
block_put :: proc "contextless" (e: ^Encoder, last: bool) {
	literals: Codes(LITERALS)
	distances: Codes(DISTANCES)
	codes_make(&literals, &e.literal_counts, CODE_MOST)
	codes_make(&distances, &e.distance_counts, CODE_MOST)
	lengths: Lengths
	lengths_make(&lengths, literals.lengths[:], distances.lengths[:])

	own, fixed := lengths.cost, 0
	for count, symbol in e.literal_counts {
		extra := (symbol - 261) / 4 if symbol >= 265 && symbol < 285 else 0
		own += int(count) * (int(literals.lengths[symbol]) + extra)
		fixed += int(count) * (int(fixed_length(symbol)) + extra)
	}
	for count, symbol in e.distance_counts {
		extra := max(symbol / 2 - 1, 0)
		own += int(count) * (int(distances.lengths[symbol]) + extra)
		fixed += int(count) * (5 + extra)
	}
	size := e.packed - e.block_from
	stored := 3 + 7 + 32 + size * 8
	switch {
	case e.block_from >= 0 && size <= STORED_MOST && stored <= min(own, fixed): // 3.2.4
		bits_put(e, u32(last), 3)
		bits_put(e, 0, -e.bit_count % 8)
		bits_put(e, u32(size) | u32(size ~ STORED_MOST) << 16, 32)
		for ; e.bit_count > 0; e.bit_count -= 8 {
			packed_put(e, {u8(e.bits)})
			e.bits >>= 8
		}
		packed_put(e, e.plain[e.block_from:e.packed])
	case fixed <= own: // 3.2.6
		bits_put(e, u32(last) | 1 << 1, 3)
		for &length, symbol in literals.lengths {
			length = fixed_length(symbol)
		}
		distances.lengths = 5
		codes_number(&literals)
		codes_number(&distances)
		symbols_put(e, &literals, &distances)
	case: // 3.2.7
		bits_put(e, u32(last) | 2 << 1, 3)
		lengths_put(e, &lengths)
		symbols_put(e, &literals, &distances)
	}
	block_clear(e)
}

@(private)
symbols_put :: proc "contextless" (e: ^Encoder, literals: ^Codes(LITERALS), distances: ^Codes(DISTANCES)) {
	for symbol in e.symbols[:e.symbol_count] {
		distance := symbol >> 16
		if distance == 0 {
			bits_put(e, u32(literals.codes[symbol]), uint(literals.lengths[symbol]))
			continue
		}
		code, more, extra := length_split(symbol & 0xFFFF)
		count := uint(literals.lengths[code])
		bits_put(e, u32(literals.codes[code]) | more << count, count + extra)
		code, more, extra = distance_split(distance)
		count = uint(distances.lengths[code])
		bits_put(e, u32(distances.codes[code]) | more << count, count + extra)
	}
	bits_put(e, u32(literals.codes[END_OF_BLOCK]), uint(literals.lengths[END_OF_BLOCK]))
}
