#+vet !unused-procedures
package inflate

import "base:intrinsics"

/*
Compresses with DEFLATE, RFC 1951, https://www.rfc-editor.org/rfc/rfc1951.html. The data is given piece by piece, so it
need not be in memory at once. Matches are found as its section 4 suggests, with chains of places that have the same
hash, and by looking whether the next byte begins a longer one. Each block is stored, or has the fixed codes or its own
(huffman.odin), by what is shortest.
*/

@(private)
WINDOW :: 32768 // as far back as a distance reaches. RFC 1951, 2
@(private)
MATCH_LEAST :: 3 // 3.2.5
@(private)
MATCH_MOST :: 258
@(private)
HASH_BITS :: 15
@(private)
SYMBOLS_MOST :: 16384 // our choice: in a block
@(private)
FAR :: 4096 // our choice: a match of three bytes from further away takes more bits than the bytes
@(private)
ENOUGH :: 8 // our choice: with a match that long, one byte further only a few places are tried
@(private)
STORED_MOST :: 65535 // 3.2.4

// Takes the next bytes that come out, which are valid until it returns. False ends the writing.
Write :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

// How long to look for matches
Effort :: enum u8 {
	Normal,
	Fast, // for pictures, which gain little from more
}

@(private)
Search :: struct {
	tries: int, // places of a chain
	good:  int, // with a match that long, the next byte is not tried
	great: int, // and a match that long is taken at once
}

@(rodata)
@(private)
SEARCHES := [Effort]Search { // our choice, by measuring
	.Normal = {tries = 24, good = 16, great = 66},
	.Fast   = {tries = 6, good = 0, great = 32},
}

// One stream that is being written. Some 330 KiB: a global, or memory of its own, and never on the stack.
Encoder :: struct {
	write:           Write,
	user_ptr:        rawptr,
	failed:          bool,
	effort:          Effort,
	packed_bytes:    [4096]u8, // not yet handed to `write`
	packed_count:    int,
	bits:            u64, // not yet in there, the first in the low bit
	bit_count:       uint, // less than 32
	plain:           [2 * WINDOW]u8, // what was packed last, and what is still to be packed
	plain_count:     int,
	packed:          int,
	hashed:          int, // up to there `heads` and `links` know the places
	base:            u32, // what to add to a place in `plain` so that it stays the same when that moves
	heads:           [1 << HASH_BITS]u32, // the last place with that hash
	links:           [WINDOW]u16, // of each place, how far back the one before it with that hash is, or 0
	// The block
	block_from:      int, // where it begins in `plain`, or less than 0 if that is gone
	symbols:         [SYMBOLS_MOST]u32, // a byte, or a distance << 16 | length
	symbol_count:    int,
	literal_counts:  [LITERALS]u32,
	distance_counts: [DISTANCES]u32,
}

// Whatever `e` was used for before is forgotten.
encode_begin :: proc "contextless" (e: ^Encoder, write: Write, user_ptr: rawptr = nil, effort := Effort.Normal) {
	e.write, e.user_ptr, e.failed, e.effort = write, user_ptr, false, effort
	e.packed_count, e.bits, e.bit_count, e.plain_count, e.packed, e.hashed = 0, 0, 0, 0, 0, 0
	e.base = WINDOW + 1 // so that a head of 0 is too far away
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

// False if any of it could not be written.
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

// Packs what is there, and then keeps as much of it as a distance reaches back. Unless it is the `last`,
// the end waits, as it may be the start of a longer match.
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

// Makes all places in front of `at` known.
@(private)
hash_up_to :: #force_inline proc "contextless" (e: ^Encoder, at: int) {
	for ; e.hashed < min(at, e.plain_count - MATCH_LEAST + 1); e.hashed += 1 {
		place := u32(e.hashed) + e.base
		head := &e.heads[hash_at(e, e.hashed)]
		back := place - head^ // this may wrap after 4 GiB, and then only leads to bytes that are not the same
		e.links[place % WINDOW] = u16(back) if back <= WINDOW else 0
		head^ = place
	}
}

// The longest match for what is at `at`, if it is longer than `least`. Of several it is the nearest.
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

// `behind` is the place behind what the symbol stands for.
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

// 3.2.5. In both tables each code but the first ones covers twice as many values as those a few before it: four codes for
// the same count of extra bits with lengths, and two with distances.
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

// Puts out the symbols, up to `e.packed`, in the shortest of the three ways.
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
