package page

import "lib:draw"
import "lib:draw/svg"
import "lib:dsa"
import "lib:math"
import "lib:strings"
import "lib:web/css"
import "lib:web/layout"

// What `clip-path` leaves of an element. filter.odin draws that aside, and puts only this much of it on the page.
// https://www.w3.org/TR/css-masking-1/#the-clip-path

@(private = "file")
CLIP_EDGES  :: 4096 // our choice, like the next one. A shape with more of them cuts nothing off
@(private = "file")
RASTER_MOST :: 2 * CLIP_EDGES

@(private)
is_clipped :: #force_inline proc "contextless" (p: ^Page, frame: u16) -> bool {
	return p.frames[frame].kind == .Filtered && p.styles[p.frames[frame].style].clips != .None
}

/*
What the clip of a Filtered frame leaves of `area`, in pixels of the space that the frame is in. The mask is in p.layers, so that
whoever asks has to give that back. Without enough memory, or with a link that leads nowhere, it is all of the area.
*/
@(private)
clip_make :: #force_no_inline proc "contextless" (p: ^Page, frame: u16, area: draw.Rect) -> (clip: draw.Clip) {
	f := &p.frames[frame]
	shape := css.clip_of(&p.c, &p.styles[f.style])
	before := p.layers.used
	clip = draw.clip_open(area, dsa.arena_reserve(&p.layers, area.w * area.h, 1)) // it can do without that for a rectangle
	room := p.layers.used
	// Its box is as it is drawn, at whole pixels
	by := p.seen[f.outer].shift
	r := shifted(border_of(f), by)
	low := [2]f32{math.floor(r.x + 0.5), math.floor(r.y + 0.5)}
	high := [2]f32{math.floor(r.x + r.w + 0.5), math.floor(r.y + r.h + 0.5)}
	border := layout.Rect{low.x, low.y, high.x - low.x, high.y - low.y}
	if shape.kind == .Link {
		link_clip(p, f, &shape, border, &clip)
	} else if shape.kind != .None {
		shape_clip(p, f, &shape, border, &clip)
	}
	p.layers.used = room if clip.has_mask else before
	return
}

// What the clip goes by. An inline element in several lines has only the first one's.
@(private = "file")
border_of :: #force_inline proc "contextless" (f: ^layout.Frame) -> layout.Rect {
	return f.limit if f.is_inline else f.rect
}

// Those of a shape, from the corner of the border box
@(private = "file")
edges_make :: proc "contextless" (p: ^Page, f: ^layout.Frame, shape: ^css.Shape, size: [2]f32, into: []css.Edge) -> (edges: []css.Edge, is_even, ok: bool) {
	s := &p.styles[f.style]
	margin, pad: [css.Side]f32
	if f.box != 0 {
		margin, pad = p.boxes[f.box].margin, p.boxes[f.box].pad
	} else { // parts of a width are not known here
		for side in css.Side {
			margin[side] = s.length[css.Lengths(int(css.Lengths.Margin_Top) + int(side))].px
			pad[side] = s.length[css.Lengths(int(css.Lengths.Padding_Top) + int(side))].px + s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px
		}
	}
	count: int
	count, is_even, ok = css.shape_edges(&p.c, s, shape, size, margin, pad, into)
	edges = into[:count]
	for &one in edges {
		one.a -= {margin[.Left], margin[.Top]}
		one.b -= {margin[.Left], margin[.Top]}
	}
	return
}

@(private = "file")
shape_clip :: proc "contextless" (p: ^Page, f: ^layout.Frame, shape: ^css.Shape, border: layout.Rect, clip: ^draw.Clip) {
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	room := dsa.arena_reserve(&p.layers, CLIP_EDGES * size_of(css.Edge), 16)
	ops := dsa.arena_reserve(&p.layers, 2 * CLIP_EDGES * size_of(draw.Path_Op), 16)
	points := dsa.arena_reserve(&p.layers, 2 * CLIP_EDGES * size_of([2]f64), 16)
	w, h := max(clip.rect.w, 1), max(clip.rect.h, 1)
	memory := dsa.arena_reserve(&p.layers, draw.raster_bytes(w, h, RASTER_MOST), 16)
	raster: draw.Raster
	if room == nil || ops == nil || points == nil || memory == nil || !draw.raster_open(&raster, memory, w, h, RASTER_MOST) {
		return
	}
	edges, is_even, ok := edges_make(p, f, shape, {border.w, border.h}, ([^]css.Edge)(raw_data(room))[:CLIP_EDGES])
	if !ok {
		return
	}
	if len(edges) == 0 {
		clip.rect = {}
		return
	}
	path := draw.path_open(([^]draw.Path_Op)(raw_data(ops))[:2 * CLIP_EDGES], ([^][2]f64)(raw_data(points))[:2 * CLIP_EDGES])
	css.edges_path(&path, edges)
	draw.clip_path(&raster, clip, &path, draw.mat2d_translate(f64(border.x), f64(border.y)), .Even_Odd if is_even else .Non_Zero)
}

// Of a <clipPath> in the page. Files are not read. https://www.w3.org/TR/css-masking-1/#clip-path-reference-box
@(private = "file")
link_clip :: proc "contextless" (p: ^Page, f: ^layout.Frame, shape: ^css.Shape, border: layout.Rect, clip: ^draw.Clip) {
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	s := &p.styles[f.style]
	link := strings.trim(css.text_of(&p.c, shape.pick.url))
	at := strings.find_fold(link, "#")
	if at < 0 || at + 1 == len(link) {
		return
	}
	text, ok := drawing_linked(p, link[:at], {link[at + 1:]}, "clipPath")
	zoom := p.c.zoom * s.zoom
	if !ok || !(zoom > 1e-3) {
		return
	}
	fonts := &p.type.fonts
	svg.layer_clip(&p.layers, {
		text = text, name = link[at + 1:], box = {f64(border.x), f64(border.y), f64(border.w), f64(border.h)}, scale = f64(zoom),
		view = {f64(p.l.width / zoom), f64(p.l.height / zoom)},
	}, clip, {.Sans = &fonts[.Sans], .Serif = &fonts[.Serif], .Mono = &fonts[.Mono]})
}

// Whether the clips around something let a place of the page be seen, which a pointer is at. Those of a <clipPath> count as if they
// left everything.
@(private)
clips_show :: proc "contextless" (p: ^Page, frame: u16, at: [2]f32) -> bool {
	for one := frame; one != 0; one = p.frames[one].outer {
		if !is_clipped(p, one) {
			continue
		}
		f := &p.frames[one]
		shape := css.clip_of(&p.c, &p.styles[f.style])
		if shape.kind == .None || shape.kind == .Link {
			continue
		}
		border := border_of(f)
		rest := p.outs[p.l.out_count:]
		room := len(rest) * size_of(layout.Out) / size_of(css.Edge)
		edges, is_even, ok := edges_make(p, f, &shape, {border.w, border.h}, ([^]css.Edge)(raw_data(rest))[:min(room, CLIP_EDGES)])
		if !ok {
			continue
		}
		q, _ := local(p, one, at, true)
		q -= {border.x, border.y}
		winding := 0
		for e in edges { // https://www.w3.org/TR/SVG2/painting.html#FillRuleProperty
			if (e.a.y <= q.y) != (e.b.y <= q.y) && e.a.x + (e.b.x - e.a.x) * (q.y - e.a.y) / (e.b.y - e.a.y) > q.x {
				winding += 1 if e.a.y < e.b.y else -1
			}
		}
		if winding == 0 || is_even && winding & 1 == 0 {
			return false
		}
	}
	return true
}
