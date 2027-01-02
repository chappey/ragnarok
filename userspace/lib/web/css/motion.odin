#+vet !unused-procedures
package css

import "lib:draw"
import "lib:draw/outline"
import "lib:math"
import "lib:strings"
import "lib:web/html"

/*
Boxes that are put somewhere on a path, and turned the way that it goes there. https://drafts.csswg.org/motion-1/

The path is that of a ray, of a shape as in shape.odin, or of an element of a drawing in the same page. Nobody keeps it: it is
gone along twice, once for its length and once up to the place.
Left out: `offset` for all of them at once, paths in other files, and units and percentages in the attributes of a drawing.
*/

// What a path goes by, from the corner of the box that `transform-box` names
Motion_Ground :: struct {
	at, size: [2]f32, // the border box of the element that makes the containing block
	pad:      [Side]f32, // of that one: border and padding
	style:    ^Style, // or nil if it is the window or a drawing
	own:      [2]f32, // the corner of the border box of the element itself
	d:        ^html.Document, // for links
}

// Goes along lines up to a place on them
@(private)
Trail :: struct {
	want:       f32, // how far along that is
	total:      f32, // how long all of them are
	at, way:    [2]f32, // the place, and where the lines go there. Behind their end it is that one
	has_begun:  bool, // `at` is known
	has_way:    bool,
	found:      bool,
	is_closed:  bool, // it goes around and around
}

// `way_a` and `way_b`: see edge_add
@(private)
trail_add :: proc "contextless" (t: ^Trail, a, b, way_a, way_b: [2]f32) {
	even :: proc "contextless" (v, other: [2]f32) -> [2]f32 {
		long := math.sqrt(v.x * v.x + v.y * v.y)
		return v / long if long > 0 else other
	}
	if !t.has_begun {
		t.at, t.has_begun = a, true
	}
	long := math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
	if !(long > 0) {
		return
	}
	if !t.found {
		first, last := even(way_a, (b - a) / long), even(way_b, (b - a) / long)
		part := clamp((t.want - t.total) / long, 0, 1)
		t.at, t.way, t.has_way = a + (b - a) * part, first + (last - first) * part, true
		t.found = t.want <= t.total + long + 1e-3 // at a corner it still goes the way that it came
	}
	t.total += long
}

// Where the path of an element puts it
@(private)
Motion :: struct {
	at:    [2]f32,
	angle: f32, // in radians
}

@(private = "file")
Ray_Size :: enum u8 {
	Closest_Side, Closest_Corner, Farthest_Side, Farthest_Corner, Sides,
}

@(private = "file", rodata)
ray_sizes := [Ray_Size]string {
	.Closest_Side = "closest-side", .Closest_Corner = "closest-corner", .Farthest_Side = "farthest-side", .Farthest_Corner = "farthest-corner", .Sides = "sides",
}

@(private = "file")
Ray :: struct {
	angle:   f32,
	size:    Ray_Size,
	contain: bool, // the box stays within that size
	has_at:  bool,
	at:      [2]Len,
}

// What `offset-path` says
@(private = "file")
Path :: struct {
	using shape: Shape,
	is_ray:      bool, // and `shape` has only the box
	ray:         Ray,
}

