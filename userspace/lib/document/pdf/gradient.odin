#+vet !unused-procedures
package lib_pdf

import "lib:draw"
import "lib:dsa"
import "lib:math"

/*
Patterns, 8.7. A gradient along a line or between circles is worked out for each pixel. The other kinds of shadings,
from triangles and patches, are a stand-in: one color from the middle.
*/

GRADIENT_STEPS :: 256 // our choice: colors along the way

@(private)
Gradient :: struct {
	key:        Value, // what it was made of, as a text can ask for the same one for each letter
	key_matrix: Matrix,
	is_pattern: bool, // and not of the operator sh, for which some entries do not count
	kind:       int, // the number that 8.7.4.5 has for it: 2, 3, or 0 for one color
	back:       Matrix, // from pixels
	from, to:   [3]f64, // x, y and the radius
	extend:     [2]bool,
	limits:     [4]f64, // the least and most x, and y, of triangles and patches
	has_limits: bool,
	box:        [4]f64, // the same, but nothing is outside of it, not even the ground
	has_box:    bool,
	ground:     u32, // 0xAARRGGBB, where the gradient is not
	colors:     [GRADIENT_STEPS]u32,
}

@(private)
gradient_make :: proc "contextless" (r: ^Render, w: ^Walk, given: Value, m: Matrix, is_pattern: bool) -> bool {
	d, g := r.d, &r.gradient
	if g.key.kind == .Reference && g.key.number == given.number && given.kind == .Reference && g.key_matrix == m && g.is_pattern == is_pattern {
		return true
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	shading := hold(d, resolve(d, given))
	if !has_entries(shading) {
		return false
	}
	g.key, g.key_matrix, g.is_pattern = {}, m, is_pattern
	ok: bool
	if g.back, ok = draw.mat2d_invert(m); !ok {
		return false
	}
	space := (^Space)(raw_data(dsa.arena_reserve(&d.arena, size_of(Space), 16)))
	if space == nil || !space_read(d, find(d, shading, "ColorSpace"), w.resources, space) {
		return false
	}
	fs := (^Functions)(raw_data(dsa.arena_push(&d.arena, size_of(Functions), 16)))
	if fs == nil {
		return false
	}
	fs.d = d
	function := hold(d, get(d, shading, "Function"))
	domain := [4]f64{0, 1, 0, 1}
	kind := integer(get(d, shading, "ShadingType"))
	n: [6]f64
	count := numbers_get(d, get(d, shading, "Coords"), n[:])
	g.kind, g.has_limits = 0, false
	switch {
	case kind == 2 && count == 4: g.kind, g.from, g.to = 2, {n[0], n[1], 0}, {n[2], n[3], 0}
	case kind == 3 && count == 6: g.kind, g.from, g.to = 3, {n[0], n[1], max(n[2], 0)}, {n[3], n[4], max(n[5], 0)}
	}
	if kind <= 3 {
		numbers_get(d, get(d, shading, "Domain"), domain[:])
	} else if decode := get(d, shading, "Decode"); decode.kind == .Array { // of x and y first, and then of the colors
		at := 0
		for i in 0 ..< 6 {
			v := item_get(d, decode, &at) or_break
			if i >= 4 {
				domain[i - 4] = v.number
			} else {
				g.limits[i], g.has_limits = v.number, true
			}
		}
	}
	g.extend = false
	at := 0
	extend := get(d, shading, "Extend")
	for &e in g.extend {
		v := item_get(d, extend, &at) or_break
		e = is_true(v)
	}
	for &color, i in g.colors {
		if g.kind == 0 && i > 0 {
			color = g.colors[0]
			continue
		}
		part := f64(i) / (GRADIENT_STEPS - 1) if g.kind != 0 else 0.5
		t := [2]f64{domain[0] + part * (domain[1] - domain[0]), domain[2] + part * (domain[3] - domain[2])}
		numbers: Numbers
		have := 0
		if function.kind != .None {
			have = function_eval(fs, function, t[:2 if kind == 1 else 1], &numbers)
		}
		if have == 0 {
			color = 0xFFC0C0C0
			continue
		}
		color = 0xFF000000 | space_color(fs, space, numbers[:have])
	}
	g.ground, g.has_box = 0, false
	if is_pattern { // sh has it in its clip
		if b := &g.box; numbers_get(d, get(d, shading, "BBox"), b[:]) == 4 {
			b^ = {min(b[0], b[2]), max(b[0], b[2]), min(b[1], b[3]), max(b[1], b[3])}
			g.has_box = true
		}
		numbers: Numbers
		if have := numbers_get(d, get(d, shading, "Background"), numbers[:]); have > 0 {
			g.ground = 0xFF000000 | space_color(fs, space, numbers[:have])
		}
	}
	g.key = given
	return true
}

@(private)
gradient_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	g := (^Gradient)(user_ptr)
	defer if g.has_box {
		p := draw.mat2d_point(g.back, {f64(x) + 0.5, f64(y) + 0.5})
		for &color in colors {
			if p.x < g.box[0] || p.x > g.box[1] || p.y < g.box[2] || p.y > g.box[3] {
				color = 0
			}
			p += {g.back.a, g.back.b}
		}
	}
	if g.kind == 0 {
		p, l := draw.mat2d_point(g.back, {f64(x) + 0.5, f64(y) + 0.5}), g.limits
		for &color in colors {
			color = g.colors[0] if !g.has_limits || (p.x >= l[0] && p.x <= l[1] && p.y >= l[2] && p.y <= l[3]) else g.ground
			p += {g.back.a, g.back.b}
		}
		return
	}
	way := g.to - g.from
	p := draw.mat2d_point(g.back, {f64(x) + 0.5, f64(y) + 0.5}) - g.from.xy
	step := [2]f64{g.back.a, g.back.b}
	square := way.x * way.x + way.y * way.y
	a := square - way.z * way.z
	for &color in colors {
		t: f64
		ok := true
		if g.kind == 2 { // 8.7.4.5.3
			ok = square > 0
			t = (p.x * way.x + p.y * way.y) / square if ok else 0
		} else { // 8.7.4.5.4: the largest t of the circles that go through here
			b := p.x * way.x + p.y * way.y + g.from.z * way.z
			c := p.x * p.x + p.y * p.y - g.from.z * g.from.z
			t, ok = circle_find(g, a, b, c)
		}
		if ok && (t != t || (t < 0 && !g.extend[0]) || (t > 1 && !g.extend[1])) {
			ok = false
		}
		color = g.colors[int(clamp(t, 0, 1) * (GRADIENT_STEPS - 1) + 0.5)] if ok else g.ground
		p += step
	}
}

