#+vet !unused-procedures
package canvas

import "lib:draw"
import "lib:math"

/*
Paths as a script builds them. Each point goes through the map `m` at once, so that a later change of the map does not move
what is there. https://html.spec.whatwg.org/multipage/canvas.html#building-paths
*/

@(private)
at_point :: #force_inline proc "contextless" (m: draw.Mat2D, x, y: f64) -> (f64, f64) {
	p := draw.mat2d_point(m, {x, y})
	return p.x, p.y
}

move :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x, y: f64) {
	draw.move_to(p, at_point(m, x, y))
}

// The first point of all is where the path begins.
line :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x, y: f64) {
	if p.op_count == 0 {
		move(p, m, x, y)
	} else {
		draw.line_to(p, at_point(m, x, y))
	}
}

quad :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x1, y1, x, y: f64) {
	if p.op_count == 0 {
		move(p, m, x1, y1)
	}
	a, b := draw.mat2d_point(m, {x1, y1}), draw.mat2d_point(m, {x, y})
	draw.quad_to(p, a.x, a.y, b.x, b.y)
}

cubic :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x1, y1, x2, y2, x, y: f64) {
	if p.op_count == 0 {
		move(p, m, x1, y1)
	}
	a, b, c := draw.mat2d_point(m, {x1, y1}), draw.mat2d_point(m, {x2, y2}), draw.mat2d_point(m, {x, y})
	draw.cubic_to(p, a.x, a.y, b.x, b.y, c.x, c.y)
}

rect :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x, y, w, h: f64) {
	move(p, m, x, y)
	line(p, m, x + w, y)
	line(p, m, x + w, y + h)
	line(p, m, x, y + h)
	draw.path_close(p)
}

// The radii are from the top left on, clockwise. https://html.spec.whatwg.org/multipage/canvas.html#dom-context-2d-roundrect
round_rect :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x, y, w, h: f64, radii: [4][2]f64) {
	radii := radii
	less := f64(1)
	for side in 0 ..< 4 {
		way := side & 1
		room := abs(h) if way == 1 else abs(w)
		if need := radii[side][way] + radii[(side + 1) % 4][way]; need > room {
			less = min(less, room / need)
		}
	}
	for &r in radii {
		r *= less
	}
	at, size := [2]f64{x, y}, [2]f64{w, h}
	sign := [2]f64{-1 if w < 0 else 1, -1 if h < 0 else 1}
	corners := [4][2]f64{{0, 0}, {1, 0}, {1, 1}, {0, 1}}
	out := [4][2]f64{{0, 1}, {-1, 0}, {0, -1}, {1, 0}} // from each corner to where its curve begins
	for corner, i in corners {
		tip := at + corner * size
		begin := tip + out[i] * radii[i] * sign
		end := tip + {-out[(i + 1) % 4].x, -out[(i + 1) % 4].y} * radii[i] * sign
		if i == 0 {
			move(p, m, begin.x, begin.y)
		} else {
			line(p, m, begin.x, begin.y)
		}
		if radii[i].x > 0 && radii[i].y > 0 {
			a, b := begin + (tip - begin) * ROUND, end + (tip - end) * ROUND
			cubic(p, m, a.x, a.y, b.x, b.y, end.x, end.y)
		}
	}
	draw.path_close(p)
}

@(private)
ROUND :: 0.5522847498307936 // 4/3 (sqrt 2 - 1): how far the points of a cubic are that is a quarter of a circle

// A part of an ellipse, with a line from where the path was.
// https://html.spec.whatwg.org/multipage/canvas.html#dom-context-2d-ellipse
arc :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x, y, rx, ry, turn, from, to: f64, is_back: bool) {
	sum := x + y + rx + ry + turn + from + to
	if sum - sum != 0 {
		return
	}
	whole :: 2 * math.PI
	sweep := to - from
	switch {
	case !is_back && sweep >= whole:  sweep = whole
	case is_back && -sweep >= whole:  sweep = -whole
	case:
		sweep -= math.floor(sweep / whole) * whole
		if is_back && sweep > 0 {
			sweep -= whole
		}
	}
	all := draw.mat2d_concat(draw.mat2d_concat({rx, 0, 0, ry, 0, 0}, draw.mat2d_rotate(turn)), draw.mat2d_concat(draw.mat2d_translate(x, y), m))
	s, c := math.sincos(from)
	line(p, all, c, s)
	if sweep == 0 || rx == 0 && ry == 0 {
		return
	}
	pieces := max(int(math.ceil(abs(sweep) / (math.PI / 2) - 1e-9)), 1)
	step := sweep / f64(pieces)
	quarter_s, quarter_c := math.sincos(step / 4)
	pull := 4.0 / 3 * quarter_s / quarter_c
	for i in 1 ..= pieces {
		next_s, next_c := math.sincos(from + step * f64(i))
		cubic(p, all, c - pull * s, s + pull * c, next_c + pull * next_s, next_s - pull * next_c, next_c, next_s)
		s, c = next_s, next_c
	}
}

// Rounds the corner at the first point on the way to the second.
// https://html.spec.whatwg.org/multipage/canvas.html#dom-context-2d-arcto
arc_to :: proc "contextless" (p: ^draw.Path, m: draw.Mat2D, x1, y1, x2, y2, radius: f64) {
	back, ok := draw.mat2d_invert(m)
	if p.op_count == 0 || !ok {
		line(p, m, x1, y1)
		return
	}
	corner := [2]f64{x1, y1}
	a, b := draw.mat2d_point(back, p.at) - corner, [2]f64{x2, y2} - corner
	long_a, long_b := math.sqrt(a.x * a.x + a.y * a.y), math.sqrt(b.x * b.x + b.y * b.y)
	cross := a.x * b.y - a.y * b.x
	if radius == 0 || long_a == 0 || long_b == 0 || abs(cross) < 1e-9 * long_a * long_b {
		line(p, m, x1, y1)
		return
	}
	a /= long_a
	b /= long_b
	cosine := a.x * b.x + a.y * b.y
	reach := radius * math.sqrt((1 + cosine) / (1 - cosine)) // from the corner to where the arc touches both lines
	middle := (a + b) / math.sqrt(2 + 2 * cosine)
	center := corner + middle * math.sqrt(reach * reach + radius * radius)
	from, to := corner + a * reach - center, corner + b * reach - center
	arc(p, m, center.x, center.y, radius, radius, 0, math.atan2(from.y, from.x), math.atan2(to.y, to.x), cross > 0)
}

// Whether a point is inside, or at most 1/128 of a pixel beside it
has_point :: proc "contextless" (r: ^draw.Raster, p: ^draw.Path, x, y: f64, rule: draw.Rule) -> (has: bool) {
	clip := draw.clip_open({0, 0, 1, 1}, nil)
	m := draw.mat2d_concat(draw.mat2d_translate(-x, -y), {64, 0, 0, 64, 0.5, 0.5})
	draw.path_cover(r, &clip, p, m, rule, point_covered, rawptr(&has))
	return
}

has_point_stroke :: proc "contextless" (r: ^draw.Raster, p: ^draw.Path, m: draw.Mat2D, s: ^draw.Stroke, x, y: f64) -> (has: bool) {
	clip := draw.clip_open({0, 0, 1, 1}, nil)
	near := draw.mat2d_concat(m, draw.mat2d_concat(draw.mat2d_translate(-x, -y), {64, 0, 0, 64, 0.5, 0.5}))
	draw.path_stroke_cover(r, &clip, p, near, s, point_covered, rawptr(&has))
	return
}

@(private)
point_covered :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
	(^bool)(user_ptr)^ = cover[0] > 0
}
