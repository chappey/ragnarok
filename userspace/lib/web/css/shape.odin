#+vet !unused-procedures
package css

import "lib:draw"
import "lib:draw/outline"
import "lib:math"
import "lib:web/html"

/*
The shape that lines run along beside a float, instead of its margin box: https://www.w3.org/TR/css-shapes-1/
And the one that is left of an element with `clip-path`: https://www.w3.org/TR/css-masking-1/#the-clip-path

What comes out is a list of straight edges from the corner of the margin box, with curves in short pieces. Each line around a
part of the shape is closed, and its edges come one after the other. Or there is a Trail that only goes along them: see motion.odin.
Left out: places in shape() that are said with three or four values, and that x-start and y-start go by the flow of the text.
*/

Shape_Box :: enum u8 {
	Margin,
	Border,
	Padding,
	Content,
	Half_Border, // through the middle of the border
	View, // of a drawing. For any other element it is the border box
}

Shape_Kind :: enum u8 {
	None,
	Box, // with its round corners
	Basic, // a function like circle()
	Picture, // what is solid enough in it
	Link, // for a clip: to a <clipPath>, in `pick.url`
}

// What a `clip-path` leaves of an element
Clips :: enum u8 {
	None, // there is none, so all of it
	Part,
	All, // it cuts all of it off
}

Shape :: struct {
	kind:  Shape_Kind,
	box:   Shape_Box, // what the function is relative to
	basic: Span,
	pick:  Pick,
}

Edge :: struct {
	a, b: [2]f32,
}

@(private = "file")
Edges :: struct {
	into:      []Edge, // or nil, to see whether a value is a good one
	count:     int,
	cut:       bool, // there was no room for all of them
	is_even:   bool, // what two lines go around is outside again. https://www.w3.org/TR/SVG2/painting.html#FillRuleProperty
	has_both:  bool, // ellipse() needs both of its radii, or none
	at:        [2]f32, // where the box begins that the coordinates are of
	low, high: [2]f32, // the box around them
	trail:     ^Trail, // goes along them instead. Then what does not say that it is closed is not
	center:    [2]f32, // for circle() and ellipse() without a place, if `has_center`
	has_center: bool,
}

// A length with a part of a size on top of it
@(private = "file")
Share :: struct {
	px, part: f32,
}

@(private = "file")
FAR :: 1e6 // our choice: nothing is further away, so that sums stay exact enough

@(private = "file")
share_of :: #force_inline proc "contextless" (v: Share, side: f32) -> f32 {
	return clamp(v.px + v.part * side, -FAR, FAR)
}

// https://www.w3.org/TR/css-shapes-1/#shape-outside-property and https://www.w3.org/TR/css-masking-1/#the-clip-path
@(private)
shape_read :: proc "contextless" (c: ^Sheets, from, to: int, is_clip := false) -> (shape: Shape, ok: bool) {
	r := Reader{c, from, to}
	has_box := false
	shape.box = .Border if is_clip else .Margin
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End:
			if shape.kind == .None && has_box {
				shape.kind = .Box
			}
			return shape, shape.kind != .None
		case .Ident:
			name := text_of(c, t.text)
			if html.same(name, "none") {
				return {}, !has_box && shape.kind == .None && next_solid(&r).kind == .End
			}
			if has_box || shape.kind == .Picture || shape.kind == .Link {
				return
			}
			switch {
			case html.same(name, "margin-box"):      shape.box = .Margin
			case html.same(name, "border-box"):      shape.box = .Border
			case html.same(name, "padding-box"):     shape.box = .Padding
			case html.same(name, "content-box"):     shape.box = .Content
			case html.same(name, "half-border-box"): shape.box = .Half_Border
			// https://www.w3.org/TR/css-masking-1/#typedef-geometry-box: those of a drawing are these for a box
			case is_clip && html.same(name, "fill-box"): shape.box = .Content
			case is_clip && html.same(name, "stroke-box"): shape.box = .Border
			case is_clip && html.same(name, "view-box"): shape.box = .View
			case: return
			}
			has_box = true
		case .Function, .Url:
			if shape.kind != .None {
				return
			}
			if t.kind == .Function && basic_is(text_of(c, t.text)) {
				block_skip(&r)
				shape.kind, shape.basic = .Basic, span(int(t.at), r.at)
				sizes := Sizes{font = 16, root = 16, line = 18}
				// https://www.w3.org/TR/css-shapes-1/#funcdef-basic-shape-ellipse: only a clip has the newer one with a single radius
				basic_read(c, shape.basic, &sizes, {100, 100}, &Edges{has_both = !is_clip}) or_return
				continue
			}
			if has_box {
				return
			}
			if is_clip {
				if t.kind != .Url {
					return
				}
				shape.kind, shape.pick.url = .Link, t.text
				continue
			}
			shape.pick = pick_read(&r, &t) or_return
			shape.kind = .Picture
		case: return
		}
	}
}

