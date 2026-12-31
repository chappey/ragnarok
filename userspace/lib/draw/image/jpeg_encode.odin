#+vet !unused-procedures
package image

import "base:intrinsics"
import "../../compress/inflate"

/*
Writes baseline JPEG pictures as JFIF files: 8 bits, YCbCr, one scan, with the typical Huffman tables of K.3.3.
Section numbers are those of ITU-T T.81. Tables made for one picture would make its file smaller, but take a second
pass over it.
*/
// [spec:jpeg-t81]

Jpeg_Sampling :: enum u8 {
	Half, // 4:2:0: one color for four pixels, which photographs and videos hardly show
	Full, // 4:4:4: for text and thin lines in color
}

@(private)
SCAN_BYTES :: 16384 // our choice: given to `write` at once
@(private)
MCU_BYTES_MOST :: 6 * 2 * 256 // six blocks of 64 codes with up to 26 bits, and a zero stuffed behind every byte
@(private)
FRACTION :: 4 // bits of the samples behind the point, for the cosines

@(private)
Lane :: #simd[8]i32

// What writing one picture takes. Some 1 MiB, nearly all of it for MCUs of the widest
// pictures that are not whole yet: memory of its own, and never on the stack.
Jpeg_Encoder :: struct {
	write:       inflate.Write, // takes the next bytes of the file, valid until it returns. False ends the writing
	user_ptr:    rawptr,
	failed:      bool,
	quantizers:  [2][64]u8, // for luminance and chrominance, in zigzag order
	// For what cosines_do makes, in its order: the least that is not 0 when quantized, and 2^32 / the quantizer
	least:       [2][8]Lane,
	inverses:    [2][64]u32,
	codes:       [2][2][256]u32, // of DC and AC values for each of the two: code << 8 | length
	predictions: [3]i32,
	width, height, side: int, // the last one of an MCU
	done:        int, // rows that are written
	held:        int, // and those after them that are in `lines`
	tile:        [16 * 16]u32, // an MCU at the edge
	samples:     [8]Lane, // of the block that is next
	reds:        [8]Lane, // of the one after that, if both come from the same pixels
	// The scan
	word:        u64, // the last bits, at its bottom
	bits:        int, // of `word` that are not in `bytes`, less than 32
	count:       int, // in `bytes`
	bytes:       [SCAN_BYTES]u8,
	lines:       [16 * SIDE_MOST]u32,
}

// Tables K.1 and K.2
@(rodata)
@(private)
TYPICAL_QUANTIZERS := [2][64]u8{
	{
		16, 11, 10, 16,  24,  40,  51,  61,
		12, 12, 14, 19,  26,  58,  60,  55,
		14, 13, 16, 24,  40,  57,  69,  56,
		14, 17, 22, 29,  51,  87,  80,  62,
		18, 22, 37, 56,  68, 109, 103,  77,
		24, 35, 55, 64,  81, 104, 113,  92,
		49, 64, 78, 87, 103, 121, 120, 101,
		72, 92, 95, 98, 112, 100, 103,  99,
	},
	{
		17, 18, 24, 47, 99, 99, 99, 99,
		18, 21, 26, 66, 99, 99, 99, 99,
		24, 26, 56, 99, 99, 99, 99, 99,
		47, 66, 99, 99, 99, 99, 99, 99,
		99, 99, 99, 99, 99, 99, 99, 99,
		99, 99, 99, 99, 99, 99, 99, 99,
		99, 99, 99, 99, 99, 99, 99, 99,
		99, 99, 99, 99, 99, 99, 99, 99,
	},
}

// Where in the zigzag order the coefficients in block_put are, which has across what Figure A.6 has down.
@(rodata)
@(private)
ZIGZAG_PLACES := [64]u8{
	 0,  2,  3,  9, 10, 20, 21, 35,
	 1,  4,  8, 11, 19, 22, 34, 36,
	 5,  7, 12, 18, 23, 33, 37, 48,
	 6, 13, 17, 24, 32, 38, 47, 49,
	14, 16, 25, 31, 39, 46, 50, 57,
	15, 26, 30, 40, 45, 51, 56, 58,
	27, 29, 41, 44, 52, 55, 59, 62,
	28, 42, 43, 53, 54, 60, 61, 63,
}

