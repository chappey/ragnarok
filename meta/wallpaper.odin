package meta

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:os"
import "../userspace/lib/image"

// Draws the picture that is behind the windows after a start, so that no binary of it is in the repository:
// waves in the colors of userspace/lib/theme. userspace/lib/image writes the PNG.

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

// It takes a while to draw, and is always the same if nobody has changed the code for it.
wallpaper_cached :: proc(o: Build_Options) -> []u8 {
	FILE  :: CACHE_DIR + "/default_wallpaper.png"
	STAMP :: FILE + ".stamp"
	s: Sources
	inputs := digest_behind(&s, {"meta/wallpaper.odin"})
	if !os.exists(FILE) || o.rebuild || !stamp_fits(STAMP, inputs, {FILE}) {
		write_file(FILE, wallpaper_png())
		stamp_write(STAMP, inputs, {FILE})
	}
	return read_file(FILE)
}

wallpaper_png :: proc() -> []u8 {
	picture: [dynamic]u8
	encoder := new(image.Encoder)
	defer free(encoder)
	image.png_begin(encoder, WALLPAPER_WIDTH, WALLPAPER_HEIGHT, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		context = runtime.default_context()
		_, err := append((^[dynamic]u8)(user_ptr), ..bytes)
		return err == nil
	}, rawptr(&picture))
	row: [WALLPAPER_WIDTH]u32
	for y in 0 ..< WALLPAPER_HEIGHT {
		for &pixel, x in row {
			color := wallpaper_color(f32(x) / WALLPAPER_WIDTH, f32(y) / WALLPAPER_HEIGHT)
			pixel = 0
			for part, i in color {
				// Noise of one step hides the edges between steps of a slow gradient.
				pixel = pixel << 8 | u32(clamp(part + noise(x, y, i), 0, 255))
			}
		}
		image.png_row(encoder, row[:])
	}
	if !image.png_end(encoder) {
		fail("cannot draw the wallpaper")
	}
	return picture[:]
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