// https://drafts.csswg.org/motion-1/#offset-path-property
@(private = "file")
offset_path_read :: proc "contextless" (c: ^Sheets, text: Span, sizes: ^Sizes) -> (path: Path, ok: bool) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	before := r
	t := next_solid(&r)
	if t.kind == .Ident { // the box can also stand in front
		before = r
		t = next_solid(&r)
	}
	is_link := t.kind == .Url
	if !is_link && (t.kind != .Function || !html.same(text_of(c, t.text), "ray")) {
		shape, fits := shape_read(c, int(text.at), int(text.at + text.count), true)
		if fits && is_path(c, &shape) { // nothing is inside of it, so it has no rule for that
			inside := Reader{c, int(shape.basic.at), int(shape.basic.at + shape.basic.count)}
			next_solid(&inside)
			fits = next_solid(&inside).kind == .String
		}
		return {shape = shape}, fits && shape.kind != .None && shape.box != .Margin && shape.box != .Half_Border
	}
	if is_link { // unlike in `clip-path` it can have a box
		path.kind, path.pick.url = .Link, t.text
	} else {
		inside := r.at
		block_skip(&r)
		end := r.at - 1 if c.bytes[r.at - 1] == ')' else r.at
		path.ray = ray_read(c, inside, end, sizes) or_return
		path.is_ray = true
	}
	// What is left is the box, if it is on one side of it
	front, back := span(int(text.at), before.at), span(r.at, int(text.at + text.count))
	has_front, has_back := strings.trim(text_of(c, front)) != "", strings.trim(text_of(c, back)) != ""
	if has_front && has_back {
		return
	}
	path.box = .Border
	if has_front || has_back {
		one := front if has_front else back
		box := shape_read(c, int(one.at), int(one.at + one.count), true) or_return
		if box.kind != .Box || box.box == .Margin || box.box == .Half_Border {
			return
		}
		path.box = box.box
	}
	return path, true
}

// https://drafts.csswg.org/motion-1/#ray-function
@(private = "file")
ray_read :: proc "contextless" (c: ^Sheets, from, to: int, sizes: ^Sizes) -> (ray: Ray, ok: bool) {
	r := Reader{c, from, to}
	has_angle, has_size := false, false
	loop: for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: break loop
		case .Ident:
			name := text_of(c, t.text)
			if html.same(name, "at") {
				ray.at = place_lengths(c, span(r.at, to), sizes) or_return
				ray.has_at = true
				break loop
			}
			if html.same(name, "contain") && !ray.contain {
				ray.contain = true
				continue
			}
			is_known := false
			for word, size in ray_sizes {
				if html.same(name, word) && !has_size {
					ray.size, has_size, is_known = size, true, true
				}
			}
			if !is_known {
				return
			}
		case:
			if has_angle {
				return
			}
			if t.kind == .Function {
				block_skip(&r)
			}
			angle := argument_read(c, int(t.at), r.at, sizes) or_return
			if !angle.is_angle || angle.is_number && t.kind != .Function {
				return
			}
			ray.angle, has_angle = angle.value, true
		}
	}
	return ray, has_angle
}

// A place as in `offset-position`, which can have up to four values. https://www.w3.org/TR/css-values-4/#position
@(private = "file")
place_lengths :: proc "contextless" (c: ^Sheets, text: Span, sizes: ^Sizes) -> (at: [2]Len, ok: bool) {
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, int(text.at), int(text.at + text.count), sizes, &pieces) or_return
	if count == 0 || count == 3 || count > 4 {
		return
	}
	for piece in pieces[:count] {
		if piece.comma || piece.slash {
			return
		}
	}
	both := position_take(c, pieces[:count], sizes) or_return
	for &one, i in both {
		at[i] = length_make(c, &one, sizes)
	}
	return at, true
}

@(private = "file")
place_in :: proc "contextless" (at: [2]Len, room: [2]f32) -> [2]f32 {
	return {at.x.px + f32(at.x.part) * room.x / 10000, at.y.px + f32(at.y.part) * room.y / 10000}
}

@(private = "file")
Turning :: struct {
	is_fixed: bool, // it does not go by the path
	angle:    f32, // on top of that
}

// https://drafts.csswg.org/motion-1/#offset-rotate-property
@(private = "file")
turning_read :: proc "contextless" (c: ^Sheets, text: Span, sizes: ^Sizes) -> (turning: Turning, ok: bool) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	has_word, has_angle := false, false
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if t.kind == .Ident {
			name := text_of(c, t.text)
			is_back := html.same(name, "reverse")
			if has_word || !is_back && !html.same(name, "auto") {
				return
			}
			has_word = true
			turning.angle += math.PI if is_back else 0
			continue
		}
		if has_angle {
			return
		}
		if t.kind == .Function {
			block_skip(&r)
		}
		angle := argument_read(c, int(t.at), r.at, sizes) or_return
		if !angle.is_angle || angle.is_number && t.kind != .Function {
			return
		}
		turning.angle += angle.value
		has_angle = true
	}
	turning.is_fixed = !has_word
	return turning, has_word || has_angle
}