shape_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Shape {
	text := rare_of(c, s).shape
	if text.count == 0 {
		return {}
	}
	return shape_read(c, int(text.at), int(text.at + text.count)) or_else {}
}

clip_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Shape {
	text := rare_of(c, s).clip
	if text.count == 0 {
		return {}
	}
	return shape_read(c, int(text.at), int(text.at + text.count), true) or_else {}
}

// Where one of its boxes is in the margin box of an element whose border box has that size.
shape_box :: proc "contextless" (s: ^Style, box: Shape_Box, size: [2]f32, margin, pad: [Side]f32) -> (at, room: [2]f32) {
	less := box_less(s, box, margin, pad)
	at = {margin[.Left] + less[.Left], margin[.Top] + less[.Top]}
	room = {max(size.x - less[.Left] - less[.Right], 0), max(size.y - less[.Top] - less[.Bottom], 0)}
	return
}

// How far inside of the border box it is
@(private = "file")
box_less :: proc "contextless" (s: ^Style, box: Shape_Box, margin, pad: [Side]f32) -> (less: [Side]f32) {
	for side in Side {
		border := min(s.length[Lengths(int(Lengths.Border_Top_Width) + int(side))].px, pad[side])
		switch box {
		case .Margin:      less[side] = -margin[side]
		case .Border, .View:
		case .Padding:     less[side] = border
		case .Content:     less[side] = pad[side]
		case .Half_Border: less[side] = border / 2
		}
	}
	return
}

// The edges of a shape that is no picture, and whether they count by the rule of evenodd. None: nothing is inside. False if there
// are too many of them.
shape_edges :: proc "contextless" (c: ^Sheets, s: ^Style, shape: ^Shape, size: [2]f32, margin, pad: [Side]f32, into: []Edge) -> (count: int, is_even, ok: bool) {
	at, room := shape_box(s, shape.box, size, margin, pad)
	e := Edges{into = into, at = at, low = {FAR, FAR}, high = {-FAR, -FAR}}
	if shape.kind == .Basic {
		sizes := sizes_of(c, s)
		basic_read(c, shape.basic, &sizes, room, &e) or_return
	} else {
		box_add(&e, c, s, shape.box, size, room, margin, pad)
	}
	return edges_done(&e)
}

// Goes along a shape around a box, from the corner of its border box on. `s` is the element that has it, and `center` is where circle()
// and ellipse() are if they do not say so.
@(private)
shape_track :: proc "contextless" (c: ^Sheets, s: ^Style, shape: ^Shape, around: ^Style, size: [2]f32, pad: [Side]f32, center: [2]f32, trail: ^Trail) -> bool {
	at, room := shape_box(around, shape.box, size, {}, pad)
	e := Edges{at = at, trail = trail, center = center, has_center = true}
	if shape.kind == .Basic {
		sizes := sizes_of(c, s)
		return basic_read(c, shape.basic, &sizes, room, &e)
	}
	trail.is_closed = true
	box_add(&e, c, around, shape.box, size, room, {}, pad)
	return true
}

// The same for a path that has its place already
@(private)
path_track :: proc "contextless" (p: ^draw.Path, at: [2]f32, zoom: f32, trail: ^Trail) {
	path_add(&Edges{at = at, trail = trail}, p, zoom)
}

@(private)
is_path :: proc "contextless" (c: ^Sheets, shape: ^Shape) -> bool {
	r := Reader{c, int(shape.basic.at), int(shape.basic.at + shape.basic.count)}
	return shape.kind == .Basic && html.same(text_of(c, next_solid(&r).text), "path")
}

// One of the boxes of an element, with its round corners
@(private = "file")
box_add :: proc "contextless" (e: ^Edges, c: ^Sheets, s: ^Style, box: Shape_Box, size, room: [2]f32, margin, pad: [Side]f32) {
	corners: [4][2]f32
	for &one, i in corners {
		one = {max(of_side(s.length[Lengths(int(Lengths.Radius_Top_Left) + i)], size.x), 0), max(of_side(radius_down(c, s, i), size.y), 0)}
	}
	corners_fit(&corners, size)
	less := box_less(s, box, margin, pad)
	for &one, i in corners { // https://www.w3.org/TR/css-shapes-1/#shapes-from-box-values
		by := [2]f32{less[.Left if i == 0 || i == 3 else .Right], less[.Top if i < 2 else .Bottom]}
		for &radius, k in one {
			if out := -by[k]; out > radius && out > 0 { // so that a sharp corner stays sharp
				part := radius / out - 1
				radius += out * (1 + part * part * part)
			} else {
				radius -= by[k]
			}
		}
		if one.x <= 0 || one.y <= 0 {
			one = {}
		}
	}
	round_add(e, {}, room, &corners)
}

@(private = "file")
edges_done :: proc "contextless" (e: ^Edges) -> (count: int, is_even, ok: bool) {
	if e.high.x <= e.low.x || e.high.y <= e.low.y { // it has no area
		return 0, e.is_even, true
	}
	return e.count, e.is_even, !e.cut
}

