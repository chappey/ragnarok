#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:draw"
import "lib:draw/image"
import "lib:dsa"
import "lib:math"

/*
Pictures, 8.9. They come row by row out of their filters and are made smaller on the way, so that one of any size
takes only the memory of what is seen of it. What cannot be read is a gray box, as a gap would look like nothing
was there.
*/

PICTURE_SIDE_MOST :: 1 << 16
UNREAD_COLOR      :: 0xD0D0D0 // our choice

// The rows of one, from the top. The memory of all of it lies on the arena of the document.
@(private)
Rows :: struct {
	d:             ^Document,
	fs:            Functions,
	stream:        Stream,
	input:         Input,
	jpeg:          ^image.Jpeg_Decoder,
	band:          []u32,
	band_rows:     int,
	band_at:       int,
	width, height: int,
	first:         int, // the column and row that is wanted first
	top:           int,
	next:          int, // the row that comes next
	is_over:       bool,
	is_mask:       bool, // all that counts is where it is
	bits, colors:  int, // of a sample, and samples of a pixel
	row:           []u8,
	decode:        [2 * FUNCTION_NUMBERS_MOST]f64,
	is_plain:      bool, // 8 bits as they are for the screen
	is_cal:        bool, // 8 bits of CalRGB, which go through these two
	light:         [3][256]f32,
	numbers:       [4096]u8, // of the screen, for a light
	table:         [256]u32, // for one color
	space:         Space,
	keyed:         int, // samples whose range is not seen. 8.9.6.4
	key:           [2 * FUNCTION_NUMBERS_MOST]f64,
	last:          [FUNCTION_NUMBERS_MOST]u16, // colors that repeat are worked out once
	last_color:    u32,
	has_last:      bool,
}

@(private)
Grid :: struct {
	pixels:        []u32, // 0xAARRGGBB
	alpha:         []u8, // or only this
	width, height: int,
	back:          Matrix, // from pixels of the surface to those of the grid
}

@(private)
Picture :: struct {
	color, mask:  Grid,
	smooth:       bool,
	paint:        draw.Paint, // what a mask is painted with
	has_paint:    bool,
}