// Keeps the text if it is a good one, and nothing for what a property has to begin with.
@(private)
motion_read :: proc "contextless" (c: ^Sheets, property: Property, from, to: int) -> bool {
	s := span(from, to)
	r := Reader{c, from, to}
	word := ""
	if first := next_solid(&r); first.kind == .Ident && next_solid(&r).kind == .End {
		word = text_of(c, first.text)
	}
	sizes := Sizes{font = 16, root = 16, line = 18}
	#partial switch Others(int(property) - P_OTHERS) {
	case .Offset_Path:
		if html.same(word, "none") {
			s = {}
		} else {
			offset_path_read(c, s, &sizes) or_return
		}
	case .Offset_Distance:
		far := argument_read(c, from, to, &sizes) or_return
		if !far.is_length {
			return false
		}
	case .Offset_Position:
		if html.same(word, "normal") {
			s = {}
		} else if !html.same(word, "auto") {
			place_lengths(c, s, &sizes) or_return
		}
	case .Offset_Anchor:
		if html.same(word, "auto") {
			s = {}
		} else {
			place_lengths(c, s, &sizes) or_return
		}
	case .Offset_Rotate:
		if html.same(word, "auto") {
			s = {}
		} else {
			turning_read(c, s, &sizes) or_return
		}
	}
	put(c, property, {kind = .Text, span = s})
	return true
}

// The point of a box that is put on the path. https://drafts.csswg.org/motion-1/#offset-anchor-property
@(private)
anchor_of :: proc "contextless" (c: ^Sheets, s: ^Style, size: [2]f32) -> [2]f32 {
	if text := rare_of(c, s).offset_anchor; text.count > 0 {
		sizes := sizes_of(c, s)
		if at, ok := place_lengths(c, text, &sizes); ok {
			return place_in(at, size)
		}
	}
	return origin_of(c, s, size.x, size.y).xy
}

@(private)
motion_matrix :: proc "contextless" (m: Motion, anchor: [2]f32) -> Matrix {
	return matrix_join(matrix_join(matrix_shift(-anchor.x, -anchor.y), matrix_turn({0, 0, 1}, m.angle)), matrix_shift(m.at.x, m.at.y))
}

// Where the path of an element with one puts a box of that size. https://drafts.csswg.org/motion-1/#calculating-the-computed-distance-along-a-path
@(private)
motion_of :: #force_no_inline proc "contextless" (c: ^Sheets, s: ^Style, own: [2]f32, g: ^Motion_Ground) -> (m: Motion) {
	r := rare_of(c, s)
	sizes := sizes_of(c, s)
	path, ok := offset_path_read(c, r.offset_path, &sizes)
	if !ok {
		return
	}
	none: Style
	around := g.style if g.style != nil else &none
	at, room := shape_box(around, path.box, g.size, {}, g.pad)
	// https://drafts.csswg.org/motion-1/#offset-position-property
	begin := at + room / 2
	if text := r.offset_position; text.count > 0 {
		if place, is_place := place_lengths(c, text, &sizes); is_place {
			begin = at + place_in(place, room)
		} else { // auto
			begin = g.own - g.at
		}
	}
	far: Argument
	if r.offset_distance.count > 0 {
		far = argument_read(c, int(r.offset_distance.at), int(r.offset_distance.at + r.offset_distance.count), &sizes) or_else {}
	}
	way: f32
	if path.is_ray {
		if path.ray.has_at {
			begin = at + place_in(path.ray.at, room)
		}
		sine, cosine := math.sincos(path.ray.angle)
		long := ray_length(&path.ray, begin - at, room, {sine, -cosine})
		if path.ray.contain {
			long = max(long - max(own.x, own.y) / 2, 0)
		}
		m.at = g.at + begin + [2]f32{sine, -cosine} * (far.value + far.part * long)
		way = path.ray.angle - math.PI / 2
	} else {
		trail: Trail
		walk(c, s, &path, around, g, begin, &trail)
		want := far.value + far.part * trail.total
		if trail.is_closed && trail.total > 0 {
			want = math.mod(want, trail.total)
			want += trail.total if want < 0 else 0
		}
		trail = {want = clamp(want, 0, trail.total)}
		walk(c, s, &path, around, g, begin, &trail)
		m.at = g.at + trail.at
		way = math.atan2(trail.way.y, trail.way.x) if trail.has_way else 0
	}
	turning := Turning{}
	if r.offset_rotate.count > 0 {
		turning = turning_read(c, r.offset_rotate, &sizes) or_else {}
	}
	angle := (turning.angle + (0 if turning.is_fixed else way)) * 180 / math.PI
	if whole := math.round(angle); abs(angle - whole) < 1e-4 { // so that a sum of whole degrees is as exact as one that rotate() has
		angle = whole
	}
	m.angle = angle * (math.PI / 180)
	return
}

