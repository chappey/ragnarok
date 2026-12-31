package flac

import "base:intrinsics"

// One frame: its header, a subframe for each channel, and its sum. [spec:rfc-9639#9]

@(private)
HEADER_BYTES_MOST :: 16 // with seven for the number and four for uncommon sizes and rates. [spec:rfc-9639#9.1]

@(private)
Pairing :: enum { // how two channels are stored. [spec:rfc-9639#4.2]
	None,
	Left_Side,
	Side_Right,
	Mid_Side,
}

@(private)
Header :: struct {
	size:    int, // samples of each channel
	pairing: Pairing,
	sample:  u64, // the number of the first one
	bytes:   int, // of the header
}

// Reads the header that begins there, if there is one. It has to be what the start of the file promised, as
// nothing here can change its rate or depth on the way, and that also tells most false ones. [spec:rfc-9639#9.1]
@(private)
header_read :: proc "contextless" (d: ^Decoder, bytes: []u8) -> (h: Header, ok: bool) {
	b: [HEADER_BYTES_MOST]u8
	there := copy(b[:], bytes)
	if b[0] != 0xFF || b[1] & 0xFE != 0xF8 || b[3] & 1 != 0 {
		return
	}

	// The number is written as UTF-8 writes a character, but goes up to 36 bits.
	ones := int(intrinsics.count_leading_zeros(~b[4]))
	if ones == 1 || ones == 8 {
		return
	}
	at := 5
	number := u64(b[4]) & (0x7F >> uint(ones))
	for ; at < 4 + ones; at += 1 {
		if b[at] & 0xC0 != 0x80 {
			return
		}
		number = number << 6 | u64(b[at] & 0x3F)
	}

	switch v := uint(b[2] >> 4); v {
	case 0:      return
	case 1:      h.size = 192
	case 2 ..= 5: h.size = 144 << v
	case 6:
		h.size = int(b[at]) + 1
		at += 1
	case 7:
		h.size = int(b[at]) << 8 + int(b[at + 1]) + 1
		at += 2
	case:        h.size = 1 << v
	}
	@(static, rodata) rates := [12]int{0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000}
	rate := 0
	switch v := b[2] & 15; v {
	case 0 ..= 11: rate = rates[v]
	case 12:
		rate = int(b[at]) * 1000
		at += 1
	case 13, 14:
		rate = (int(b[at]) << 8 + int(b[at + 1])) * (1 if v == 13 else 10)
		at += 2
	case: return
	}
	channels := int(b[3] >> 4) + 1
	if channels > CHANNELS_MOST {
		if channels > 11 {
			return
		}
		h.pairing = Pairing(channels - CHANNELS_MOST)
		channels = 2
	}
	@(static, rodata) depths := [8]int{0, 8, 12, -1, 16, 20, 24, 32}
	depth := depths[b[3] >> 1 & 7]

	if at >= there || (rate != 0 && rate != d.rate) || (depth != 0 && depth != d.depth) || channels != d.channels || h.size > d.block_most {
		return
	}
	crc := u8(0)
	for byte in b[:at] {
		crc = g_crc_8[crc ~ byte]
	}
	h.sample = number if b[1] & 1 != 0 else number * u64(d.block_most)
	h.bytes = at + 1
	return h, crc == b[at]
}

// Finds the first header from `from` on that begins before `end`.
@(private)
header_find :: proc "contextless" (d: ^Decoder, from, end: u64) -> (h: Header, place: u64, ok: bool) {
	f := &d.input
	for place = from; place < end; {
		input_seek(f, place)
		bytes := input_look(f, 4096)
		if len(bytes) == 0 {
			break
		}
		// The last ones are looked at again with what follows them, unless nothing does.
		sure := len(bytes) - HEADER_BYTES_MOST + 1 if len(bytes) == 4096 else len(bytes)
		for i in 0 ..< min(sure, int(min(end - place, 4096))) {
			if bytes[i] == 0xFF {
				if h, ok = header_read(d, bytes[i:min(i + HEADER_BYTES_MOST, len(bytes))]); ok {
					return h, place + u64(i), true
				}
			}
		}
		place += u64(sure)
	}
	return
}