// How much larger cosines_do makes each coefficient in one direction: 1, and cos(k * pi / 16) * sqrt(2)
@(rodata)
@(private)
COSINE_SCALES := [8]f64{1, 1.387039845, 1.306562965, 1.175875602, 1, 0.785694958, 0.541196100, 0.275899379}

/*
Writes a picture row by row, as png_begin does. The quality goes from 1 to 100. No side can have more than SIDE_MOST
pixels. `e` needs no zeroes, and whatever it was used for before is forgotten.
*/
jpeg_begin :: proc "contextless" (e: ^Jpeg_Encoder, width, height, quality: int, write: inflate.Write, user_ptr: rawptr = nil, sampling := Jpeg_Sampling.Half) {
	e.write, e.user_ptr = write, user_ptr
	e.width, e.height, e.side = width, height, 16 if sampling == .Half else 8
	e.done, e.held = 0, 0
	e.count, e.word, e.bits, e.predictions = 0, 0, 0, {}
	e.failed = width < 1 || width > SIDE_MOST || height < 1 || height > SIDE_MOST
	if e.failed {
		return
	}
	quantizers_make(e, clamp(quality, 1, 100))
	for i in 0 ..< 2 {
		codes_make(&e.codes[i][0], TYPICAL_DC[i])
		codes_make(&e.codes[i][1], TYPICAL_AC[i])
	}
	headers_put(e)
}

// `row` has a pixel in each word, as 0x00RRGGBB; what is in the top byte does not count.
jpeg_row :: proc "contextless" (e: ^Jpeg_Encoder, row: []u32) {
	if !e.failed && e.done + e.held < e.height {
		copy(e.lines[e.held * e.width:][:e.width], row[:e.width])
		row_held(e)
	}
}

// False if any of it could not be written, or if there were too few rows.
jpeg_end :: proc "contextless" (e: ^Jpeg_Encoder) -> bool {
	if e.failed || e.done < e.height {
		return false
	}
	for e.bits % 8 != 0 { // F.1.2.3
		e.word, e.bits = e.word << 1 | 1, e.bits + 1
	}
	for e.bits > 0 {
		e.bits -= 8
		b := u8(e.word >> uint(e.bits))
		bytes_put(e, b)
		if b == 0xFF {
			bytes_put(e, 0)
		}
	}
	bytes_put(e, 0xFF, 0xD9) // EOI
	scan_flush(e)
	return !e.failed
}

// Writes a picture that has `width`, `height` and `pixels`. False if it could not all be written.
jpeg_encode :: proc "contextless" (e: ^Jpeg_Encoder, picture: ^Picture, quality: int, write: inflate.Write, user_ptr: rawptr = nil, sampling := Jpeg_Sampling.Half) -> bool {
	jpeg_begin(e, picture.width, picture.height, quality, write, user_ptr, sampling)
	for y := 0; y < picture.height && !e.failed; y += 1 {
		from := picture.pixels[y * picture.width * 3:]
		for &pixel, x in e.lines[e.held * e.width:][:e.width] {
			pixel = u32(from[x * 3]) << 16 | u32(from[x * 3 + 1]) << 8 | u32(from[x * 3 + 2])
		}
		row_held(e)
	}
	return jpeg_end(e)
}