// https://drafts.csswg.org/motion-1/#size-sides. `at` is where it begins in the box.
@(private = "file")
ray_length :: proc "contextless" (ray: ^Ray, at, room, way: [2]f32) -> f32 {
	near := [2]f32{min(abs(at.x), abs(room.x - at.x)), min(abs(at.y), abs(room.y - at.y))}
	far := [2]f32{max(abs(at.x), abs(room.x - at.x)), max(abs(at.y), abs(room.y - at.y))}
	switch ray.size {
	case .Closest_Side:    return min(near.x, near.y)
	case .Farthest_Side:   return max(far.x, far.y)
	case .Closest_Corner:  return math.sqrt(near.x * near.x + near.y * near.y)
	case .Farthest_Corner: return math.sqrt(far.x * far.x + far.y * far.y)
	case .Sides: // up to where it leaves the box, if it is in there
		long := f32(math.INF)
		for i in 0 ..< 2 {
			if at[i] < 0 || at[i] > room[i] {
				return 0
			}
			if abs(way[i]) > 1e-6 {
				long = min(long, ((room[i] if way[i] > 0 else 0) - at[i]) / way[i])
			}
		}
		return long if long < f32(math.INF) else 0
	}
	return 0
}

// Goes along the path of an element, from the corner of the border box in `g`
@(private = "file")
walk :: proc "contextless" (c: ^Sheets, s: ^Style, path: ^Path, around: ^Style, g: ^Motion_Ground, begin: [2]f32, trail: ^Trail) {
	switch {
	case path.kind == .Link:
		at, _ := shape_box(around, path.box, g.size, {}, g.pad)
		link_walk(c, s, path.pick.url, at, g.d, trail)
		if !trail.has_begun { // https://drafts.csswg.org/motion-1/#valdef-offset-path-url: as path("m 0 0")
			trail.at = at
		}
	case is_path(c, path): // it begins where the box is
		shape_track(c, s, path, &Style{}, {}, {}, {}, trail)
		trail.at += g.own - g.at
	case: shape_track(c, s, path, around, g.size, g.pad, begin, trail)
	}
}

@(private = "file")
LINK_OPS :: 128 // our choice, for the stack, as for path(). What is behind them is left out

