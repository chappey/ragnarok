#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:draw"
import "lib:dsa"
import "lib:math"

/*
Draws pages: the device of `page_walk` that wants all of it. Services 55.14

What is drawn goes right into the pixels of the caller, one thing over the other. What has to be put together first is
in layer.odin.
*/
// [doc:services/55#55]

RENDER_BYTES_GOOD  :: 24 << 20 // our choice: a picture as large as a page at 150 dpi keeps all its pixels
RENDER_BYTES_LEAST :: 12 << 20
WORK_RENDER        :: 1 << 30

// The bytes of the fonts of the system, which stand in for those that a file leaves out. Any of them can be nil.
Fonts :: struct {
	sans, serif, mono: []u8,
}

CELLS_MOST :: 4096 // our choice: glyphs that are kept as pixels
CELL_STEPS :: 4 // places within a pixel, each way
CELL_SIDE  :: 256 // pixels. Larger ones are drawn each time

// How much of each pixel a glyph covers. All zero: free
@(private)
Cell :: struct {
	key:           Cell_Key,
	at:            int, // in cell_bytes
	left, top:     i16, // from the pixel that the glyph stands on
	width, height: u16,
}

@(private)
Cell_Key :: struct {
	serial:     u32, // of the look, from 1 on
	code:       u32,
	a, b, c, d: f32,
	step:       [2]u8,
	_:          [6]u8, // so that no byte is left to chance
}

@(private)
Render :: struct {
	d:           ^Document,
	to:          draw.Surface,
	raster:      draw.Raster,
	path:        draw.Path, // of the page
	glyph:       draw.Path,
	text:        draw.Path, // of glyphs that become a clip, in pixels
	inner:       draw.Path, // of what the tiles of a pattern have in them
	/*
	One piece of memory for what no page needs all of: the masks of clips from the start on, the programs of fonts from
	the end back to `programs`, and a picture for as long as it is drawn in between. When fonts are in the way, they all
	go, and come back from the file if they are used again.
	*/
	shared:      []u8,
	programs:    int,
	programs_end: int, // where they go back to
	generation:  int, // of the programs
	looks:       [FONTS_MOST]Look,
	serial:      u32,
	system:      [3]System_Face,
	cells:       []Cell,
	cell_count:  int,
	cell_bytes:  []u8,
	cell_used:   int,
	gradient:    Gradient,
	tile:        Tile,
	under:       draw.Paint, // what is blended by `mode`
	mode:        Blend,
	stop:        proc "contextless" (user_ptr: rawptr) -> bool,
	user_ptr:    rawptr,
	is_stopped:  bool,
}

