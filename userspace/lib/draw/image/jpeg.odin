#+vet !unused-procedures
package image

import "base:intrinsics"

/*
JPEG pictures: baseline and progressive, 8 bits, gray, YCbCr, RGB, CMYK or YCCK. Section numbers are those of ITU-T T.81;
the colors are those of JFIF 1.02, and which ones a file has is told as in ITU-T T.872. Every table and length in the file may
be a lie. The rows in front of a damaged place are kept. The frames of an MJPEG video are such pictures too, but may leave out
the Huffman tables, and then the typical ones of K.3 are meant. This file reads a picture that has all in one scan; jpeg_scans.odin has
those with several.
*/
// [spec:jpeg-t81] [spec:jfif-1.02]

@(private)
MCU_SIDE_MOST :: 32 // samples: four blocks. Table B.2
@(private)
FAST_BITS :: 9 // our choice: codes up to this length take one look

@(private)
Huffman :: struct {
	there:  bool,
	fast:   [1 << FAST_BITS]u16, // by the next bits: length << 8 | value, or 0 for a longer code
	ends:   [17]u32, // of each length, the first code that is too large, with 16 bits
	first:  [17]i32, // of each length, what to add to a code to get its place in `values`
	values: [256]u8,
	from:   rawptr, // the bytes that it was made of
}

@(private)
Component :: struct {
	id:           u8,
	across, down: int, // blocks in an MCU
	shift_x:      uint, // how much fewer samples it has than the first component, as a power of two
	shift_y:      uint,
	quantizer:    int, // which one
	dc, ac:       ^Huffman,
	prediction:   i32,
}

@(private)
Frame :: struct {
	width, height:         int,
	count:                 int, // of components: 1, 3 or 4
	components:            [4]Component,
	mcu_width, mcu_height: int,
	is_progressive:        bool,
	is_rgb:                bool, // the first three are red, green and blue, or the inks, as they are
}

// What reading one picture takes. Some 800 KiB, nearly all of it for the coefficients of a picture with several
// scans, whose pages are only touched then: a global, or memory of its own, and never on the stack.
Jpeg_Decoder :: struct {
	frame:        Frame,
	quantizers:   [4][64]i32, // in zigzag order
	quantized:    bit_set[0 ..< 4], // those that are there
	dc, ac:       [4]Huffman,
	is_jfif:      bool, // there is a marker of JFIF, whose colors are always YCbCr
	has_adobe:    bool, // and one of Adobe, which says if they are
	adobe_rgb:    bool,
	keeps_inks:   bool, // the caller wants the four of CMYK, and not what they look like
	restart:      int, // MCUs between two restart markers, or 0
	coefficients: [64]i32,
	samples:      [4][MCU_SIDE_MOST * MCU_SIDE_MOST]u8, // of one MCU
	// The bits of the scan
	data:         []u8,
	at:           int, // the next byte that is not in `word`
	word:         u64, // the next bits, at its top
	bits:         int, // of `word` that count
	padded:       int, // of those, the last ones that are not in the file
	done:         int, // MCUs
	// Only for several scans
	has_scans:    bool,
	scans:        Jpeg_Scans,
}

@(rodata)
@(private)
ZIGZAG := [64]u8{ // Figure A.6
	 0,  1,  8, 16,  9,  2,  3, 10, 17, 24, 32, 25, 18, 11,  4,  5,
	12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13,  6,  7, 14, 21, 28,
	35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
	58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
}