@(private)
circle_find :: proc "contextless" (g: ^Gradient, a, b, c: f64) -> (t: f64, ok: bool) {
	tries: [2]f64
	if abs(a) < 1e-9 {
		if b == 0 {
			return
		}
		tries = c / (2 * b)
	} else {
		root := b * b - a * c
		if root < 0 {
			return
		}
		root = math.sqrt(root)
		tries = {(b + root) / a, (b - root) / a}
		if tries[0] < tries[1] {
			tries = tries.yx
		}
	}
	for one in tries {
		if (one < 0 && !g.extend[0]) || (one > 1 && !g.extend[1]) || g.from.z + one * (g.to.z - g.from.z) < 0 {
			continue
		}
		return one, true
	}
	return
}

// The operator sh, which fills all that can be seen. 8.7.4.2
@(private)
shading_paint :: proc "contextless" (user_ptr: rawptr, w: ^Walk, shading: Value) {
	r := (^Render)(user_ptr)
	s := &w.states[w.depth]
	paint := draw.Paint{alpha = u8(s.fill.alpha * s.group * 255 + 0.5)}
	if paint.alpha == 0 || draw.is_empty(s.clip.rect) || !gradient_make(r, w, shading, s.ctm, false) {
		return
	}
	paint.shade, paint.user_ptr = gradient_shade, &r.gradient
	blend_add(r, s, &paint)
	clip := s.clip
	draw.path_clear(&r.glyph)
	n: [4]f64
	if numbers_get(r.d, get(r.d, resolve(r.d, shading), "BBox"), n[:]) == 4 {
		draw.path_rect(&r.glyph, n[0], n[1], n[2] - n[0], n[3] - n[1])
		shape_fill(r, &clip, &r.glyph, s.ctm, .Non_Zero, &paint)
		return
	}
	draw.path_rect(&r.glyph, f64(clip.rect.x), f64(clip.rect.y), f64(clip.rect.w), f64(clip.rect.h))
	shape_fill(r, &clip, &r.glyph, MATRIX_ONE, .Non_Zero, &paint)
}