// Decodes the frame whose header was read at `place`, and goes on behind it. False if any of it is wrong.
@(private)
frame_read :: proc "contextless" (d: ^Decoder, h: Header, place: u64) -> bool {
	f := &d.input
	input_seek(f, place)
	f.end = place + FRAME_BYTES
	for _ in 0 ..< h.bytes {
		bits_take(f, 8)
	}
	for channel in 0 ..< d.channels {
		side := (h.pairing == .Left_Side || h.pairing == .Mid_Side) && channel == 1 || h.pairing == .Side_Right && channel == 0
		subframe_read(f, channel_samples(d, channel)[:h.size], uint(d.depth) + (1 if side else 0)) or_return
	}
	bits_take(f, f.bits % 8) // up to the next byte
	crc_add(f, f.at - int(f.bits / 8))
	crc := f.crc
	if u16(bits_take(f, 16)) != crc || f.over {
		return false
	}

	if h.pairing == .None {
		return true
	}
	a, b := channel_samples(d, 0)[:h.size], channel_samples(d, 1)[:h.size]
	wrong := false
	for &x, i in a {
		y := &b[i]
		#partial switch h.pairing {
		case .Left_Side:  y^ = x - y^
		case .Side_Right: x += y^
		case .Mid_Side:
			middle := x << 1 | y^ & 1
			x, y^ = (middle + y^) >> 1, (middle - y^) >> 1
		}
		wrong |= !fits(x, uint(d.depth)) || !fits(y^, uint(d.depth))
	}
	return !wrong
}

@(private)
fits :: #force_inline proc "contextless" (sample: i64, depth: uint) -> bool {
	return u64(sample + 1 << (depth - 1)) >> depth == 0
}

// [spec:rfc-9639#9.2]
@(private)
subframe_read :: proc "contextless" (f: ^Input, samples: []i64, depth: uint) -> bool {
	depth := depth
	if bits_take(f, 1) != 0 {
		return false
	}
	type := int(bits_take(f, 6))
	wasted := uint(0)
	if bits_take(f, 1) != 0 {
		zeroes := unary_take(f, 32) or_return
		wasted = uint(zeroes) + 1
		if wasted >= depth {
			return false
		}
		depth -= wasted
	}

	switch type {
	case 0:
		value := bits_signed(f, depth)
		for &sample in samples {
			sample = value
		}
	case 1:
		for &sample in samples {
			sample = bits_signed(f, depth)
		}
	case 8 ..= 12:  predicted_read(f, samples, depth, type - 8, linear = false) or_return
	case 32 ..= 63: predicted_read(f, samples, depth, type - 31, linear = true) or_return
	case:           return false
	}
	if wasted > 0 {
		for &sample in samples {
			sample <<= wasted
		}
	}
	return !f.over
}

