package flac

import "base:intrinsics"

// The file, from which bits are taken from the highest down, with the sum of what a frame has had so far.

INPUT_BYTES :: 128 * 1024 // our choice: two chunks of a file

// Fills `into` with what is in the file from `offset` on, and returns how much that was: less than there is
// room for if it likes, and nothing only at the end or if the file cannot be read.
Read :: #type proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int

@(private)
Input :: struct {
	read:     Read,
	user_ptr: rawptr,
	base:     u64, // where `bytes` begins in the file
	count:    int, // of them
	at:       int, // the next one that is not in `word`
	word:     u64, // the next bits, at its top. Below those that count, it may have some that follow them
	bits:     uint, // of `word` that count
	summed:   int, // `crc` has the bytes of the frame up to here
	crc:      u16,
	over:     bool, // something was taken that is not there
	end:      u64, // nothing is read behind this, so that a damaged frame does not take forever
	bytes:    [INPUT_BYTES]u8,
}

// CRC-8 with x^8 + x^2 + x + 1, and CRC-16 with x^16 + x^15 + x^2 + 1. [spec:rfc-9639#9.1.8] and [spec:rfc-9639#9.3]
@(private)
g_crc_8: [256]u8
@(private)
g_crc_16: [8][256]u16 // of a byte, and of one with so many zeroes behind it

@(private)
crc_begin :: proc "contextless" () {
	for i in 0 ..< 256 {
		a, b := u8(i), u16(i) << 8
		for _ in 0 ..< 8 {
			a = a << 1 ~ (0x07 if a & 0x80 != 0 else 0)
			b = b << 1 ~ (0x8005 if b & 0x8000 != 0 else 0)
		}
		g_crc_8[i], g_crc_16[0][i] = a, b
	}
	for zeroes in 1 ..< 8 {
		for i in 0 ..< 256 {
			before := g_crc_16[zeroes - 1][i]
			g_crc_16[zeroes][i] = before << 8 ~ g_crc_16[0][before >> 8]
		}
	}
}

@(private)
crc_add :: proc "contextless" (f: ^Input, end: int) {
	crc := f.crc
	for ; end - f.summed >= 8; f.summed += 8 { // the sum of all is that of each, with the others as zeroes behind it
		x := u64(intrinsics.unaligned_load((^u64be)(&f.bytes[f.summed]))) ~ u64(crc) << 48
		crc = 0
		#unroll for i in 0 ..< 8 {
			crc ~= g_crc_16[i][u8(x >> uint(i * 8))]
		}
	}
	for f.summed < end {
		crc = crc << 8 ~ g_crc_16[0][u8(crc >> 8) ~ f.bytes[f.summed]]
		f.summed += 1
	}
	f.crc = crc
}

// Where the next byte is in the file. Only between bytes.
@(private)
input_place :: proc "contextless" (f: ^Input) -> u64 {
	return f.base + u64(f.at) - u64(f.bits / 8)
}

@(private)
input_seek :: proc "contextless" (f: ^Input, place: u64) {
	f.word, f.bits, f.over, f.end = 0, 0, false, max(u64)
	if place >= f.base && place <= f.base + u64(f.count) {
		f.at = int(place - f.base)
	} else {
		f.base, f.count, f.at = place, 0, 0
	}
	f.summed, f.crc = f.at, 0
}

// Drops what is before `from`, and reads on behind the rest. False if there is no more.
@(private)
input_more :: proc "contextless" (f: ^Input, from: int) -> bool {
	copy(f.bytes[:], f.bytes[from:f.count])
	f.base += u64(from)
	f.count -= from
	f.at -= from
	f.summed -= from
	count := clamp(f.read(f.user_ptr, f.base + u64(f.count), f.bytes[f.count:]), 0, len(f.bytes) - f.count)
	f.count += count
	return count > 0
}

// The next bytes as they lie there, or fewer at the end of the file. Only right after input_seek.
@(private)
input_look :: proc "contextless" (f: ^Input, count: int) -> []u8 {
	for f.count - f.at < count && input_more(f, f.at) {}
	return f.bytes[f.at:min(f.at + count, f.count)]
}

// Makes `word` as full as it can be: 57 bits or more, unless the file ends.
@(private)
bits_fill :: proc "contextless" (f: ^Input) {
	for f.bits <= 56 {
		if f.count - f.at >= 8 {
			next := u64(intrinsics.unaligned_load((^u64be)(&f.bytes[f.at])))
			f.word |= next >> f.bits
			whole := (64 - f.bits) / 8
			f.at += int(whole)
			f.bits += whole * 8
			return
		}
		if f.at == f.count {
			from := max(f.count - 8, 0) // those in `word` are not summed yet
			crc_add(f, from)
			if f.base + u64(f.at) >= f.end || !input_more(f, from) {
				return
			}
			continue
		}
		f.word |= u64(f.bytes[f.at]) << (56 - f.bits)
		f.at += 1
		f.bits += 8
	}
}

// Takes up to 57 bits. Past the end of the file they are all 0, and `over` says so.
@(private)
bits_take :: #force_inline proc "contextless" (f: ^Input, count: uint) -> u64 {
	if f.bits < count {
		bits_fill(f)
		if f.bits < count {
			f.word, f.bits, f.over = 0, 0, true
			return 0
		}
	}
	value := f.word >> (64 - count)
	f.word <<= count
	f.bits -= count
	return value
}

// The same for a number with a sign, in two's complement.
@(private)
bits_signed :: #force_inline proc "contextless" (f: ^Input, count: uint) -> i64 {
	return i64(bits_take(f, count) << (64 - count)) >> (64 - count) if count > 0 else 0
}

// Counts the zeroes in front of the next one, and takes all of them. Not ok if there are more than `most`.
@(private)
unary_take :: #force_inline proc "contextless" (f: ^Input, most: u64) -> (count: u64, ok: bool) {
	for {
		zeroes := uint(intrinsics.count_leading_zeros(f.word))
		if zeroes < f.bits {
			f.word <<= zeroes + 1
			f.bits -= zeroes + 1
			count += u64(zeroes)
			return count, count <= most
		}
		count += u64(f.bits)
		f.word, f.bits = 0, 0
		if count > most {
			return
		}
		bits_fill(f)
		if f.bits == 0 {
			f.over = true
			return
		}
	}
}
