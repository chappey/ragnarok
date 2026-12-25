package tests

import "core:testing"
import "lib:image"

// One frame in which each code stands for one more pixel than the one before. GIF89a, sections 20 and 22, and Appendix F
@(private = "file")
gif_frame :: proc(b: ^[dynamic]u8, side, color, codes: int) {
	append(b, 0x2C, 0, 0, 0, 0, u8(side), u8(side >> 8), u8(side), u8(side >> 8), 0, 2)
	data := make([dynamic]u8, context.temp_allocator)
	word, have := 0, uint(0)
	put :: proc(data: ^[dynamic]u8, word: ^int, have: ^uint, code: int, size: uint) {
		word^ |= code << have^
		have^ += size
		for have^ >= 8 {
			append(data, u8(word^))
			word^ >>= 8
			have^ -= 8
		}
	}
	size, next := uint(3), 6
	put(&data, &word, &have, 4, size) // clear
	put(&data, &word, &have, color, size)
	for _ in 1 ..< codes {
		put(&data, &word, &have, next, size)
		next += 1
		if next == 1 << size && size < 12 {
			size += 1
		}
	}
	put(&data, &word, &have, 5, size) // the end
	put(&data, &word, &have, 0, 8)
	for rest := data[:]; len(rest) > 0; {
		count := min(len(rest), 255)
		append(b, u8(count))
		append(b, ..rest[:count])
		rest = rest[count:]
	}
	append(b, 0)
}

// Frames of 65535 x 65535 in a picture of 4 x 4: what nobody sees is unpacked only up to a limit for the whole file, and
// what can be seen still comes.
@(test)
gif_unpacks_little_that_is_not_seen :: proc(t: ^testing.T) {
	SIDE :: 4
	file := make([dynamic]u8, context.temp_allocator)
	append(&file, "GIF89a")
	append(&file, SIDE, 0, SIDE, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255) // black and white
	gif_frame(&file, SIDE, 0, 6)
	for _ in 0 ..< 3 {
		gif_frame(&file, 65535, 1, 4000) // of which each has 8 million pixels
	}
	gif_frame(&file, SIDE, 0, 6)
	append(&file, 0x3B)

	d := new(image.Gif_Decoder, context.temp_allocator)
	picture, error := image.gif_open(d, file[:])
	testing.expect_value(t, error, image.Error.None)
	testing.expect_value(t, [2]int{picture.width, picture.height}, [2]int{SIDE, SIDE})
	pixels: [SIDE * SIDE * 3]u8
	picture.pixels = raw_data(&pixels)
	for i in 0 ..< 5 {
		_, ok := image.gif_next(d, &picture, 0x808080)
		testing.expect(t, ok)
		testing.expect_value(t, pixels[0], 255 if i >= 1 && i <= 3 else 0)
		testing.expect_value(t, pixels[SIDE * SIDE * 3 - 1] == 0, i == 0 || i == 4)
	}
	testing.expect_value(t, d.error, image.Error.Too_Large)
	testing.expect(t, d.unseen < 4 << 20 + 3 * 65535)
	_, more := image.gif_next(d, &picture, 0)
	testing.expect(t, !more)
}

// A picture of 8 x 8 in one color, whose three components are 255, 1 and 128. Tables that are missing are those of
// ITU-T T.81, K.3. Are they RGB or YCbCr?
@(private = "file")
jpeg_color :: proc(t: ^testing.T, marker: []u8, ids: [3]u8, transform := -1) -> u32 {
	file := make([dynamic]u8, context.temp_allocator)
	append(&file, 0xFF, 0xD8)
	append(&file, ..marker)
	append(&file, 0xFF, 0xDB, 0, 67, 0)
	for _ in 0 ..< 64 {
		append(&file, 8) // so that DC is the level, less 128
	}
	append(&file, 0xFF, 0xC0, 0, 17, 8, 0, 8, 0, 8, 3)
	for id in ids {
		append(&file, id, 0x11, 0)
	}
	append(&file, 0xFF, 0xDA, 0, 12, 3, ids[0], 0, ids[1], 0, ids[2], 0, 0, 63, 0)
	// 11110 1111111 for 127, 11110 0000000 for -127, 00 for 0, and 1010 behind each for the end of a block
	append(&file, 0xF7, 0xFA, 0xF0, 0x0A, 0x2B, 0xFF, 0xD9)
	d := new(image.Jpeg_Decoder, context.temp_allocator)
	_, error := image.jpeg_open(d, file[:], transform)
	testing.expect_value(t, error, image.Error.None)
	pixels := make([]u32, 8 * image.JPEG_BAND_ROWS, context.temp_allocator)
	rows, wrong := image.jpeg_band(d, pixels)
	testing.expect_value(t, rows, 8)
	testing.expect_value(t, wrong, image.Error.None)
	return pixels[0]
}

@(test)
jpeg_tells_rgb_from_ycbcr :: proc(t: ^testing.T) {
	RGB :: 0xFF0180
	YCBCR :: 0xFFFF1E
	JFIF :: "\xFF\xE0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
	ADOBE :: "\xFF\xEE\x00\x0EAdobe\x00\x64\x00\x00\x00\x00" // without the last byte, the transform
	numbers, names := [3]u8{1, 2, 3}, [3]u8{'R', 'G', 'B'}
	none := transmute([]u8)string("")
	plain := transmute([]u8)string(ADOBE + "\x00")
	changed := transmute([]u8)string(ADOBE + "\x01")
	jfif := transmute([]u8)string(JFIF)

	testing.expect_value(t, jpeg_color(t, none, numbers), YCBCR)
	testing.expect_value(t, jpeg_color(t, none, names), RGB)
	testing.expect_value(t, jpeg_color(t, jfif, numbers), YCBCR)
	testing.expect_value(t, jpeg_color(t, jfif, names), YCBCR)
	testing.expect_value(t, jpeg_color(t, plain, numbers), RGB)
	testing.expect_value(t, jpeg_color(t, changed, names), YCBCR)
	// ISO 32000-1, Table 13
	testing.expect_value(t, jpeg_color(t, none, numbers, transform = 0), RGB)
	testing.expect_value(t, jpeg_color(t, changed, numbers, transform = 0), YCBCR)
	testing.expect_value(t, jpeg_color(t, plain, numbers, transform = 1), RGB)
}