/*
Draws a page into `to`, on white. `scale` is pixels for a point, and `at` where the top left corner of the page
goes, which can be outside. The page is upright, as page_size has it. `memory` is aligned to 16 bytes and only used
during the call.

`stop` is asked every few milliseconds, and true ends it with .Stopped. It must not call anything else for the same
document. With .Stopped and .Too_Complex, what was drawn until then is there.
*/
page_render :: proc "contextless" (d: ^Document, page: int, to: draw.Surface, at: [2]int, scale: f32, fonts: ^Fonts, memory: []u8, stop: proc "contextless" (user_ptr: rawptr) -> bool = nil, user_ptr: rawptr = nil) -> Error {
	if page < 0 || page >= len(d.pages) {
		return .No_Page
	}
	if len(memory) < RENDER_BYTES_LEAST {
		return .Too_Large
	}
	size := page_size(d, page) * scale
	if !(scale > 0) || !(size.x < draw.SIDE_MOST * 8) || !(size.y < draw.SIDE_MOST * 8) {
		return .Too_Large
	}
	seen := draw.intersect(to.clip, {at.x, at.y, max(int(size.x + 0.5), 1), max(int(size.y + 0.5), 1)})
	if draw.is_empty(seen) {
		return .None
	}
	draw.fill(to, seen, BLANK | 0xFFFFFF)
	defer blanks_clear(to, seen)

	arena := dsa.Arena{memory = memory}
	r := (^Render)(raw_data(dsa.arena_push(&arena, size_of(Render), 16)))
	is_large := len(memory) >= 20 << 20
	edges := 64 << 10 if is_large else 24 << 10
	raster := dsa.arena_reserve(&arena, draw.raster_bytes(to.width, to.height, edges), 16)
	path_room(&arena, &r.path, 64 << 10 if is_large else 24 << 10)
	path_room(&arena, &r.glyph, 8 << 10)
	path_room(&arena, &r.text, 8 << 10)
	path_room(&arena, &r.inner, 8 << 10)
	r.cells = ([^]Cell)(raw_data(dsa.arena_push(&arena, CELLS_MOST * size_of(Cell), 16)))[:CELLS_MOST]
	r.cell_bytes = dsa.arena_reserve(&arena, 1 << 20, 16)
	r.shared = arena.memory[(arena.used + 15) &~ 15:]
	if raster == nil || !draw.raster_open(&r.raster, raster, to.width, to.height, edges) {
		return .Too_Large
	}
	r.d, r.to = d, to
	r.programs_end = len(r.shared) &~ 15
	r.programs = r.programs_end
	r.stop, r.user_ptr = stop, user_ptr
	r.raster.stop, r.raster.user_ptr = render_stop, r // one path can take seconds
	if fonts != nil {
		for bytes, i in ([3][]u8{fonts.sans, fonts.serif, fonts.mono}) {
			system_open(&r.system[i], bytes)
		}
	}
	device := Device {
		user_ptr  = r,
		glyph     = glyph_draw,
		path      = &r.path,
		paint     = path_paint,
		clip      = path_clip,
		shading   = shading_paint,
		picture   = picture_draw,
		text_over = text_clip,
		mask      = soft_mask,
		layer_begin = layer_begin,
		layer_end = layer_end,
		stop      = render_stop,
	}
	s := f64(scale)
	error := page_walk(d, page, device, {s, 0, 0, s, f64(at.x), f64(at.y)}, draw.clip_open(seen, r.shared[:r.programs]), WORK_RENDER)
	return .Stopped if r.is_stopped else error
}

@(private)
path_room :: proc "contextless" (arena: ^dsa.Arena, p: ^draw.Path, ops: int) {
	o := ([^]draw.Path_Op)(raw_data(dsa.arena_reserve(arena, ops * size_of(draw.Path_Op), 16)))[:ops]
	points := ([^][2]f64)(raw_data(dsa.arena_reserve(arena, ops * 2 * size_of([2]f64), 16)))[:ops * 2]
	p^ = draw.path_open(o, points)
}

@(private)
render_stop :: proc "contextless" (user_ptr: rawptr) -> bool {
	r := (^Render)(user_ptr)
	r.is_stopped ||= r.stop != nil && r.stop(r.user_ptr)
	return r.is_stopped
}

// For what takes long by itself. False if it has to end.
@(private)
render_goes_on :: proc "contextless" (r: ^Render, w: ^Walk) -> bool {
	return walk_goes_on(w)
}

// -- Paths --

@(private)
path_paint :: proc "contextless" (user_ptr: rawptr, w: ^Walk, is_filled, is_stroked: bool, rule: draw.Rule) {
	r := (^Render)(user_ptr)
	s := &w.states[w.depth]
	if is_filled && !is_stroked {
		shape_paint(r, w, s, &s.fill, w.device.path, s.ctm, rule)
	}
	if is_stroked {
		stroke := stroke_make(s, s.line_width)
		if is_filled {
			shape_both(r, w, s, w.device.path, s.ctm, rule, &stroke)
			return
		}
		shape_paint(r, w, s, &s.stroke, w.device.path, s.ctm, rule, &stroke)
	}
}

