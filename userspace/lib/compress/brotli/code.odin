package brotli

import "base:intrinsics"

/*
Prefix codes, https://www.rfc-editor.org/rfc/rfc7932.html#section-3, and the block types and contexts that select one. A block
can have 768 codes for data, so they are packed into one array, Decoder.pool, each with only as many symbols as it uses:

	[1 << FAST_BITS] by the next bits of input: symbol << 4 | length, or LONG if the code is longer than FAST_BITS
	[16]             the number of symbols with each code length
	[...]            the symbols, sorted by code length and then by value

A code is referred to by its offset in the pool.
*/

@(private)
FAST_BITS  :: 8 // our choice
@(private)
CODE_HEAD  :: 1 << FAST_BITS + 16
@(private)
LONG       :: 0xFFFF
// For the most codes that can exist at once, all with their whole alphabets: the codes for block types and block counts of the
// three kinds, one for a context map, and those for data
@(private)
POOL_COUNT :: (3 * 2 + 1 + 3 * TYPES_MOST) * CODE_HEAD + 3 * (TYPES_MOST + 2 + COUNTS) + TYPES_MOST + 16 +
	TYPES_MOST * (256 + COMMANDS + DISTANCES_MOST)

// Reads the next symbol.
@(private)
symbol_read :: #force_inline proc "contextless" (d: ^Decoder, code: int) -> int {
	if d.bit_count < 15 {
		bits_fill(d)
	}
	entry := d.pool[code + int(d.bits & (1 << FAST_BITS - 1))]
	if length := uint(entry & 15); entry != LONG && length <= d.bit_count {
		bits_drop(d, length)
		return int(entry >> 4)
	}
	return symbol_long(d, code)
}

// The same one bit at a time, for longer codes, and near the end of the input
@(private)
symbol_long :: #force_no_inline proc "contextless" (d: ^Decoder, code: int) -> int {
	counts := d.pool[code + 1 << FAST_BITS:][:16]
	value, first, index := 0, 0, 0
	for length in 1 ..= min(uint(15), d.bit_count) {
		value |= int(d.bits >> (length - 1) & 1)
		count := int(counts[length])
		if value - first < count {
			bits_drop(d, length)
			return int(d.pool[code + CODE_HEAD + index + value - first])
		}
		index, first, value = index + count, (first + count) << 1, value << 1
	}
	note(d, .Truncated) // the only possible reason, as code_read only accepts complete codes
	return 0
}

// Fills a lookup table with 1 << bits entries of symbol << 4 | length. Entries of longer codes are not changed.
// https://www.rfc-editor.org/rfc/rfc7932.html#section-3.2
@(private)
table_fill :: proc "contextless" (table: []u16, bits: uint, lengths: []u8, counts: []u16) {
	next: [16]int
	for length in 1 ..< 16 {
		next[length] = (next[length - 1] + int(counts[length - 1])) << 1
	}
	for length, symbol in lengths {
		if length == 0 {
			continue
		}
		value := next[length]
		next[length] += 1
		if uint(length) > bits {
			continue
		}
		// Codes are stored with the most significant bit first, unlike all other numbers, so the index is bit-reversed.
		for i := int(intrinsics.reverse_bits(u16(value)) >> (16 - uint(length))); i < len(table); i += 1 << uint(length) {
			table[i] = u16(symbol << 4) | u16(length)
		}
	}
}

// Adds the code with these lengths to the pool, and returns its offset. The lengths must make a complete code.
@(private)
code_make :: proc "contextless" (d: ^Decoder, lengths: []u8) -> (code: int) {
	code = d.pool_used
	table, counts := d.pool[code:][:1 << FAST_BITS], d.pool[code + 1 << FAST_BITS:][:16]
	for &entry in table {
		entry = LONG
	}
	for &count in counts {
		count = 0
	}
	for length in lengths {
		counts[length] += 1
	}
	counts[0] = 0
	place: [16]int
	place[0] = code + CODE_HEAD
	for length in 1 ..< 16 {
		place[length] = place[length - 1] + int(counts[length - 1])
	}
	d.pool_used = place[15] + int(counts[15])
	for length, symbol in lengths {
		if length > 0 {
			d.pool[place[length]] = u16(symbol)
			place[length] += 1
		}
	}
	table_fill(table, FAST_BITS, lengths, counts)
	return
}

