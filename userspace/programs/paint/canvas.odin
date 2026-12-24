package paint

import "lib:draw"
import "lib:math"

/*
Painting on the active layer, without a window. Every shape first says in the mask how much of each pixel it covers,
and then color goes through that onto the pixels from before the change. So a stroke that crosses itself is no
darker there. Shapes can reach out of the canvas, and nothing gets out of the selection.
*/

RADIUS_MOST :: 100 // our choice
BLOCK       :: 16 // our choice: pixels, each way, that are looked at together first

Ink :: enum u8 {
	Color,
	Nothing, // what an eraser leaves
}

g_mask: [^]u8 // a byte for each pixel of the canvas, 255 for all of it
g_masked: draw.Rect // where it can be other than 0
g_fresh: draw.Rect // and where that is new since mask_paint
g_disc: [RADIUS_MOST + 1]int // half the width of the brush, by the distance from its middle row
g_radius: int

// Where can be painted now
paint_clip :: proc "contextless" () -> draw.Rect {
	if draw.is_empty(g_state.selection) {
		return canvas_rect()
	}
	return draw.intersect(g_state.selection, canvas_rect())
}

active_slot :: proc "contextless" () -> u8 {
	return g_state.layers[g_state.active].slot
}

rect_union :: proc "contextless" (a, b: draw.Rect) -> draw.Rect {
	if draw.is_empty(a) || draw.is_empty(b) {
		return a if draw.is_empty(b) else b
	}
	x, y := min(a.x, b.x), min(a.y, b.y)
	return {x, y, max(a.x + a.w, b.x + b.w) - x, max(a.y + a.h, b.y + b.h) - y}
}

// -- The mask --

mask_clear :: proc "contextless" () {
	for y in g_masked.y ..< g_masked.y + g_masked.h {
		for &cover in g_mask[y * g_width + g_masked.x:][:g_masked.w] {
			cover = 0
		}
	}
	g_masked, g_fresh = {}, {}
}

// Before any of `r` is set, which has to be on the canvas
@(private)
mask_touch :: proc "contextless" (r: draw.Rect) {
	g_masked, g_fresh = rect_union(g_masked, r), rect_union(g_fresh, r)
}

span_put :: proc "contextless" (x, y, width: int) {
	r := draw.intersect({x, y, width, 1}, paint_clip())
	if draw.is_empty(r) {
		return
	}
	mask_touch(r)
	for &cover in g_mask[r.y * g_width + r.x:][:r.w] {
		cover = 255
	}
}

box_put :: proc "contextless" (r: draw.Rect) {
	seen := draw.intersect(r, paint_clip())
	for y in seen.y ..< seen.y + seen.h {
		span_put(seen.x, y, seen.w)
	}
}

// Puts what the mask has got since the last time on the active layer.
mask_paint :: proc "contextless" (ink: Ink, color: u32) {
	slot, cursor := active_slot(), -1
	for at in tile_next(g_fresh, &cursor) {
		part := draw.intersect(tile_rect(at), g_fresh)
		if !mask_any(part) {
			continue
		}
		to := tile_write(slot, at)
		if to == nil {
			continue
		}
		from := tile_pixels(g_kept_tiles[slot][at])
		for y in part.y ..< part.y + part.h {
			start := y % TILE * TILE + part.x % TILE
			for cover, i in g_mask[y * g_width + part.x:][:part.w] {
				if cover == 0 {
					continue
				}
				pixel := from[start + i]
				if ink == .Color {
					to[start + i] = over(pixel, color, u32(cover))
				} else {
					alpha := faded(pixel >> 24, 255 - u32(cover))
					to[start + i] = pixel & 0xFF_FFFF | alpha << 24 if alpha != 0 else 0
				}
			}
		}
	}
	g_fresh = {}
}

@(private)
mask_any :: proc "contextless" (r: draw.Rect) -> bool {
	for y in r.y ..< r.y + r.h {
		for cover in g_mask[y * g_width + r.x:][:r.w] {
			if cover != 0 {
				return true
			}
		}
	}
	return false
}

// -- The brush without smooth edges: all pixels no further from its middle than the radius and a half, or just that
// one for 0 --

brush_set :: proc "contextless" (radius: int) {
	g_radius = clamp(radius, 0, RADIUS_MOST)
	half := g_radius
	for y in 0 ..= g_radius {
		for half * half + y * y > g_radius * g_radius + g_radius { // the square of a half more, but for a quarter
			half -= 1
		}
		g_disc[y] = half
	}
}

brush_put :: proc "contextless" (at: [2]int) {
	for y in max(-g_radius, -at.y) ..= min(g_radius, g_height - 1 - at.y) {
		half := g_disc[abs(y)]
		span_put(at.x - half, at.y + y, 2 * half + 1)
	}
}

// The brush at every pixel from one place to the other, with both.
line_put :: proc "contextless" (a, b: [2]int) {
	by := b - a
	steps := max(abs(by.x), abs(by.y))
	if steps == 0 {
		brush_put(a)
		return
	}
	for i in 0 ..= steps {
		x := math.floor_div(2 * by.x * i + steps, 2 * steps) // to the nearest
		y := math.floor_div(2 * by.y * i + steps, 2 * steps)
		brush_put({a.x + x, a.y + y})
	}
}