@(private)
stroke_make :: proc "contextless" (s: ^State, width: f64) -> draw.Stroke {
	return {
		width = width,
		least = 0.7, // our choice: what is thinner fades away
		cap   = draw.Cap(s.cap),
		join  = draw.Join(s.join),
		miter = s.miter,
		dash  = s.dash[:s.dash_count],
		phase = s.dash_phase,
	}
}

@(private)
path_clip :: proc "contextless" (user_ptr: rawptr, w: ^Walk, rule: draw.Rule) {
	r := (^Render)(user_ptr)
	s := &w.states[w.depth]
	clip_both(r, s, w.device.path, s.ctm, rule)
}

// What comes after a soft mask has to stay when that one goes.
@(private)
clip_both :: proc "contextless" (r: ^Render, s: ^State, p: ^draw.Path, m: Matrix, rule: draw.Rule) {
	clip_add(r, s, p, m, rule)
	if s.is_soft {
		soft := s.clip
		s.clip = s.hard
		s.clip.used = soft.used
		clip_add(r, s, p, m, rule)
		s.hard, soft.used = s.clip, s.clip.used
		s.clip = soft
	}
}

/*
A soft mask from the graphics state, 11.6.5.2: a form is drawn somewhere else, and its light, or how much of the ground
it hides, becomes a part of the clip. For the second it is drawn on white and on black, which says the same.
*/
@(private)
soft_mask :: proc "contextless" (user_ptr: rawptr, w: ^Walk, mask: Value) {
	r := (^Render)(user_ptr)
	d := r.d
	s := &w.states[w.depth]
	if s.is_soft {
		s.clip, s.is_soft = s.hard, false
	}
	form := get(d, mask, "G")
	if form.kind != .Stream || w.depth + 2 >= len(w.states) || w.form_depth == FORMS_MOST {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	form = hold(d, form)
	is_light := name_is(get(d, mask, "S"), "Luminosity")
	n: [6]f64
	m := s.ctm
	if numbers_get(d, get(d, form, "Matrix"), n[:]) == 6 {
		m = draw.mat2d_concat({n[0], n[1], n[2], n[3], n[4], n[5]}, m)
	}
	next := s.clip
	ground := [2]u32{0, 0xFFFFFF}
	if is_light {
		numbers: Numbers
		switch numbers_get(d, get(d, mask, "BC"), numbers[:]) { // by how many there are, as most spaces are plain ones
		case 1: ground[0] = level(numbers[0]) * 0x010101
		case 3: ground[0] = level(numbers[0]) << 16 | level(numbers[1]) << 8 | level(numbers[2])
		case 4: ground[0] = cmyk_color({f32(numbers[0]), f32(numbers[1]), f32(numbers[2]), f32(numbers[3])})
		}
	}
	levels: [256]u8 // what the transfer function makes of each
	transfer := hold(d, get(d, mask, "TR"))
	fs := Functions{d = d}
	for &out, i in levels {
		out = u8(i)
		numbers: Numbers
		if has_entries(transfer) && function_eval(&fs, transfer, {f64(i) / 255}, &numbers) > 0 {
			out = u8(level(numbers[0]))
		}
	}
	if ground[0] == 0 && levels[0] == 0 && numbers_get(d, get(d, form, "BBox"), n[:4]) == 4 {
		box := box_around(m, n[0], n[1], n[2], n[3])
		next.rect = draw.intersect(next.rect, box_pixels(box))
	}
	hard := s.clip
	if draw.is_empty(next.rect) {
		s.hard, s.is_soft = hard, true
		s.clip.rect.w = 0
		return
	}
	area := next.rect
	if !clip_room(r, &next) {
		return
	}
	count := area.w * area.h
	grounds := 1 if is_light else 2
	from := (next.used + 15) &~ 15
	bytes := count * grounds * size_of(u32)
	if from + bytes + 256 << 10 > r.programs {
		programs_drop(r)
		if from + bytes > r.programs {
			return // without it, as there is no room
		}
	}
	end, to := r.programs_end, r.to
	r.programs = (r.programs - bytes) &~ 15
	r.programs_end = r.programs
	pixels := ([^]u32)(raw_data(r.shared[r.programs:]))[:count * grounds]
	for i in 0 ..< grounds {
		into := pixels[i * count:][:count]
		blanks_fill(into, ground[i])
		// The first pixel is where it would be on the page.
		r.to = {pixels = intrinsics.ptr_offset(([^]u32)(raw_data(into)), -(area.y * area.w + area.x)), pitch = area.w, width = area.x + area.w, height = area.y + area.h, clip = area}
		clip := draw.clip_open(area, r.shared[:r.programs])
		clip.used = from
		w.depth += 1
		w.states[w.depth] = state_new(s.ctm, clip)
		form_walk(w, form, w.resources)
		w.depth -= 1
	}
	r.to = to
	r.programs_end = end
	programs_drop(r)
	charge(d, count)
	out := next.masks[next.mask:next.used]
	for &b, i in out {
		b = 255
		if hard.has_mask {
			b = hard.masks[hard.mask + (area.y + i / area.w - hard.of.y) * hard.of.w + area.x + i % area.w - hard.of.x]
		}
		value: u32
		if is_light {
			value = ((pixels[i] >> 16 & 0xFF) * 77 + (pixels[i] >> 8 & 0xFF) * 151 + (pixels[i] & 0xFF) * 28) >> 8
		} else {
			value = 255 - min((pixels[count + i] >> 8 & 0xFF) - min(pixels[i] >> 8 & 0xFF, pixels[count + i] >> 8 & 0xFF), 255)
		}
		b = u8((u32(b) * u32(levels[value]) + 127) / 255)
	}
	s.hard, s.clip, s.is_soft = hard, next, true
}

@(private)
clip_add :: proc "contextless" (r: ^Render, s: ^State, p: ^draw.Path, m: Matrix, rule: draw.Rule) {
	if p.op_count == 0 {
		s.clip.rect.w = 0 // a path without anything has nothing inside
		return
	}
	s.clip.masks = r.shared[:r.programs]
	error := draw.clip_path(&r.raster, &s.clip, p, m, rule)
	if error == .No_Room && r.programs < r.programs_end {
		programs_drop(r)
		s.clip.masks = r.shared[:r.programs]
		draw.clip_path(&r.raster, &s.clip, p, m, rule)
	}
	charge(r.d, r.raster.work + s.clip.rect.w * s.clip.rect.h / 16)
}

// Leaves only what a stroke covers.
@(private)
clip_stroke :: proc "contextless" (r: ^Render, s: ^State, p: ^draw.Path, m: Matrix, stroke: ^draw.Stroke) {
	next := s.clip
	if !clip_room(r, &next) {
		return
	}
	draw.path_stroke_cover(&r.raster, &s.clip, p, m, stroke, clip_keep, rawptr(&next))
	charge(r.d, r.raster.work)
	s.clip = next
}

// Gives a clip a mask of its own for all of its rectangle, all 0 at first.
@(private)
clip_room :: proc "contextless" (r: ^Render, c: ^draw.Clip) -> bool {
	bytes := c.rect.w * c.rect.h
	if bytes <= 0 {
		return false
	}
	if bytes > r.programs - c.used {
		programs_drop(r)
		if bytes > r.programs - c.used {
			return false
		}
	}
	c.masks = r.shared[:r.programs]
	c.mask, c.of, c.has_mask = c.used, c.rect, true
	c.used += bytes
	intrinsics.mem_zero(raw_data(c.masks[c.mask:]), bytes)
	charge(r.d, bytes / 16)
	return true
}

@(private)
clip_keep :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
	c := (^draw.Clip)(user_ptr)
	copy(c.masks[c.mask + (y - c.of.y) * c.of.w + x - c.of.x:], cover)
}