// Adds a code with only one symbol, which takes 0 bits. Its counts are never read, as no entry is LONG.
@(private)
code_single :: proc "contextless" (d: ^Decoder, symbol: int) -> (code: int) {
	code = d.pool_used
	for &entry in d.pool[code:][:1 << FAST_BITS] {
		entry = u16(symbol << 4)
	}
	d.pool_used += CODE_HEAD
	return
}

// Reads the description of a code for `alphabet` symbols, and adds it to the pool. Returns 0 after an error.
@(private)
code_read :: proc "contextless" (d: ^Decoder, alphabet: int) -> (code: int) {
	if d.error != .None {
		return 0
	}
	lengths: [COMMANDS]u8
	skips := bits_read(d, 2)
	if skips == 1 { // https://www.rfc-editor.org/rfc/rfc7932.html#section-3.4
		@(static, rodata) SIMPLE := [5][4]u8{{}, {1, 1, 0, 0}, {1, 2, 2, 0}, {2, 2, 2, 2}, {1, 2, 3, 3}}
		shape, symbol := bits_read(d, 2), 0
		symbols: [4]int
		for i in 0 ..= shape {
			symbol = bits_read(d, uint(64 - intrinsics.count_leading_zeros(u64(alphabet - 1))))
			for other in symbols[:i] {
				if other == symbol {
					note(d, .Bad_Data)
				}
			}
			if symbol >= alphabet {
				note(d, .Bad_Data)
			}
			symbols[i] = symbol
		}
		if d.error != .None {
			return 0
		}
		if shape == 0 {
			return code_single(d, symbol)
		}
		if shape == 3 {
			shape += bits_read(d, 1)
		}
		for i in 0 ..< min(shape + 1, 4) {
			lengths[symbols[i]] = SIMPLE[shape][i]
		}
		return code_make(d, lengths[:alphabet])
	}

	// https://www.rfc-editor.org/rfc/rfc7932.html#section-3.5
	@(static, rodata) ORDER := [18]u8{1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	short: [18]u8
	counts: [16]u16
	space, used, only := 32, 0, 0
	for i := skips; i < len(ORDER) && space > 0; i += 1 {
		length := 0
		switch bits_read(d, 2) {
		case 0:
		case 1: length = 4
		case 2: length = 3
		case 3: length = 2 if bits_read(d, 1) == 0 else 1 if bits_read(d, 1) == 0 else 5
		}
		if length > 0 {
			short[ORDER[i]] = u8(length)
			counts[length] += 1
			space -= 32 >> uint(length)
			used, only = used + 1, int(ORDER[i])
		}
	}
	table: [32]u16
	switch {
	case used == 1:
		for &entry in table {
			entry = u16(only << 4)
		}
	case space != 0:
		note(d, .Bad_Data)
		return 0
	case:
		table_fill(table[:], 5, short[:], counts[:])
	}
	left := 32768 // of the code space, in units of a code of 15 bits. A complete code uses all of it
	previous, repeated, repeats := u8(8), 0, 0
	for at := 0; at < alphabet && left > 0; {
		if d.bit_count < 5 {
			bits_fill(d)
		}
		entry := table[d.bits & 31]
		if d.bit_count < uint(entry & 15) {
			note(d, .Truncated)
		}
		if d.error != .None {
			return 0
		}
		bits_drop(d, uint(entry & 15))
		symbol := int(entry >> 4)
		if symbol < 16 {
			lengths[at] = u8(symbol)
			at, repeated = at + 1, 0
			if symbol > 0 {
				previous = u8(symbol)
				left -= 32768 >> uint(symbol)
			}
			continue
		}
		// A repeat symbol right after the same one does not start a new run, but extends the count of the last one.
		bits := uint(symbol - 14)
		was := repeats if repeated == symbol else 0
		repeats = (was - 2) << bits if was > 0 else 0
		repeats += 3 + bits_read(d, bits)
		repeated = symbol
		more := repeats - was
		if more > alphabet - at {
			note(d, .Bad_Data)
			return 0
		}
		if symbol == 16 {
			for &length in lengths[at:][:more] {
				length = previous
			}
			left -= more * (32768 >> uint(previous))
		}
		at += more
	}
	if left != 0 {
		note(d, .Bad_Data)
	}
	if d.error != .None {
		return 0
	}
	return code_make(d, lengths[:alphabet])
}

// https://www.rfc-editor.org/rfc/rfc7932.html#section-6
@(rodata)
@(private)
BLOCK_COUNTS := [COUNTS]Extra{
	{1, 2}, {5, 2}, {9, 2}, {13, 2}, {17, 3}, {25, 3}, {33, 3}, {41, 3}, {49, 4}, {65, 4}, {81, 4}, {97, 4}, {113, 5},
	{145, 5}, {177, 5}, {209, 5}, {241, 6}, {305, 6}, {369, 7}, {497, 8}, {753, 9}, {1265, 10}, {2289, 11}, {4337, 12}, {8433, 13}, {16625, 24},
}

// Reads the number of block types of one kind, and the codes for switching between them if there are several.
@(private)
blocks_open :: proc "contextless" (d: ^Decoder, b: ^Blocks) {
	b^ = {types = number_read(d), before = 1, left = max(int)}
	if b.types > 1 {
		b.type_code = code_read(d, b.types + 2)
		b.count_code = code_read(d, COUNTS)
		b.left = block_count(d, b)
	}
}

@(private)
block_count :: proc "contextless" (d: ^Decoder, b: ^Blocks) -> int {
	if d.error != .None {
		return 1
	}
	extra := BLOCK_COUNTS[symbol_read(d, b.count_code)]
	return int(extra.base) + bits_read(d, uint(extra.bits))
}

// Begins the next block of one kind.
@(private)
block_switch :: #force_no_inline proc "contextless" (d: ^Decoder, b: ^Blocks) {
	type := symbol_read(d, b.type_code)
	switch type {
	case 0: type = b.before
	case 1: type = (b.type + 1) % b.types
	case:   type -= 2
	}
	b.before, b.type = b.type, type
	b.left = block_count(d, b)
}