// The lines along edges, as a path. Each part of it goes on until it is closed.
edges_path :: proc "contextless" (p: ^draw.Path, edges: []Edge) {
	start: [2]f32
	is_closed := true
	for one in edges {
		if is_closed {
			start = one.a
			draw.move_to(p, f64(start.x), f64(start.y))
		}
		is_closed = one.b == start
		if is_closed { // so that a line along it has a corner there too
			draw.path_close(p)
		} else {
			draw.line_to(p, f64(one.b.x), f64(one.b.y))
		}
	}
}

// -- In a drawing --

// Reads a `clip-path` that is no link, for lib:draw/svg. `c` is one without any sheet, that has room for texts.
drawing_shape :: proc "contextless" (c: ^Sheets, text: string, view: [2]f32) -> (shape: Shape, ok: bool) {
	c.used, c.cut, c.zoom = 1, false, 1
	c.width, c.height = view.x, view.y
	kept := keep(c, text)
	shape, ok = shape_read(c, int(kept.at), int(kept.at + kept.count), true)
	return shape, ok && !c.cut && (shape.kind == .Basic || shape.kind == .Box)
}

// Its edges for the box that it is relative to. `letter` is the size of the font.
drawing_edges :: proc "contextless" (c: ^Sheets, shape: ^Shape, at, room: [2]f32, letter: f32, into: []Edge) -> (count: int, is_even, ok: bool) {
	e := Edges{into = into, at = at, low = {FAR, FAR}, high = {-FAR, -FAR}}
	if shape.kind == .Basic {
		sizes := Sizes{font = letter, root = 16, line = letter * 1.2}
		basic_read(c, shape.basic, &sizes, room, &e) or_return
	} else {
		corners: [4][2]f32
		round_add(&e, {}, room, &corners)
	}
	return edges_done(&e)
}

// `way_a` and `way_b` are where a curve goes at both ends of the piece, if it is one of a curve.
@(private = "file")
edge_add :: proc "contextless" (e: ^Edges, a, b: [2]f32, way_a := [2]f32{}, way_b := [2]f32{}) {
	if e.trail != nil {
		trail_add(e.trail, a + e.at, b + e.at, way_a, way_b)
		return
	}
	if a == b || e.into == nil {
		return
	}
	if e.count == len(e.into) {
		e.cut = true
		return
	}
	one := Edge{a + e.at, b + e.at}
	e.low = {min(e.low.x, one.a.x, one.b.x), min(e.low.y, one.a.y, one.b.y)}
	e.high = {max(e.high.x, one.a.x, one.b.x), max(e.high.y, one.a.y, one.b.y)}
	e.into[e.count] = one
	e.count += 1
}

// A quarter of an ellipse from `a` to `b`, which are where it goes along the axes. `a` is above or below the center if `is_upright`.
@(private = "file")
quarter_add :: proc "contextless" (e: ^Edges, a, b: [2]f32, is_upright: bool) {
	center := [2]f32{a.x, b.y} if is_upright else [2]f32{b.x, a.y}
	steps := clamp(int(math.sqrt(max(abs(a.x - b.x), abs(a.y - b.y))) * 6), 8, 64) // our choice: 1/100 of a pixel off at most, up to a radius of 100
	last, way := a, b - center
	for i in 1 ..= steps {
		sine, cosine := math.sincos(f32(i) / f32(steps) * math.PI / 2)
		next_ := center + (a - center) * cosine + (b - center) * sine if i < steps else b
		next_way := (b - center) * cosine - (a - center) * sine if i < steps else center - a
		edge_add(e, last, next_, way, next_way)
		last, way = next_, next_way
	}
}

// A rectangle with corners from the upper left one on
@(private = "file")
round_add :: proc "contextless" (e: ^Edges, low, high: [2]f32, corners: ^[4][2]f32) {
	corners_fit(corners, high - low)
	r := corners
	edge_add(e, {low.x + r[0].x, low.y}, {high.x - r[1].x, low.y})
	if r[1] != {} {
		quarter_add(e, {high.x - r[1].x, low.y}, {high.x, low.y + r[1].y}, true)
	}
	edge_add(e, {high.x, low.y + r[1].y}, {high.x, high.y - r[2].y})
	if r[2] != {} {
		quarter_add(e, {high.x, high.y - r[2].y}, {high.x - r[2].x, high.y}, false)
	}
	edge_add(e, {high.x - r[2].x, high.y}, {low.x + r[3].x, high.y})
	if r[3] != {} {
		quarter_add(e, {low.x + r[3].x, high.y}, {low.x, high.y - r[3].y}, true)
	}
	edge_add(e, {low.x, high.y - r[3].y}, {low.x, low.y + r[0].y})
	if r[0] != {} {
		quarter_add(e, {low.x, low.y + r[0].y}, {low.x + r[0].x, low.y}, false)
	}
}