/*
Writes a frame of 0x00RRGGBB, where a row begins every `pitch`, right from there into memory of the caller. Returns
how many bytes of it that took. If they did not fit, or if `pixels` are too few, `ok` is false, and nothing behind
`into` was touched.
*/
jpeg_encode_bgra :: proc "contextless" (e: ^Jpeg_Encoder, pixels: []u32, pitch, width, height, quality: int, into: []u8, sampling := Jpeg_Sampling.Half) -> (size: int, ok: bool) {
	Room :: struct {
		into:  []u8,
		count: int,
	}
	room_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		r := (^Room)(user_ptr)
		if len(bytes) > len(r.into) - r.count {
			return false
		}
		r.count += copy(r.into[r.count:], bytes)
		return true
	}

	room := Room{into = into}
	jpeg_begin(e, width, height, quality, room_put, &room, sampling)
	defer e.user_ptr = nil
	if e.failed || pitch < width || pitch > max(int) / SIDE_MOST || (height - 1) * pitch + width > len(pixels) {
		return 0, false
	}
	for e.done < height && !e.failed {
		blocks_put(e, raw_data(pixels[e.done * pitch:]), pitch, min(e.side, height - e.done))
	}
	ok = jpeg_end(e) // which writes the last of them
	return room.count, ok
}

// One more row is in `lines`.
@(private)
row_held :: proc "contextless" (e: ^Jpeg_Encoder) {
	e.held += 1
	if e.held == e.side || e.done + e.held == e.height {
		blocks_put(e, raw_data(e.lines[:]), e.width, e.held)
		e.held = 0
	}
}

// Writes the next MCUs, all that are next to each other. They have `rows`, which are less only at the bottom.
@(private)
blocks_put :: proc "contextless" (e: ^Jpeg_Encoder, from: [^]u32, from_pitch, rows: int) {
	for left := 0; left < e.width; left += e.side {
		pixels, pitch := from[left:], from_pitch
		if left + e.side > e.width || rows < e.side {
			tile_fill(e, pixels, pitch, min(e.side, e.width - left), rows)
			pixels, pitch = ([^]u32)(&e.tile), e.side
		}
		if e.side == 16 {
			for i in 0 ..< 4 {
				light_make(pixels[(i / 2 * pitch + i % 2) * 8:], pitch, &e.samples)
				block_put(e, &e.samples, 0)
			}
			colors_halve(pixels, pitch, &e.samples, &e.reds)
		} else {
			light_make(pixels, pitch, &e.samples)
			block_put(e, &e.samples, 0)
			colors_take(pixels, pitch, &e.samples, &e.reds)
		}
		block_put(e, &e.samples, 1)
		block_put(e, &e.reds, 2)
		if e.count > SCAN_BYTES - MCU_BYTES_MOST {
			scan_flush(e)
			if e.failed {
				return
			}
		}
	}
	e.done += rows
}

@(private)
scan_flush :: proc "contextless" (e: ^Jpeg_Encoder) {
	e.failed = e.failed || !e.write(e.user_ptr, e.bytes[:e.count])
	e.count = 0
}

@(private)
bytes_put :: proc "contextless" (e: ^Jpeg_Encoder, bytes: ..u8) {
	e.count += copy(e.bytes[e.count:], bytes)
}

// The specification has no quality, only tables. That 50 stands for the typical ones, 100 for no loss but that of
// rounding, and what the others stand for, is how most programs understand it.
@(private)
quantizers_make :: proc "contextless" (e: ^Jpeg_Encoder, quality: int) {
	percent := 5000 / quality if quality < 50 else 200 - 2 * quality
	for &table, i in e.quantizers {
		least := (^[64]i32)(&e.least[i])
		for place, n in ZIGZAG_PLACES {
			down, across := n % 8, n / 8
			q := clamp((int(TYPICAL_QUANTIZERS[i][down * 8 + across]) * percent + 50) / 100, 1, 255)
			table[place] = u8(q)
			divisor := f64(q << (3 + FRACTION)) * COSINE_SCALES[down] * COSINE_SCALES[across]
			inverse := u32((1 << 32) / divisor + 0.5)
			e.inverses[i][n], least[n] = inverse, i32((1 << 31 + inverse - 1) / inverse)
		}
	}
}

// The code of each value, from how many there are of each length and the values in their order. C.2
@(private)
codes_make :: proc "contextless" (codes: ^[256]u32, spec: string) {
	code, place := u32(0), 16
	for length in 1 ..= 16 {
		for _ in 0 ..< spec[length - 1] {
			codes[spec[place]] = code << 8 | u32(length)
			code += 1
			place += 1
		}
		code <<= 1
	}
}