// Reads a context map, and returns the number of codes that it refers to. https://www.rfc-editor.org/rfc/rfc7932.html#section-7.3
@(private)
map_read :: proc "contextless" (d: ^Decoder, to: []u8) -> (trees: int) {
	for &tree in to {
		tree = 0
	}
	trees = number_read(d)
	if trees == 1 {
		return
	}
	runs := 0
	if bits_read(d, 1) == 1 {
		runs = 1 + bits_read(d, 4)
	}
	pool := d.pool_used
	code := code_read(d, trees + runs)
	for at := 0; at < len(to) && d.error == .None; {
		symbol := symbol_read(d, code)
		switch {
		case symbol == 0:
			at += 1
		case symbol <= runs:
			at += 1 << uint(symbol) + bits_read(d, uint(symbol))
			if at > len(to) {
				note(d, .Bad_Data)
			}
		case:
			to[at] = u8(symbol - runs)
			at += 1
		}
	}
	d.pool_used = pool
	if bits_read(d, 1) == 1 { // undo the move-to-front transform
		front: [256]u8
		for &tree, i in front {
			tree = u8(i)
		}
		for &tree in to {
			place := int(tree)
			tree = front[place]
			for ; place > 0; place -= 1 {
				front[place] = front[place - 1]
			}
			front[0] = tree
		}
	}
	return
}

// The context of a literal, from 0 to 63: computed from the last byte, `one`, and the one before it, `two`.
// https://www.rfc-editor.org/rfc/rfc7932.html#section-7.1, which also has the tables
@(private)
context_of :: #force_inline proc "contextless" (mode, one, two: u8) -> int {
	switch mode {
	case 0: return int(one & 63)
	case 1: return int(one >> 2)
	case 2: return int(TEXT_ONE[one] | TEXT_TWO[two])
	}
	return int(SIGNED[one] << 3 | SIGNED[two])
}

@(rodata)
@(private)
TEXT_ONE := [256]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	8, 12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36, 12, 44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12,
	12, 48, 52, 52, 52, 48, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 24, 12, 28, 12, 12,
	12, 56, 60, 60, 60, 56, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 24, 12, 28, 12, 0,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
}
@(rodata)
@(private)
TEXT_TWO := [256]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1,
	1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1,
	1, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 1, 1, 1, 1, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
}
@(rodata)
@(private)
SIGNED := [256]u8{
	0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
	3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
	3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
	4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
	4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
	5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
	5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 7,
}
