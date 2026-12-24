#+vet !unused-procedures
package lib_pdf

import "lib:dsa"
import "lib:math"

/*
Color spaces, 8.6. Every color ends as sRGB. What a file says about the exact colors of a device, such as an ICC
profile or the gamma of CalRGB, is not used: these spaces count as the plain ones with as many numbers.
*/

@(private)
Space_Kind :: enum u8 {
	Gray,
	Rgb,
	Cmyk,
	Lab, // 8.6.5.4
	Pattern, // 8.6.6.2
}

@(private)
Space :: struct {
	kind:        Space_Kind, // what a color is in the end
	count:       int, // numbers in a color as a page gives it
	is_indexed:  bool, // 8.6.6.3
	index_most:  int,
	table:       [256 * 4]u8, // of the others that a file may have, only the first colors count
	table_count: int, // bytes for each color
	tint:        Value, // the function that makes one of `kind`. 8.6.6.4 and 8.6.6.5
	white:       [3]f64, // of Lab
	range:       [4]f64,
}

@(rodata)
@(private)
SPACE_COUNTS := [Space_Kind]int {
	.Gray    = 1,
	.Rgb     = 3,
	.Cmyk    = 4,
	.Lab     = 3,
	.Pattern = 0,
}

// False for one that is not known. `s` is large, so it belongs to the caller.
@(private)
space_read :: proc "contextless" (d: ^Document, given, resources: Value, s: ^Space, depth := 0) -> bool {
	v := resolve(d, given)
	if depth == 0 {
		s.kind, s.count, s.is_indexed, s.tint, s.white, s.range = .Gray, 1, false, {}, {}, {}
	}
	if depth > 4 {
		return false
	}
	name := v
	at := 0
	if v.kind == .Array {
		name = item_get(d, v, &at) or_return
	}
	buffer: [16]u8
	switch text := name_text(name, buffer[:]); text {
	case "DeviceGray", "G", "CalGray":             s.kind = .Gray
	case "DeviceRGB", "RGB", "CalRGB", "CalCMYK":  s.kind = .Rgb if text != "CalCMYK" else .Cmyk
	case "DeviceCMYK", "CMYK":                     s.kind = .Cmyk
	case "Pattern":
		if v.kind == .Array { // the color that a pattern without its own is drawn in
			if under, ok := item_next(d, v, &at); ok && space_read(d, under, resources, s, depth + 1) {
				return true
			}
		}
		s.kind = .Pattern
	case "ICCBased":
		profile, _ := item_get(d, v, &at)
		switch integer(get(d, profile, "N")) {
		case 1: s.kind = .Gray
		case 3: s.kind = .Lab if space_read(d, find(d, profile, "Alternate"), resources, s, depth + 1) && s.kind == .Lab else .Rgb
		case 4: s.kind = .Cmyk
		case:   return false
		}
	case "Lab":
		s.kind = .Lab
		dict, _ := item_get(d, v, &at)
		numbers_get(d, get(d, dict, "WhitePoint"), s.white[:])
		if numbers_get(d, get(d, dict, "Range"), s.range[:]) != 4 {
			s.range = {-100, 100, -100, 100}
		}
	case "Separation", "DeviceN":
		names := item_get(d, v, &at) or_return
		under := item_next(d, v, &at) or_return
		tint := item_next(d, v, &at) or_return
		if s.tint.kind != .None || !space_read(d, under, resources, s, depth + 1) || s.is_indexed || s.kind == .Pattern {
			return false
		}
		count := 1
		if names.kind == .Array {
			count = 0
			i := 0
			for _ in item_next(d, names, &i) {
				count += 1
			}
		}
		s.tint = tint
		s.count = min(count, FUNCTION_NUMBERS_MOST)
		return count > 0
	case "Indexed", "I":
		under := item_next(d, v, &at) or_return
		most := item_get(d, v, &at) or_return
		table := item_get(d, v, &at) or_return
		if !space_read(d, under, resources, s, depth + 1) || s.is_indexed || s.kind == .Pattern {
			return false
		}
		s.table_count = s.count
		s.is_indexed, s.count = true, 1
		s.index_most = clamp(integer(most), 0, min(255, len(s.table) / s.table_count - 1))
		wanted := s.table[:(s.index_most + 1) * s.table_count]
		filled := 0
		temp := dsa.arena_temp_begin(&d.arena)
		defer dsa.arena_temp_end(temp)
		if table.kind == .Stream {
			if stream, ok := stream_open(d, table); ok {
				filled, _ = stream_load(d, &stream, wanted)
			}
		} else {
			filled = string_copy(string_open(d, table), wanted)
		}
		for &b in wanted[filled:] {
			b = 0
		}
		return true
	case:
		if v.kind != .Name {
			return false
		}
		other := find_named(d, get(d, resources, "ColorSpace"), v)
		return other.kind != .None && space_read(d, other, resources, s, depth + 1)
	}
	s.count = SPACE_COUNTS[s.kind]
	return true
}

