package scene

import "lib:draw/gpu"
import "lib:math"

// Surfaces that come from a formula. They repeat without a seam, as the noise in them does.

TEXTURE_SIDE :: 256

Surface :: enum u8 {
	Stone,
	Runes, // stone, with a band of runes cut into it
	Marble,
	Wood,
	Checker,
	Brushed, // metal
	Ground,
}

g_textures: [Surface]gpu.Texture

textures_make :: proc "contextless" (c: ^gpu.Context, pixels: []u32) -> gpu.Error {
	for &texture, surface in g_textures {
		texture_paint(surface, pixels)
		if surface == .Runes {
			runes_cut(pixels)
		}
		texture = gpu.texture_make(c, TEXTURE_SIDE, TEXTURE_SIDE, pixels) or_return
	}
	return .None
}

@(private="file")
texture_paint :: proc "contextless" (surface: Surface, pixels: []u32) {
	for y in 0 ..< TEXTURE_SIDE {
		for x in 0 ..< TEXTURE_SIDE {
			r, g, b: int // of 256
			switch surface {
			case .Stone, .Runes:
				rough := layers(x, y, 16, 1)
				grain := noise(x * 4, y * 4, 8, 7)
				v := 168 + (rough - 128) / 4 + (grain - 128) / 8
				if crack := abs(layers(x, y, 64, 3) - 128); crack < 3 {
					v -= 30 - crack * 9
				}
				r, g, b = v, v - 3, v - 10
			case .Marble:
				vein := abs(wave(x + (layers(x, y, 128, 11) - 128) * 3 / 2 + y, TEXTURE_SIDE))
				v := 226 + (noise(x, y, 64, 12) - 128) / 10
				dark := max(28 - vein, 0)
				r, g, b = v - dark * 3, v - dark * 3 + 2, v - dark * 5 / 2 + 4
			case .Wood:
				ring := abs(wave(y * 4 + (layers(x / 4, y, 32, 21) - 128), 64))
				grain := (noise(x, y * 16, 16, 22) - 128) / 8
				v := ring / 4 + grain
				r, g, b = 150 + v, 100 + v * 3 / 4, 58 + v / 2
			case .Checker:
				v := 205 if (x / 32 + y / 32) % 2 == 0 else 72
				v += (noise(x, y, 16, 31) - 128) / 16
				r, g, b = v, v, v + 4
			case .Brushed:
				v := 226 + (noise(x, y * 32, 64, 41) - 128) / 7 + (noise(x, y * 8, 32, 42) - 128) / 12
				r, g, b = v, v, v
			case .Ground:
				v := 196 + (layers(x, y, 32, 51) - 128) / 2 + (noise(x * 8, y * 8, 8, 52) - 128) / 6
				r, g, b = v, v, v - 6
			}
			pixels[y * TEXTURE_SIDE + x] = 255 << 24 | byte_of(r) << 16 | byte_of(g) << 8 | byte_of(b)
		}
	}
}

@(private="file")
byte_of :: proc "contextless" (v: int) -> u32 {
	return u32(clamp(v, 0, 255))
}

// From -128 to 128 and back, once in `length`
@(private="file")
wave :: proc "contextless" (x, length: int) -> int {
	at := x %% length
	return abs(at - length / 2) * 512 / length - 128
}

// Value noise: a random number from 0 to 255 at each corner of cells of that size, and in between it goes smoothly. `cell`
// is a power of two.
@(private="file")
noise :: proc "contextless" (x, y, cell, seed: int) -> int {
	value_at :: proc "contextless" (x, y, cells, seed: int) -> int {
		h := u32(x & (cells - 1)) * 0x9E3779B1 ~ u32(y & (cells - 1)) * 0x85EBCA77 ~ u32(seed) * 0xC2B2AE3D
		h ~= h >> 15
		h *= 0x2C1B3C6D
		h ~= h >> 12
		return int(h >> 8 & 255)
	}
	cells := TEXTURE_SIDE / cell
	column, row := math.floor_div(x, cell), math.floor_div(y, cell)
	u, v := x - column * cell, y - row * cell
	u, v = u * u * (3 * cell - 2 * u) / (cell * cell), v * v * (3 * cell - 2 * v) / (cell * cell)
	top := value_at(column, row, cells, seed) * (cell - u) + value_at(column + 1, row, cells, seed) * u
	low := value_at(column, row + 1, cells, seed) * (cell - u) + value_at(column + 1, row + 1, cells, seed) * u
	return (top * (cell - v) + low * v) / (cell * cell)
}

// Three of them, each half as large and half as strong as the one before
@(private="file")
layers :: proc "contextless" (x, y, cell, seed: int) -> int {
	return (noise(x, y, cell, seed) * 4 + noise(x, y, cell / 2, seed + 1) * 2 + noise(x, y, cell / 4, seed + 2)) / 7
}

// Letters of the Elder Futhark, as lines on a grid of 4 by 8. They say VALKNUT.
@(private="file", rodata)
g_runes := [7][4][4]i8 {
	{{0, 0, 0, 8}, {0, 1, 3, 3}, {3, 3, 0, 5}, {}}, // wunjo
	{{0, 0, 0, 8}, {0, 0, 3, 2}, {0, 3, 3, 5}, {}}, // ansuz
	{{1, 0, 1, 8}, {1, 0, 4, 3}, {}, {}}, // laguz
	{{3, 1, 0, 4}, {0, 4, 3, 7}, {}, {}}, // kenaz
	{{2, 0, 2, 8}, {0, 3, 4, 5}, {}, {}}, // naudiz
	{{0, 0, 0, 8}, {0, 0, 3, 3}, {3, 3, 3, 8}, {}}, // uruz
	{{2, 0, 2, 8}, {2, 0, 0, 2}, {2, 0, 4, 2}, {}}, // tiwaz
}

@(private="file")
runes_cut :: proc "contextless" (pixels: []u32) {
	STEP :: TEXTURE_SIDE / 7
	for rune, number in g_runes {
		left, top := number * STEP + 9, 84
		for line in rune {
			if line == {} {
				continue
			}
			steps := 160
			for i in 0 ..= steps {
				x := left + (int(line[0]) * (steps - i) + int(line[2]) * i) * 5 / steps
				y := top + (int(line[1]) * (steps - i) + int(line[3]) * i) * 11 / steps
				for dy in -2 ..= 3 {
					for dx in -2 ..= 3 {
						at := ((y + dy) %% TEXTURE_SIDE) * TEXTURE_SIDE + (x + dx) %% TEXTURE_SIDE
						// The lower right border of a cut catches the light.
						pixels[at] = 0xFF3A342E if dx < 3 && dy < 3 else (0xFFD6CFC0 if pixels[at] != 0xFF3A342E else 0xFF3A342E)
					}
				}
			}
		}
	}
	for row in ([2]int{66, 190}) { // a line above and one below
		for y in row ..< row + 4 {
			for x in 0 ..< TEXTURE_SIDE {
				pixels[y * TEXTURE_SIDE + x] = 0xFF4A443D if y < row + 3 else 0xFFCFC8BA
			}
		}
	}
}