// The shape of an element in a drawing. https://www.w3.org/TR/SVG2/shapes.html
@(private = "file")
link_walk :: #force_no_inline proc "contextless" (c: ^Sheets, s: ^Style, url: Span, at: [2]f32, d: ^html.Document, trail: ^Trail) {
	link := strings.trim(text_of(c, url))
	if d == nil || len(link) < 2 || link[0] != '#' {
		return
	}
	id := html.named(d, link[1:])
	if id == 0 || d.nodes[id].space != .Svg {
		return
	}
	number_of :: proc "contextless" (d: ^html.Document, id: html.Id, name: string) -> (v: f64, ok: bool) #optional_ok {
		text := html.attr(d, id, name) or_return
		r := outline.Reader{text = text}
		return outline.number_next(&r)
	}
	ops: [LINK_OPS]draw.Path_Op
	points: [3 * LINK_OPS][2]f64
	p := draw.path_open(ops[:], points[:])
	round :: proc "contextless" (p: ^draw.Path, center, size: [2]f64) {
		right, left := center + {size.x, 0}, center - {size.x, 0}
		draw.move_to(p, right.x, right.y)
		if size.x > 0 && size.y > 0 {
			outline.arc_add(p, right, left, size.x, size.y, 0, false, true)
			outline.arc_add(p, left, right, size.x, size.y, 0, false, true)
			draw.path_close(p)
		}
	}
	switch html.element_name(d, id).local {
	case "path":
		text, _ := html.attr(d, id, "d")
		outline.path_read(&p, text)
	case "line":
		draw.move_to(&p, number_of(d, id, "x1"), number_of(d, id, "y1"))
		draw.line_to(&p, number_of(d, id, "x2"), number_of(d, id, "y2"))
	case "polyline", "polygon":
		text, _ := html.attr(d, id, "points")
		r := outline.Reader{text = text}
		for count := 0;; count += 1 {
			x, has_x := outline.number_next(&r)
			y, has_y := outline.number_next(&r)
			if !has_x || !has_y {
				break
			}
			if count == 0 {
				draw.move_to(&p, x, y)
			} else {
				draw.line_to(&p, x, y)
			}
		}
		if p.op_count > 0 && html.element_name(d, id).local == "polygon" {
			draw.path_close(&p)
		}
	case "circle": round(&p, {number_of(d, id, "cx"), number_of(d, id, "cy")}, number_of(d, id, "r"))
	case "ellipse":
		rx, has_rx := number_of(d, id, "rx")
		ry, has_ry := number_of(d, id, "ry")
		round(&p, {number_of(d, id, "cx"), number_of(d, id, "cy")}, {rx if has_rx else ry, ry if has_ry else rx}) // one that is not there is as the other
	case "rect":
		low := [2]f64{number_of(d, id, "x"), number_of(d, id, "y")}
		size := [2]f64{max(number_of(d, id, "width"), 0), max(number_of(d, id, "height"), 0)}
		rx, has_rx := number_of(d, id, "rx")
		ry, has_ry := number_of(d, id, "ry")
		r := [2]f64{clamp(rx if has_rx else ry, 0, size.x / 2), clamp(ry if has_ry else rx, 0, size.y / 2)}
		if r.x == 0 || r.y == 0 {
			r = {}
		}
		high := low + size
		draw.move_to(&p, low.x + r.x, low.y)
		for side in ([4][2][2]f64{ // where each side ends, and the corner behind it
			{{high.x - r.x, low.y}, {high.x, low.y + r.y}},
			{{high.x, high.y - r.y}, {high.x - r.x, high.y}},
			{{low.x + r.x, high.y}, {low.x, high.y - r.y}},
			{{low.x, low.y + r.y}, {low.x + r.x, low.y}},
		}) {
			draw.line_to(&p, side[0].x, side[0].y)
			outline.arc_add(&p, side[0], side[1], r.x, r.y, 0, false, true)
		}
		draw.path_close(&p)
	}
	path_track(&p, at, c.zoom * s.zoom, trail)
}

// For a part of a drawing, in its own pixels: where its point is put, the angle in degrees, and that point as a length and as a
// part of the box that `transform-box` names, for each axis.
part_offset :: proc "contextless" (c: ^Sheets, s: ^Style, g: ^Motion_Ground) -> (n: [7]f32, ok: bool) {
	r := rare_of(c, s)
	if r.offset_path.count == 0 {
		return
	}
	zoom := max(c.zoom * s.zoom, 1e-3)
	m := motion_of(c, s, {}, g)
	anchor: [2]Len // without an origin it is the corner. https://www.w3.org/TR/css-transforms-1/#transform-origin-property
	sizes := sizes_of(c, s)
	if text := r.offset_anchor if r.offset_anchor.count > 0 else r.origin; text.count > 0 {
		anchor = place_lengths(c, text, &sizes) or_else {}
	}
	n = {m.at.x / zoom, m.at.y / zoom, m.angle * 180 / math.PI, anchor.x.px / zoom, f32(anchor.x.part) / 10000, anchor.y.px / zoom, f32(anchor.y.part) / 10000}
	for v in n {
		if !(abs(v) < 1e8) {
			return
		}
	}
	return n, true
}