// https://www.w3.org/TR/css-backgrounds-3/#corner-overlap
@(private = "file")
corners_fit :: proc "contextless" (corners: ^[4][2]f32, size: [2]f32) {
	factor := f32(1)
	for pair, i in ([4][2]int{{0, 1}, {3, 2}, {0, 3}, {1, 2}}) {
		axis := i / 2
		if sum := corners[pair[0]][axis] + corners[pair[1]][axis]; sum > size[axis] && sum > 0 {
			factor = min(factor, max(size[axis], 0) / sum)
		}
	}
	for &one in corners {
		one *= factor
	}
}

@(private = "file")
basic_is :: proc "contextless" (name: string) -> bool {
	for one in ([?]string{"inset", "xywh", "rect", "circle", "ellipse", "polygon", "path", "shape"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
}

// One of the functions for a box of that size. https://www.w3.org/TR/css-shapes-1/#supported-basic-shapes
@(private = "file")
basic_read :: proc "contextless" (c: ^Sheets, text: Span, sizes: ^Sizes, box: [2]f32, e: ^Edges) -> bool {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	name := text_of(c, next_solid(&r).text)
	if e.trail != nil {
		e.trail.is_closed = true // path() and shape() say it themselves
	}
	if r.end > r.at && c.bytes[r.end - 1] == ')' { // the end of a sheet closes it too
		r.end -= 1
	}
	switch {
	case html.same(name, "circle"):  return circle_read(&r, true, sizes, box, e)
	case html.same(name, "ellipse"): return circle_read(&r, false, sizes, box, e)
	case html.same(name, "polygon"): return polygon_read(&r, sizes, box, e)
	case html.same(name, "path"):    return path_read(&r, sizes, e)
	case html.same(name, "shape"):   return commands_read(&r, sizes, box, e)
	}
	return rect_read(&r, name, sizes, box, e)
}

@(private = "file")
share_read :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> (v: Share, ok: bool) {
	#partial switch t.kind {
	case .Number:  return {}, t.number == 0
	case .Percent: return {part = t.number / 100}, true
	case .Dimension:
		unit := unit_find(text_of(r.c, t.text)) or_return
		return {px = in_pixels(r.c, t.number, unit, sizes)}, true
	case .Function:
		name := text_of(r.c, t.text)
		if math_is(name) {
			sum := function_read(r, sizes, name, 0)
			return {sum.px, sum.percent / 100}, sum.ok && sum.type == .Length
		}
	}
	return
}

// One that is not below 0. What is worked out can be, and counts as 0.
@(private = "file")
size_read :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> (v: Share, ok: bool) {
	v = share_read(r, t, sizes) or_return
	return v, t.kind == .Function || v.px >= 0 && v.part >= 0
}

@(private = "file")
pair_read :: proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32) -> (p: [2]f32, ok: bool) {
	for &v, i in p {
		t := next_solid(r)
		v = share_of(share_read(r, &t, sizes) or_return, box[i])
	}
	return p, true
}

// As in all that has up to four values, those that are not there are as the ones across from them.
@(private = "file")
four_fill :: proc "contextless" (v: ^[4]Share, count: int) {
	for i in count ..< 4 {
		v[i] = v[i - 2] if i >= 2 else v[0]
	}
}

// inset(), xywh() and rect(). https://www.w3.org/TR/css-shapes-1/#funcdef-basic-shape-inset
@(private = "file")
rect_read :: proc "contextless" (r: ^Reader, name: string, sizes: ^Sizes, box: [2]f32, e: ^Edges) -> bool {
	v: [4]Share
	count := 0
	corners: [4][2]f32
	is_rect, is_inset := html.same(name, "rect"), html.same(name, "inset")
	for {
		t := next_solid(r)
		if t.kind == .End {
			break
		}
		if t.kind == .Ident && html.same(text_of(r.c, t.text), "round") {
			corners = corners_read(r, sizes, box) or_return
			break
		}
		if count == 4 {
			return false
		}
		if is_rect && t.kind == .Ident && html.same(text_of(r.c, t.text), "auto") {
			v[count] = {part = 1 if count == 1 || count == 2 else 0}
		} else if !is_rect && !is_inset && count >= 2 {
			v[count] = size_read(r, &t, sizes) or_return
		} else {
			v[count] = share_read(r, &t, sizes) or_return
		}
		count += 1
	}
	if count == 0 || !is_inset && count != 4 {
		return false
	}
	low, high: [2]f32
	switch {
	case is_inset:
		four_fill(&v, count)
		for i in 0 ..< 2 {
			before, after := share_of(v[3 if i == 0 else 0], box[i]), share_of(v[1 if i == 0 else 2], box[i])
			if before + after > box[i] { // they share what there is
				part := box[i] / (before + after)
				before, after = before * part, after * part
			}
			low[i], high[i] = before, max(box[i] - after, before)
		}
	case is_rect:
		low = {share_of(v[3], box.x), share_of(v[0], box.y)}
		high = {max(share_of(v[1], box.x), low.x), max(share_of(v[2], box.y), low.y)}
	case:
		low = {share_of(v[0], box.x), share_of(v[1], box.y)}
		high = low + {max(share_of(v[2], box.x), 0), max(share_of(v[3], box.y), 0)}
	}
	round_add(e, low, high, &corners)
	return true
}

