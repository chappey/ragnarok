#+vet !unused-procedures
package svg

import "lib:draw"
import "lib:draw/font"
import "lib:dsa"

/*
Which element is at a place, for a pointer: the drawing is gone through as if it was painted, but into one pixel around that place,
and each shape is only asked whether it covers that. https://www.w3.org/TR/SVG2/interact.html#PointerEventsProperty
Of what a <use> shows, it is the <use>. Filters change nothing, and a letter counts as its whole cell.
*/

@(private = "file")
PICK_EDGES :: 16 * 1024 // our choice, like the next one
@(private = "file")
PICK_WORK  :: 1 << 23

// What of an element takes the pointer
@(private)
Pointer :: enum u8 {
	Visible_Painted, // and `auto`
	Visible_Fill,
	Visible_Stroke,
	Visible,
	Painted,
	Fill,
	Stroke,
	All,
	Box,
	None,
}

@(private)
Pick :: struct {
	is_on: bool,
	found: int, // where the last element begins that was there, or -1
	pixel: [1]u32, // around the place
}

// Where the upmost element at a place begins in the text of the drawing, if that is seen with so many pixels. Not ok if there is none.
pick :: proc "contextless" (d: ^Drawing, place: [2]f64, width, height: int, memory: []u8) -> (at: int, ok: bool) {
	if width < 1 || height < 1 || d.is_flat {
		return
	}
	a := dsa.Arena{memory = memory}
	r := room_open(&a, d, 1, 1, POINTS_MOST, PICK_EDGES, clip_bytes(d, 1, 1))
	if r == nil || d.has_shapes && !shapes_open(r, &a) {
		return
	}
	r.pick = {is_on = true, found = -1}
	r.work = PICK_WORK
	r.asked = r.work - WORK_CHECK
	box := box_seen(d, f64(width), f64(height))
	m := draw.mat2d_concat(fit_matrix(box, f64(width), f64(height), d.fit), draw.mat2d_translate(0.5 - place.x, 0.5 - place.y))
	r.states[0] = state_first(d, m, {0, 0, 1, 1}, r.masks)
	r.view, r.states[0].view = box.zw, box.zw
	tree_draw(r, 0, 1, 0, nil)
	return r.pick.found, r.pick.found >= 0
}

@(private)
pointer_read :: proc "contextless" (pointer: ^Pointer, value: string) {
	switch {
	case same(value, "auto"), same(value, "visiblepainted"): pointer^ = .Visible_Painted
	case same(value, "visiblefill"):   pointer^ = .Visible_Fill
	case same(value, "visiblestroke"): pointer^ = .Visible_Stroke
	case same(value, "visible"):       pointer^ = .Visible
	case same(value, "painted"):       pointer^ = .Painted
	case same(value, "fill"):          pointer^ = .Fill
	case same(value, "stroke"):        pointer^ = .Stroke
	case same(value, "all"):           pointer^ = .All
	case same(value, "bounding-box"):  pointer^ = .Box
	case same(value, "none"):          pointer^ = .None
	}
}

// Whether the inside and the line of an element take the pointer. How much one can see through them does not matter.
@(private = "file")
pointer_takes :: proc "contextless" (s: ^State) -> (fill, stroke: bool) {
	switch s.pointer {
	case .Visible_Painted: return !s.is_hidden && s.fill.kind != .None, !s.is_hidden && s.stroke.kind != .None
	case .Visible_Fill:    return !s.is_hidden, false
	case .Visible_Stroke:  return false, !s.is_hidden
	case .Visible:         return !s.is_hidden, !s.is_hidden
	case .Painted:         return s.fill.kind != .None, s.stroke.kind != .None
	case .Fill, .Box:      return true, false
	case .Stroke:          return false, true
	case .All:             return true, true
	case .None:
	}
	return
}

// Instead of painting the shape in r.path
@(private)
shape_pick :: proc "contextless" (r: ^Render, s: ^State) {
	fill, stroke := pointer_takes(s)
	if s.pointer == .Box {
		box := path_box(&r.path)
		draw.path_clear(&r.path)
		draw.path_rect(&r.path, box[0], box[1], box[2], box[3])
	}
	if fill && covers(r, s, false) || stroke && s.line.width > 0 && covers(r, s, true) {
		r.pick.found = s.element
	}
}

// The same for a letter whose place is `pen`. https://www.w3.org/TR/SVG2/interact.html#PointerEventsProperty: as for its cell
@(private)
letter_pick :: proc "contextless" (r: ^Render, s: ^State, f: ^font.Font, pen: [2]f64, size, step: f64) {
	if fill, stroke := pointer_takes(s); !fill && !stroke {
		return
	}
	draw.path_clear(&r.path)
	draw.path_rect(&r.path, pen.x, pen.y - f64(f.ascent) * size, step, f64(f.ascent + f.descent) * size)
	if covers(r, s, false) {
		r.pick.found = s.element
	}
}

// Whether the shape in r.path, or the line along it, is over at least half of the pixel
@(private = "file")
covers :: proc "contextless" (r: ^Render, s: ^State, is_line: bool) -> bool {
	r.pick.pixel = {}
	to := draw.surface(raw_data(r.pick.pixel[:]), 1, 1, 1)
	paint := draw.Paint{color = 0xFFFFFF, alpha = 255}
	if is_line {
		line := s.line
		line.dash = s.dashes[:s.dash_count]
		draw.path_stroke(&r.raster, to, &s.clip, &r.path, s.m, &line, &paint)
	} else {
		draw.path_fill(&r.raster, to, &s.clip, &r.path, s.m, s.rule, &paint)
	}
	charge(r, r.raster.work + r.path.point_count)
	return r.pick.pixel[0] & 0xFF >= 128
}