// All that is in front of the scan: some 620 bytes
@(private)
headers_put :: proc "contextless" (e: ^Jpeg_Encoder) {
	bytes_put(e, 0xFF, 0xD8) // SOI
	// [spec:jfif-1.02], "JPEG File Interchange Format Specification": square pixels, and no small picture
	bytes_put(e, 0xFF, 0xE0, 0, 16, 'J', 'F', 'I', 'F', 0, 1, 2, 0, 0, 1, 0, 1, 0, 0)
	for &table, i in e.quantizers { // B.2.4.1
		bytes_put(e, 0xFF, 0xDB, 0, 2 + 65, u8(i))
		bytes_put(e, ..table[:])
	}
	bytes_put(e, 0xFF, 0xC0, 0, 8 + 3 * 3, 8, u8(e.height >> 8), u8(e.height), u8(e.width >> 8), u8(e.width), 3) // B.2.2
	bytes_put(e, 1, 0x22 if e.side == 16 else 0x11, 0, 2, 0x11, 1, 3, 0x11, 1)
	for i in 0 ..< 2 { // B.2.4.2
		for spec, class in ([2]string{TYPICAL_DC[i], TYPICAL_AC[i]}) {
			bytes_put(e, 0xFF, 0xC4, 0, u8(3 + len(spec)), u8(class << 4 | i))
			bytes_put(e, ..transmute([]u8)spec)
		}
	}
	bytes_put(e, 0xFF, 0xDA, 0, 6 + 2 * 3, 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0) // B.2.3
}

// Copies what there is of an MCU. Beyond the edges the last pixels are repeated, as A.2.4 recommends.
@(private)
tile_fill :: proc "contextless" (e: ^Jpeg_Encoder, from: [^]u32, pitch, count, rows: int) {
	for y in 0 ..< e.side {
		row := e.tile[y * e.side:][:e.side]
		copy(row, from[min(y, rows - 1) * pitch:][:count])
		for &pixel in row[count:] {
			pixel = row[count - 1]
		}
	}
}

@(private)
Shift :: #simd[8]u32

@(private)
pixels_load :: #force_inline proc "contextless" (from: [^]u32) -> Lane {
	return transmute(Lane)intrinsics.unaligned_load((^#simd[8]u32)(from))
}

// Luminance of a block as in [spec:jfif-1.02], "Conversion to and from RGB", less 128 (A.3.1), and with FRACTION
@(private)
light_make :: proc "contextless" (from: [^]u32, pitch: int, to: ^[8]Lane) {
	for y in 0 ..< 8 {
		p := pixels_load(from[y * pitch:])
		r := intrinsics.simd_shr(p, Shift(16)) & Lane(255)
		g := intrinsics.simd_shr(p, Shift(8)) & Lane(255)
		b := p & Lane(255)
		LEVEL :: -128 << 16 + 1 << (15 - FRACTION)
		to[y] = intrinsics.simd_shr(r * Lane(19595) + g * Lane(38470) + b * Lane(7471) + Lane(LEVEL), Shift(16 - FRACTION))
	}
}

// Cb and Cr of a block in the same way, from sums of 1 << `more` pixels. They have no level to take off.
@(private)
colors_convert :: #force_inline proc "contextless" (r, g, b: Lane, $MORE: uint) -> (blue, red: Lane) {
	SHIFT :: 16 - FRACTION + MORE
	HALF :: i32(1 << (SHIFT - 1))
	blue = intrinsics.simd_shr(b * Lane(32768) - r * Lane(11059) - g * Lane(21709) + Lane(HALF), Shift(SHIFT))
	red = intrinsics.simd_shr(r * Lane(32768) - g * Lane(27439) - b * Lane(5329) + Lane(HALF), Shift(SHIFT))
	return
}

@(private)
colors_take :: proc "contextless" (from: [^]u32, pitch: int, blue, red: ^[8]Lane) {
	for y in 0 ..< 8 {
		p := pixels_load(from[y * pitch:])
		r := intrinsics.simd_shr(p, Shift(16)) & Lane(255)
		g := intrinsics.simd_shr(p, Shift(8)) & Lane(255)
		blue[y], red[y] = colors_convert(r, g, p & Lane(255), 0)
	}
}