// -- Shapes in the box that has two pixels in its corners --

box_between :: proc "contextless" (a, b: [2]int) -> draw.Rect {
	return {min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x) + 1, abs(a.y - b.y) + 1}
}

// Its outline has the middle of the brush on the edge of the box, and sharp corners.
rectangle_put :: proc "contextless" (r: draw.Rect, filled: bool) {
	if filled {
		box_put(r)
		return
	}
	THICK := 2 * g_radius + 1
	rest := draw.inset(r, -g_radius)
	box_put(draw.split_top(&rest, THICK))
	box_put(draw.split_bottom(&rest, THICK))
	box_put(draw.split_left(&rest, THICK))
	box_put(draw.split_right(&rest, THICK))
}

// The first pixel of a row that is in the ellipse of a box: its middle is, or the ellipse would not touch a side of
// a narrow box without it. The last one is as far from the other side. `width` if there is no such row.
ellipse_first :: proc "contextless" (width, height, y: int) -> int {
	if y < 0 || y >= height {
		return width
	}
	if y == (height - 1) / 2 || y == height / 2 {
		return 0
	}
	from_middle := 2 * y + 1 - height
	limit := width * width * (height * height - from_middle * from_middle)
	low, high := 0, (width - 1) / 2
	for low < high {
		x := (low + high) / 2
		if across := (2 * x + 1 - width) * height; across * across <= limit {
			high = x
		} else {
			low = x + 1
		}
	}
	return low
}

// The outline is the brush at every pixel of the ellipse with one beside, above or below it that is outside.
ellipse_put :: proc "contextless" (r: draw.Rect, filled: bool) {
	margin := 0 if filled else g_radius
	for y in max(0, -r.y - margin) ..< min(r.h, g_height - r.y + margin) {
		first := ellipse_first(r.w, r.h, y)
		if filled {
			span_put(r.x + first, r.y + y, r.w - 2 * first)
			continue
		}
		end := max(ellipse_first(r.w, r.h, y - 1), ellipse_first(r.w, r.h, y + 1), first + 1)
		for x in first ..< min(end, (r.w + 1) / 2) {
			brush_put({r.x + x, r.y + y})
			brush_put({r.x + r.w - 1 - x, r.y + y})
		}
	}
}

// -- Shapes with smooth edges: each pixel by how far its middle is from the edge --

Vector :: [2]f32

Shape :: struct {
	kind:   enum u8 {
		Segment, // from a to b
		Box, // with its middle in a and half its size in b, and round corners
		Ellipse, // the same
		Arrow, // from a to b, with the head at b
	},
	a, b:   Vector, // the middle of the pixel (0, 0) is there
	corner: f32, // its radius
	filled: bool, // else it is the edge that is painted, `reach` to both sides
	reach:  f32,
	soft:   f32, // from 0 to 1: how much of the reach fades out
	crisp:  bool, // each pixel all or nothing
}

vector_of :: proc "contextless" (p: [2]int) -> Vector {
	return {f32(p.x), f32(p.y)}
}

@(private)
length :: proc "contextless" (v: Vector) -> f32 {
	return math.sqrt(v.x * v.x + v.y * v.y)
}

@(private)
segment_distance :: proc "contextless" (p, a, b: Vector) -> f32 {
	along, from := b - a, p - a
	square := along.x * along.x + along.y * along.y
	t := clamp((from.x * along.x + from.y * along.y) / square, 0, 1) if square > 0 else 0
	return length(from - along * t)
}

/*
Below 0 inside. The nearest point is found by going round the circle of the curvature there, a few times: a published
way without angles, https://blog.chatfield.io/simple-method-for-distance-to-ellipse/.
*/
@(private)
ellipse_distance :: proc "contextless" (p, radii: Vector) -> f32 {
	p := p
	p = {abs(p.x), abs(p.y)}
	a, b := radii.x, radii.y
	t := Vector{0.70710678, 0.70710678}
	for _ in 0 ..< 4 {
		near := Vector{a * t.x, b * t.y}
		center := Vector{(a * a - b * b) * t.x * t.x * t.x / a, (b * b - a * a) * t.y * t.y * t.y / b}
		r, q := length(near - center), length(p - center)
		if q < 1e-6 {
			break
		}
		t = {clamp(((p.x - center.x) * r / q + center.x) / a, 0, 1), clamp(((p.y - center.y) * r / q + center.y) / b, 0, 1)}
		size := length(t)
		if size < 1e-6 {
			break
		}
		t /= size
	}
	far := length(p - {a * t.x, b * t.y})
	return -far if p.x * p.x / (a * a) + p.y * p.y / (b * b) < 1 else far
}

@(private)
triangle_distance :: proc "contextless" (p: Vector, corners: [3]Vector) -> f32 {
	far := max(f32)
	left, right := true, true
	for from, i in corners {
		to := corners[(i + 1) % 3]
		far = min(far, segment_distance(p, from, to))
		side := (to.x - from.x) * (p.y - from.y) - (to.y - from.y) * (p.x - from.x)
		left &&= side >= 0
		right &&= side <= 0
	}
	return -far if left || right else far
}

