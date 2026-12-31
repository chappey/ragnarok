#+vet !unused-procedures
package canvas

import "lib:draw"
import "lib:math"

/*
Drawing on pixels that can be seen through, as <canvas> does: https://html.spec.whatwg.org/multipage/canvas.html
lib:draw says how much of each pixel a shape covers, and this mixes the colors. What a script has to do with it is in lib:web/dom.
Services 97
*/
// [doc:services/97#97]

// 0xAARRGGBB, where the color is not multiplied by the alpha
Canvas :: struct {
	pixels:        []u32,
	width, height: int,
}

// https://www.w3.org/TR/compositing-1/#porterduffcompositingoperators and #blending
Mode :: enum u8 {
	Source_Over, Source_In, Source_Out, Source_Atop, Destination_Over, Destination_In, Destination_Out, Destination_Atop, Lighter, Copy, Xor,
	Multiply, Screen, Overlay, Darken, Lighten, Color_Dodge, Color_Burn, Hard_Light, Soft_Light, Difference, Exclusion,
}

@(rodata)
MODE_NAMES := [Mode]string {
	.Source_Over = "source-over", .Source_In = "source-in", .Source_Out = "source-out", .Source_Atop = "source-atop",
	.Destination_Over = "destination-over", .Destination_In = "destination-in", .Destination_Out = "destination-out", .Destination_Atop = "destination-atop",
	.Lighter = "lighter", .Copy = "copy", .Xor = "xor", .Multiply = "multiply", .Screen = "screen", .Overlay = "overlay", .Darken = "darken",
	.Lighten = "lighten", .Color_Dodge = "color-dodge", .Color_Burn = "color-burn", .Hard_Light = "hard-light", .Soft_Light = "soft-light",
	.Difference = "difference", .Exclusion = "exclusion",
}

// These also change what the shape does not cover.
@(private)
CLEARING :: bit_set[Mode]{.Source_In, .Source_Out, .Destination_In, .Destination_Atop, .Copy}

Brush :: struct {
	raster: ^draw.Raster, // as large as the canvas
	clip:   ^draw.Clip, // that does not reach out of it
	paint:  draw.Paint, // `color` as 0xAARRGGBB. `blend` does not count
	mode:   Mode,
	to:     Canvas,
	x, y:   int, // where the next pixel comes that was not looked at, for those that clear
}

fill :: proc "contextless" (b: ^Brush, p: ^draw.Path, m: draw.Mat2D, rule: draw.Rule) -> draw.Path_Error {
	b.x, b.y = b.clip.rect.x, b.clip.rect.y
	error := draw.path_cover(b.raster, b.clip, p, m, rule, put, rawptr(b))
	finish(b)
	return error
}

stroke :: proc "contextless" (b: ^Brush, p: ^draw.Path, m: draw.Mat2D, s: ^draw.Stroke) -> draw.Path_Error {
	b.x, b.y = b.clip.rect.x, b.clip.rect.y
	error := draw.path_stroke_cover(b.raster, b.clip, p, m, s, put, rawptr(b))
	finish(b)
	return error
}

// Makes all that a path covers clear, whatever the brush says.
clear :: proc "contextless" (b: ^Brush, p: ^draw.Path, m: draw.Mat2D) -> draw.Path_Error {
	one := b^
	one.paint, one.mode = {color = 0xFF000000, alpha = 255}, .Destination_Out
	return fill(&one, p, m, .Non_Zero)
}

@(private)
finish :: proc "contextless" (b: ^Brush) {
	if r := b.clip.rect; b.mode in CLEARING && r.w > 0 && r.h > 0 {
		gap_clear(b, r.x, r.y + r.h)
	}
}

// All from the last pixel that was drawn up to that one
@(private)
gap_clear :: proc "contextless" (b: ^Brush, x, y: int) {
	r := b.clip.rect
	for b.y < y {
		row_clear(b, b.x, r.x + r.w, b.y)
		b.x = r.x
		b.y += 1
	}
	row_clear(b, b.x, x, y)
}