// The same for 16x16 pixels, of which four become one sample, in the middle of them as [spec:jfif-1.02] has it
@(private)
colors_halve :: proc "contextless" (from: [^]u32, pitch: int, blue, red: ^[8]Lane) {
	for y in 0 ..< 8 {
		// Red and blue fit into the same lane, as 16 bits have room for the sum of four.
		outer, green: [2]Lane
		for i in 0 ..< 2 {
			a := pixels_load(from[2 * y * pitch + i * 8:])
			b := pixels_load(from[(2 * y + 1) * pitch + i * 8:])
			outer[i] = a & Lane(0xFF00FF) + b & Lane(0xFF00FF)
			green[i] = intrinsics.simd_shr(a, Shift(8)) & Lane(255) + intrinsics.simd_shr(b, Shift(8)) & Lane(255)
		}
		sum := pairs_add(outer[0], outer[1])
		blue[y], red[y] = colors_convert(intrinsics.simd_shr(sum, Shift(16)), pairs_add(green[0], green[1]), sum & Lane(0xFFFF), 2)
	}
}

@(private)
pairs_add :: #force_inline proc "contextless" (a, b: Lane) -> Lane {
	return intrinsics.simd_shuffle(a, b, 0, 2, 4, 6, 8, 10, 12, 14) + intrinsics.simd_shuffle(a, b, 1, 3, 5, 7, 9, 11, 13, 15)
}

/*
The DCT of A.3.3 down each of the eight columns, by the butterflies of Arai, Agui and Nakajima: five
multiplications instead of 64, because each result is still too large by a factor of its own, which the quantizer
takes along (COSINE_SCALES).
*/
@(private)
cosines_do :: #force_inline proc "contextless" (s: ^[8]Lane) {
	times :: #force_inline proc "contextless" (x: Lane, $FACTOR: i32) -> Lane { // that is times 2^13
		return intrinsics.simd_shr(x * Lane(FACTOR) + Lane(1 << 12), Shift(13))
	}

	a0, a1, a2, a3 := s[0] + s[7], s[1] + s[6], s[2] + s[5], s[3] + s[4]
	d0, d1, d2, d3 := s[0] - s[7], s[1] - s[6], s[2] - s[5], s[3] - s[4]

	b0, b1, b2, b3 := a0 + a3, a1 + a2, a1 - a2, a0 - a3
	s[0], s[4] = b0 + b1, b0 - b1
	c := times(b2 + b3, 5793) // cos(4 * pi / 16)
	s[2], s[6] = b3 + c, b3 - c

	e0, e1, e2 := d3 + d2, d2 + d1, d1 + d0
	turn := times(e0 - e2, 3135) // cos(6 * pi / 16)
	f0 := times(e0, 4433) + turn // cos(2 * pi / 16) - cos(6 * pi / 16)
	f2 := times(e2, 10703) + turn // their sum
	f1 := times(e1, 5793)
	g0, g1 := d0 + f1, d0 - f1
	s[5], s[3] = g1 + f0, g1 - f0
	s[1], s[7] = g0 + f2, g0 - f2
}

@(private)
transpose :: #force_inline proc "contextless" (s: ^[8]Lane) {
	low :: #force_inline proc "contextless" (a, b: Lane) -> Lane {
		return intrinsics.simd_shuffle(a, b, 0, 8, 1, 9, 2, 10, 3, 11)
	}
	high :: #force_inline proc "contextless" (a, b: Lane) -> Lane {
		return intrinsics.simd_shuffle(a, b, 4, 12, 5, 13, 6, 14, 7, 15)
	}
	// Three times the same perfect shuffle of all 64
	for _ in 0 ..< 3 {
		s^ = {
			low(s[0], s[4]), high(s[0], s[4]), low(s[1], s[5]), high(s[1], s[5]),
			low(s[2], s[6]), high(s[2], s[6]), low(s[3], s[7]), high(s[3], s[7]),
		}
	}
}