// The first samples as they are, and for the others how far each is from what those before it promise. The
// sums have 33 bits, 15 and 5 at most, so they fit. What is out of range only wraps, and counts as wrong.
// [spec:rfc-9639#9.2.5], [spec:rfc-9639#9.2.6] and [spec:rfc-9639#A.3]
@(private)
predicted_read :: proc "contextless" (f: ^Input, samples: []i64, depth: uint, order: int, linear: bool) -> bool {
	if order > len(samples) {
		return false
	}
	for &sample in samples[:order] {
		sample = bits_signed(f, depth)
	}
	factors: [32]i64 // the first is for the sample just before
	shift := uint(0)
	if linear {
		precision := uint(bits_take(f, 4)) + 1
		places := bits_signed(f, 5)
		if precision == 16 || places < 0 {
			return false
		}
		shift = uint(places)
		for &factor in factors[:order] {
			factor = bits_signed(f, precision)
		}
	} else {
		@(static, rodata) fixed := [5][4]i64{{}, {1, 0, 0, 0}, {2, -1, 0, 0}, {3, -3, 1, 0}, {4, -6, 4, -1}}
		copy(factors[:], fixed[order][:])
	}
	residual_read(f, samples, order) or_return
	if !linear && order == 0 {
		return samples_sum(0, samples, &factors, order, shift, depth)
	}
	switch order { // with a number that is known, there is no loop for the sum. Few encoders go above 12
	case 1:  return samples_sum(1, samples, &factors, order, shift, depth)
	case 2:  return samples_sum(2, samples, &factors, order, shift, depth)
	case 3:  return samples_sum(3, samples, &factors, order, shift, depth)
	case 4:  return samples_sum(4, samples, &factors, order, shift, depth)
	case 5:  return samples_sum(5, samples, &factors, order, shift, depth)
	case 6:  return samples_sum(6, samples, &factors, order, shift, depth)
	case 7:  return samples_sum(7, samples, &factors, order, shift, depth)
	case 8:  return samples_sum(8, samples, &factors, order, shift, depth)
	case 9:  return samples_sum(9, samples, &factors, order, shift, depth)
	case 10: return samples_sum(10, samples, &factors, order, shift, depth)
	case 11: return samples_sum(11, samples, &factors, order, shift, depth)
	case 12: return samples_sum(12, samples, &factors, order, shift, depth)
	}
	return samples_sum(-1, samples, &factors, order, shift, depth)
}

// Adds to each sample what those before it promise. ORDER is `order`, or -1. False if any is out of range.
@(private)
samples_sum :: proc "contextless" ($ORDER: int, samples: []i64, factors: ^[32]i64, order: int, shift, depth: uint) -> bool {
	all := raw_data(samples)
	beyond := u64(0)
	for i in order ..< len(samples) {
		sum := i64(0)
		when ORDER > 0 {
			#unroll for j in 0 ..< ORDER {
				sum += all[i - 1 - j] * factors[j]
			}
		} else when ORDER < 0 {
			for factor, j in factors[:order] {
				sum += all[i - 1 - j] * factor
			}
		}
		sample := all[i] + sum >> shift
		all[i] = sample
		beyond |= u64(sample + 1 << (depth - 1)) // as in `fits`
	}
	return beyond >> depth == 0
}

// [spec:rfc-9639#9.2.7]
@(private)
residual_read :: proc "contextless" (f: ^Input, samples: []i64, order: int) -> bool {
	method, parts := bits_take(f, 2), uint(bits_take(f, 4))
	size := len(samples) >> parts
	if method > 1 || size << parts != len(samples) || size < order {
		return false
	}
	width := uint(4 + method)
	at := order
	for part in 1 ..= 1 << parts {
		end := part * size
		parameter := uint(bits_take(f, width))
		if parameter == 1 << width - 1 { // each has the same number of bits
			bits := uint(bits_take(f, 5))
			for &sample in samples[at:end] {
				sample = bits_signed(f, bits)
			}
		} else {
			most := u64(max(u32)) >> parameter // so that the whole fits 32 bits. [spec:rfc-9639#9.2.7.3]
			word, bits := f.word, f.bits // in registers, as this is what most of a file has
			for &sample in samples[at:end] {
				if f.count - f.at >= 8 { // as in bits_fill
					word |= u64(intrinsics.unaligned_load((^u64be)(&f.bytes[f.at]))) >> bits
					whole := (64 - bits) / 8
					f.at += int(whole)
					bits += whole * 8
				}
				folded: u64
				if high := uint(intrinsics.count_leading_zeros(word)); high + 1 + parameter <= bits && u64(high) <= most {
					word <<= high + 1
					folded = u64(high) << parameter | word >> 1 >> (63 - parameter)
					word <<= parameter
					bits -= high + 1 + parameter
				} else {
					f.word, f.bits = word, bits
					above := unary_take(f, most) or_return
					folded = above << parameter | bits_take(f, parameter)
					word, bits = f.word, f.bits
				}
				sample = i64(folded >> 1) ~ -i64(folded & 1)
			}
			f.word, f.bits = word, bits
		}
		if f.over {
			return false
		}
		at = end
	}
	return true
}