// The typical tables, for luminance and for chrominance, as a DHT segment has them: how many codes there are
// of each length, and their values. K.3.3
@(rodata)
@(private)
TYPICAL_DC := [2]string{
	"\x00\x01\x05\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00" + "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0A\x0B",
	"\x00\x03\x01\x01\x01\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00" + "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0A\x0B",
}
@(rodata)
@(private)
TYPICAL_AC := [2]string{
	"\x00\x02\x01\x03\x03\x02\x04\x03\x05\x05\x04\x04\x00\x00\x01\x7D" +
	"\x01\x02\x03\x00\x04\x11\x05\x12\x21\x31\x41\x06\x13\x51\x61\x07" +
	"\x22\x71\x14\x32\x81\x91\xA1\x08\x23\x42\xB1\xC1\x15\x52\xD1\xF0" +
	"\x24\x33\x62\x72\x82\x09\x0A\x16\x17\x18\x19\x1A\x25\x26\x27\x28" +
	"\x29\x2A\x34\x35\x36\x37\x38\x39\x3A\x43\x44\x45\x46\x47\x48\x49" +
	"\x4A\x53\x54\x55\x56\x57\x58\x59\x5A\x63\x64\x65\x66\x67\x68\x69" +
	"\x6A\x73\x74\x75\x76\x77\x78\x79\x7A\x83\x84\x85\x86\x87\x88\x89" +
	"\x8A\x92\x93\x94\x95\x96\x97\x98\x99\x9A\xA2\xA3\xA4\xA5\xA6\xA7" +
	"\xA8\xA9\xAA\xB2\xB3\xB4\xB5\xB6\xB7\xB8\xB9\xBA\xC2\xC3\xC4\xC5" +
	"\xC6\xC7\xC8\xC9\xCA\xD2\xD3\xD4\xD5\xD6\xD7\xD8\xD9\xDA\xE1\xE2" +
	"\xE3\xE4\xE5\xE6\xE7\xE8\xE9\xEA\xF1\xF2\xF3\xF4\xF5\xF6\xF7\xF8" +
	"\xF9\xFA",
	"\x00\x02\x01\x02\x04\x04\x03\x04\x07\x05\x04\x04\x00\x01\x02\x77" +
	"\x00\x01\x02\x03\x11\x04\x05\x21\x31\x06\x12\x41\x51\x07\x61\x71" +
	"\x13\x22\x32\x81\x08\x14\x42\x91\xA1\xB1\xC1\x09\x23\x33\x52\xF0" +
	"\x15\x62\x72\xD1\x0A\x16\x24\x34\xE1\x25\xF1\x17\x18\x19\x1A\x26" +
	"\x27\x28\x29\x2A\x35\x36\x37\x38\x39\x3A\x43\x44\x45\x46\x47\x48" +
	"\x49\x4A\x53\x54\x55\x56\x57\x58\x59\x5A\x63\x64\x65\x66\x67\x68" +
	"\x69\x6A\x73\x74\x75\x76\x77\x78\x79\x7A\x82\x83\x84\x85\x86\x87" +
	"\x88\x89\x8A\x92\x93\x94\x95\x96\x97\x98\x99\x9A\xA2\xA3\xA4\xA5" +
	"\xA6\xA7\xA8\xA9\xAA\xB2\xB3\xB4\xB5\xB6\xB7\xB8\xB9\xBA\xC2\xC3" +
	"\xC4\xC5\xC6\xC7\xC8\xC9\xCA\xD2\xD3\xD4\xD5\xD6\xD7\xD8\xD9\xDA" +
	"\xE2\xE3\xE4\xE5\xE6\xE7\xE8\xE9\xEA\xF2\xF3\xF4\xF5\xF6\xF7\xF8" +
	"\xF9\xFA",
}

is_jpeg :: proc "contextless" (data: []u8) -> bool {
	return len(data) >= 2 && data[0] == 0xFF && data[1] == 0xD8
}

// The next marker and what belongs to it, from `at` on, which moves behind it. B.1.1.2 and B.1.1.4
@(private)
segment_next :: proc "contextless" (data: []u8, at: ^int) -> (marker: u8, body: []u8, error: Error) {
	for at^ < len(data) && data[at^] != 0xFF { // nothing should be there, but some cameras leave a few bytes
		at^ += 1
	}
	for at^ < len(data) && data[at^] == 0xFF {
		at^ += 1
	}
	if at^ >= len(data) {
		return 0, nil, .Truncated
	}
	marker = data[at^]
	at^ += 1
	switch marker {
	case 0x01, 0xD0 ..= 0xD9: return // these stand alone. Table B.1
	}
	if len(data) - at^ < 2 {
		return 0, nil, .Truncated
	}
	length := int(data[at^]) << 8 | int(data[at^ + 1])
	if length < 2 {
		return 0, nil, .Bad_Chunk
	}
	if length > len(data) - at^ {
		return 0, nil, .Truncated
	}
	body = data[at^ + 2:at^ + length]
	at^ += length
	return
}