// Transforms and quantizes a block, and writes its codes. F.1.2.1, F.1.2.2
@(private)
block_put :: proc "contextless" (e: ^Jpeg_Encoder, block: ^[8]Lane, component: int) {
	s := block^
	first := intrinsics.simd_extract(s[0], 0)
	differences: Lane
	for row in s {
		differences |= row ~ Lane(first)
	}
	if intrinsics.simd_extract_msbs(intrinsics.simd_lanes_ne(differences, Lane(0))) == {} { // as most of a desktop
		s = {}
		s[0] = intrinsics.simd_replace(s[0], 0, first * 64)
	} else {
		cosines_do(&s)
		transpose(&s)
		cosines_do(&s)
	}

	// A bit for each coefficient that is not 0 when quantized, in zigzag order. Most are, so only these get divided.
	table := min(component, 1)
	there := u64(0)
	for row, i in s {
		sign := intrinsics.simd_shr(row, Shift(31))
		size := row ~ sign - sign
		some := transmute(u8)intrinsics.simd_extract_msbs(intrinsics.simd_lanes_ge(size, e.least[table][i]))
		for some != 0 {
			there |= 1 << ZIGZAG_PLACES[i * 8 + int(intrinsics.count_trailing_zeros(some))]
			some &= some - 1
		}
	}

	// To the nearest whole number. A.3.4
	quantized :: #force_inline proc "contextless" (x: i32, inverse: u32) -> i32 {
		value := i32((u64(abs(x)) * u64(inverse) + 1 << 31) >> 32)
		return -value if x < 0 else value
	}
	sums, inverses := ([^]i32)(&s), ([^]u32)(&e.inverses[table])
	word, bits, to := e.word, e.bits, ([^]u8)(&e.bytes[e.count])
	put :: #force_inline proc "contextless" (word: ^u64, bits: ^int, to: ^[^]u8, code: u32, value: i32, size: uint) {
		// A negative number is one less, in the bits that it has. F.1.2.1.1
		extra := u64(u32(value + value >> 31)) & (1 << size - 1)
		length := uint(code & 255) + size
		word^ = word^ << length | u64(code >> 8) << size | extra
		bits^ += int(length)
		if bits^ < 32 {
			return
		}
		bits^ -= 32
		four := u32(word^ >> uint(bits^))
		if four & 0x8080_8080 & ~(four + 0x0101_0101) == 0 { // no byte is 0xFF
			intrinsics.unaligned_store((^u32be)(to^), u32be(four))
			to^ = to^[4:]
			return
		}
		for shift := uint(32); shift > 0; {
			shift -= 8
			b := u8(four >> shift)
			to^[0] = b
			to^ = to^[1:]
			if b == 0xFF { // F.1.2.3
				to^[0] = 0
				to^ = to^[1:]
			}
		}
	}
	size_of_value :: #force_inline proc "contextless" (value: i32) -> uint {
		return uint(32 - intrinsics.count_leading_zeros(u32(abs(value))))
	}

	level := quantized(sums[0], inverses[0])
	change := level - e.predictions[component]
	e.predictions[component] = level
	size := size_of_value(change)
	put(&word, &bits, &to, e.codes[table][0][size], change, size)

	codes := ([^]u32)(&e.codes[table][1])
	last := 0
	for there &~= 1; there != 0; there &= there - 1 {
		place := int(intrinsics.count_trailing_zeros(there))
		run := place - last - 1
		last = place
		for ; run > 15; run -= 16 {
			put(&word, &bits, &to, codes[0xF0], 0, 0)
		}
		n := ZIGZAG[place]
		n = n % 8 * 8 + n / 8
		value := quantized(sums[n], inverses[n])
		size = size_of_value(value)
		put(&word, &bits, &to, codes[uint(run) << 4 | size], value, size)
	}
	if last != 63 {
		put(&word, &bits, &to, codes[0], 0, 0)
	}
	e.word, e.bits = word, bits
	e.count = intrinsics.ptr_sub(to, ([^]u8)(&e.bytes))
}