// -- Tiles, 8.7.3 --

TILES_MOST     :: 16 // our choice: with more, one is drawn, and then copied
TILE_SIDE_MOST :: 1024

// One cell of a pattern as pixels
@(private)
Tile :: struct {
	back:          Matrix, // from pixels to cells
	width, height: int,
	white, black:  []u32, // the same drawn on both, which gives away how much of the ground it lets through
}

// Fills what the clip of the state leaves.
@(private)
tiles_paint :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, ink: ^Ink) {
	d := r.d
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	pattern := hold(d, resolve(d, ink.pattern))
	resources := hold(d, get(d, pattern, "Resources"))
	n, box: [6]f64
	m := w.base
	if numbers_get(d, get(d, pattern, "Matrix"), n[:]) == 6 {
		m = draw.mat2d_concat({n[0], n[1], n[2], n[3], n[4], n[5]}, m)
	}
	step := [2]f64{abs(get(d, pattern, "XStep").number), abs(get(d, pattern, "YStep").number)}
	back, ok := draw.mat2d_invert(m)
	if !ok || draw.is_empty(s.clip.rect) || numbers_get(d, get(d, pattern, "BBox"), box[:4]) != 4 {
		return
	}
	low, high := [2]f64{min(box[0], box[2]), min(box[1], box[3])}, [2]f64{max(box[0], box[2]), max(box[1], box[3])}
	for &one, i in step {
		if one < 1e-3 {
			one = max(high[i] - low[i], 1e-3)
		}
	}
	seen := s.clip.rect
	area := box_around(back, f64(seen.x), f64(seen.y), f64(seen.x + seen.w), f64(seen.y + seen.h))
	first := [2]f64{math.floor((f64(area.x0) - high.x) / step.x), math.floor((f64(area.y0) - high.y) / step.y)}
	last := [2]f64{math.ceil((f64(area.x1) - low.x) / step.x), math.ceil((f64(area.y1) - low.y) / step.y)}
	is_stencil := integer(get(d, pattern, "PaintType")) == 2
	state := state_new(m, s.clip)
	if is_stencil {
		state.fill.color, state.stroke.color = ink.color, ink.color
	}
	base, path := w.base, w.device.path
	w.device.path = &r.inner // the other one may still be needed for a stroke
	defer w.base, w.device.path = base, path
	draw_all :: proc "contextless" (w: ^Walk, state: ^State, m: Matrix, first, last, step: [2]f64, pattern, resources: Value, box: []f64, is_stencil: bool) {
		// Counted apart, as adding 1 to a number over 2^53 leaves it as it is. Both are at most TILES_MOST
		columns, rows := int(last.x - first.x) + 1, int(last.y - first.y) + 1
		for row in 0 ..< rows {
			for column in 0 ..< columns {
				if !charge(w.d, 64) {
					return
				}
				state.ctm = draw.mat2d_concat({1, 0, 0, 1, (first.x + f64(column)) * step.x, (first.y + f64(row)) * step.y}, m)
				w.base = state.ctm
				inner_walk(w, state, pattern, resources, box, is_stencil)
			}
		}
	}
	if (last.x - first.x + 1) * (last.y - first.y + 1) <= TILES_MOST {
		state.group = ink.alpha * s.group
		state.group_mode = s.blend if s.blend != .Normal else s.group_mode
		draw_all(w, &state, m, first, last, step, pattern, resources, box[:4], is_stencil)
		return
	}

	across, down := math.sqrt(m.a * m.a + m.b * m.b) * step.x, math.sqrt(m.c * m.c + m.d * m.d) * step.y
	width, height := clamp(int(across + 0.5), 1, min(TILE_SIDE_MOST, r.raster.width)), clamp(int(down + 0.5), 1, min(TILE_SIDE_MOST, r.raster.height))
	bytes := width * height * size_of(u32)
	from := (s.clip.used + 15) &~ 15
	if from + 2 * bytes + 1 << 20 > r.programs {
		programs_drop(r)
		if from + 2 * bytes > r.programs {
			return
		}
	}
	r.programs = (r.programs - 2 * bytes) &~ 15
	outer, end := r.tile, r.programs_end
	r.programs_end = r.programs
	r.tile = {width = width, height = height}
	pixels := ([^]u32)(raw_data(r.shared[r.programs:]))
	r.tile.white, r.tile.black = pixels[:width * height], pixels[width * height:][:width * height]
	tile := r.tile
	to := r.to
	to_cell := Matrix{f64(width) / step.x, 0, 0, f64(height) / step.y, -low.x * f64(width) / step.x, -low.y * f64(height) / step.y}
	// What reaches over the edge of the cell comes in at the other side.
	reach := [2]f64{math.ceil((high.x - low.x) / step.x - 1e-6) - 1, math.ceil((high.y - low.y) / step.y - 1e-6) - 1}
	for ground in ([2]u32{0xFFFFFF, 0}) {
		into := tile.white if ground != 0 else tile.black
		blanks_fill(into, ground)
		r.to = draw.surface(raw_data(into), width, width, height)
		state.clip = draw.clip_open({0, 0, width, height}, r.shared[:r.programs])
		state.clip.used = from
		draw_all(w, &state, to_cell, {-min(reach.x, 3), -min(reach.y, 3)}, 0, step, pattern, resources, box[:4], is_stencil)
	}
	r.to = to
	r.tile = tile
	r.tile.back = draw.mat2d_concat(back, {1 / step.x, 0, 0, 1 / step.y, -low.x / step.x, -low.y / step.y})
	paint := draw.Paint{alpha = u8(ink.alpha * s.group * 255 + 0.5), shade = tile_shade, user_ptr = &r.tile}
	blend_add(r, s, &paint)
	draw.path_clear(&r.glyph)
	draw.path_rect(&r.glyph, f64(seen.x), f64(seen.y), f64(seen.w), f64(seen.h))
	shape_fill(r, &s.clip, &r.glyph, MATRIX_ONE, .Non_Zero, &paint)
	r.tile = outer
	r.programs_end = end
	programs_drop(r) // the fonts that came in after the pixels lie below them
}