@(private)
row_clear :: proc "contextless" (b: ^Brush, from, to, y: int) {
	if from >= to {
		return
	}
	pixels := b.to.pixels[y * b.to.width + from:][:to - from]
	if c := b.clip; c.has_mask {
		mask := c.masks[c.mask + (y - c.of.y) * c.of.w + from - c.of.x:][:to - from]
		for &pixel, i in pixels {
			pixel = pixel & 0xFFFFFF | part_of(pixel >> 24, 255 - u32(mask[i])) << 24
		}
		return
	}
	for &pixel in pixels {
		pixel = 0
	}
}

@(private)
part_of :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	t := a * b + 128
	return (t + t >> 8) >> 8
}

@(private)
put :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
	b := (^Brush)(user_ptr)
	if b.mode in CLEARING {
		gap_clear(b, x, y)
		b.x = x + len(cover)
	}
	pixels := b.to.pixels[y * b.to.width + x:][:len(cover)]
	colors: []u32
	if b.paint.shade != nil {
		colors = b.raster.colors[:len(cover)]
		b.paint.shade(b.paint.user_ptr, x, y, colors)
	}
	color := b.paint.color
	for &pixel, i in pixels {
		if colors != nil {
			color = colors[i]
		}
		part := part_of(part_of(u32(cover[i]), u32(b.paint.alpha)), color >> 24)
		if b.mode != .Source_Over {
			pixel = mix(pixel, color, part, b.mode)
			continue
		}
		switch below := pixel >> 24; {
		case part == 0:
		case part == 255:  pixel = color | 0xFF000000
		case below == 0:   pixel = color & 0xFFFFFF | part << 24
		case below == 255: pixel = draw.blend_plain(pixel, color, part) | 0xFF000000
		case:              pixel = mix(pixel, color, part, .Source_Over)
		}
	}
}

// `part` of 255 of a color above a pixel. https://www.w3.org/TR/compositing-1/#generalformula
@(private)
mix :: proc "contextless" (below, color, part: u32, mode: Mode) -> u32 {
	a, b := f32(part) / 255, f32(below >> 24) / 255
	of_a, of_b := f32(1), 1 - a
	#partial switch mode {
	case .Source_In:        of_a, of_b = b, 0
	case .Source_Out:       of_a, of_b = 1 - b, 0
	case .Source_Atop:      of_a, of_b = b, 1 - a
	case .Destination_Over: of_a, of_b = 1 - b, 1
	case .Destination_In:   of_a, of_b = 0, a
	case .Destination_Out:  of_a, of_b = 0, 1 - a
	case .Destination_Atop: of_a, of_b = 1 - b, a
	case .Lighter:          of_a, of_b = 1, 1
	case .Copy:             of_a, of_b = 1, 0
	case .Xor:              of_a, of_b = 1 - b, 1 - a
	}
	all := min(a * of_a + b * of_b, 1)
	if all <= 0 {
		return 0
	}
	result := u32(all * 255 + 0.5) << 24
	for shift in ([3]u32{16, 8, 0}) {
		s, d := f32(color >> shift & 255) / 255, f32(below >> shift & 255) / 255
		if mode >= .Multiply {
			s = (1 - b) * s + b * blended(d, s, mode)
		}
		result |= u32(clamp((s * a * of_a + d * b * of_b) / all, 0, 1) * 255 + 0.5) << shift
	}
	return result
}

// https://www.w3.org/TR/compositing-1/#blendingseparable
@(private)
blended :: proc "contextless" (below, above: f32, mode: Mode) -> f32 {
	hard :: proc "contextless" (a, b: f32) -> f32 {
		return a * 2 * b if b <= 0.5 else a + (2 * b - 1) - a * (2 * b - 1)
	}
	b, s := below, above
	#partial switch mode {
	case .Multiply:    return b * s
	case .Screen:      return b + s - b * s
	case .Overlay:     return hard(s, b)
	case .Hard_Light:  return hard(b, s)
	case .Darken:      return min(b, s)
	case .Lighten:     return max(b, s)
	case .Color_Dodge: return 0 if b == 0 else 1 if s >= 1 else min(1, b / (1 - s))
	case .Color_Burn:  return 1 if b >= 1 else 0 if s <= 0 else 1 - min(1, (1 - b) / s)
	case .Difference:  return abs(b - s)
	case .Exclusion:   return b + s - 2 * b * s
	case .Soft_Light:
		if s <= 0.5 {
			return b - (1 - 2 * s) * b * (1 - b)
		}
		d := ((16 * b - 12) * b + 4) * b if b <= 0.25 else f32(math.sqrt(f64(b)))
		return b + (2 * s - 1) * (d - b)
	}
	return s
}