@(private)
programs_drop :: proc "contextless" (r: ^Render) {
	r.programs = r.programs_end
	r.generation += 1
}

@(private)
Ink_Kind :: enum u8 {
	Nothing,
	Paint,
	Tiles,
}

// Says how to paint with an ink. 11.3.5 and 8.7
@(private)
ink_paint :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, ink: ^Ink, paint: ^draw.Paint) -> Ink_Kind {
	paint^ = {color = ink.color, alpha = u8(ink.alpha * s.group * 255 + 0.5)}
	if paint.alpha == 0 || ink.pattern.kind == .Null {
		return .Nothing
	}
	if ink.pattern.kind != .None {
		pattern := resolve(r.d, ink.pattern)
		if integer(get(r.d, pattern, "PatternType")) == 1 {
			return .Tiles
		}
		m := MATRIX_ONE
		n: [6]f64
		if numbers_get(r.d, get(r.d, pattern, "Matrix"), n[:]) == 6 {
			m = {n[0], n[1], n[2], n[3], n[4], n[5]}
		}
		if !gradient_make(r, w, find(r.d, pattern, "Shading"), draw.mat2d_concat(m, w.base), true) {
			return .Nothing
		}
		paint.shade, paint.user_ptr = gradient_shade, &r.gradient
	}
	blend_add(r, s, paint)
	return .Paint
}

