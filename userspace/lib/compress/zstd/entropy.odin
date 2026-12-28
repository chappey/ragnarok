package zstd

import "base:intrinsics"

// Bits that are read from the end to the front, and the two codes that are made of them: Huffman for literals, and FSE for
// all else. https://www.rfc-editor.org/rfc/rfc8878.html#section-4

@(private)
PAD :: 8 // bytes behind what is read, so that 8 can always be loaded

@(private)
HUFFMAN_BITS_MOST :: 11 // https://www.rfc-editor.org/rfc/rfc8878.html#section-4.2.1

@(private)
Huffman_Cell :: struct {
	symbol, bits: u8,
}

@(private)
Code_Cell :: struct {
	base:         u16,
	symbol, bits: u8,
}

@(private)
Code :: struct {
	bits:  uint, // of a state
	cells: [512]Code_Cell,
}

@(private)
Bits :: struct {
	data: [^]u8, // has PAD bytes more than are read
	left: int, // bits. Less than 0 once more were read than there are; those are 0
}

// The highest 1 of the last byte only marks where the bits end.
@(private)
bits_begin :: proc "contextless" (s: ^Bits, data: []u8, from, end: int) -> bool {
	if end <= from || end + PAD > len(data) || data[end - 1] == 0 {
		return false
	}
	s.data = raw_data(data[from:])
	s.left = 8 * (end - from) - int(intrinsics.count_leading_zeros(data[end - 1])) - 1
	return true
}

// The next bits, which are not taken yet. At most 32
@(private)
bits_look :: #force_inline proc "contextless" (s: ^Bits, count: uint) -> u64 {
	at := s.left - int(count)
	if at < 0 {
		have := uint(max(s.left, 0))
		if have == 0 {
			return 0
		}
		return (u64(intrinsics.unaligned_load((^u64le)(s.data))) & (1 << have - 1)) << (count - have)
	}
	return u64(intrinsics.unaligned_load((^u64le)(s.data[at >> 3:]))) >> uint(at & 7) & (1 << count - 1)
}

@(private)
bits_read :: #force_inline proc "contextless" (s: ^Bits, count: uint) -> u64 {
	value := bits_look(s, count)
	s.left -= int(count)
	return value
}

// Reads a code for up to `symbols` symbols, and returns how many bytes that took: 0 if it is wrong.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-4.1.1
@(private)
code_read :: proc "contextless" (code: ^Code, data: []u8, symbols: int, bits_most: uint) -> (used: int) {
	shares: [256]i16
	at := uint(0) // bits
	next :: proc "contextless" (data: []u8, at, count: uint) -> int {
		value := u32(0)
		for i in 0 ..< uint(3) {
			if int(at / 8 + i) < len(data) {
				value |= u32(data[at / 8 + i]) << (8 * i)
			}
		}
		return int(value >> (at % 8) & (1 << count - 1))
	}
	bits := uint(next(data, 0, 4)) + 5
	at = 4
	if bits > bits_most {
		return 0
	}
	left := 1 << bits
	count := 0
	for left > 0 {
		if count >= symbols {
			return 0
		}
		// From 0 to left + 1. The small ones take a bit less, as many as there are too many in that many bits.
		wide := uint(64 - intrinsics.count_leading_zeros(u64(left + 1)))
		small := 1 << wide - 1 - (left + 1)
		value := next(data, at, wide)
		if low := value & (1 << (wide - 1) - 1); low < small {
			value = low
			at += wide - 1
		} else {
			if value >= 1 << (wide - 1) {
				value -= small
			}
			at += wide
		}
		share := value - 1
		left -= abs(share)
		shares[count] = i16(share)
		count += 1
		for share == 0 {
			more := next(data, at, 2)
			at += 2
			count += more // those are 0 already
			if more < 3 {
				break
			}
			if count > symbols {
				return 0
			}
		}
	}
	used = int(at + 7) / 8
	if left < 0 || count > symbols || used > len(data) {
		return 0
	}
	code_make(code, shares[:count], bits)
	return used
}

