package page

import "lib:draw"
import "lib:dsa"
import "lib:web/css"

/*
Borders along a shape: https://drafts.csswg.org/css-borders-4/#border-shape
What is in such a box is drawn as if it had none, and what was there before is put back where the shape does not reach.
Left out: box shadows and outlines stay square, a border has the color of one side and no dashes, and nothing is drawn outside of
the border box.
*/

@(private = "file")
SHAPE_EDGES :: 4096 // our choice. With more of them the box stays square

@(private)
Shape_Cover :: struct {
	rect:         draw.Rect, // the pixels that it is of
	outer, inner: []u8, // how much of each lies inside of the outer edge of the border, and inside of the inner one
	before:       []u32,
}

// Keeps the pixels of `part` of a box as they are now, and works out how the shape covers them. `border` is its border box. All of it
// is in p.layers, for the caller to give back. Not ok without enough memory.
@(private)
shape_keep :: proc "contextless" (p: ^Page, to: draw.Surface, s: ^css.Style, border, part: draw.Rect) -> (cover: Shape_Cover, ok: bool) {
	r := draw.intersect(part, to.clip)
	if draw.is_empty(r) {
		return
	}
	before := dsa.arena_reserve(&p.layers, r.w * r.h * size_of(u32), 16)
	outer := dsa.arena_push(&p.layers, r.w * r.h, 1)
	inner := dsa.arena_push(&p.layers, r.w * r.h, 1)
	if before == nil || outer == nil || inner == nil {
		return
	}
	cover = {r, outer, inner, ([^]u32)(raw_data(before))[:r.w * r.h]}
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	room := dsa.arena_reserve(&p.layers, SHAPE_EDGES * size_of(css.Edge), 16)
	ops := dsa.arena_reserve(&p.layers, 2 * SHAPE_EDGES * size_of(draw.Path_Op), 16)
	points := dsa.arena_reserve(&p.layers, 2 * SHAPE_EDGES * size_of([2]f64), 16)
	RASTER_MOST :: 8 * SHAPE_EDGES
	memory := dsa.arena_reserve(&p.layers, draw.raster_bytes(r.w, r.h, RASTER_MOST), 16)
	raster: draw.Raster
	if room == nil || ops == nil || points == nil || memory == nil || !draw.raster_open(&raster, memory, r.w, r.h, RASTER_MOST) {
		return
	}
	pad: [css.Side]f32
	for side in css.Side {
		pad[side] = s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px + s.length[css.Lengths(int(css.Lengths.Padding_Top) + int(side))].px
	}
	// The raster has the corner of `r` as its own
	m := draw.mat2d_translate(f64(border.x - r.x), f64(border.y - r.y))
	clip := draw.clip_open({0, 0, r.w, r.h}, nil)
	shapes, count := css.border_shapes(&p.c, s)
	for &shape, i in shapes[:count] {
		edges := ([^]css.Edge)(raw_data(room))[:SHAPE_EDGES]
		edge_count, is_even, fits := css.shape_edges(&p.c, s, &shape, {f32(border.w), f32(border.h)}, {}, pad, edges)
		if !fits {
			return
		}
		path := draw.path_open(([^]draw.Path_Op)(raw_data(ops))[:2 * SHAPE_EDGES], ([^][2]f64)(raw_data(points))[:2 * SHAPE_EDGES])
		css.edges_path(&path, edges[:edge_count])
		rule := draw.Rule.Even_Odd if is_even else .Non_Zero
		if i == 0 {
			draw.path_cover(&raster, &clip, &path, m, rule, cover_add, &Cover_Into{cover.outer, r.w, .Add})
		}
		if i == count - 1 {
			draw.path_cover(&raster, &clip, &path, m, rule, cover_add, &Cover_Into{cover.inner, r.w, .Add})
		}
		if _, width := shape_line(s); count == 1 && width > 0 { // it is the middle of the border
			line := draw.Stroke{width = f64(width), join = .Miter}
			draw.path_stroke_cover(&raster, &clip, &path, m, &line, cover_add, &Cover_Into{cover.outer, r.w, .Add})
			draw.path_stroke_cover(&raster, &clip, &path, m, &line, cover_add, &Cover_Into{cover.inner, r.w, .Cut})
		}
	}
	for row in 0 ..< r.h {
		copy(cover.before[row * r.w:][:r.w], to.pixels[(r.y + row) * to.pitch + r.x:][:r.w])
	}
	return cover, true
}

@(private = "file")
Cover_Into :: struct {
	mask: []u8,
	wide: int,
	how:  enum u8 {Add, Cut},
}

@(private = "file")
cover_add :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
	into := (^Cover_Into)(user_ptr)
	for v, i in cover {
		at := &into.mask[y * into.wide + x + i]
		switch into.how {
		case .Add: at^ = max(at^, v)
		case .Cut: at^ = min(at^, 255 - v)
		}
	}
}

// The side that says how the border looks: the first one that has any.
// https://drafts.csswg.org/css-borders-4/#relevant-side-for-border-shape
@(private = "file")
shape_line :: proc "contextless" (s: ^css.Style) -> (side: css.Side, width: f32) {
	for one in ([4]css.Side{.Top, .Left, .Bottom, .Right}) {
		if width = s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(one))].px; width > 0 {
			return one, width
		}
	}
	return
}

// Draws the border over all that is not inside of it. What is too much goes away with shape_put.
@(private)
shape_border :: proc "contextless" (to: draw.Surface, cover: ^Shape_Cover, s: ^css.Style) {
	side, width := shape_line(s)
	if width <= 0 {
		return
	}
	ink := border_ink(s, side)
	r := cover.rect
	for row in 0 ..< r.h {
		for &pixel, i in to.pixels[(r.y + row) * to.pitch + r.x:][:r.w] {
			if part := 255 - u32(cover.inner[row * r.w + i]); part > 0 {
				pixel = draw.blend_plain(pixel, ink & 0xFFFFFF, (ink >> 24) * part / 255)
			}
		}
	}
}

// Puts back what was there before, where `mask` leaves room for that.
@(private)
shape_put :: proc "contextless" (to: draw.Surface, cover: ^Shape_Cover, mask: []u8) {
	r := cover.rect
	for row in 0 ..< r.h {
		for &pixel, i in to.pixels[(r.y + row) * to.pitch + r.x:][:r.w] {
			if part := u32(mask[row * r.w + i]); part < 255 {
				pixel = draw.blend_plain(cover.before[row * r.w + i], pixel, part)
			}
		}
	}
}
