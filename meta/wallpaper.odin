package meta

import "core:hash"
import "core:math"
import "core:math/linalg"

// Draws the picture that is behind the windows after a start, so that no binary of it is in the repository:
// waves in the colors of userspace/lib/theme. It is a PNG of 8 bit RGB, stored and not compressed.

WALLPAPER_WIDTH  :: 1920
WALLPAPER_HEIGHT :: 1080

Color :: [3]f32 // 0 to 255

SKY_TOP :: Color{0x1E, 0x1F, 0x22}
SKY_LOW :: Color{0x26, 0x2C, 0x3A}
GLOW    :: Color{0x3E, 0x62, 0x96}

Wave :: struct {
	height, swing, length, shift: f32, // in parts of the picture
	crest, foot:                  Color,
}

@(rodata)
WAVES := [?]Wave{ // the farthest first
	{0.50, 0.060, 0.90, 0.10, {0x35, 0x4F, 0x7E}, {0x24, 0x2B, 0x3B}},
	{0.61, 0.070, 1.25, 0.55, {0x2E, 0x43, 0x6E}, {0x21, 0x26, 0x32}},
	{0.73, 0.055, 0.80, 0.30, {0x29, 0x37, 0x57}, {0x1F, 0x22, 0x2A}},
	{0.85, 0.045, 1.10, 0.80, {0x24, 0x2D, 0x42}, {0x1C, 0x1D, 0x20}},
}

wallpaper_png :: proc() -> []u8 {
	row_bytes := 1 + 3 * WALLPAPER_WIDTH // the filter type, which is 0, and the pixels
	rows := make([]u8, row_bytes * WALLPAPER_HEIGHT)
	for y in 0 ..< WALLPAPER_HEIGHT {
		for x in 0 ..< WALLPAPER_WIDTH {
			color := wallpaper_color(f32(x) / WALLPAPER_WIDTH, f32(y) / WALLPAPER_HEIGHT)
			for part, i in color {
				// Noise of one step hides the edges between steps of a slow gradient.
				rows[y * row_bytes + 1 + 3 * x + i] = u8(clamp(part + noise(x, y, i), 0, 255))
			}
		}
	}

	png: [dynamic]u8
	append(&png, "\x89PNG\r\n\x1a\n")
	header := [13]u8{8 = 8, 9 = 2} // RFC 2083, 4.1.1
	put(header[:], 0, u32be(WALLPAPER_WIDTH))
	put(header[:], 4, u32be(WALLPAPER_HEIGHT))
	chunk_add(&png, "IHDR", header[:])
	data: [dynamic]u8
	append(&data, 0x78, 0x01) // RFC 1950, 2.2
	for rest := rows; len(rest) > 0; { // RFC 1951, 3.2.4
		count := min(len(rest), 65535)
		block := [5]u8{1 if count == len(rest) else 0, u8(count), u8(count >> 8), ~u8(count), ~u8(count >> 8)}
		append(&data, ..block[:])
		append(&data, ..rest[:count])
		rest = rest[count:]
	}
	end: [4]u8
	put(end[:], 0, u32be(hash.adler32(rows)))
	append(&data, ..end[:])
	chunk_add(&png, "IDAT", data[:])
	chunk_add(&png, "IEND", nil)
	return png[:]
}

chunk_add :: proc(png: ^[dynamic]u8, name: string, data: []u8) {
	number: [4]u8
	put(number[:], 0, u32be(len(data)))
	append(png, ..number[:])
	start := len(png)
	append(png, name)
	append(png, ..data)
	put(number[:], 0, u32be(hash.crc32(png[start:])))
	append(png, ..number[:])
}

// `x` and `y` are from 0 to 1.
wallpaper_color :: proc(x, y: f32) -> Color {
	away := math.sqrt((x - 0.72) * (x - 0.72) + (y - 0.40) * (y - 0.40) * 1.6)
	color := linalg.lerp(SKY_TOP, SKY_LOW, math.smoothstep(f32(0), 0.7, y))
	color = linalg.lerp(color, GLOW, 0.55 * math.exp(-away * away * 9))
	for w in WAVES {
		angle := (x / w.length + w.shift) * math.TAU
		top := w.height + w.swing * (math.sin(angle) + 0.35 * math.sin(2.3 * angle + 1))
		inside := math.smoothstep(f32(0), 2.0 / WALLPAPER_HEIGHT, y - top)
		light := math.exp(-(y - top) * 9) * (0.55 + 0.45 * math.exp(-(x - 0.72) * (x - 0.72) * 6))
		color = linalg.lerp(color, linalg.lerp(w.foot, w.crest, light), inside)
	}
	return color
}

// From 0 to 1, always the same for the same place.
noise :: proc(x, y, part: int) -> f32 {
	n := u32(x) * 0x9E37_79B1 ~ u32(y) * 0x85EB_CA77 ~ u32(part) * 0xC2B2_AE3D
	n = (n ~ n >> 15) * 0x2C1B_3C6D
	n = (n ~ n >> 12) * 0x297A_2D39
	return f32((n ~ n >> 15) >> 8) / (1 << 24)
}
