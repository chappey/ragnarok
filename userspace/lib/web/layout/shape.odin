package layout

import "lib:math"
import "lib:web/css"

/*
Floats that lines run along in another shape than a rectangle. https://www.w3.org/TR/css-shapes-1/

Only lines go by it: other floats, and boxes that stand beside a float, keep away from its margin box as ever.
*/

// The edges of what is solid in a picture that is drawn at `at`, for as many as there is room. False if it is not there (yet).
Picture_Edges :: #type proc "contextless" (user_ptr: rawptr, s: ^css.Style, pick: ^css.Pick, at: Rect, threshold: f32, into: []css.Edge) -> (count: int, ok: bool)

// Finds the shape of a float that is about to be the last one. Its edges go behind those of the one before it, so they are
// gone as soon as that is the last one again.
@(private)
float_shape :: proc "contextless" (l: ^Layout, one: ^Float, around: f32) {
	if l.float_count > 0 {
		before := &l.floats[l.float_count - 1]
		one.edge_first = before.edge_first + before.edge_count
	}
	b := &l.boxes[one.box]
	if css.rare_of(l.c, style(l, one.box)).shape.count == 0 {
		return
	}
	is_turned := b.aside // the shape is said for the page
	if is_turned {
		aside_leave(l, one.box)
	}
	s := style(l, one.box)
	rare := css.rare_of(l.c, s)
	shape := css.shape_of(l.c, s)
	free := l.edges[one.edge_first:]
	count: int
	ok: bool
	switch shape.kind {
	case .None, .Link:
	case .Box, .Basic: count, _, ok = css.shape_edges(l.c, s, &shape, {b.w, b.h}, b.margin, b.pad, free)
	case .Picture: // https://www.w3.org/TR/css-shapes-1/#shapes-from-image
		at, room := css.shape_box(s, .Content, {b.w, b.h}, b.margin, b.pad)
		count, ok = l.picture_edges(l.user_ptr, s, &shape.pick, {at.x, at.y, room.x, room.y}, rare.shape_threshold, free)
	}
	if is_turned {
		room := [2]f32{b.w + across(b.margin), b.h + upright(b.margin)}
		aside_enter(l, one.box)
		sides := css.flow_sides(style(l, b.parent))
		for &edge in free[:count] {
			for p in ([2]^[2]f32{&edge.a, &edge.b}) {
				p^ = {room.y - p.y if sides[.Left] == .Bottom else p.y, room.x - p.x if sides[.Top] == .Right else p.x}
			}
		}
	}
	if ok { // else it is as if there was no shape
		one.shaped, one.edge_count, one.reach = true, count, max(length(rare.shape_margin, around), 0)
	}
}

// From where to where the shape of a float is in the way between y0 and y1. False if it is not.
// https://www.w3.org/TR/css-shapes-1/#shape-margin-property
@(private)
shape_across :: proc "contextless" (l: ^Layout, one: ^Float, y0, y1: f32) -> (x0, x1: f32, ok: bool) {
	Band :: struct {
		top, bottom: f32,
		low, high:   f32,
	}
	line :: proc "contextless" (band: ^Band, a, b: [2]f32) {
		if b.y <= band.top || a.y >= band.bottom {
			return
		}
		from, to := a.x, b.x
		if a.y < band.top {
			from = a.x + (b.x - a.x) * (band.top - a.y) / (b.y - a.y)
		}
		if b.y > band.bottom {
			to = a.x + (b.x - a.x) * (band.bottom - a.y) / (b.y - a.y)
		}
		band.low, band.high = min(band.low, from, to), max(band.high, from, to)
	}
	disc :: proc "contextless" (band: ^Band, center: [2]f32, radius: f32) {
		away := clamp(center.y, band.top, band.bottom) - center.y
		if abs(away) >= radius {
			return
		}
		half := math.sqrt(radius * radius - away * away)
		band.low, band.high = min(band.low, center.x - half), max(band.high, center.x + half)
	}
	band := Band{max(y0, one.y0) - one.y0, min(y1, one.y1) - one.y0, 1e30, -1e30}
	reach := one.reach
	for edge in l.edges[one.edge_first:][:one.edge_count] {
		a, b := edge.a, edge.b
		if a.y > b.y {
			a, b = b, a
		}
		if b.y + reach <= band.top || a.y - reach >= band.bottom {
			continue
		}
		line(&band, a, b)
		if reach > 0 { // all that is as near as that to the edge
			way := b - a
			long := math.sqrt(way.x * way.x + way.y * way.y)
			if long > 0 {
				aside := [2]f32{-way.y, way.x} * (reach / long)
				line(&band, a + aside, b + aside)
				line(&band, a - aside, b - aside)
			}
			disc(&band, a, reach)
			disc(&band, b, reach)
		}
	}
	wide := one.x1 - one.x0 // it is cut off at the margin box
	if band.low >= band.high || band.low >= wide || band.high <= 0 {
		return
	}
	return one.x0 + max(band.low, 0), one.x0 + min(band.high, wide), true
}