// Not ok if it is something that nobody here can read.
@(private)
rows_open :: proc "contextless" (r: ^Rows, d: ^Document, dict: Value, data: []u8, resources: Value, is_mask: bool) -> bool {
	r.d = d
	r.fs.d = d
	r.width, r.height = integer(get_either(d, dict, "Width", "W")), integer(get_either(d, dict, "Height", "H"))
	if r.width < 1 || r.height < 1 || r.width > PICTURE_SIDE_MOST || r.height > PICTURE_SIDE_MOST {
		return false
	}
	raw := data
	is_sealed := false
	if data == nil {
		raw = stream_bytes(d, dict)
		is_sealed = stream_method(d, dict) != .None
		r.stream, _ = stream_open(d, dict)
	} else {
		r.stream = filters_open(d, dict, raw)
	}
	r.bits = integer(get_either(d, dict, "BitsPerComponent", "BPC"), 8)
	is_stencil := get_either(d, dict, "ImageMask", "IM")
	if is_true(is_stencil) {
		r.bits, r.is_mask = 1, true
	}
	space := get_either(d, dict, "ColorSpace", "CS")
	has_space := !r.is_mask && space.kind != .None && space_read(d, space, resources, &r.space)
	if !has_space {
		r.space.kind, r.space.count = .Gray, 1
	}
	#partial switch r.stream.codec {
	case .None:
	case .Dct:
		transform := integer(get(d, r.stream.parameters, "ColorTransform"), -1) // [spec:iso-32000#table-13]
		if is_sealed || get_either(d, dict, "Filter", "F").kind == .Array { // there may be others around it
			room := (len(d.arena.memory) - d.arena.used) / 2
			into := dsa.arena_reserve(&d.arena, room, 16)
			if into == nil {
				return false
			}
			count, whole := stream_load(d, &r.stream, into)
			if !whole {
				return false
			}
			raw = into[:count]
			d.arena.used -= room - count
		}
		r.jpeg = (^image.Jpeg_Decoder)(raw_data(dsa.arena_reserve(&d.arena, size_of(image.Jpeg_Decoder), 16)))
		if r.jpeg == nil {
			return false
		}
		picture, error := image.jpeg_open(r.jpeg, raw, transform, inks = true)
		if error != .None || picture.width > PICTURE_SIDE_MOST || picture.height > PICTURE_SIDE_MOST {
			return false
		}
		r.width, r.height, r.bits = picture.width, picture.height, 8
		if colors := 4 if image.jpeg_has_inks(r.jpeg) else 1 if picture.color == 0 else 3; colors != r.space.count {
			r.space.kind = .Cmyk if colors == 4 else .Gray if colors == 1 else .Rgb
			r.space.count, r.space.is_indexed, r.space.tint = colors, false, {}
			r.space.is_cal, r.space.is_none = false, false
		}
		band := dsa.arena_reserve(&d.arena, image.JPEG_BAND_ROWS * r.width * size_of(u32), 16)
		if band == nil {
			return false
		}
		r.band = ([^]u32)(raw_data(band))[:len(band) / size_of(u32)]
	case: return false
	}
	r.colors = r.space.count
	switch r.bits {
	case 1, 2, 4, 8, 16:
	case: return false
	}
	if r.colors < 1 || r.colors > FUNCTION_NUMBERS_MOST {
		return false
	}
	r.row = dsa.arena_reserve(&d.arena, (r.width * r.colors * r.bits + 7) / 8, 16)
	if r.row == nil {
		return false
	}
	r.input = {source = r.stream.source, document = d}

	// 8.9.5.2
	given := numbers_get(d, get_either(d, dict, "Decode", "D"), r.decode[:]) >= 2 * r.colors
	is_changed := false
	for i in 0 ..< r.colors {
		range := space_range(&r.space, i, r.bits)
		if given {
			is_changed ||= r.decode[2 * i] != range[0] || r.decode[2 * i + 1] != range[1]
		} else {
			r.decode[2 * i], r.decode[2 * i + 1] = range[0], range[1]
		}
	}
	if r.is_mask { // 8.9.6.2: what is 0 gets painted
		is_flipped := given && r.decode[0] > r.decode[1]
		r.table[0], r.table[1] = 0 if is_flipped else 0xFF000000, 0xFF000000 if is_flipped else 0
		return true
	}
	if keys := get(d, dict, "Mask"); keys.kind == .Array && !is_mask {
		if numbers_get(d, keys, r.key[:]) >= 2 * r.colors {
			r.keyed = r.colors
		}
	}
	r.is_plain = r.space.kind == .Rgb && !r.space.is_indexed && r.space.tint.kind == .None && !is_changed && r.bits == 8 && r.keyed == 0
	if r.is_plain && r.space.is_cal {
		r.is_plain, r.is_cal = false, true
		for &lights, i in r.light {
			for &light, number in lights {
				light = f32(math.pow(f64(number) / 255, r.space.gamma[i]))
			}
		}
		for &number, i in r.numbers {
			number = u8(level(light_number(f64(i) / (len(r.numbers) - 1))))
		}
	}
	if r.colors == 1 {
		steps := min(1 << uint(r.bits), 256)
		for i in 0 ..< steps {
			number := [1]f64{between(f64(i), 0, f64(steps - 1), r.decode[0], r.decode[1])}
			r.table[i] = 0xFF000000 | space_color(&r.fs, &r.space, number[:])
			if r.keyed != 0 && r.bits <= 8 && f64(i) >= r.key[0] && f64(i) <= r.key[1] {
				r.table[i] = 0
			}
		}
	}
	return true
}

@(private)
is_true :: proc "contextless" (v: Value) -> bool {
	return v.kind == .Bool && v.number == 1
}

