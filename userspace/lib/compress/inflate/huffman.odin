package inflate

import "base:intrinsics"

// Huffman codes for compression: building them from the frequency of each symbol, and writing their lengths at the start of a
// block. [spec:rfc-1951#3.2.2] and [spec:rfc-1951#3.2.7]. For decompression, see huffman_build.

@(private)
LITERALS :: 288 // symbols for bytes, lengths and the end of the block. The last two are never used. 3.2.6
@(private)
DISTANCES :: 32
@(private)
END_OF_BLOCK :: 256
@(private)
CODE_MOST :: 15 // bits
@(private)
LENGTH_CODE_MOST :: 7

@(private)
Codes :: struct($N: int) {
	lengths: [N]u8,
	codes:   [N]u16, // bit-reversed, so that the first bit is the lowest
}

// The code lengths of the fixed code for literals. 3.2.6
@(private)
fixed_length :: #force_inline proc "contextless" (symbol: int) -> u8 {
	return 8 if symbol < 144 else 9 if symbol < 256 else 7 if symbol < 280 else 8
}

/*
Builds a code of at most `most` bits per symbol from how often each symbol occurs.

Huffman's algorithm joins the two rarest nodes until one is left. With the symbols sorted, that needs no heap but two queues:
the symbols, and the joined nodes, which are created in ascending order. If the tree is deeper than `most`, the codes that are
too long are cut to `most`, and shorter ones become longer until all fit. The result can be slightly longer than the optimum.
*/
@(private)
codes_make :: proc "contextless" (c: ^Codes($N), counts: ^[N]u32, most: int) {
	c^ = {}
	order: [N]u32 // count << 9 | symbol. This fits, as a block has less than 2^15 symbols
	used := 0
	for count, symbol in counts {
		if count > 0 {
			order[used] = count << 9 | u32(symbol)
			used += 1
		}
	}
	// Always use at least two symbols: a code with fewer is only allowed for distances (3.2.7), and some decoders reject it.
	for symbol := 0; used < 2; symbol += 1 {
		if counts[symbol] == 0 {
			order[used] = 1 << 9 | u32(symbol)
			used += 1
		}
	}
	sort_up(order[:used])

	weights: [N]u32 // of the joined nodes
	parents: [2 * N]u16 // of the symbols, followed by the joined nodes
	leaf, node := 0, 0
	for made in 0 ..< used - 1 {
		for _ in 0 ..< 2 {
			if leaf < used && (node == made || order[leaf] >> 9 <= weights[node]) {
				weights[made] += order[leaf] >> 9
				parents[leaf] = u16(made)
				leaf += 1
			} else {
				weights[made] += weights[node]
				parents[used + node] = u16(made)
				node += 1
			}
		}
	}
	depths: [N]u8
	of_length: [CODE_MOST + 1]int
	for i := used - 3; i >= 0; i -= 1 { // from the root down. The root is the last node, with depth 0
		depths[i] = depths[parents[used + i]] + 1
	}
	for i in 0 ..< used {
		of_length[min(int(depths[parents[i]]) + 1, most)] += 1
	}

	taken := 0 // the share of the code space in use, in units of a code of `most` bits: at most 1 << most
	for count, length in of_length[:most + 1] {
		taken += count << uint(most - length) if length > 0 else 0
	}
	for ; taken > 1 << uint(most); taken -= 1 { // make one shorter code longer by a bit, and move a longest one beside it
		length := most - 1
		for of_length[length] == 0 {
			length -= 1
		}
		of_length[most] -= 1
		of_length[length] -= 1
		of_length[length + 1] += 2
	}
	next := 0 // the rarest symbols get the longest codes
	for length := most; length > 0; length -= 1 {
		for symbol in order[next:][:of_length[length]] {
			c.lengths[symbol & 511] = u8(length)
		}
		next += of_length[length]
	}
	codes_number(c)
}

// Assigns the canonical codes for the lengths. 3.2.2
@(private)
codes_number :: proc "contextless" (c: ^Codes($N)) {
	next: [CODE_MOST + 2]u16
	for length in c.lengths {
		if length > 0 {
			next[length + 1] += 1
		}
	}
	for length in 1 ..= CODE_MOST {
		next[length + 1] = (next[length + 1] + next[length]) << 1
	}
	for length, symbol in c.lengths {
		if length > 0 {
			c.codes[symbol] = intrinsics.reverse_bits(next[length]) >> (16 - length)
			next[length] += 1
		}
	}
}

