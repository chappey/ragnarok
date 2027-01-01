package svg

import "lib:draw"
import "lib:dsa"
import "lib:encoding/xml"
import "lib:web/css"

// Clips that are no link to a <clipPath>, but a function like circle() or the name of a box. lib:web/css reads them.
// https://www.w3.org/TR/css-masking-1/#the-clip-path

@(private = "file")
EDGES_ROOM :: 4096 // our choice, like the next one. A shape with more of them cuts nothing off
@(private = "file")
TEXT_ROOM  :: 8 << 10 // bytes of one of them, with a copy of some names

@(private)
Shapes :: struct {
	sheets: ^css.Sheets, // empty, but reading needs one. nil if nothing in the drawing has such a clip
	edges:  []css.Edge,
}

// Whether a `clip-path` stands in a text that seems to be no link
@(private)
shapes_named :: proc "contextless" (text: string) -> bool {
	none := false
	for at := xml.end_find(text, 0, "clip-path", &none); at > 0; at = xml.end_find(text, at, "clip-path", &none) {
		next := at
		skip: for next < len(text) {
			switch text[next] {
			case ' ', '\t', '\r', '\n', '=', ':', '"', '\'': next += 1
			case: break skip
			}
		}
		if next > at && !xml.begins(text[next:], "url(") && !xml.begins(text[next:], "none") {
			return true
		}
	}
	return false
}

@(private)
shapes_bytes :: proc "contextless" (d: ^Drawing) -> int {
	return size_of(css.Sheets) + EDGES_ROOM * size_of(css.Edge) + TEXT_ROOM + 3 * 16 if d.has_shapes else 0
}

@(private)
shapes_open :: proc "contextless" (r: ^Render, a: ^dsa.Arena) -> bool {
	sheets := (^css.Sheets)(raw_data(dsa.arena_push(a, size_of(css.Sheets), 16)))
	edges := dsa.arena_reserve(a, EDGES_ROOM * size_of(css.Edge), 16)
	text := dsa.arena_reserve(a, TEXT_ROOM, 16)
	if sheets == nil || edges == nil || text == nil {
		return false
	}
	sheets.bytes = text
	r.shapes = {sheets, ([^]css.Edge)(raw_data(edges))[:EDGES_ROOM]}
	return true
}

// Cuts an element that has others in it, whose boxes are not known yet.
@(private)
part_cut :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token, level, at, uses: int, used: ^Used) {
	if r.shapes.sheets == nil || r.sizing.is_on || r.clips {
		return
	}
	fill := own_box(r, s, t, level, at, uses, used, false)
	shape_cut(r, s, fill, own_box(r, s, t, level, at, uses, used, true))
}

// Leaves only what is in the shape that the element has as its `clip-path`. Both boxes are in its own coordinates.
@(private)
shape_cut :: proc "contextless" (r: ^Render, s: ^State, fill, stroke: [4]f64) {
	c := r.shapes.sheets
	if s.clip_shape == "" || c == nil || r.sizing.is_on || r.clips {
		return
	}
	charge(r, USE_WORK + len(s.clip_shape))
	shape, ok := css.drawing_shape(c, s.clip_shape, {f32(s.view.x), f32(s.view.y)})
	if !ok {
		return
	}
	box := stroke
	#partial switch shape.box { // https://www.w3.org/TR/css-masking-1/#typedef-geometry-box
	case .Padding, .Content: box = fill
	case .View:              box = {0, 0, s.view.x, s.view.y}
	}
	count: int
	is_even: bool
	count, is_even, ok = css.drawing_edges(c, &shape, {f32(box[0]), f32(box[1])}, {f32(box[2]), f32(box[3])}, f32(s.letter), r.shapes.edges)
	if !ok {
		return
	}
	if count == 0 {
		s.clip.rect = {}
		return
	}
	p := &r.outline
	draw.path_clear(p)
	css.edges_path(p, r.shapes.edges[:count])
	if draw.clip_path(&r.raster, &s.clip, p, s.m, .Even_Odd if is_even else .Non_Zero) != .None {
		r.is_cut = true
	}
	charge(r, r.raster.work + s.clip.rect.w * s.clip.rect.h)
}