@(private)
blend_add :: proc "contextless" (r: ^Render, s: ^State, paint: ^draw.Paint) {
	if mode := s.blend if s.blend != .Normal else s.group_mode; mode != .Normal {
		r.under, r.mode = paint^, mode
		paint.shade, paint.user_ptr = blend_shade, r
	}
}

// The shape is a path, filled, or stroked if there is a stroke.
@(private)
shape_paint :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, ink: ^Ink, p: ^draw.Path, m: Matrix, rule: draw.Rule, stroke: ^draw.Stroke = nil) {
	paint: draw.Paint
	switch ink_paint(r, w, s, ink, &paint) {
	case .Nothing:
	case .Paint:
		if stroke != nil {
			draw.path_stroke(&r.raster, r.to, &s.clip, p, m, stroke, &paint)
			charge(r.d, r.raster.work)
		} else {
			shape_fill(r, &s.clip, p, m, rule, &paint)
		}
	case .Tiles:
		state := s^
		if stroke == nil {
			clip_add(r, &state, p, m, rule)
		} else {
			clip_stroke(r, &state, p, m, stroke)
		}
		tiles_paint(r, w, &state, ink)
	}
}

// One with too many edges is done in stripes, each of which has fewer.
@(private)
shape_fill :: proc "contextless" (r: ^Render, clip: ^draw.Clip, p: ^draw.Path, m: Matrix, rule: draw.Rule, paint: ^draw.Paint, depth := 0) {
	STRIPES_MOST :: 6 // our choice: halves of halves
	error := draw.path_fill(&r.raster, r.to, clip, p, m, rule, paint)
	if !charge(r.d, r.raster.work) || error != .Too_Complex || depth == STRIPES_MOST || clip.rect.h < 2 {
		return
	}
	if render_stop(r) { // each half goes through all of the path again
		r.d.work = 0
		return
	}
	half := clip.rect.h / 2
	upper, lower := clip^, clip^
	upper.rect.h = half
	lower.rect.y += half
	lower.rect.h -= half
	shape_fill(r, &upper, p, m, rule, paint, depth + 1)
	shape_fill(r, &lower, p, m, rule, paint, depth + 1)
}

// -- Blend modes --

// Works out the colors by what is there already, and leaves the rest to who mixes them.
@(private)
blend_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	r := (^Render)(user_ptr)
	if r.under.shade != nil {
		r.under.shade(r.under.user_ptr, x, y, colors)
	} else {
		for &color in colors {
			color = 0xFF000000 | r.under.color
		}
	}
	for &color, i in colors {
		color = blend_color(r.mode, r.to.pixels[y * r.to.pitch + x + i], color)
	}
}

