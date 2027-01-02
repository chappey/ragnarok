#+vet !unused-procedures
package canvas

import "lib:math"

// Color spaces: of canvases, and of video frames, whose colors are converted to those of a canvas. Services 97.6

Space :: enum u8 {Srgb, Display_P3}
@(rodata)
SPACE_NAMES := [Space]string{.Srgb = "srgb", .Display_P3 = "display-p3"}

// https://w3c.github.io/webcodecs/#videocolorprimaries
Primaries :: enum u8 {None, Bt709, Bt470bg, Smpte170m, Bt2020, Smpte432}
@(rodata)
PRIMARIES_NAMES := [Primaries]string{.None = "", .Bt709 = "bt709", .Bt470bg = "bt470bg", .Smpte170m = "smpte170m", .Bt2020 = "bt2020", .Smpte432 = "smpte432"}

// https://w3c.github.io/webcodecs/#videotransfercharacteristics
Transfer :: enum u8 {None, Bt709, Smpte170m, Srgb, Linear, Pq, Hlg}
@(rodata)
TRANSFER_NAMES := [Transfer]string {
	.None = "", .Bt709 = "bt709", .Smpte170m = "smpte170m", .Srgb = "iec61966-2-1", .Linear = "linear", .Pq = "pq", .Hlg = "hlg",
}

// https://w3c.github.io/webcodecs/#videomatrixcoefficients
Coefficients :: enum u8 {None, Rgb, Bt709, Bt470bg, Smpte170m, Bt2020_Ncl}
@(rodata)
COEFFICIENTS_NAMES := [Coefficients]string {
	.None = "", .Rgb = "rgb", .Bt709 = "bt709", .Bt470bg = "bt470bg", .Smpte170m = "smpte170m", .Bt2020_Ncl = "bt2020-ncl",
}

// The chromaticities x and y of red, green and blue. ITU-T H.273, table 2. All of them have the white point D65.
@(private = "file", rodata)
CHROMATICITIES := [Primaries][3][2]f64 {
	.None      = {{0.64, 0.33}, {0.30, 0.60}, {0.15, 0.06}},
	.Bt709     = {{0.64, 0.33}, {0.30, 0.60}, {0.15, 0.06}},
	.Bt470bg   = {{0.64, 0.33}, {0.29, 0.60}, {0.15, 0.06}},
	.Smpte170m = {{0.63, 0.34}, {0.31, 0.595}, {0.155, 0.07}},
	.Bt2020    = {{0.708, 0.292}, {0.17, 0.797}, {0.131, 0.046}},
	.Smpte432  = {{0.68, 0.32}, {0.265, 0.69}, {0.15, 0.06}},
}

@(private = "file")
CURVE_STEPS :: 1024 // our choice: between two of them the curve is taken as straight

// Converts colors to a canvas. Tables spare three powers in each direction per pixel.
Converter :: struct {
	is_same: bool, // only rounding is left to do
	turn:    matrix[3, 3]f32, // of linear light
	curve:   [CURVE_STEPS + 1]f32, // the light of a value from 0 to 1
	bounds:  [256]f32, // the least light that is written as each byte
}

space_primaries :: proc "contextless" (space: Space) -> Primaries {
	return .Smpte432 if space == .Display_P3 else .Bt709
}

converter_open :: proc "contextless" (c: ^Converter, primaries: Primaries, transfer: Transfer, to: Space) {
	from := primaries if primaries != .None else .Bt709
	c.is_same = from == space_primaries(to) && transfer == .Srgb
	if c.is_same {
		return
	}
	c.turn = primaries_turn(from, space_primaries(to))
	for &light, i in c.curve {
		light = f32(to_light(transfer, f64(i) / CURVE_STEPS))
	}
	c.bounds[0] = 0
	for i in 1 ..< len(c.bounds) {
		c.bounds[i] = f32(to_light(.Srgb, (f64(i) - 0.5) / 255))
	}
}

// Red, green and blue from 0 to 1, as 0x00RRGGBB
convert :: proc "contextless" (c: ^Converter, v: [3]f32) -> (color: u32) {
	v := v
	for &one in v {
		one = clamp(one, 0, 1)
	}
	if c.is_same {
		return u32(v.r * 255 + 0.5) << 16 | u32(v.g * 255 + 0.5) << 8 | u32(v.b * 255 + 0.5)
	}
	return light_write(c, light_read(c, v))
}