// What stands behind `round`, which is as border-radius has it
@(private = "file")
corners_read :: proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32) -> (corners: [4][2]f32, ok: bool) {
	v: [2][4]Share
	count: [2]int
	half := 0
	for {
		t := next_solid(r)
		if t.kind == .End {
			break
		}
		if t.kind == .Delim && t.char == '/' && half == 0 {
			half = 1
			continue
		}
		if count[half] == 4 {
			return
		}
		v[half][count[half]] = size_read(r, &t, sizes) or_return
		count[half] += 1
	}
	if count[0] == 0 || count[half] == 0 {
		return
	}
	four_fill(&v[0], count[0])
	if half == 0 {
		v[1] = v[0]
	} else {
		four_fill(&v[1], count[1])
	}
	for &one, i in corners {
		one = {max(share_of(v[0][i], box.x), 0), max(share_of(v[1][i], box.y), 0)}
		if one.x == 0 || one.y == 0 {
			one = {}
		}
	}
	return corners, true
}

// https://www.w3.org/TR/css-shapes-1/#funcdef-basic-shape-circle
@(private = "file")
circle_read :: proc "contextless" (r: ^Reader, is_circle: bool, sizes: ^Sizes, box: [2]f32, e: ^Edges) -> bool {
	c := r.c
	Radius :: struct {
		share:                      Share,
		is_side, is_far, is_corner: bool, // one of them, or `share`
	}
	radii := [2]Radius{{is_side = true}, {is_side = true}}
	count := 0
	center := e.center - e.at if e.has_center else box / 2
	loop: for {
		t := next_solid(r)
		if t.kind == .End {
			break
		}
		word := text_of(c, t.text) if t.kind == .Ident else ""
		if html.same(word, "at") {
			pieces: [PIECES_MOST]Piece
			n := pieces_read(c, r.at, r.end, sizes, &pieces) or_return
			if n == 3 || n > 4 {
				return false
			}
			for piece in pieces[:n] {
				if piece.comma || piece.slash {
					return false
				}
			}
			both := position_take(c, pieces[:n], sizes) or_return
			for &one, i in both {
				center[i] = clamp(of_side(length_make(c, &one, sizes), box[i]), -FAR, FAR)
			}
			break loop
		}
		if count == (1 if is_circle else 2) {
			return false
		}
		switch {
		case html.same(word, "closest-side"):
		case html.same(word, "farthest-side"): radii[count].is_far = true
		case html.same(word, "closest-corner"): radii[count].is_corner = true // https://drafts.csswg.org/css-images-3/#typedef-radial-extent
		case html.same(word, "farthest-corner"): radii[count].is_corner, radii[count].is_far = true, true
		case:
			radii[count] = {share = size_read(r, &t, sizes) or_return}
		}
		count += 1
	}
	is_single := count == 1
	if !is_circle && is_single { // https://drafts.csswg.org/css-images-3/#typedef-radial-size
		if e.has_both {
			return false
		}
		radii[1] = radii[0]
	}
	near := [2]f32{min(abs(center.x), abs(box.x - center.x)), min(abs(center.y), abs(box.y - center.y))}
	far := [2]f32{max(abs(center.x), abs(box.x - center.x)), max(abs(center.y), abs(box.y - center.y))}
	size: [2]f32
	for radius, i in radii {
		switch {
		case radius.is_corner:
			corner := far if radius.is_far else near
			if is_single && !is_circle { // as wide for its height as one up to the sides
				size[i] = corner[i] * math.sqrt(f32(2))
			} else {
				size[i] = math.sqrt(corner.x * corner.x + corner.y * corner.y)
			}
		case !radius.is_side: size[i] = max(share_of(radius.share, math.sqrt((box.x * box.x + box.y * box.y) / 2) if is_circle else box[i]), 0)
		case is_circle:       size[i] = max(far.x, far.y) if radius.is_far else min(near.x, near.y)
		case:                 size[i] = far[i] if radius.is_far else near[i]
		}
	}
	size.y = size.x if is_circle else size.y
	if size.x <= 0 || size.y <= 0 {
		if e.trail != nil {
			edge_add(e, center, center)
		}
		return true
	}
	top, right := [2]f32{center.x, center.y - size.y}, [2]f32{center.x + size.x, center.y}
	bottom, left := [2]f32{center.x, center.y + size.y}, [2]f32{center.x - size.x, center.y}
	quarter_add(e, right, bottom, false) // https://drafts.csswg.org/css-shapes-1/#basic-shape-path: they begin at the right
	quarter_add(e, bottom, left, true)
	quarter_add(e, left, top, false)
	quarter_add(e, top, right, true)
	return true
}