// Tables 136 and 137, where 255 is 1
@(private)
blend_level :: proc "contextless" (mode: Blend, b, s: int) -> int {
	switch mode {
	case .Normal:      return s
	case .Multiply:    return b * s / 255
	case .Screen:      return b + s - b * s / 255
	case .Overlay:     return blend_level(.Hard_Light, s, b)
	case .Darken:      return min(b, s)
	case .Lighten:     return max(b, s)
	case .Color_Dodge: return 0 if b == 0 else 255 if s == 255 else min(255, b * 255 / (255 - s))
	case .Color_Burn:  return 255 if b == 255 else 0 if s == 0 else 255 - min(255, (255 - b) * 255 / s)
	case .Hard_Light:  return b * 2 * s / 255 if s < 128 else b + 2 * s - 255 - b * (2 * s - 255) / 255
	case .Soft_Light:
		x, y := f64(b) / 255, f64(s) / 255
		if y <= 0.5 {
			x -= (1 - 2 * y) * x * (1 - x)
		} else {
			curve := ((16 * x - 12) * x + 4) * x if x <= 0.25 else math.sqrt(x)
			x += (2 * y - 1) * (curve - x)
		}
		return clamp(int(x * 255 + 0.5), 0, 255)
	case .Difference:  return abs(b - s)
	case .Exclusion:   return b + s - 2 * b * s / 255
	}
	return s
}

// -- Text --

@(private)
text_clip :: proc "contextless" (user_ptr: rawptr, w: ^Walk) {
	r := (^Render)(user_ptr)
	if r.text.op_count > 0 { // 9.3.6
		clip_both(r, &w.states[w.depth], &r.text, MATRIX_ONE, .Non_Zero)
		draw.path_clear(&r.text)
	}
}

@(private)
glyph_draw :: proc "contextless" (user_ptr: rawptr, g: ^Glyph) {
	r := (^Render)(user_ptr)
	w, s := g.walk, g.state
	if g.font.is_type3 || s.mode == 3 {
		return
	}
	m := g.matrix_
	size := math.sqrt(abs(m.a * m.d - m.b * m.c))
	reach := 8 * max(abs(m.a), abs(m.b), abs(m.c), abs(m.d)) + 2 // no glyph is that large
	seen := s.clip.rect
	if !(reach < 1e6) || m.e + reach < f64(seen.x) || m.f + reach < f64(seen.y) || m.e - reach > f64(seen.x + seen.w) || m.f - reach > f64(seen.y + seen.h) || draw.is_empty(seen) {
		return
	}
	look := look_of(r, w, s, g.font)
	paint: draw.Paint
	if s.mode == 0 && size < CELL_SIDE && ink_paint(r, w, s, &s.fill, &paint) != .Tiles {
		if paint.alpha == 0 || s.fill.pattern.kind == .Null || cell_draw(r, s, look, g, m, &paint) {
			return
		}
	}
	draw.path_clear(&r.glyph)
	to_unit, ok := look_outline(r, look, g, &r.glyph)
	if !ok || r.glyph.op_count == 0 {
		return
	}
	m = draw.mat2d_concat(to_unit, m)
	switch s.mode {
	case 0, 4: shape_paint(r, w, s, &s.fill, &r.glyph, m, .Non_Zero)
	}
	switch s.mode {
	case 1, 2, 5, 6:
		// The width and the dashes are in the coordinates of the page, and the path in those of the glyph.
		scale := draw.mat2d_size(s.ctm) / draw.mat2d_size(m)
		stroke := stroke_make(s, s.line_width * scale)
		dashes := s.dash
		for &length in dashes[:s.dash_count] {
			length *= scale
		}
		stroke.dash = dashes[:s.dash_count]
		stroke.phase *= scale
		if s.mode == 2 || s.mode == 6 {
			shape_both(r, w, s, &r.glyph, m, .Non_Zero, &stroke)
		} else {
			shape_paint(r, w, s, &s.stroke, &r.glyph, m, .Non_Zero, &stroke)
		}
	}
	if s.mode >= 4 {
		draw.path_append(&r.text, &r.glyph, m)
	}
}