// How far the shape is from there, below 0 inside, with nothing of `reach` yet
@(private)
shape_distance :: proc "contextless" (s: ^Shape, p: Vector) -> (far: f32) {
	switch s.kind {
	case .Segment: return segment_distance(p, s.a, s.b)
	case .Box:
		corner := min(s.corner, s.b.x, s.b.y)
		out := Vector{abs(p.x - s.a.x), abs(p.y - s.a.y)} - s.b + corner
		far = min(max(out.x, out.y), 0) + length({max(out.x, 0), max(out.y, 0)}) - corner
	case .Ellipse: far = ellipse_distance(p - s.a, s.b)
	case .Arrow:
		by := s.b - s.a
		size := length(by)
		if size < 1 {
			return segment_distance(p, s.a, s.b)
		}
		by /= size
		head := min(4 * s.reach + 6, size)
		base := s.b - by * head
		aside := Vector{-by.y, by.x} * head * 0.5
		// The reach goes on top of the triangle too, so it is made smaller by that.
		return min(segment_distance(p, s.a, base), triangle_distance(p, {s.b, base + aside, base - aside}) + s.reach)
	}
	return far if s.filled else abs(far)
}

@(private)
shape_bounds :: proc "contextless" (s: ^Shape) -> draw.Rect {
	low, high: Vector
	#partial switch s.kind {
	case .Box, .Ellipse: low, high = s.a - s.b, s.a + s.b
	case:                low, high = {min(s.a.x, s.b.x), min(s.a.y, s.b.y)}, {max(s.a.x, s.b.x), max(s.a.y, s.b.y)}
	}
	margin := s.reach + 2
	if s.kind == .Arrow {
		margin += 2 * s.reach + 3 // half of the head
	}
	x, y := int(math.floor(low.x - margin)), int(math.floor(low.y - margin))
	return {x, y, int(math.ceil(high.x + margin)) + 1 - x, int(math.ceil(high.y + margin)) + 1 - y}
}

/*
A distance never changes faster than the place does. So the middle of a block tells if all of it is outside, or
covered, and only blocks at an edge are looked at pixel by pixel.
*/
shape_put :: proc "contextless" (s: Shape) {
	s := s
	r := draw.intersect(shape_bounds(&s), paint_clip())
	if draw.is_empty(r) {
		return
	}
	mask_touch(r)
	reach := 0 if s.filled else s.reach
	edge := 1 + s.soft * reach // how wide the edge is
	AROUND :: 0.7072 * BLOCK + 1 // from the middle of a block to all of it, and what the ellipse can be wrong by
	for top := r.y; top < r.y + r.h; top += BLOCK {
		for left := r.x; left < r.x + r.w; left += BLOCK {
			middle := Vector{f32(left) + (BLOCK - 1) * 0.5, f32(top) + (BLOCK - 1) * 0.5}
			far := shape_distance(&s, middle)
			if far - AROUND > reach + 0.5 {
				continue
			}
			whole := far + AROUND < reach + 0.5 - edge
			for y in top ..< min(top + BLOCK, r.y + r.h) {
				for &cover, i in g_mask[y * g_width + left:][:min(BLOCK, r.x + r.w - left)] {
					if whole {
						cover = 255
						continue
					}
					part := clamp((reach + 0.5 - shape_distance(&s, {f32(left + i), f32(y)})) / edge, 0, 1)
					if s.soft > 0 {
						part = part * part * (3 - 2 * part)
					}
					level := u8(part * 255 + 0.5)
					if s.crisp {
						level = 255 if part >= 0.5 else 0
					}
					cover = max(cover, level)
				}
			}
		}
	}
}

ellipse_smooth_put :: proc "contextless" (r: draw.Rect, filled: bool) {
	size := Vector{f32(r.w), f32(r.h)} if filled else Vector{f32(r.w - 1), f32(r.h - 1)}
	middle := vector_of({r.x, r.y}) + Vector{f32(r.w - 1), f32(r.h - 1)} * 0.5
	if min(size.x, size.y) < 2 { // hardly more than a line
		half := size * 0.5
		shape_put({kind = .Box, a = middle, b = half, filled = filled, reach = f32(g_radius) + 0.5 if !filled else 0})
		return
	}
	shape_put({kind = .Ellipse, a = middle, b = size * 0.5, filled = filled, reach = 0 if filled else f32(g_radius) + 0.5})
}

box_round_put :: proc "contextless" (r: draw.Rect, corner: int, filled, crisp: bool) {
	size := Vector{f32(r.w), f32(r.h)} if filled else Vector{f32(r.w - 1), f32(r.h - 1)}
	middle := vector_of({r.x, r.y}) + Vector{f32(r.w - 1), f32(r.h - 1)} * 0.5
	shape_put({kind = .Box, a = middle, b = size * 0.5, corner = f32(corner), filled = filled, reach = 0 if filled else f32(g_radius) + 0.5, crisp = crisp})
}