// The light of a color in the space of the canvas, where it can be below 0 or above 1. Only if not `is_same`, as the next one.
light_read :: proc "contextless" (c: ^Converter, v: [3]f32) -> [3]f32 {
	v := v
	for &one in v {
		at := clamp(one, 0, 1) * CURVE_STEPS
		i := min(int(at), CURVE_STEPS - 1)
		one = c.curve[i] + (c.curve[i + 1] - c.curve[i]) * (at - f32(i))
	}
	return c.turn * v
}

// Light as 0x00RRGGBB. What is outside is cut off.
light_write :: proc "contextless" (c: ^Converter, v: [3]f32) -> (color: u32) {
	for light in v {
		low, high := 0, len(c.bounds) // the last bound that is not above the light
		for high - low > 1 {
			middle := (low + high) / 2
			if c.bounds[middle] <= light {
				low = middle
			} else {
				high = middle
			}
		}
		color = color << 8 | u32(low)
	}
	return
}

// Red, green and blue of 0xAARRGGBB, from 0 to 1
color_parts :: #force_inline proc "contextless" (color: u32) -> [3]f32 {
	return {f32(color >> 16 & 255), f32(color >> 8 & 255), f32(color & 255)} / 255
}

// `convert` for 0xAARRGGBB, which keeps its alpha
convert_pixel :: #force_inline proc "contextless" (c: ^Converter, color: u32) -> u32 {
	if c.is_same {
		return color
	}
	return color & 0xFF000000 | convert(c, color_parts(color))
}

// A single color of CSS for a canvas, without tables
color_for :: proc "contextless" (color: u32, to: Space) -> u32 {
	if to == .Srgb {
		return color
	}
	light: [3]f32
	for shift, i in ([3]u32{16, 8, 0}) {
		light[i] = f32(to_light(.Srgb, f64(color >> shift & 255) / 255))
	}
	light = primaries_turn(.Bt709, space_primaries(to)) * light
	result := color >> 24
	for one in light {
		x := f64(clamp(one, 0, 1))
		x = 12.92 * x if x <= 0.0031308 else 1.055 * math.pow(x, 1 / 2.4) - 0.055
		result = result << 8 | u32(x * 255 + 0.5)
	}
	return result
}

@(private = "file")
primaries_turn :: proc "contextless" (from, to: Primaries) -> (turn: matrix[3, 3]f32) {
	back := math.inverse(primaries_to_xyz(to)) or_else 1
	both := back * primaries_to_xyz(from)
	for row in 0 ..< 3 {
		for column in 0 ..< 3 {
			turn[row, column] = f32(both[row, column])
		}
	}
	return
}

// SMPTE RP 177: the columns are scaled so that equal parts of all three give the white point
@(private = "file")
primaries_to_xyz :: proc "contextless" (p: Primaries) -> (m: matrix[3, 3]f64) {
	WHITE :: [3]f64{0.3127 / 0.3290, 1, (1 - 0.3127 - 0.3290) / 0.3290}
	xy := CHROMATICITIES[p]
	for one, i in xy {
		m[0, i], m[1, i], m[2, i] = one.x, one.y, 1 - one.x - one.y
	}
	back := math.inverse(m) or_else 1
	parts := back * WHITE
	for part, i in parts {
		for row in 0 ..< 3 {
			m[row, i] *= part
		}
	}
	return
}

// The light of a value from 0 to 1, where 1 is white. ITU-T H.273, table 3. What is brighter than the reference white of HDR
// (ITU-R BT.2408: 203 cd/m2, or 75% of HLG) is cut off later.
@(private = "file")
to_light :: proc "contextless" (transfer: Transfer, x: f64) -> f64 {
	switch transfer {
	case .None, .Bt709, .Smpte170m: return x / 4.5 if x < 0.081 else math.pow((x + 0.099) / 1.099, 1 / 0.45)
	case .Srgb:   return x / 12.92 if x <= 0.04045 else math.pow((x + 0.055) / 1.055, 2.4)
	case .Linear: return x
	case .Pq:
		root := math.pow(x, 32.0 / 2523)
		return math.pow(max(root - 0.8359375, 0) / (18.8515625 - 18.6875 * root), 16384.0 / 2610) * 10000 / 203
	case .Hlg:
		light := x * x / 3 if x <= 0.5 else (math.exp((x - 0.55991073) / 0.17883277) + 0.28466892) / 12
		return light / 0.26496256
	}
	return x
}