// -- Pictures --

// The `user_ptr` of `image_shade`
Image :: struct {
	pixels:               []u32,
	pitch, width, height: int,
	back:                 draw.Mat2D, // from the canvas to its pixels
	from, to:             [2]int, // the part that counts; what is beyond has the color of its edge
	is_pattern:           bool, // or it is clear, or begins again:
	repeats:              [2]bool,
	is_smooth:            bool,
}

@(private)
SAMPLES_MOST :: 8 // our choice: pixels in a row, and rows, that become one

image_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	s := (^Image)(user_ptr)
	m := s.back
	p := draw.mat2d_point(m, {f64(x) + 0.5, f64(y) + 0.5})
	step := [2]f64{m.a, m.b}
	wide, high := abs(m.a) + abs(m.c), abs(m.b) + abs(m.d) // what one pixel of the canvas stands for
	corner := p - 0.5
	is_exact := m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1 && corner.x == math.floor(corner.x) && corner.y == math.floor(corner.y)
	for &color in colors {
		defer p += step
		if !(abs(p.x) < 1e9 && abs(p.y) < 1e9) {
			color = 0
			continue
		}
		if is_exact || !s.is_smooth {
			color = pixel_at(s, int(math.floor(p.x)), int(math.floor(p.y)))
			continue
		}
		sum: [4]f32 // the colors times their alpha, and that
		add :: #force_inline proc "contextless" (sum: ^[4]f32, c: u32, part: f32) {
			a := f32(c >> 24) * part
			sum^ += {f32(c >> 16 & 255) * a, f32(c >> 8 & 255) * a, f32(c & 255) * a, a}
		}
		if wide > 1.5 || high > 1.5 {
			across, down := clamp(int(math.ceil(wide)), 1, SAMPLES_MOST), clamp(int(math.ceil(high)), 1, SAMPLES_MOST)
			part := 1 / f32(across * down)
			for j in 0 ..< down {
				v := int(math.floor(p.y + ((f64(j) + 0.5) / f64(down) - 0.5) * high))
				for i in 0 ..< across {
					add(&sum, pixel_at(s, int(math.floor(p.x + ((f64(i) + 0.5) / f64(across) - 0.5) * wide)), v), part)
				}
			}
		} else {
			u, v := math.floor(p.x - 0.5), math.floor(p.y - 0.5)
			fx, fy := f32(p.x - 0.5 - u), f32(p.y - 0.5 - v)
			column, row := int(u), int(v)
			add(&sum, pixel_at(s, column, row), (1 - fx) * (1 - fy))
			add(&sum, pixel_at(s, column + 1, row), fx * (1 - fy))
			add(&sum, pixel_at(s, column, row + 1), (1 - fx) * fy)
			add(&sum, pixel_at(s, column + 1, row + 1), fx * fy)
		}
		color = 0
		if sum[3] > 0 {
			color = u32(min(sum[3] + 0.5, 255)) << 24
			for shift, i in ([3]u32{16, 8, 0}) {
				color |= u32(min(sum[i] / sum[3] + 0.5, 255)) << shift
			}
		}
	}
}

@(private)
pixel_at :: #force_inline proc "contextless" (s: ^Image, x, y: int) -> u32 {
	at := [2]int{x, y}
	for &v, i in at {
		size := s.to[i] - s.from[i]
		switch {
		case size <= 0:       return 0
		case !s.is_pattern:   v = clamp(v, s.from[i], s.to[i] - 1)
		case s.repeats[i]:    v = s.from[i] + ((v - s.from[i]) % size + size) % size
		case v < s.from[i] || v >= s.to[i]: return 0
		}
	}
	return s.pixels[at.y * s.pitch + at.x]
}