// Makes the table from the shares, which are 1 << bits in all. -1 is for the least that there can be.
@(private)
code_make :: proc "contextless" (code: ^Code, shares: []i16, bits: uint) {
	size := 1 << bits
	code.bits = bits
	next: [256]u16
	end := size
	for share, symbol in shares {
		if share == -1 {
			end -= 1
			code.cells[end].symbol = u8(symbol)
			next[symbol] = 1
		}
	}
	at := 0
	for share, symbol in shares {
		if share <= 0 {
			continue
		}
		next[symbol] = u16(share)
		for _ in 0 ..< share {
			code.cells[at].symbol = u8(symbol)
			for {
				at = (at + size >> 1 + size >> 3 + 3) & (size - 1)
				if at < end {
					break
				}
			}
		}
	}
	for &cell in code.cells[:size] {
		n := next[cell.symbol]
		next[cell.symbol] += 1
		cell.bits = u8(bits) - (15 - u8(intrinsics.count_leading_zeros(n)))
		cell.base = u16(int(n) << cell.bits - size)
	}
}

// Reads the code of the literals, and returns how many bytes that took: 0 if it is wrong.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-4.2.1. `data` lies in the block, so there is PAD behind it.
@(private)
huffman_read :: proc "contextless" (d: ^Decoder, data: []u8) -> (used: int) {
	weights: [256]u8
	count := 0
	if len(data) == 0 {
		return 0
	}
	first := int(data[0])
	if first >= 128 {
		count = first - 127
		used = 1 + (count + 1) / 2
		if used > len(data) {
			return 0
		}
		for i in 0 ..< count {
			both := data[1 + i / 2]
			weights[i] = both >> 4 if i % 2 == 0 else both & 15
		}
	} else {
		used = 1 + first
		if used > len(data) {
			return 0
		}
		code: Code = ---
		at := code_read(&code, data[1:used], HUFFMAN_BITS_MOST + 1, 6)
		s: Bits
		if at == 0 || !bits_begin(&s, raw_data(data)[:len(data) + PAD], 1 + at, used) {
			return 0
		}
		states := [2]u32{u32(bits_read(&s, code.bits)), u32(bits_read(&s, code.bits))}
		if s.left < 0 {
			return 0
		}
		// The two take turns, until one wants more than there is. Then the other has the last.
		for turn := 0;; turn ~= 1 {
			if count == 254 {
				return 0
			}
			cell := code.cells[states[turn]]
			weights[count] = cell.symbol
			count += 1
			states[turn] = u32(cell.base) + u32(bits_read(&s, uint(cell.bits)))
			if s.left < 0 {
				weights[count] = code.cells[states[turn ~ 1]].symbol
				count += 1
				break
			}
		}
	}
	// The last one is not told, as it is what lacks to a power of two.
	sum := 0
	for w in weights[:count] {
		if w > HUFFMAN_BITS_MOST {
			return 0
		}
		if w > 0 {
			sum += 1 << (w - 1)
		}
	}
	if sum == 0 {
		return 0
	}
	bits := uint(64 - intrinsics.count_leading_zeros(u64(sum)))
	lacks := 1 << bits - sum
	if bits > HUFFMAN_BITS_MOST || lacks & (lacks - 1) != 0 {
		return 0
	}
	weights[count] = u8(intrinsics.count_trailing_zeros(lacks)) + 1
	count += 1

	// Those with the lowest weight come first, and take one cell each.
	at := 0
	for w in 1 ..= bits {
		for weight, symbol in weights[:count] {
			if uint(weight) == w {
				for &cell in d.huffman[at:][:1 << (w - 1)] {
					cell = {u8(symbol), u8(bits + 1 - w)}
				}
				at += 1 << (w - 1)
			}
		}
	}
	d.huffman_bits, d.has_huffman = bits, true
	return used
}

// Unpacks one stream, which has to give exactly that. https://www.rfc-editor.org/rfc/rfc8878.html#section-4.2.2
@(private)
huffman_unpack :: proc "contextless" (d: ^Decoder, from, end: int, into: []u8) -> bool {
	s: Bits
	if !bits_begin(&s, d.block[:], from, end) {
		return false
	}
	bits := d.huffman_bits
	i := 0
	// Four at a time, as they have at most 44 bits
	for ; i + 4 <= len(into) && s.left >= 64; i += 4 {
		at := s.left - 56
		have := u64(intrinsics.unaligned_load((^u64le)(s.data[at >> 3:]))) << (8 - uint(at & 7))
		used := uint(0)
		#unroll for k in 0 ..< 4 {
			cell := d.huffman[have >> (64 - bits)]
			into[i + k] = cell.symbol
			have <<= cell.bits
			used += uint(cell.bits)
		}
		s.left -= int(used)
	}
	for ; i < len(into); i += 1 {
		cell := d.huffman[bits_look(&s, bits)]
		into[i] = cell.symbol
		s.left -= int(cell.bits)
	}
	return s.left == 0
}