// B.2.2. The first component has to have all samples, Cb and Cr the same share of them, and black any.
@(private)
frame_header_read :: proc "contextless" (marker: u8, body: []u8) -> (f: Frame, error: Error) {
	// Table B.1. An extended sequential one, 0xC1, with 8 bits differs from baseline only by its tables, which all may have
	if marker > 0xC2 || len(body) > 0 && body[0] == 12 {
		return {}, .Not_Baseline
	}
	f.is_progressive = marker == 0xC2
	if len(body) < 6 || len(body) != 6 + 3 * int(body[5]) || body[0] != 8 {
		return {}, .Bad_Header
	}
	f.height, f.width = int(body[1]) << 8 | int(body[2]), int(body[3]) << 8 | int(body[4])
	f.count = int(body[5])
	if f.width == 0 || f.height == 0 { // a height that only comes behind the scan (B.2.5) is not supported
		return {}, .Bad_Header
	}
	if f.width > SIDE_MOST || f.height > SIDE_MOST || f.width * f.height > PIXELS_MOST {
		return {}, .Too_Large
	}
	if f.count != 1 && f.count != 3 && f.count != 4 {
		return {}, .Unknown_Colors
	}
	for &c, i in f.components[:f.count] {
		spec := body[6 + i * 3:][:3]
		c.id, c.across, c.down, c.quantizer = spec[0], int(spec[1] >> 4), int(spec[1] & 15), int(spec[2])
		if c.across < 1 || c.across > 4 || c.down < 1 || c.down > 4 || c.quantizer > 3 {
			return {}, .Bad_Header
		}
	}
	y, cb, cr := &f.components[0], &f.components[1], &f.components[2]
	if f.count == 1 {
		y.across, y.down = 1, 1 // whatever it says. A.2.2
	} else {
		if cb.across != cr.across || cb.down != cr.down {
			return {}, .Unknown_Colors
		}
		for &c in f.components[1:f.count] {
			for c.across << c.shift_x < y.across {
				c.shift_x += 1
			}
			for c.down << c.shift_y < y.down {
				c.shift_y += 1
			}
			if c.across << c.shift_x != y.across || c.down << c.shift_y != y.down {
				return {}, .Unknown_Colors
			}
		}
	}
	f.mcu_width, f.mcu_height = y.across * 8, y.down * 8
	return
}

// The size and kind of a picture, from the start of the file up to its frame header.
jpeg_header :: proc "contextless" (data: []u8) -> (picture: Picture, error: Error) {
	if !is_jpeg(data) {
		return {}, .Not_Jpeg
	}
	at := 2
	for {
		marker, body := segment_next(data, &at) or_return
		switch marker {
		case 0xC0 ..= 0xC3, 0xC5 ..= 0xC7, 0xC9 ..= 0xCB, 0xCD ..= 0xCF:
			f := frame_header_read(marker, body) or_return
			return {width = f.width, height = f.height, depth = 8, color = 0 if f.count == 1 else 2, is_jpeg = true}, .None
		case 0xD8 ..= 0xDA: return {}, .Bad_Chunk // the picture cannot begin or end yet
		}
	}
}

// B.2.4.1
@(private)
quantizers_read :: proc "contextless" (d: ^Jpeg_Decoder, body: []u8) -> Error {
	for left := body; len(left) > 0; {
		which, wide := int(left[0] & 15), int(left[0] >> 4) // 1: two bytes each, as libjpeg has them at a low quality
		if which > 3 || wide > 1 || len(left) < 1 + 64 << uint(wide) {
			return .Bad_Chunk
		}
		left = left[1:]
		for &q in d.quantizers[which] {
			q = i32(left[0]) if wide == 0 else i32(left[0]) << 8 | i32(left[1])
			left = left[1 + wide:]
		}
		d.quantized += {which}
	}
	return .None
}

// B.2.4.2
@(private)
huffmans_read :: proc "contextless" (d: ^Jpeg_Decoder, body: []u8) -> Error {
	for left := body; len(left) > 0; {
		if left[0] & 0xEF > 3 {
			return .Bad_Chunk
		}
		tables := &d.dc if left[0] < 0x10 else &d.ac
		used := huffman_make(&tables[left[0] & 3], left[1:])
		if used == 0 {
			return .Bad_Chunk
		}
		d.scans.specs[left[0] >> 4][left[0] & 3] = left[1:][:used]
		left = left[1 + used:]
	}
	return .None
}