// Reads a word that says what is inside of lines that cross each other. False if there is one without its comma.
@(private = "file")
rule_read :: proc "contextless" (r: ^Reader, e: ^Edges, has_comma: bool) -> bool {
	before := r^
	if t := next_solid(r); t.kind == .Ident {
		if name := text_of(r.c, t.text); html.same(name, "nonzero") || html.same(name, "evenodd") {
			e.is_even = html.same(name, "evenodd")
			return !has_comma || next_solid(r).kind == .Comma
		}
	}
	r^ = before
	return true
}

// https://drafts.csswg.org/css-shapes-1/#funcdef-basic-shape-polygon
@(private = "file")
polygon_read :: proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32, e: ^Edges) -> bool {
	before := r^
	t := next_solid(r)
	has_rule := t.kind == .Ident && !html.same(text_of(r.c, t.text), "round")
	if has_rule {
		r^ = before
		rule_read(r, e, false) or_return
		t = next_solid(r)
	}
	if t.kind == .Ident && html.same(text_of(r.c, t.text), "round") {
		t = next_solid(r)
		radius := size_read(r, &t, sizes) or_return
		if radius.part != 0 || next_solid(r).kind != .Comma {
			return false
		}
		return polygon_round(r, sizes, box, radius.px, e)
	}
	if has_rule && t.kind != .Comma {
		return false
	} else if !has_rule {
		r^ = before
	}
	first := pair_read(r, sizes, box) or_return
	last := first
	for {
		t = next_solid(r)
		if t.kind == .End {
			edge_add(e, last, first)
			return true
		}
		if t.kind != .Comma {
			return false
		}
		point := pair_read(r, sizes, box) or_return
		edge_add(e, last, point)
		last = point
	}
}

@(private = "file")
ROUND_MOST :: 128 // our choice, for the stack: corners of one that is round. One with more is no good value

// One whose corners are as round as its sides have room for, up to that radius
@(private = "file")
polygon_round :: #force_no_inline proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32, radius: f32, e: ^Edges) -> bool {
	points: [ROUND_MOST][2]f32
	count := 0
	for {
		point := pair_read(r, sizes, box) or_return
		if count == ROUND_MOST {
			return false
		}
		points[count] = point
		count += 1
		t := next_solid(r)
		if t.kind == .End {
			break
		}
		if t.kind != .Comma {
			return false
		}
	}
	way_of :: proc "contextless" (from, to: [2]f32) -> (way: [2]f32, long: f32) {
		way = to - from
		long = math.sqrt(way.x * way.x + way.y * way.y)
		return way / long if long > 0 else {}, long
	}
	start, last: [2]f32
	for corner, i in points[:count] {
		a, before := way_of(corner, points[(i + count - 1) % count])
		b, after := way_of(corner, points[(i + 1) % count])
		cosine := clamp(a.x * b.x + a.y * b.y, -1, 1) // of the angle between both sides
		half := math.sqrt((1 - cosine) / max(1 + cosine, 1e-6)) // its tangent of a half
		along := min(radius / half if half > 1e-3 else 0, before / 2, after / 2) // where the arc leaves the sides
		from, to := corner + a * along, corner + b * along
		if i == 0 {
			start = from
		} else {
			edge_add(e, last, from)
		}
		steps := 1
		if along > 0 {
			steps = clamp(int(math.sqrt(along) * 6), 8, 64) // our choice, as in quarter_add
		}
		// As the weights of a conic that touches both sides. The middle one is the sine of half the angle
		weight := math.sqrt((1 - cosine) / 2)
		at := from
		for step in 1 ..= steps {
			t := f32(step) / f32(steps)
			u := 1 - t
			next_ := (u * u * from + 2 * u * t * weight * corner + t * t * to) / (u * u + 2 * u * t * weight + t * t) if step < steps else to
			edge_add(e, at, next_)
			at = next_
		}
		last = to
	}
	edge_add(e, last, start)
	return true
}

@(private = "file")
PATH_OPS :: 128 // our choice, for the stack. One with more is no good value

// https://www.w3.org/TR/css-shapes-1/#funcdef-basic-shape-path
@(private = "file")
path_read :: #force_no_inline proc "contextless" (r: ^Reader, sizes: ^Sizes, e: ^Edges) -> bool {
	rule_read(r, e, true) or_return
	t := next_solid(r)
	if t.kind != .String || next_solid(r).kind != .End {
		return false
	}
	ops: [PATH_OPS]draw.Path_Op
	points: [3 * PATH_OPS][2]f64
	p := draw.path_open(ops[:], points[:])
	outline.path_read(&p, text_of(r.c, t.text)) or_return // one with a mistake is no good value, unlike in a drawing
	path_add(e, &p, r.c.zoom * zoom_of(sizes))
	return p.error == .None && p.op_count > 0
}