// Shellsort, which is short, and fast enough for a few hundred items
@(private)
sort_up :: proc "contextless" (items: []u32) {
	for step in ([?]int{121, 40, 13, 4, 1}) {
		for i in step ..< len(items) {
			item, at := items[i], i
			for at >= step && items[at - step] > item {
				items[at] = items[at - step]
				at -= step
			}
			items[at] = item
		}
	}
}

// The start of a block with its own codes: the code lengths of both, run-length encoded, and those compressed with a third
// Huffman code. 3.2.7
@(private)
Lengths :: struct {
	literals, distances: int, // the number of lengths for each code, without the unused symbols at the end
	symbols:             [LITERALS + DISTANCES][2]u8, // the run-length encoding: a symbol from 0 to 18, and the value of its extra bits
	count:               int,
	codes:               Codes(19), // for these symbols
	sent:                int, // how many lengths of `codes` are written, in LENGTH_ORDER
	cost:                int, // the size of all this in bits, with the 3 bits of the block header
}

// The order in which the lengths of the third code are stored: those that are often 0 come last, and are left out
@(rodata)
@(private)
LENGTH_ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}
@(rodata)
@(private)
LENGTH_REPEAT_BITS := [19]u8{16 = 2, 17 = 3, 18 = 7}

@(private)
lengths_make :: proc "contextless" (l: ^Lengths, literals, distances: []u8) {
	l.literals, l.distances = 286, 30
	for l.literals > 257 && literals[l.literals - 1] == 0 {
		l.literals -= 1
	}
	for l.distances > 1 && distances[l.distances - 1] == 0 {
		l.distances -= 1
	}
	all: [286 + 30]u8 // one sequence, so a repeat may cross from one into the other
	copy(all[:], literals[:l.literals])
	copy(all[l.literals:], distances[:l.distances])

	counts: [19]u32
	add :: #force_inline proc "contextless" (l: ^Lengths, counts: ^[19]u32, symbol, more: int) {
		l.symbols[l.count] = {u8(symbol), u8(more)}
		l.count += 1
		counts[symbol] += 1
	}
	total := l.literals + l.distances
	for at := 0; at < total; {
		value, run := all[at], 1
		for at + run < total && all[at + run] == value {
			run += 1
		}
		at += run
		if value > 0 {
			add(l, &counts, int(value), 0)
			run -= 1
		}
		for run >= 3 {
			switch {
			case value > 0:
				n := min(run, 6)
				add(l, &counts, 16, n - 3)
				run -= n
			case run <= 10:
				add(l, &counts, 17, run - 3)
				run = 0
			case:
				n := min(run, 138)
				add(l, &counts, 18, n - 11)
				run -= n
			}
		}
		for _ in 0 ..< run {
			add(l, &counts, int(value), 0)
		}
	}
	codes_make(&l.codes, &counts, LENGTH_CODE_MOST)
	l.sent = 19
	for l.sent > 4 && l.codes.lengths[LENGTH_ORDER[l.sent - 1]] == 0 {
		l.sent -= 1
	}
	l.cost = 3 + 14 + l.sent * 3
	for count, symbol in counts {
		l.cost += int(count) * int(l.codes.lengths[symbol] + LENGTH_REPEAT_BITS[symbol])
	}
}

@(private)
lengths_put :: proc "contextless" (e: ^Encoder, l: ^Lengths) {
	bits_put(e, u32(l.literals - 257), 5)
	bits_put(e, u32(l.distances - 1), 5)
	bits_put(e, u32(l.sent - 4), 4)
	for symbol in LENGTH_ORDER[:l.sent] {
		bits_put(e, u32(l.codes.lengths[symbol]), 3)
	}
	for s in l.symbols[:l.count] {
		bits_put(e, u32(l.codes.codes[s[0]]), uint(l.codes.lengths[s[0]]))
		bits_put(e, u32(s[1]), uint(LENGTH_REPEAT_BITS[s[0]]))
	}
}