// Makes a table from the number of codes of each length and their values, and returns how many bytes those
// took, or 0 if they are wrong. C.2 and F.2.2.3, but a table for the short codes takes the place of a search.
@(private)
huffman_make :: proc "contextless" (h: ^Huffman, spec: []u8) -> (used: int) {
	if len(spec) < 16 {
		return 0
	}
	count := 0
	for n in spec[:16] {
		count += int(n)
	}
	if count > len(h.values) || count > len(spec) - 16 {
		return 0
	}
	h.there, h.from = false, nil
	h.fast = {}
	copy(h.values[:], spec[16:16 + count])
	code, place := 0, 0
	for length in 1 ..= 16 {
		n := int(spec[length - 1])
		if code + n > 1 << uint(length) { // more codes than there can be
			return 0
		}
		h.first[length] = i32(place - code)
		if length <= FAST_BITS {
			rest := uint(FAST_BITS - length)
			for i in 0 ..< n {
				for &entry in h.fast[(code + i) << rest:][:1 << rest] {
					entry = u16(length << 8) | u16(h.values[place + i])
				}
			}
		}
		code += n
		place += n
		h.ends[length] = u32(code) << uint(16 - length)
		code <<= 1
	}
	h.there, h.from = true, raw_data(spec)
	return 16 + count
}

// B.2.3, for a scan with all components. A table that the file does not have is a typical one.
@(private)
scan_header_read :: proc "contextless" (d: ^Jpeg_Decoder, body: []u8) -> Error {
	f := &d.frame
	if len(body) != 4 + 2 * f.count {
		return .Bad_Chunk
	}
	for &c, i in f.components[:f.count] {
		id, dc, ac := body[1 + i * 2], int(body[2 + i * 2] >> 4), int(body[2 + i * 2] & 15)
		if id != c.id || dc > 3 || ac > 3 || c.quantizer not_in d.quantized {
			return .Bad_Chunk
		}
		c.dc, c.ac = &d.dc[dc], &d.ac[ac]
		if !c.dc.there && (dc > 1 || huffman_make(c.dc, transmute([]u8)TYPICAL_DC[dc]) == 0) ||
		   !c.ac.there && (ac > 1 || huffman_make(c.ac, transmute([]u8)TYPICAL_AC[ac]) == 0) {
			return .Bad_Chunk
		}
	}
	return .None
}

// Makes `word` as full as it can be. A stuffed zero is left out, and at a marker or the end of the file there
// are only zeroes, which count as `padded`. F.2.2.5
@(private)
bits_fill :: proc "contextless" (d: ^Jpeg_Decoder) {
	if len(d.data) - d.at >= 8 {
		next := u64(intrinsics.unaligned_load((^u64be)(&d.data[d.at])))
		// Without a byte of 0xFF all can be taken at once. This tests ~next for a byte of 0.
		if (~next - 0x0101_0101_0101_0101) & next & 0x8080_8080_8080_8080 == 0 {
			d.word |= next >> uint(d.bits)
			whole := (64 - d.bits) / 8
			d.at += whole
			d.bits += whole * 8
			return
		}
	}
	for d.bits <= 56 {
		if d.at < len(d.data) && (d.data[d.at] != 0xFF || d.at + 1 < len(d.data) && d.data[d.at + 1] == 0) {
			d.word |= u64(d.data[d.at]) << uint(56 - d.bits)
			d.at += 2 if d.data[d.at] == 0xFF else 1
		} else {
			d.padded += 8
		}
		d.bits += 8
	}
}

// The value of the next code. Needs 16 bits in `word`. F.2.2.3
@(private)
code_take :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, h: ^Huffman) -> (value: u8, ok: bool) {
	if entry := h.fast[d.word >> (64 - FAST_BITS)]; entry != 0 {
		d.word <<= entry >> 8
		d.bits -= int(entry >> 8)
		return u8(entry), true
	}
	next := u32(d.word >> 48)
	for length in FAST_BITS + 1 ..= 16 {
		if next < h.ends[length] {
			d.word <<= uint(length)
			d.bits -= length
			return h.values[(i32(next >> uint(16 - length)) + h.first[length]) & 255], true
		}
	}
	return
}

// The next `count` bits as a number with a sign, for a count of 1 to 15. F.2.2.1 and F.2.2.4
@(private)
number_take :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, count: uint) -> i32 {
	value := i32(d.word >> (64 - count))
	d.word <<= count
	d.bits -= int(count)
	return value if value >> (count - 1) != 0 else value - (1 << count - 1)
}