@(private)
Cell_Room :: struct {
	bytes: []u8,
	width: int,
}

// Draws a glyph from those that are kept, or keeps it. False if it is too large for that.
@(private)
cell_draw :: proc "contextless" (r: ^Render, s: ^State, look: ^Look, g: ^Glyph, m: Matrix, paint: ^draw.Paint) -> bool {
	x, y := math.floor(m.e * CELL_STEPS + 0.5), math.floor(m.f * CELL_STEPS + 0.5)
	pixel := [2]int{int(x) >> 2, int(y) >> 2}
	#assert(CELL_STEPS == 4)
	key := Cell_Key {
		serial = look.serial,
		code   = g.code,
		a      = f32(m.a),
		b      = f32(m.b),
		c      = f32(m.c),
		d      = f32(m.d),
		step   = {u8(int(x) & 3), u8(int(y) & 3)},
	}
	bytes := transmute([size_of(Cell_Key)]u8)key
	slot := int(dsa_hash(bytes[:]) >> 7 % CELLS_MOST)
	for r.cells[slot].key.serial != 0 && r.cells[slot].key != key {
		slot = (slot + 1) % CELLS_MOST
	}
	cell := &r.cells[slot]
	if cell.key.serial == 0 {
		draw.path_clear(&r.glyph)
		to_unit, ok := look_outline(r, look, g, &r.glyph)
		place := draw.mat2d_concat(to_unit, Matrix{m.a, m.b, m.c, m.d, f64(key.step.x) / CELL_STEPS, f64(key.step.y) / CELL_STEPS})
		box: draw.Rect
		if ok && r.glyph.op_count > 0 {
			box, _ = draw.path_bounds(&r.glyph, place)
		}
		if box.w > CELL_SIDE || box.h > CELL_SIDE || abs(box.x) > 1 << 14 || abs(box.y) > 1 << 14 {
			return false
		}
		count := max(box.w * box.h, 0)
		if r.cell_count >= CELLS_MOST * 3 / 4 || r.cell_used + count > len(r.cell_bytes) {
			intrinsics.mem_zero(raw_data(r.cells), len(r.cells) * size_of(Cell))
			r.cell_count, r.cell_used = 0, 0
			cell = &r.cells[int(dsa_hash(bytes[:]) >> 7 % CELLS_MOST)]
		}
		room := Cell_Room{r.cell_bytes[r.cell_used:][:count], box.w}
		cell^ = {key = key, at = r.cell_used, left = i16(box.x), top = i16(box.y), width = u16(max(box.w, 0)), height = u16(max(box.h, 0))}
		r.cell_count += 1
		r.cell_used += count
		if count > 0 {
			intrinsics.mem_zero(raw_data(room.bytes), count)
			place.e -= f64(box.x)
			place.f -= f64(box.y)
			clip := draw.clip_open({0, 0, box.w, box.h}, nil)
			draw.path_cover(&r.raster, &clip, &r.glyph, place, .Non_Zero, proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
				room := (^Cell_Room)(user_ptr)
				copy(room.bytes[y * room.width + x:], cover)
			}, rawptr(&room))
		}
		charge(r.d, 2000 + count)
	}
	if cell.width > 0 && cell.height > 0 {
		width, height := int(cell.width), int(cell.height)
		charge(r.d, width * height / 4)
		draw.mask_paint(&r.raster, r.to, &s.clip, pixel.x + int(cell.left), pixel.y + int(cell.top), r.cell_bytes[cell.at:][:width * height], width, height, paint)
	}
	return true
}