@(private)
tile_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	t := (^Tile)(user_ptr)
	p := draw.mat2d_point(t.back, {f64(x) + 0.5, f64(y) + 0.5})
	for &color in colors {
		column := clamp(int((p.x - math.floor(p.x)) * f64(t.width)), 0, t.width - 1)
		row := clamp(int((p.y - math.floor(p.y)) * f64(t.height)), 0, t.height - 1)
		at := row * t.width + column
		white, black := t.white[at], t.black[at]
		alpha := 255 - clamp(int(white >> 8 & 0xFF) - int(black >> 8 & 0xFF), 0, 255)
		color = 0
		if alpha > 0 {
			color = u32(alpha) << 24
			for shift := uint(0); shift < 24; shift += 8 {
				color |= u32(min(int(black >> shift & 0xFF) * 255 / alpha, 255)) << shift
			}
		}
		p += {t.back.a, t.back.b}
	}
}

@(private)
box_paint :: proc "contextless" (r: ^Render, s: ^State, m: Matrix, color: u32) {
	paint := draw.Paint{color = color, alpha = 255}
	draw.path_clear(&r.glyph)
	draw.path_rect(&r.glyph, 0, 0, 1, 1)
	shape_fill(r, &s.clip, &r.glyph, m, .Non_Zero, &paint)
}