// Reads the coefficients of a block, times their quantizers (F.2.2.1, F.2.2.2, F.2.1.4), and makes its samples.
@(private)
block_read :: proc "contextless" (d: ^Jpeg_Decoder, c: ^Component, to: [^]u8) -> bool {
	quantizer := &d.quantizers[c.quantizer]
	bits_fill(d)
	size := code_take(d, c.dc) or_return
	if size > 15 {
		return false
	}
	if size > 0 {
		c.prediction += number_take(d, uint(size))
	}
	block := &d.coefficients
	block^ = {}
	block[0] = c.prediction * quantizer[0]
	flat := true
	for k := 1; k < 64; k += 1 {
		if d.bits < 32 { // the longest code and number together have 31
			bits_fill(d)
		}
		value := code_take(d, c.ac) or_return
		run, bits := int(value >> 4), uint(value & 15)
		if bits == 0 {
			if run != 15 {
				break
			}
			k += 15
			continue
		}
		k += run
		if k > 63 {
			return false
		}
		block[ZIGZAG[k]] = number_take(d, bits) * quantizer[k]
		flat = false
	}
	if d.bits < d.padded { // some of that was not in the file
		return false
	}
	if flat {
		block_fill(block[0], to)
	} else {
		cosines_undo(block, to)
	}
	return true
}

// The samples of a block that has nothing but DC
@(private)
block_fill :: #force_inline proc "contextless" (dc: i32, to: [^]u8) {
	sample := u8(clamp((dc + 4) >> 3 + 128, 0, 255))
	for y in 0 ..< 8 {
		for &out in to[y * MCU_SIDE_MOST:][:8] {
			out = sample
		}
	}
}