// What the numbers of a color can be, as a picture has them. Table 90
@(private)
space_range :: proc "contextless" (s: ^Space, i, bits: int) -> [2]f64 {
	switch {
	case s.is_indexed:      return {0, f64(int(1) << uint(bits) - 1)}
	case s.tint.kind != .None || s.kind != .Lab: return {0, 1}
	case i == 0:            return {0, 100}
	}
	return {s.range[2 * i - 2], s.range[2 * i - 1]}
}

// 0x00RRGGBB
@(private)
space_color :: proc "contextless" (fs: ^Functions, s: ^Space, given: []f64) -> u32 {
	c: Numbers
	count := copy(c[:], given[:min(len(given), len(c))])
	if s.is_indexed {
		index := clamp(int(clamp(c[0], 0, 255) + 0.5), 0, s.index_most)
		count = s.table_count
		for b, i in s.table[index * count:][:count] {
			c[i] = f64(b) / 255
			if s.kind == .Lab && s.tint.kind == .None {
				range: [2]f64
				range = {0, 100} if i == 0 else {s.range[2 * i - 2], s.range[2 * i - 1]}
				c[i] = range[0] + c[i] * (range[1] - range[0])
			}
		}
	}
	if s.tint.kind != .None {
		out: Numbers
		count = function_eval(fs, resolve(fs.d, s.tint), c[:count], &out)
		if count == 0 {
			out = 0 // black ink, or no light
			if s.kind == .Cmyk {
				out[3] = 1
			}
		}
		c = out
	}
	return color_make(s, c)
}

@(private)
color_make :: proc "contextless" (s: ^Space, c: Numbers) -> u32 {
	rgb: [3]f64
	switch s.kind {
	case .Gray, .Pattern: rgb = c[0]
	case .Rgb:            rgb = {c[0], c[1], c[2]}
	case .Cmyk:           return cmyk_color({f32(c[0]), f32(c[1]), f32(c[2]), f32(c[3])})
	case .Lab:
		m := (clamp(c[0], 0, 100) + 16) / 116
		l, n := m + c[1] / 500, m - c[2] / 200
		// The white of the space becomes the white of the screen.
		curve :: proc "contextless" (x: f64) -> f64 {
			return x * x * x if x >= 6.0 / 29 else 108.0 / 841 * (x - 4.0 / 29)
		}
		x, y, z := 0.9505 * curve(l), curve(m), 1.089 * curve(n)
		light := [3]f64 { // the primaries of sRGB
			3.2406 * x - 1.5372 * y - 0.4986 * z,
			-0.9689 * x + 1.8758 * y + 0.0415 * z,
			0.0557 * x - 0.204 * y + 1.057 * z,
		}
		for v, i in light {
			rgb[i] = 12.92 * v if v <= 0.0031308 else 1.055 * math.pow(v, 1 / 2.4) - 0.055
		}
	}
	return level(rgb[0]) << 16 | level(rgb[1]) << 8 | level(rgb[2])
}

@(private)
level :: proc "contextless" (x: f64) -> u32 {
	return u32(clamp(x, 0, 1) * 255 + 0.5)
}

/*
What inks look like on paper: the colors of all ways to lay full inks over each other, and in between by how much of
the paper each one covers. To take each ink off its light alone gives glaring colors that no print has. The table is
a guess at common offset print. Black is that of the screen, so that text is as dark as it can be.
*/
@(rodata)
@(private)
INKS := [8][4]f32 { // cyan is bit 0, magenta 1, and yellow 2
	{255, 255, 255, 0}, {0, 172, 236, 0}, {234, 10, 140, 0}, {48, 50, 146, 0},
	{255, 240, 10, 0},  {0, 164, 80, 0},  {236, 30, 38, 0},  {56, 54, 56, 0},
}

@(private)
cmyk_color :: proc "contextless" (given: [4]f32) -> u32 {
	c: [4]f32
	for x, i in given {
		c[i] = clamp(x, 0, 1)
	}
	sum: [4]f32
	light := 1 - c[3]
	for ink, i in INKS {
		weight := light
		weight *= c[0] if i & 1 != 0 else 1 - c[0]
		weight *= c[1] if i & 2 != 0 else 1 - c[1]
		weight *= c[2] if i & 4 != 0 else 1 - c[2]
		sum += ink * weight
	}
	return u32(sum[0] + 0.5) << 16 | u32(sum[1] + 0.5) << 8 | u32(sum[2] + 0.5)
}