// A place in the box: lengths or words, one for each axis, or a word alone. https://www.w3.org/TR/css-values-4/#position
@(private = "file")
place_read :: proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32) -> (p: [2]f32, ok: bool) {
	parts := [2]Share{{part = 0.5}, {part = 0.5}}
	axes := [2]int{-1, -1} // that a word is for. -1: any
	count, words := 0, 0
	for i in 0 ..< 2 {
		before := r^
		t := next_solid(r)
		if t.kind != .Ident {
			if i == 1 && (t.kind == .Comma || t.kind == .End || t.kind == .Delim) {
				r^ = before
				break
			}
			parts[i] = share_read(r, &t, sizes) or_return
			count += 1
			continue
		}
		name := text_of(r.c, t.text)
		axis, is_word := word_place(name, &parts[i])
		if !is_word { // what follows the place
			if i == 0 {
				return
			}
			r^ = before
			break
		}
		axes[i] = axis
		count += 1
		words += 1
	}
	if axes[0] == 1 || axes[1] == 0 {
		if words != count || axes[0] == axes[1] {
			return
		}
		parts[0], parts[1] = parts[1], parts[0]
	}
	return {share_of(parts[0], box.x), share_of(parts[1], box.y)}, true
}

// Where a word is on its axis, or on both (-1)
@(private = "file")
word_place :: proc "contextless" (name: string, v: ^Share) -> (axis: int, ok: bool) {
	switch {
	case html.same(name, "left"), html.same(name, "x-start"): v^ = {}
	case html.same(name, "right"), html.same(name, "x-end"):  v^ = {part = 1}
	case html.same(name, "top"), html.same(name, "y-start"):  v^, axis = {}, 1
	case html.same(name, "bottom"), html.same(name, "y-end"): v^, axis = {part = 1}, 1
	case html.same(name, "center"): v^, axis = {part = 0.5}, -1
	case: return
	}
	return axis, true
}

// A point that pulls at a curve. https://drafts.csswg.org/css-shapes-2/#typedef-shape-control-point
@(private = "file")
pull_read :: proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32, start, end: [2]f64, is_by: bool) -> (p: [2]f64, ok: bool) {
	before := r^
	pair, is_pair := pair_read(r, sizes, box)
	if !is_pair {
		r^ = before
		pair = place_read(r, sizes, box) or_return
		return {f64(pair.x), f64(pair.y)}, true
	}
	p = {f64(pair.x), f64(pair.y)}
	before = r^
	if t := next_solid(r); t.kind == .Ident && html.same(text_of(r.c, t.text), "from") {
		t = next_solid(r)
		name := text_of(r.c, t.text) if t.kind == .Ident else ""
		switch {
		case html.same(name, "start"):  return p + start, true
		case html.same(name, "end"):    return p + end, true
		case html.same(name, "origin"): return p, true
		}
		return
	}
	r^ = before
	return p + start if is_by else p, true
}