/*
The inverse DCT of A.3.3, first of the columns and then of the rows, eight at the same time. Of the cosines, those with
an even u are the same in both halves of a row, and those with an odd u have the other sign, so half of the sums do.
Numbers that no encoder makes can wrap, which gives a wrong sample and no more. The columns keep three bits of fraction.
*/
@(private)
cosines_undo :: proc "contextless" (block: ^[64]i32, to: [^]u8) {
	// cos(k * pi / 16) * 2^13
	C1, C2, C3, C4, C5, C6, C7 :: Lane(8035), Lane(7568), Lane(6811), Lane(5793), Lane(4551), Lane(3135), Lane(1598)

	sums_make :: #force_inline proc "contextless" (s: ^[8]Lane, $HALF: i32, $SHIFT: u32) {
		a, b := (s[0] + s[4]) * C4 + Lane(HALF), (s[0] - s[4]) * C4 + Lane(HALF)
		c, d := s[2] * C2 + s[6] * C6, s[2] * C6 - s[6] * C2
		even := [4]Lane{a + c, b + d, b - d, a - c}
		odd := [4]Lane {
			s[1] * C1 + s[3] * C3 + s[5] * C5 + s[7] * C7,
			s[1] * C3 - s[3] * C7 - s[5] * C1 - s[7] * C5,
			s[1] * C5 - s[3] * C1 + s[5] * C7 + s[7] * C3,
			s[1] * C7 - s[3] * C5 + s[5] * C3 - s[7] * C1,
		}
		#unroll for y in 0 ..< 4 {
			s[y] = intrinsics.simd_shr(even[y] + odd[y], Shift(SHIFT))
			s[7 - y] = intrinsics.simd_shr(even[y] - odd[y], Shift(SHIFT))
		}
	}

	s: [8]Lane
	#unroll for y in 0 ..< 8 {
		s[y] = intrinsics.unaligned_load((^Lane)(&block[y * 8]))
	}
	sums_make(&s, 1 << 10, 11)
	transpose(&s)
	sums_make(&s, 128 << 17 + 1 << 16, 17) // with the shift of A.3.1, and a half
	transpose(&s)
	#unroll for y in 0 ..< 8 {
		row := cast(#simd[8]u8)intrinsics.simd_clamp(s[y], Lane(0), Lane(255))
		intrinsics.unaligned_store((^#simd[8]u8)(to[y * MCU_SIDE_MOST:]), row)
	}
}

// One row of an MCU as 0x00RRGGBB, or as 0xCCMMYYKK with `keeps_inks`. The samples of Cb and Cr are repeated.
// [spec:jfif-1.02], "Conversion to and from RGB"
@(private)
colors_make :: proc "contextless" (d: ^Jpeg_Decoder, y: int, to: [^]u32) {
	f := &d.frame
	light := d.samples[0][y * MCU_SIDE_MOST:][:f.mcu_width]
	if f.count == 1 {
		for sample, x in light {
			to[x] = u32(sample) * 0x01_01_01
		}
		return
	}
	defer if f.count == 4 {
		black_add(d, y, to[:f.mcu_width])
	}
	shift_x := f.components[1].shift_x
	row := y >> f.components[1].shift_y * MCU_SIDE_MOST
	blues, reds := d.samples[1][row:][:MCU_SIDE_MOST], d.samples[2][row:][:MCU_SIDE_MOST]
	if f.is_rgb { // the order is that of T.872, 6.3
		for red, x in light {
			to[x] = u32(red) << 16 | u32(blues[x >> shift_x]) << 8 | u32(reds[x >> shift_x])
		}
		return
	}
	load :: #force_inline proc "contextless" (from: []u8) -> Lane {
		return cast(Lane)intrinsics.unaligned_load((^#simd[8]u8)(raw_data(from[:8])))
	}
	byte :: #force_inline proc "contextless" (v: Lane) -> Lane {
		return intrinsics.simd_clamp(intrinsics.simd_shr(v, Shift(16)), Lane(0), Lane(255))
	}
	for x := 0; x < len(light); x += 8 {
		cb, cr := load(blues[x >> shift_x:]) - Lane(128), load(reds[x >> shift_x:]) - Lane(128)
		for _ in 0 ..< shift_x {
			cb, cr = intrinsics.simd_shuffle(cb, cb, 0, 0, 1, 1, 2, 2, 3, 3), intrinsics.simd_shuffle(cr, cr, 0, 0, 1, 1, 2, 2, 3, 3)
		}
		level := load(light[x:]) * Lane(1 << 16) + Lane(1 << 15) // the factors are times 2^16, and this has a half for rounding
		red, green := byte(level + Lane(91881) * cr), byte(level - Lane(22554) * cb - Lane(46802) * cr)
		blue := byte(level + Lane(116130) * cb)
		intrinsics.unaligned_store((^Lane)(to[x:]), red * Lane(1 << 16) + green * Lane(1 << 8) + blue)
	}
}

/*
Takes the light that black leaves off a row of the three other colors. T.872 has the inks stored as their complement, so as
the light that each leaves, if there is a marker of Adobe (6.5.3), and those of YCCK are only that once they are turned
around (7). Without the marker 0 would be no ink (6.1), but such files have the complement too, and ffmpeg reads them so.
*/
@(private)
black_add :: proc "contextless" (d: ^Jpeg_Decoder, y: int, row: []u32) {
	black := &d.frame.components[3]
	samples := d.samples[3][y >> black.shift_y * MCU_SIDE_MOST:][:MCU_SIDE_MOST]
	turn := u32(0) if d.frame.is_rgb else 0xFFFFFF
	for &pixel, x in row {
		inks, light := pixel ~ turn, u32(samples[x >> black.shift_x])
		if d.keeps_inks {
			pixel = inks << 8 | light
			continue
		}
		// Each times light / 255, rounded: (n + n / 256) / 256 is n / 255 with the half that is in n already.
		outer, green := (inks & 0xFF00FF) * light + 0x800080, (inks >> 8 & 0xFF) * light + 0x80
		pixel = (outer + outer >> 8 & 0xFF00FF) >> 8 & 0xFF00FF | (green + green >> 8) & 0xFF00
	}
}

// Reads all that is in front of the scan. `d` needs no zeroes.
@(private)
headers_read :: proc "contextless" (d: ^Jpeg_Decoder, data: []u8) -> Error {
	if !is_jpeg(data) {
		return .Not_Jpeg
	}
	d.frame, d.quantized, d.restart, d.has_scans, d.scans.specs = {}, {}, 0, false, {}
	d.is_jfif, d.has_adobe, d.adobe_rgb, d.keeps_inks = false, false, false, false
	for i in 0 ..< 4 {
		d.dc[i].there, d.ac[i].there = false, false
		d.dc[i].from, d.ac[i].from = nil, nil // another file may be at the same place in memory
	}
	at := 2
	for {
		marker, body := segment_next(data, &at) or_return
		switch marker {
		case 0xC0 ..= 0xC3, 0xC5 ..= 0xC7, 0xC9 ..= 0xCB, 0xCD ..= 0xCF:
			if d.frame.count != 0 {
				return .Bad_Chunk
			}
			d.frame = frame_header_read(marker, body) or_return
		case 0xE0: d.is_jfif ||= len(body) >= 5 && string(body[:5]) == "JFIF\x00"
		case 0xEE: // T.872, 6.5.3
			if len(body) >= 12 && string(body[:6]) == "Adobe\x00" {
				d.has_adobe, d.adobe_rgb = true, body[11] == 0
			}
		case 0xC4: huffmans_read(d, body) or_return
		case 0xDB: quantizers_read(d, body) or_return
		case 0xDD: // B.2.4.4
			if len(body) != 2 {
				return .Bad_Chunk
			}
			d.restart = int(body[0]) << 8 | int(body[1])
		case 0xDA:
			if d.frame.count == 0 {
				return .Bad_Chunk
			}
			d.data, d.at = data, at
			d.word, d.bits, d.padded, d.done = 0, 0, 0, 0
			d.frame.is_rgb = is_rgb(d)
			if d.frame.is_progressive || len(body) > 0 && int(body[0]) < d.frame.count {
				return scans_find(d, body)
			}
			return scan_header_read(d, body)
		case 0xD8, 0xD9: return .Bad_Chunk
		}
	}
}

// T.872, 6.1. As in libjpeg, https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/src/jdapimin.c, JFIF counts more, and
// without any marker the names of the components do. JFIF has no four components, and those are only YCCK if Adobe says so.
@(private)
is_rgb :: proc "contextless" (d: ^Jpeg_Decoder) -> bool {
	c := &d.frame.components
	switch {
	case d.frame.count == 4: return !d.has_adobe || d.adobe_rgb
	case d.is_jfif:          return false
	case d.has_adobe:        return d.adobe_rgb
	}
	return c[0].id == 'R' && c[1].id == 'G' && c[2].id == 'B'
}

// Goes behind the marker that ends a restart interval, and starts anew. E.2.4
@(private)
restart_take :: proc "contextless" (d: ^Jpeg_Decoder, number: int) -> Error {
	d.word, d.bits, d.padded = 0, 0, 0
	for d.at + 1 < len(d.data) && (d.data[d.at] != 0xFF || d.data[d.at + 1] == 0 || d.data[d.at + 1] == 0xFF) {
		d.at += 1
	}
	if d.at + 1 >= len(d.data) {
		return .Truncated
	}
	if d.data[d.at + 1] != 0xD0 | u8(number & 7) {
		return .Bad_Data
	}
	d.at += 2
	for &c in d.frame.components {
		c.prediction = 0
	}
	return .None
}

// Reads the next row of MCUs, whose first row of pixels is `top`, and puts it into one of the two from row `at` on.
@(private)
band_read :: proc "contextless" (d: ^Jpeg_Decoder, top, at: int, bytes: [^]u8, words: [^]u32, pitch: int) -> Error {
	f := &d.frame
	if d.has_scans {
		return scans_band_read(d, top, at, bytes, words, pitch)
	}
	for left := 0; left < f.width; left += f.mcu_width {
		if d.restart != 0 && d.done != 0 && d.done % d.restart == 0 {
			restart_take(d, d.done / d.restart - 1) or_return
		}
		d.done += 1
		for &c, i in f.components[:f.count] {
			for block in 0 ..< c.across * c.down {
				to := &d.samples[i][block / c.across * 8 * MCU_SIDE_MOST + block % c.across * 8]
				if !block_read(d, &c, to) {
					return .Truncated if d.bits < d.padded && d.at + 1 >= len(d.data) else .Bad_Data
				}
			}
		}
		mcu_put(d, left, top, at, bytes, words, pitch)
	}
	return .None
}

// Puts the samples of the MCU at `left` and `top` into the picture, as far as it reaches.
@(private)
mcu_put :: proc "contextless" (d: ^Jpeg_Decoder, left, top, at: int, bytes: [^]u8, words: [^]u32, pitch: int) {
	f := &d.frame
	count := min(f.mcu_width, f.width - left)
	for y in 0 ..< min(f.mcu_height, f.height - top) {
		line: [MCU_SIDE_MOST]u32
		if words != nil && count == f.mcu_width {
			colors_make(d, y, words[(at + y) * pitch + left:])
			continue
		}
		colors_make(d, y, &line[0])
		if words != nil {
			copy(words[(at + y) * pitch + left:][:count], line[:count])
			continue
		}
		out := bytes[((at + y) * f.width + left) * 3:]
		for pixel, x in line[:count] {
			out[x * 3], out[x * 3 + 1], out[x * 3 + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
		}
	}
}

// Reads the scan. `rows` are whole and good.
@(private)
scan_read :: proc "contextless" (d: ^Jpeg_Decoder, bytes: [^]u8, words: [^]u32, pitch: int, check: Check, user_ptr: rawptr) -> (rows: int, error: Error) {
	f := &d.frame
	for top := 0; top < f.height; top += f.mcu_height {
		if check != nil {
			check(user_ptr)
		}
		band_read(d, top, top, bytes, words, pitch) or_return
		rows = min(top + f.mcu_height, f.height)
	}
	if d.has_scans {
		error = d.scans.error
	}
	return
}

JPEG_BAND_ROWS :: MCU_SIDE_MOST

// For a picture that is too large to have as a whole: this first, and then jpeg_band until all rows have come. What a PDF
// says about the colors counts unless there is a marker of Adobe: 0 for RGB or CMYK, 1 for YCbCr or YCCK.
// [spec:iso-32000],
// [spec:iso-32000#table-13]. With `inks` a picture in CMYK comes as 0xCCMMYYKK, just as the file has the samples, and
// jpeg_has_inks tells.
jpeg_open :: proc "contextless" (d: ^Jpeg_Decoder, data: []u8, transform := -1, inks := false) -> (picture: Picture, error: Error) {
	headers_read(d, data) or_return
	d.keeps_inks = inks
	if !d.has_adobe && transform >= 0 {
		d.frame.is_rgb = transform == 0
	}
	return {width = d.frame.width, height = d.frame.height, depth = 8, color = 0 if d.frame.count == 1 else 2, is_jpeg = true}, .None
}

jpeg_has_inks :: proc "contextless" (d: ^Jpeg_Decoder) -> bool {
	return d.keeps_inks && d.frame.count == 4
}

// The next rows as 0x00RRGGBB, of which `into` has room for JPEG_BAND_ROWS. None at the end, or with an error. If only
// some of the scans are damaged, all rows come, less sharp, and the error at the end.
jpeg_band :: proc "contextless" (d: ^Jpeg_Decoder, into: []u32) -> (rows: int, error: Error) {
	f := &d.frame
	across := (f.width + f.mcu_width - 1) / f.mcu_width
	top := d.done / across * f.mcu_height
	if top >= f.height {
		return 0, d.scans.error if d.has_scans else .None
	}
	rows = min(f.mcu_height, f.height - top)
	if len(into) < rows * f.width {
		return 0, .Too_Large
	}
	if error = band_read(d, top, 0, nil, raw_data(into), f.width); error != .None {
		rows = 0
	}
	return
}

/*
Decodes `data` into `picture`, which has what jpeg_header found and `pixels` for all of it. Returns what was
found wrong; `picture.rows` are good all the same. `d` needs no zeroes.
*/
jpeg_decode :: proc "contextless" (d: ^Jpeg_Decoder, picture: ^Picture, data: []u8, check: Check = nil, user_ptr: rawptr = nil) -> (error: Error) {
	headers_read(d, data) or_return
	if d.frame.width != picture.width || d.frame.height != picture.height {
		return .Bad_Header
	}
	picture.rows, error = scan_read(d, picture.pixels, nil, 0, check, user_ptr)
	return
}

/*
Decodes `data` as 0x00RRGGBB right into pixels of the caller, where a row begins every `pitch`. If they have no
room for it, the error is Too_Large, and `w` and `h` say what it takes. A damaged picture is there as far as it
is good. `dec` needs no zeroes.
*/
jpeg_decode_bgra :: proc "contextless" (dec: ^Jpeg_Decoder, data: []u8, dst: []u32, pitch: int) -> (w, h: int, err: Error) {
	headers_read(dec, data) or_return
	w, h = dec.frame.width, dec.frame.height
	if pitch < w || pitch > max(int) / SIDE_MOST || (h - 1) * pitch + w > len(dst) {
		return w, h, .Too_Large
	}
	_, err = scan_read(dec, nil, raw_data(dst), pitch, nil, nil)
	return
}