// Makes row `y` as 0xAARRGGBB, from `first` on. Rows that are missing at the end cannot be seen.
@(private)
rows_take :: proc "contextless" (user_ptr: rawptr, y: int, into: []u32) {
	r := (^Rows)(user_ptr)
	wanted := y + r.top
	band: []u32
	for r.next <= wanted && !r.is_over {
		if r.jpeg != nil {
			if r.band_at >= r.band_rows {
				r.band_rows, _ = image.jpeg_band(r.jpeg, r.band)
				r.band_at = 0
				if r.band_rows == 0 || !charge(r.d, r.width * r.band_rows * 4) {
					r.is_over = true
					break
				}
			}
			band = r.band[r.band_at * r.width:][:r.width]
			r.band_at += 1
		} else if input_read(&r.input, r.row) < len(r.row) {
			r.is_over = true
			break
		}
		r.next += 1
	}
	if r.is_over {
		for &pixel in into {
			pixel = 0
		}
		return
	}
	charge(r.d, len(into))
	if r.jpeg != nil {
		if band == nil {
			return
		}
		if r.is_plain {
			for &pixel, x in into {
				pixel = 0xFF000000 | band[r.first + x]
			}
			return
		}
		// As if the bytes had come from any other filter
		for pixel, x in band {
			switch r.colors {
			case 1: r.row[x] = u8(pixel)
			case 4: intrinsics.unaligned_store((^u32be)(&r.row[4 * x]), u32be(pixel))
			case:   r.row[3 * x], r.row[3 * x + 1], r.row[3 * x + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
			}
		}
	}
	if r.colors == 1 {
		switch r.bits {
		case 8:
			for &pixel, x in into {
				pixel = r.table[r.row[r.first + x]]
			}
		case 16:
			for &pixel, x in into {
				pixel = r.table[r.row[2 * (r.first + x)]]
			}
		case:
			bits := uint(r.bits)
			for &pixel, x in into {
				at := uint(r.first + x) * bits
				pixel = r.table[r.row[at / 8] >> (8 - bits - at % 8) & (1 << bits - 1)]
			}
		}
		return
	}
	if r.is_plain {
		for &pixel, x in into {
			p := r.row[3 * (r.first + x):][:3]
			pixel = 0xFF000000 | u32(p[0]) << 16 | u32(p[1]) << 8 | u32(p[2])
		}
		return
	}
	if r.is_cal {
		most := f32(len(r.numbers) - 1)
		parts: [3][3]f32
		for &part, i in parts {
			part = {f32(r.space.light[i].x), f32(r.space.light[i].y), f32(r.space.light[i].z)} * most
		}
		for &pixel, x in into {
			p := r.row[3 * (r.first + x):][:3]
			light := parts[0] * r.light[0][p[0]] + parts[1] * r.light[1][p[1]] + parts[2] * r.light[2][p[2]]
			pixel = 0xFF000000
			for one, i in light {
				pixel |= u32(r.numbers[int(clamp(one, 0, most) + 0.5)]) << uint(16 - 8 * i)
			}
		}
		return
	}
	bits := uint(r.bits)
	most := f64(int(1) << bits - 1)
	for &pixel, x in into {
		samples: [FUNCTION_NUMBERS_MOST]u16
		for i in 0 ..< r.colors {
			at := uint((r.first + x) * r.colors + i) * bits
			samples[i] = u16(r.row[at / 8]) << 8 | u16(r.row[at / 8 + 1]) if bits == 16 else u16(r.row[at / 8] >> (8 - bits - at % 8) & (1 << bits - 1))
		}
		if r.has_last && samples == r.last {
			pixel = r.last_color
			continue
		}
		numbers: Numbers
		is_hidden := r.keyed != 0
		for i in 0 ..< r.colors {
			sample := f64(samples[i])
			is_hidden &&= sample >= r.key[2 * i] && sample <= r.key[2 * i + 1]
			numbers[i] = between(sample, 0, most, r.decode[2 * i], r.decode[2 * i + 1])
		}
		pixel = 0
		if !is_hidden {
			if r.space.tint.kind != .None {
				pixel = 0xFF000000 | space_color(&r.fs, &r.space, numbers[:r.colors])
			} else {
				pixel = 0xFF000000 | color_make(&r.space, numbers)
			}
		}
		r.last, r.last_color, r.has_last = samples, pixel, true
	}
}

/*
Takes in what is seen of a picture, not larger than it will be on the surface. `m` goes from the square with a side of
1 to there. The pixels stay in the shared memory, from `used` on.
*/
@(private)
grid_load :: proc "contextless" (r: ^Render, w: ^Walk, g: ^Grid, rows: ^Rows, m, back: Matrix, seen: draw.Rect, used: ^int, is_alpha: bool) -> bool {
	d := r.d
	area := box_around(back, f64(seen.x), f64(seen.y), f64(seen.x + seen.w), f64(seen.y + seen.h))
	width, height := f64(rows.width), f64(rows.height)
	x0 := clamp(int(math.floor(clamp(f64(area.x0), 0, 1) * width)) - 1, 0, rows.width - 1)
	x1 := clamp(int(math.ceil(clamp(f64(area.x1), 0, 1) * width)) + 1, x0 + 1, rows.width)
	y0 := clamp(int(math.floor(clamp(f64(area.y0), 0, 1) * height)) - 1, 0, rows.height - 1)
	y1 := clamp(int(math.ceil(clamp(f64(area.y1), 0, 1) * height)) + 1, y0 + 1, rows.height)
	from := [2]int{x1 - x0, y1 - y0}
	// The whole of it, and so also when it is only one or two pixels off
	across, down := math.sqrt(m.a * m.a + m.b * m.b) * f64(from.x) / width, math.sqrt(m.c * m.c + m.d * m.d) * f64(from.y) / height
	to := [2]int{clamp(int(across + 0.5), 1, from.x), clamp(int(down + 0.5), 1, from.y)}

	used^ = (used^ + 15) &~ 15
	each := 1 if is_alpha else size_of(u32)
	room := r.programs - used^
	if to.x * to.y * each > room * 7 / 8 && r.programs < r.programs_end {
		programs_drop(r)
		room = r.programs - used^
	}
	if room < 64 << 10 {
		return false
	}
	if total := to.x * to.y * each; total > room * 7 / 8 { // our choice, as a mask can come behind it
		part := math.sqrt(f64(room * 7 / 8) / f64(total))
		to = {max(int(f64(to.x) * part), 1), max(int(f64(to.y) * part), 1)}
		if to.x * to.y * each > room {
			return false
		}
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	memory := dsa.arena_reserve(&d.arena, image.scale_bytes(from, to) + to.x * size_of(u32), 4096)
	if memory == nil {
		return false
	}
	pixels := r.shared[used^:][:to.x * to.y * each]
	g.width, g.height = to.x, to.y
	if is_alpha {
		g.alpha = pixels
	} else {
		g.pixels = ([^]u32)(raw_data(pixels))[:to.x * to.y]
	}
	rows.first, rows.top = x0, y0
	line := ([^]u32)(raw_data(memory[image.scale_bytes(from, to):]))[:to.x]
	scaler: image.Scaler
	image.scale_begin(&scaler, from, to, raw_data(memory), rows_take, rows)
	for y in 0 ..< to.y {
		out := g.pixels[y * to.x:][:to.x] if !is_alpha else line
		if from == to {
			rows_take(rows, y, out)
		} else {
			image.scale_row(&scaler, y, out)
			charge(d, to.x * 4)
		}
		if is_alpha {
			alpha := g.alpha[y * to.x:][:to.x]
			if rows.is_mask {
				for pixel, x in line {
					alpha[x] = u8(pixel >> 24)
				}
			} else {
				for pixel, x in line { // where rows are missing all of it is seen
					alpha[x] = u8(pixel) if pixel >> 24 != 0 else 255
				}
			}
		}
		if !render_goes_on(r, w) {
			return false
		}
	}
	used^ += len(pixels)
	g.back = draw.mat2d_concat(back, {width * f64(to.x) / f64(from.x), 0, 0, height * f64(to.y) / f64(from.y), -f64(x0) * f64(to.x) / f64(from.x), -f64(y0) * f64(to.y) / f64(from.y)})
	return true
}

@(private)
picture_draw :: proc "contextless" (user_ptr: rawptr, w: ^Walk, dict: Value, data: []u8) {
	r := (^Render)(user_ptr)
	d := r.d
	s := &w.states[w.depth]
	m := draw.mat2d_concat({1, 0, 0, -1, 0, 1}, s.ctm) // from its top left on
	// One that stands straight goes to whole pixels, so that it is sharp, and stripes of one picture meet.
	snap :: proc "contextless" (at, size: ^f64) {
		low, high := math.floor(min(at^, at^ + size^) + 0.5), math.floor(max(at^, at^ + size^) + 0.5)
		high = max(high, low + 1)
		at^, size^ = high if size^ < 0 else low, low - high if size^ < 0 else high - low
	}
	is_straight := abs(m.b) + abs(m.c) < 0.01
	if is_straight {
		m.b, m.c = 0, 0
		snap(&m.e, &m.a)
		snap(&m.f, &m.d)
	} else if abs(m.a) + abs(m.d) < 0.01 {
		m.a, m.d = 0, 0
		snap(&m.e, &m.c)
		snap(&m.f, &m.b)
	}
	box := box_around(m, 0, 0, 1, 1)
	back, ok := draw.mat2d_invert(m)
	if !ok || !(abs(box.x0) < 1e8) || !(abs(box.x1) < 1e8) || !(abs(box.y0) < 1e8) || !(abs(box.y1) < 1e8) {
		return
	}
	x, y := int(math.floor(box.x0)), int(math.floor(box.y0))
	seen := draw.intersect(s.clip.rect, {x, y, int(math.ceil(box.x1)) - x, int(math.ceil(box.y1)) - y})
	if draw.is_empty(seen) {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	picture := (^Picture)(raw_data(dsa.arena_push(&d.arena, size_of(Picture), 16)))
	if picture == nil {
		return
	}
	is_stencil := is_true(get_either(d, dict, "ImageMask", "IM"))
	paint := draw.Paint{alpha = u8(s.fill.alpha * s.group * 255 + 0.5)}
	if is_stencil {
		switch ink_paint(r, w, s, &s.fill, &picture.paint) {
		case .Nothing: return
		case .Paint:   picture.has_paint = true
		case .Tiles:
			picture.paint, picture.has_paint = {color = 0x808080, alpha = 255}, true
			blend_add(r, s, &picture.paint)
		}
		paint.alpha, picture.paint.alpha = picture.paint.alpha, 255
	}
	if paint.alpha == 0 {
		return
	}
	used := s.clip.used
	load :: proc "contextless" (r: ^Render, w: ^Walk, g: ^Grid, dict: Value, data: []u8, m, back: Matrix, seen: draw.Rect, used: ^int, is_mask, is_alpha: bool) -> bool {
		temp := dsa.arena_temp_begin(&r.d.arena)
		defer dsa.arena_temp_end(temp)
		rows := (^Rows)(raw_data(dsa.arena_push(&r.d.arena, size_of(Rows), 16)))
		return rows != nil && rows_open(rows, r.d, dict, data, w.resources, is_mask) && grid_load(r, w, g, rows, m, back, seen, used, is_alpha)
	}
	if !load(r, w, &picture.mask if is_stencil else &picture.color, dict, data, m, back, seen, &used, false, is_stencil) {
		if d.work > 0 {
			box_paint(r, s, m, UNREAD_COLOR)
		}
		return
	}
	if !is_stencil {
		mask := hold(d, get(d, dict, "SMask")) // 11.6.5.3, and 8.9.6.3
		if mask.kind != .Stream {
			mask = hold(d, get(d, dict, "Mask"))
		}
		if mask.kind == .Stream && !load(r, w, &picture.mask, mask, nil, m, back, seen, &used, true, true) {
			picture.mask = {}
		}
	}
	/*
	8.9.5.3: a picture that gets much larger is made of squares, as those who draw a plan or a code with a few pixels
	want it, unless it asks for something else.
	*/
	grid := &picture.mask if is_stencil else &picture.color
	LARGER :: 3.0 // our choice
	picture.smooth = is_true(get_either(d, dict, "Interpolate", "I")) || draw.mat2d_size(grid.back) > 1 / LARGER
	paint.shade, paint.user_ptr = picture_shade, picture
	if !is_stencil { // the paint of a stencil has it already, and there is only one `r.under`
		blend_add(r, s, &paint)
	}
	draw.path_clear(&r.glyph)
	draw.path_rect(&r.glyph, 0, 0, 1, 1)
	charge(d, seen.w * seen.h / 2)
	shape_fill(r, &s.clip, &r.glyph, m, .Non_Zero, &paint)
}

@(private)
picture_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	p := (^Picture)(user_ptr)
	if p.has_paint {
		if p.paint.shade != nil {
			p.paint.shade(p.paint.user_ptr, x, y, colors)
		} else {
			for &color in colors {
				color = 0xFF000000 | p.paint.color
			}
		}
	} else {
		at := draw.mat2d_point(p.color.back, {f64(x) + 0.5, f64(y) + 0.5})
		step := [2]f64{p.color.back.a, p.color.back.b}
		if is_exact(&p.color, at) {
			row := p.color.pixels[clamp(int(at.y), 0, p.color.height - 1) * p.color.width:][:p.color.width]
			for &color, i in colors {
				color = row[clamp(int(at.x) + i, 0, len(row) - 1)]
			}
		} else {
			for &color in colors {
				color = grid_color(&p.color, at, p.smooth)
				at += step
			}
		}
	}
	if p.mask.alpha == nil {
		return
	}
	at := draw.mat2d_point(p.mask.back, {f64(x) + 0.5, f64(y) + 0.5})
	step := [2]f64{p.mask.back.a, p.mask.back.b}
	exact := is_exact(&p.mask, at)
	for &color in colors {
		alpha: u32
		if exact {
			alpha = u32(p.mask.alpha[clamp(int(at.y), 0, p.mask.height - 1) * p.mask.width + clamp(int(at.x), 0, p.mask.width - 1)])
		} else {
			alpha = grid_alpha(&p.mask, at, p.smooth)
		}
		color = color & 0xFFFFFF | (color >> 24 * alpha + 127) / 255 << 24
		at += step
	}
}

// Each pixel of the surface is one of the grid.
@(private)
is_exact :: proc "contextless" (g: ^Grid, at: [2]f64) -> bool {
	return g.back.a == 1 && g.back.b == 0 && g.back.d == 1 && abs(at.x - math.floor(at.x) - 0.5) < 0.01 && abs(at.y - math.floor(at.y) - 0.5) < 0.01
}

// The four pixels around a place, by their numbers, and how much each of them counts, of 256
@(private)
grid_near :: #force_inline proc "contextless" (g: ^Grid, at: [2]f64) -> (index: [4]int, weights: [4]u32) {
	x, y := at.x - 0.5, at.y - 0.5
	left, top := math.floor(x), math.floor(y)
	u, v := u32((x - left) * 16), u32((y - top) * 16)
	x0, x1 := clamp(int(left), 0, g.width - 1), clamp(int(left) + 1, 0, g.width - 1)
	y0, y1 := clamp(int(top), 0, g.height - 1) * g.width, clamp(int(top) + 1, 0, g.height - 1) * g.width
	return {y0 + x0, y0 + x1, y1 + x0, y1 + x1}, {(16 - u) * (16 - v), u * (16 - v), (16 - u) * v, u * v}
}

@(private)
grid_color :: proc "contextless" (g: ^Grid, at: [2]f64, smooth: bool) -> u32 {
	if !smooth {
		return g.pixels[clamp(int(at.y), 0, g.height - 1) * g.width + clamp(int(at.x), 0, g.width - 1)]
	}
	index, weights := grid_near(g, at)
	first := g.pixels[index[0]]
	even, odd, alpha: u32
	for i, n in index {
		pixel := g.pixels[i]
		if pixel >> 24 == 0 {
			pixel = first & 0xFFFFFF // it has no color to give
		}
		even += (pixel & 0xFF00FF) * weights[n]
		odd += (pixel >> 8 & 0xFF) * weights[n]
		alpha += pixel >> 24 * weights[n]
	}
	return alpha >> 8 << 24 | even >> 8 & 0xFF00FF | odd & 0xFF00
}

@(private)
grid_alpha :: proc "contextless" (g: ^Grid, at: [2]f64, smooth: bool) -> u32 {
	if !smooth {
		return u32(g.alpha[clamp(int(at.y), 0, g.height - 1) * g.width + clamp(int(at.x), 0, g.width - 1)])
	}
	index, weights := grid_near(g, at)
	sum: u32
	for i, n in index {
		sum += u32(g.alpha[i]) * weights[n]
	}
	return sum >> 8
}