// https://drafts.csswg.org/css-shapes-2/#shape-function
@(private = "file")
commands_read :: #force_no_inline proc "contextless" (r: ^Reader, sizes: ^Sizes, box: [2]f32, e: ^Edges) -> bool {
	ops: [PATH_OPS]draw.Path_Op
	points: [3 * PATH_OPS][2]f64
	p := draw.path_open(ops[:], points[:])
	wide :: #force_inline proc "contextless" (v: [2]f32) -> [2]f64 {
		return {f64(v.x), f64(v.y)}
	}
	is_word :: proc "contextless" (r: ^Reader, t: ^Token, name: string) -> bool {
		return t.kind == .Ident && html.same(text_of(r.c, t.text), name)
	}
	rule_read(r, e, false) or_return
	t := next_solid(r)
	if !is_word(r, &t, "from") {
		return false
	}
	at := wide(place_read(r, sizes, box) or_return)
	start, pull := at, at
	draw.move_to(&p, at.x, at.y)
	t = next_solid(r)
	count := 0
	for ; t.kind == .Comma; count += 1 {
		t = next_solid(r)
		if t.kind != .Ident {
			return false
		}
		name := text_of(r.c, t.text)
		if html.same(name, "close") {
			draw.path_close(&p)
			at, pull = start, start
			t = next_solid(r)
			continue
		}
		way := next_solid(r)
		is_by := is_word(r, &way, "by")
		if !is_by && !is_word(r, &way, "to") {
			return false
		}
		from := at if is_by else {}
		is_across := html.same(name, "hline")
		if is_across || html.same(name, "vline") {
			i := 0 if is_across else 1
			one := next_solid(r)
			v: Share
			if one.kind == .Ident && !is_by {
				if axis, is_place := word_place(text_of(r.c, one.text), &v); !is_place || axis >= 0 && axis != i {
					return false
				}
			} else {
				v = share_read(r, &one, sizes) or_return
			}
			at[i] = from[i] + f64(share_of(v, box[i]))
			draw.line_to(&p, at.x, at.y)
			pull = at
			t = next_solid(r)
			continue
		}
		end := from
		if is_by {
			end += wide(pair_read(r, sizes, box) or_return)
		} else {
			end = wide(place_read(r, sizes, box) or_return)
		}
		t = next_solid(r)
		next_pull := end
		switch {
		case html.same(name, "move"):
			draw.move_to(&p, end.x, end.y)
			start = end
		case html.same(name, "line"): draw.line_to(&p, end.x, end.y)
		case html.same(name, "curve"), html.same(name, "smooth"):
			is_smooth := html.same(name, "smooth")
			a := 2 * at - pull if is_smooth else at
			b := a
			if is_word(r, &t, "with") {
				b = pull_read(r, sizes, box, at, end, is_by) or_return
				a = a if is_smooth else b
				t = next_solid(r)
			} else if !is_smooth {
				return false
			}
			is_cubic := is_smooth && b != a
			if t.kind == .Delim && t.char == '/' && !is_smooth {
				b = pull_read(r, sizes, box, at, end, is_by) or_return
				is_cubic = true
				t = next_solid(r)
			}
			next_pull = b
			if !is_cubic { // one point pulls at both ends
				a, b = at + (b - at) * 2 / 3, end + (b - end) * 2 / 3
			}
			draw.cubic_to(&p, a.x, a.y, b.x, b.y, end.x, end.y)
		case html.same(name, "arc"):
			if !is_word(r, &t, "of") {
				return false
			}
			t = next_solid(r)
			size: [2]f64
			radius := size_read(r, &t, sizes) or_return
			size = f64(share_of(radius, math.sqrt((box.x * box.x + box.y * box.y) / 2))) // one for both counts as that of a circle
			t = next_solid(r)
			if t.kind != .Ident && t.kind != .Comma && t.kind != .End {
				size.x = f64(share_of(radius, box.x))
				size.y = f64(share_of(size_read(r, &t, sizes) or_return, box.y))
				t = next_solid(r)
			}
			large, sweep := false, false
			turn: f64
			has_sweep, has_large, has_turn := false, false, false // each of them can only be said once
			for ; t.kind == .Ident; t = next_solid(r) {
				switch {
				case !has_sweep && (is_word(r, &t, "cw") || is_word(r, &t, "ccw")):
					has_sweep, sweep = true, is_word(r, &t, "cw")
				case !has_large && (is_word(r, &t, "large") || is_word(r, &t, "small")):
					has_large, large = true, is_word(r, &t, "large")
				case !has_turn && is_word(r, &t, "rotate"):
					has_turn = true
					angle := next_solid(r)
					unit := angle_unit(text_of(r.c, angle.text)) if angle.kind == .Dimension else 0
					if unit == 0 {
						return false
					}
					turn = f64(angle.number * unit) * 180 / math.PI
				case: return false
				}
			}
			outline.arc_add(&p, at, end, max(size.x, 0), max(size.y, 0), turn, large, sweep)
		case: return false
		}
		at, pull = end, next_pull
	}
	path_add(e, &p, 1)
	return count > 0 && t.kind == .End && p.error == .None
}

// Each part of a path ends where it began, also if it does not say so.
@(private = "file")
path_add :: proc "contextless" (e: ^Edges, p: ^draw.Path, zoom: f32) {
	narrow :: #force_inline proc "contextless" (v: [2]f64, zoom: f32) -> [2]f32 {
		return {clamp(f32(v.x) * zoom, -FAR, FAR), clamp(f32(v.y) * zoom, -FAR, FAR)}
	}
	start, at: [2]f32
	next_ := 0
	is_trail := e.trail != nil
	if is_trail {
		e.trail.is_closed = p.op_count > 0 && p.ops[p.op_count - 1] == .Close
	}
	for op in p.ops[:p.op_count] {
		n := p.points[next_:]
		switch op {
		case .Move:
			if !is_trail {
				edge_add(e, at, start)
			}
			start = narrow(n[0], zoom)
			at = start
			if is_trail {
				edge_add(e, at, at)
			}
			next_ += 1
		case .Line:
			to := narrow(n[0], zoom)
			edge_add(e, at, to)
			at = to
			next_ += 1
		case .Quad: next_ += 2 // there is none
		case .Cubic:
			a, b, to := narrow(n[0], zoom), narrow(n[1], zoom), narrow(n[2], zoom)
			first, second := at - 2 * a + b, a - 2 * b + to
			bend := math.sqrt(max(first.x * first.x + first.y * first.y, second.x * second.x + second.y * second.y)) * (0.75 / draw.STRAY) // as lib:draw has it for a path
			steps := int(math.ceil(math.sqrt(clamp(bend, 1, 256 * 256))))
			from := at
			way := a - from
			for i in 1 ..= steps {
				t := f32(i) / f32(steps)
				u := 1 - t
				point := u * u * u * from + 3 * u * u * t * a + 3 * u * t * t * b + t * t * t * to if i < steps else to
				next_way := u * u * (a - from) + 2 * u * t * (b - a) + t * t * (to - b)
				edge_add(e, at, point, way, next_way)
				at, way = point, next_way
			}
			next_ += 3
		case .Close:
			edge_add(e, at, start)
			at = start
		}
	}
	if !is_trail {
		edge_add(e, at, start)
	}
}
