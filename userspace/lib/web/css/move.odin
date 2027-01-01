#+vet !unused-procedures
package css

import "lib:web/html"
import "lib:math"

/*
What moves a box after it has its place. Services 64.7

Transforms 1, of February 2019     https://www.w3.org/TR/css-transforms-1/#two-d-transform-functions
Transforms 2, for the single ones  https://www.w3.org/TR/css-transforms-2/#individual-transforms

A matrix has all three dimensions. What is seen of it is a Flat, which says where a point of a plane goes on the page.
*/
// [doc:services/64#64]

// As matrix3d() has it: where x, y, z and 1 go, four numbers for each. https://www.w3.org/TR/css-transforms-2/#funcdef-matrix3d
Matrix :: [16]f32

MATRIX_ONE :: Matrix{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}

// Those that matrix() has, in its order
@(private)
PLANE :: [6]int{0, 1, 4, 5, 12, 13}

// First `inner`, then `outer`
matrix_join :: proc "contextless" (inner, outer: Matrix) -> (m: Matrix) {
	for column in 0 ..< 4 {
		for row in 0 ..< 4 {
			for k in 0 ..< 4 {
				m[column * 4 + row] += outer[k * 4 + row] * inner[column * 4 + k]
			}
		}
	}
	return
}

matrix_shift :: proc "contextless" (x, y: f32, z := f32(0)) -> Matrix {
	return {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1}
}

// The same around another point than the corner
matrix_around :: proc "contextless" (m: Matrix, x, y: f32, z := f32(0)) -> Matrix {
	return matrix_join(matrix_join(matrix_shift(-x, -y, -z), m), matrix_shift(x, y, z))
}

// Whether matrix() can say it. https://www.w3.org/TR/css-transforms-2/#2d-matrix
@(private)
is_plane :: proc "contextless" (m: Matrix) -> bool {
	return m[2] == 0 && m[3] == 0 && m[6] == 0 && m[7] == 0 && m[8] == 0 && m[9] == 0 && m[10] == 1 && m[11] == 0 && m[14] == 0 && m[15] == 1
}

// What is seen from an eye that is so far away. https://www.w3.org/TR/css-transforms-2/#perspective-matrix
@(private)
matrix_view :: proc "contextless" (away: f32) -> Matrix {
	m := MATRIX_ONE
	m[11] = -1 / max(away, 1) // https://www.w3.org/TR/css-transforms-2/#perspective-property
	return m
}

// https://www.w3.org/TR/css-transforms-2/#Rotate3dDefined
@(private)
matrix_turn :: proc "contextless" (axis: [3]f32, angle: f32) -> Matrix {
	size := math.sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z)
	if !(size > 0) {
		return MATRIX_ONE
	}
	a := axis / size
	s, c := math.sincos(angle)
	d := 1 - c
	q := a * a
	q += (1 - q) * c // just 1 along the axis, so that a turn in the plane stays in it: see is_plane
	return {
		q.x, a.x * a.y * d + a.z * s, a.x * a.z * d - a.y * s, 0,
		a.x * a.y * d - a.z * s, q.y, a.y * a.z * d + a.x * s, 0,
		a.x * a.z * d + a.y * s, a.y * a.z * d - a.x * s, q.z, 0,
		0, 0, 0, 1,
	}
}

// Whether nothing of what is moved so is seen: because there is no way back from there, or it shows its back and `hides` that.
// https://www.w3.org/TR/css-transforms-1/#transform-function-lists https://www.w3.org/TR/css-transforms-2/#backface-visibility-property
is_lost :: proc "contextless" (m: Matrix, hides: bool) -> bool {
	three :: proc "contextless" (m: ^[4][4]f64, rows, columns: [3]int) -> f64 {
		at :: #force_inline proc "contextless" (m: ^[4][4]f64, column, row: int) -> f64 {
			return m[column][row]
		}
		r, c := rows, columns
		return at(m, c[0], r[0]) * (at(m, c[1], r[1]) * at(m, c[2], r[2]) - at(m, c[2], r[1]) * at(m, c[1], r[2])) -
			at(m, c[1], r[0]) * (at(m, c[0], r[1]) * at(m, c[2], r[2]) - at(m, c[2], r[1]) * at(m, c[0], r[2])) +
			at(m, c[2], r[0]) * (at(m, c[0], r[1]) * at(m, c[1], r[2]) - at(m, c[1], r[1]) * at(m, c[0], r[2]))
	}
	n: [4][4]f64
	for v, i in m {
		n[i / 4][i % 4] = f64(v)
	}
	seen := three(&n, {0, 1, 3}, {0, 1, 3})
	whole := n[0][2] * three(&n, {0, 1, 3}, {1, 2, 3}) - n[1][2] * three(&n, {0, 1, 3}, {0, 2, 3}) +
		n[2][2] * seen - n[3][2] * three(&n, {0, 1, 3}, {0, 1, 2})
	return abs(whole) < 1e-18 || hides && seen * whole < -1e-12
}

// Where a point of a plane goes: x is (f[0] * x + f[1] * y + f[2]) / w, y the same of the next three, and w of the last three.
// What has no w above 0 is behind the eye.
Flat :: [9]f64

flat_of :: proc "contextless" (m: Matrix) -> Flat {
	return {f64(m[0]), f64(m[4]), f64(m[12]), f64(m[1]), f64(m[5]), f64(m[13]), f64(m[3]), f64(m[7]), f64(m[15])}
}

flat_back :: proc "contextless" (f: Flat) -> (back: Flat, ok: bool) {
	back = {
		f[4] * f[8] - f[5] * f[7], f[2] * f[7] - f[1] * f[8], f[1] * f[5] - f[2] * f[4],
		f[5] * f[6] - f[3] * f[8], f[0] * f[8] - f[2] * f[6], f[2] * f[3] - f[0] * f[5],
		f[3] * f[7] - f[4] * f[6], f[1] * f[6] - f[0] * f[7], f[0] * f[4] - f[1] * f[3],
	}
	d := f[0] * back[0] + f[1] * back[3] + f[2] * back[6]
	if !(abs(d) > 1e-9) {
		return
	}
	for &v in back {
		v /= d
	}
	return back, true
}

// Whether nothing is as near as something else, and all of it moves by the same
flat_is_even :: #force_inline proc "contextless" (f: Flat) -> bool {
	return f[6] == 0 && f[7] == 0
}

flat_is_shift :: #force_inline proc "contextless" (f: Flat) -> bool {
	return f[0] == 1 && f[1] == 0 && f[3] == 0 && f[4] == 1 && f[6] == 0 && f[7] == 0 && f[8] == 1
}

// First the one, and then the other
flat_join :: proc "contextless" (first, then: Flat) -> (both: Flat) {
	for row in 0 ..< 3 {
		for column in 0 ..< 3 {
			both[row * 3 + column] = then[row * 3] * first[column] + then[row * 3 + 1] * first[3 + column] + then[row * 3 + 2] * first[6 + column]
		}
	}
	return
}

// Not ok for what is behind the eye
flat_point :: #force_inline proc "contextless" (f: Flat, at: [2]f64) -> (to: [2]f64, ok: bool) {
	w := f[6] * at.x + f[7] * at.y + f[8]
	if !(w > 0) {
		return
	}
	return {(f[0] * at.x + f[1] * at.y + f[2]) / w, (f[3] * at.x + f[4] * at.y + f[5]) / w}, true
}

// Whether an element is moved so, also if it is to nowhere: such a one is a place to hold on to for those in it. What only says
// how those in it are seen is one as well. https://www.w3.org/TR/css-transforms-2/#transform-style-property
moves :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	r := rare_of(c, s)
	return r.transform.count | r.translate.count | r.rotate.count | r.scale.count != 0 || bool(r.has_view) || s.word[.Transform_Style] == .Preserve_3d
}

// Whether what is fixed in an element stays in it. https://www.w3.org/TR/css-position-3/#fixed-cb
holds_fixed :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return moves(c, s) || rare_of(c, s).filter.count > 0
}

// For a box of that size, from its upper left corner: see box_of
moved :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> Matrix {
	r := rare_of(c, s)
	sizes := sizes_of(c, s)
	m := MATRIX_ONE
	list_apply(c, r.transform, &sizes, w, h, &m)
	singles_apply(c, r, &sizes, w, h, &m)
	at := origin_of(c, s, w, h)
	m = matrix_around(m, at.x, at.y, at.z)
	for v in m {
		if !(abs(v) < 1e8) { // also what is no number
			return MATRIX_ONE
		}
	}
	return m
}

// How what is in a box of that size is seen, from its upper left corner. https://www.w3.org/TR/css-transforms-2/#perspective
view_of :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> (m: Matrix, ok: bool) {
	r := rare_of(c, s)
	if !r.has_view {
		return
	}
	at := view_origin(c, s, w, h)
	return matrix_around(matrix_view(r.perspective), at.x, at.y), true
}

// The value of view-transition-name, or an empty text for `none`.
// https://www.w3.org/TR/css-view-transitions-1/#view-transition-name-prop
@(private)
view_name_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Ident || next_solid(&r).kind != .End || html.same(text_of(c, t.text), "default") {
		return
	}
	return {} if html.same(text_of(c, t.text), "none") else span(from, to), true
}

// Whether those in an element share its space, and do not lie in its plane.
// https://www.w3.org/TR/css-transforms-2/#grouping-property-values
is_deep :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return s.word[.Transform_Style] == .Preserve_3d && s.word[.Overflow_X] == .Visible && s.word[.Overflow_Y] == .Visible && s.opacity >= 1 &&
		!s.masked && rare_of(c, s).filter.count == 0 && rare_of(c, s).view_name.count == 0 && s.word[.Clip] == .Visible && s.word[.Clip_Path] == .Visible && .Paint not_in keeps_of(c, s)
}

// `transform` alone, as if all of it was around the corner of the box
@(private)
transform_of :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> Matrix {
	sizes := sizes_of(c, s)
	m := MATRIX_ONE
	list_apply(c, rare_of(c, s).transform, &sizes, w, h, &m)
	return m
}

@(private = "file")
singles_apply :: proc "contextless" (c: ^Sheets, r: ^Rare, sizes: ^Sizes, w, h: f32, m: ^Matrix) {
	single_apply(c, .Scale, r.scale, sizes, w, h, m)
	single_apply(c, .Rotate, r.rotate, sizes, w, h, m)
	single_apply(c, .Translate, r.translate, sizes, w, h, m)
}

// The point of a box that stays where it is. https://www.w3.org/TR/css-transforms-1/#transform-origin-property
@(private)
origin_of :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> (at: [3]f32) {
	both, z := origin_lengths(c, s, rare_of(c, s).origin)
	return {both.x.px + f32(both.x.part) * w / 10000, both.y.px + f32(both.y.part) * h / 10000, z}
}

// And the one that the eye is in front of. https://www.w3.org/TR/css-transforms-2/#perspective-origin-property
@(private)
view_origin :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> [2]f32 {
	both, _ := origin_lengths(c, s, rare_of(c, s).view_at)
	return {both.x.px + f32(both.x.part) * w / 10000, both.y.px + f32(both.y.part) * h / 10000}
}

@(private = "file")
origin_lengths :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span) -> (both: [2]Len, z: f32) {
	both = {{part = 5000}, {part = 5000}}
	if text.count == 0 {
		return
	}
	sizes := sizes_of(c, s)
	pieces: [PIECES_MOST]Piece
	count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces)
	if !ok {
		return
	}
	if found, fits := position_take(c, pieces[:min(count, 2)], &sizes); fits {
		for &d, i in found {
			both[i] = length_make(c, &d, &sizes)
		}
		z = length_make(c, &pieces[2].d, &sizes).px if count == 3 else 0
	}
	return
}

// -- Parts of a drawing --

// How a part of an SVG drawing is moved in the plane, in its own pixels, for a box that is only known once it is drawn: what
// matrix() has, and how much more of e and f there is for each pixel of the width of that box, and of its height.
Part_Move :: [10]f32

Part_Moves :: struct {
	list, single:         Part_Move, // of `transform`, and of the other three together
	has_list, has_single: bool,
	origin:               [2]Len,
	has_origin:           bool,
}

// `around` is the drawing itself, if the part is right in it, and `size` how large that is.
// https://www.w3.org/TR/css-transforms-1/#svg-transform
part_moves :: proc "contextless" (c: ^Sheets, s, around: ^Style, size: [2]f32) -> (moves: Part_Moves) {
	r := rare_of(c, s)
	moves.has_list = r.transform.count > 0
	moves.has_single = r.translate.count | r.rotate.count | r.scale.count != 0
	moves.has_origin = r.origin.count > 0
	zoom := max(c.zoom * s.zoom, 1e-3)
	if moves.has_origin {
		moves.origin, _ = origin_lengths(c, s, r.origin)
		for &one in moves.origin {
			one.px /= zoom
		}
	}
	SPAN :: 1024
	list, single: [3]Matrix
	for box, i in ([3][2]f32{{}, {SPAN, 0}, {0, SPAN}}) {
		sizes := sizes_of(c, s)
		list[i], single[i] = MATRIX_ONE, MATRIX_ONE
		list_apply(c, r.transform, &sizes, box.x, box.y, &list[i])
		singles_apply(c, r, &sizes, box.x, box.y, &single[i])
	}
	if around != nil && (moves.has_list || moves.has_single) {
		if view, ok := view_of(c, around, size.x, size.y); ok { // then all of it is known
			at := origin_of(c, s, size.x, size.y) if moves.has_origin else {}
			sizes := sizes_of(c, s)
			m := MATRIX_ONE
			list_apply(c, r.transform, &sizes, size.x, size.y, &m)
			singles_apply(c, r, &sizes, size.x, size.y, &m)
			m = matrix_join(matrix_around(m, at.x, at.y, at.z), view)
			return {list = part_move({m, m, m}, SPAN, zoom), has_list = true}
		}
	}
	moves.list, moves.single = part_move(list, SPAN, zoom), part_move(single, SPAN, zoom)
	return
}

@(private = "file")
part_move :: proc "contextless" (all: [3]Matrix, span, zoom: f32) -> (to: Part_Move) {
	all := all
	for &m in all { // drawings have no depth, so all of it is as near as its corner
		by := 1 / m[15] if m[15] > 0 else 1
		for &v in m {
			v *= by
		}
	}
	for from, i in PLANE {
		to[i] = all[0][from] if i < 4 else all[0][from] / zoom
	}
	for i in 0 ..< 2 {
		to[6 + 2 * i] = (all[1 + i][12] - all[0][12]) / span
		to[7 + 2 * i] = (all[1 + i][13] - all[0][13]) / span
	}
	return
}

// Keeps the text if it is a good one, and nothing for `none`.
@(private)
move_read :: proc "contextless" (c: ^Sheets, property: Property, from, to: int) -> bool {
	r := Reader{c, from, to}
	s := span(from, to)
	if first := next_solid(&r); first.kind == .Ident && word_find(text_of(c, first.text)) == .None && next_solid(&r).kind == .End {
		s = {}
	}
	sizes := Sizes{font = 16, root = 16, line = 18}
	m := MATRIX_ONE
	#partial switch p := Others(int(property) - P_OTHERS); p {
	case .Transform:                 list_apply(c, s, &sizes, 100, 100, &m) or_return
	case .Translate, .Rotate, .Scale: single_apply(c, p, s, &sizes, 100, 100, &m) or_return
	case:
		pieces: [PIECES_MOST]Piece
		count := pieces_read(c, from, to, &sizes, &pieces) or_return
		if count > (3 if p == .Transform_Origin else 2) || count == 3 && (pieces[2].d.kind == .Percent || !length_fits(.Top, &pieces[2].d)) {
			return false
		}
		for piece in pieces[:count] {
			if piece.comma || piece.slash {
				return false
			}
		}
		position_take(c, pieces[:min(count, 2)], &sizes) or_return
	}
	put(c, property, {kind = .Text, span = s})
	return true
}

// Keeps the functions of a filter if they are good ones. https://www.w3.org/TR/filter-effects-1/#FilterProperty
@(private)
filter_read :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	s := span(from, to)
	if t := next_solid(&r); t.kind == .Ident {
		if word_find(text_of(c, t.text)) != .None || next_solid(&r).kind != .End {
			return false
		}
		s = {}
	} else if !filters_fit(c, from, to) {
		return false
	}
	put(c, of_other(.Filter), {kind = .Text, span = s})
	return true
}

// Whether these are the functions of a filter, at least one
@(private)
filters_fit :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	sizes := Sizes{font = 16, root = 16, line = 18}
	t := next_solid(&r)
	if t.kind == .End {
		return false
	}
	for ; t.kind != .End; t = next_solid(&r) {
		if t.kind == .Url {
			continue
		}
		if t.kind != .Function {
			return false
		}
		start, end := r.at, 0
		for depth := 1; depth > 0; {
			one := next(&r)
			#partial switch one.kind {
			case .Open, .Function: depth += 1
			case .Close:           depth -= 1
			case .End:             return false
			}
			end = int(one.at)
		}
		filter_fits(c, text_of(c, t.text), start, end, &sizes) or_return
	}
	return true
}

@(private = "file")
filter_fits :: proc "contextless" (c: ^Sheets, name: string, from, to: int, sizes: ^Sizes) -> bool {
	inside := Reader{c, from, to}
	is_empty := next_solid(&inside).kind == .End
	if html.same(name, "drop-shadow") {
		pieces: [PIECES_MOST]Piece
		count := pieces_read(c, from, to, sizes, &pieces) or_return
		lengths, colors := 0, 0
		for piece, i in pieces[:count] {
			#partial switch piece.d.kind {
			case .Color, .Current:
				colors += 1
				if i != 0 && i != count - 1 {
					return false
				}
			case .Length, .Number:
				if piece.d.kind == .Number && piece.d.number != 0 || lengths == 2 && piece.d.number < 0 {
					return false
				}
				lengths += 1
			case: return false
			}
			if piece.comma || piece.slash {
				return false
			}
		}
		return colors < 2 && (lengths == 2 || lengths == 3)
	}
	if html.same(name, "url") {
		return !is_empty
	}
	if html.same(name, "hue-rotate") {
		if is_empty {
			return true
		}
		a := argument_read(c, from, to, sizes) or_return
		return a.is_angle
	}
	is_blur := html.same(name, "blur")
	if !is_blur {
		known := false
		for one in ([?]string{"brightness", "contrast", "grayscale", "invert", "opacity", "saturate", "sepia"}) {
			known ||= html.same(name, one)
		}
		if !known {
			return false
		}
	}
	if is_empty {
		return true
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, to, sizes, &pieces) or_return
	d := pieces[0].d
	if count != 1 || d.number < 0 && !d.computed {
		return false
	}
	return d.kind == .Length || d.kind == .Number && d.number == 0 if is_blur else d.kind == .Number || d.kind == .Percent
}

// A number, a length or an angle, in radians
@(private = "file")
Argument :: struct {
	value:     f32,
	part:      f32, // of a size, on top of it
	is_angle:  bool, // 0 can be any of these
	is_number: bool,
	is_length: bool, // or a part of one
}

@(private = "file")
argument_read :: proc "contextless" (c: ^Sheets, from, to: int, sizes: ^Sizes) -> (a: Argument, ok: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind == .Dimension {
		if turn := angle_unit(text_of(c, t.text)); turn != 0 {
			return {value = t.number * turn, is_angle = true}, next_solid(&r).kind == .End
		}
	}
	if t.kind == .Function && math_is(text_of(c, t.text)) {
		inside := Reader{c, r.at, r.end}
		sum := function_read(&r, sizes, text_of(c, t.text), 0)
		if sum.type > .Angle {
			return
		}
		if sum.type == .Angle {
			for one := next(&inside); one.kind != .End && inside.at <= r.at; one = next(&inside) {
				if one.kind == .Percent { // there is nothing that it is a part of: https://www.w3.org/TR/css-values-4/#calc-context
					return
				}
			}
			sum.px *= math.PI / 180
		}
		a = {sum.px, sum.percent / 100, sum.type == .Angle || sum.type == .Number && sum.px == 0, sum.type == .Number, sum.type == .Length}
		return a, sum.ok && next_solid(&r).kind == .End
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, to, sizes, &pieces) or_return
	if count != 1 {
		return
	}
	#partial switch pieces[0].d.kind {
	case .Number:
		is_zero := pieces[0].d.number == 0
		return {value = pieces[0].d.number, is_angle = is_zero, is_number = true, is_length = is_zero}, true
	case .Length, .Percent:
		l := length_make(c, &pieces[0].d, sizes)
		return {value = l.px, part = f32(l.part) / 10000, is_length = true}, true
	}
	return
}

@(private = "file")
list_apply :: proc "contextless" (c: ^Sheets, list: Span, sizes: ^Sizes, w, h: f32, m: ^Matrix) -> bool {
	r := Reader{c, int(list.at), int(list.at + list.count)}
	all := MATRIX_ONE
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if t.kind != .Function {
			return false
		}
		n: [16]Argument
		count := 0
		from := r.at
		for depth := 1; depth > 0; {
			one := next(&r)
			#partial switch one.kind {
			case .Open, .Function: depth += 1
			case .Close:           depth -= 1
			case .End:             return false
			}
			if depth == 0 || depth == 1 && one.kind == .Comma {
				if count == len(n) {
					return false
				}
				ahead := Reader{c, from, int(one.at)}
				if word := next_solid(&ahead); word.kind == .Ident && html.same(text_of(c, word.text), "none") && html.same(text_of(c, t.text), "perspective") && next_solid(&ahead).kind == .End {
					n[count] = {value = f32(math.INF), is_length = true} // https://www.w3.org/TR/css-transforms-2/#funcdef-perspective
				} else {
					n[count] = argument_read(c, from, int(one.at), sizes) or_return
				}
				count += 1
				from = r.at
			}
		}
		function_apply(text_of(c, t.text), n[:count], w, h, c.zoom * zoom_of(sizes), &all) or_return
	}
	m^ = matrix_join(all, m^)
	return true
}

// What is part of the way from one list to another that has other functions, for a box without a size.
// https://www.w3.org/TR/css-transforms-1/#matrix-interpolation
@(private)
lists_mix :: proc "contextless" (c: ^Sheets, a, b: Span, part: f32) -> (m: Matrix, ok: bool) {
	Parts :: struct {
		x, y, wide, high, turn, m11, m12, m21, m22: f32,
	}
	parts_of :: proc "contextless" (m: Matrix) -> (p: Parts, ok: bool) {
		row0, row1 := [2]f32{m[0], m[1]}, [2]f32{m[4], m[5]}
		size := m[0] * m[5] - m[1] * m[4]
		if size == 0 {
			return
		}
		p.x, p.y = m[12], m[13]
		p.wide, p.high = math.sqrt(row0.x * row0.x + row0.y * row0.y), math.sqrt(row1.x * row1.x + row1.y * row1.y)
		if size < 0 { // one of them is mirrored
			if m[0] < m[5] {
				p.wide = -p.wide
			} else {
				p.high = -p.high
			}
		}
		row0 /= p.wide
		row1 /= p.high
		p.turn = math.atan2(row0.y, row0.x)
		sine, cosine := math.sincos(-p.turn)
		p.m11, p.m12 = cosine * row0.x - sine * row0.y, sine * row0.x + cosine * row0.y
		p.m21, p.m22 = cosine * row1.x - sine * row1.y, sine * row1.x + cosine * row1.y
		return p, true
	}
	sizes := Sizes{font = 16, root = 16, line = 18}
	from, to := MATRIX_ONE, MATRIX_ONE
	list_apply(c, a, &sizes, 0, 0, &from) or_return
	list_apply(c, b, &sizes, 0, 0, &to) or_return
	if !is_plane(from) || !is_plane(to) {
		return spaces_mix(from, to, part)
	}
	p := parts_of(from) or_return
	q := parts_of(to) or_return
	if p.wide < 0 && q.high < 0 || p.high < 0 && q.wide < 0 { // both are mirrored, so neither has to turn over
		p.wide, p.high = -p.wide, -p.high
		p.turn += math.PI if p.turn < 0 else -math.PI
	}
	if abs(p.turn - q.turn) > math.PI { // the short way around
		if p.turn > q.turn {
			p.turn -= 2 * math.PI
		} else {
			q.turn -= 2 * math.PI
		}
	}
	x, y := transmute([9]f32)p, transmute([9]f32)q
	z: [9]f32
	for &v, i in z {
		v = x[i] + (y[i] - x[i]) * part
	}
	n := transmute(Parts)z
	sine, cosine := math.sincos(n.turn)
	m = matrix_join(plane(n.m11, n.m12, n.m21, n.m22, 0, 0), plane(cosine, sine, -sine, cosine, n.x, n.y))
	return matrix_join(plane(n.wide, 0, 0, n.high, 0, 0), m), true
}

@(private = "file")
plane :: proc "contextless" (a, b, c, d, e, f: f32) -> Matrix {
	return {a, b, 0, 0, c, d, 0, 0, 0, 0, 1, 0, e, f, 0, 1}
}

// The same with a place, a turn and a scale, for what is neither slanted nor seen from near.
// https://www.w3.org/TR/css-transforms-2/#interpolation-of-3d-matrices
@(private = "file")
spaces_mix :: proc "contextless" (from, to: Matrix, part: f32) -> (m: Matrix, ok: bool) {
	for one in ([2]Matrix{from, to}) {
		if one[3] != 0 || one[7] != 0 || one[11] != 0 || one[15] != 1 || abs(math.determinant(transmute(math.Matrix4)one)) < 1e-9 {
			return
		}
	}
	place, turn, scale := math.decompose(transmute(math.Matrix4)from)
	place_to, turn_to, scale_to := math.decompose(transmute(math.Matrix4)to)
	return transmute(Matrix)math.compose(math.lerp(place, place_to, part), math.slerp(turn, turn_to, part), math.lerp(scale, scale_to, part)), true
}

// `zoom` is how large a pixel of the sheet is, for numbers that stand for some.
// https://www.w3.org/TR/css-transforms-1/#two-d-transform-functions https://www.w3.org/TR/css-transforms-2/#three-d-transform-functions
@(private = "file")
function_apply :: proc "contextless" (name: string, n: []Argument, w, h, zoom: f32, all: ^Matrix) -> bool {
	folded: [16]u8
	count := len(n)
	if count == 0 || len(name) > len(folded) {
		return false
	}
	for i in 0 ..< len(name) {
		folded[i] = html.lower(name[i])
	}
	angles, numbers, lengths, factors := true, true, true, true
	for a in n {
		angles &&= a.is_angle
		numbers &&= a.is_number
		lengths &&= a.is_length
		factors &&= a.is_number || a.is_length && a.value == 0 // a percentage is one of 1
	}
	x, y := n[0], n[1] if count > 1 else Argument{}
	one := MATRIX_ONE
	fits := false
	switch string(folded[:len(name)]) {
	case "translate":
		fits = count <= 2 && lengths
		one[12], one[13] = x.value + x.part * w, y.value + y.part * h
	case "translate3d":
		if count != 3 || !lengths || n[2].part != 0 {
			return false
		}
		fits = true
		one[12], one[13], one[14] = x.value + x.part * w, y.value + y.part * h, n[2].value
	case "translatex":
		fits = count == 1 && lengths
		one[12] = x.value + x.part * w
	case "translatey":
		fits = count == 1 && lengths
		one[13] = x.value + x.part * h
	case "translatez":
		fits = count == 1 && lengths && x.part == 0
		one[14] = x.value
	case "scale":
		fits = count <= 2 && factors
		one[0] = x.value + x.part
		one[5] = y.value + y.part if count > 1 else one[0]
	case "scale3d":
		if count != 3 || !factors {
			return false
		}
		fits = true
		one[0], one[5], one[10] = x.value + x.part, y.value + y.part, n[2].value + n[2].part
	case "scalex":
		fits = count == 1 && factors
		one[0] = x.value + x.part
	case "scaley":
		fits = count == 1 && factors
		one[5] = x.value + x.part
	case "scalez":
		fits = count == 1 && factors
		one[10] = x.value + x.part
	case "rotate", "rotatez":
		fits = count == 1 && angles
		one = matrix_turn({0, 0, 1}, x.value)
	case "rotatex":
		fits = count == 1 && angles
		one = matrix_turn({1, 0, 0}, x.value)
	case "rotatey":
		fits = count == 1 && angles
		one = matrix_turn({0, 1, 0}, x.value)
	case "rotate3d":
		if count != 4 || !x.is_number || !y.is_number || !n[2].is_number || !n[3].is_angle {
			return false
		}
		fits = true
		one = matrix_turn({x.value, y.value, n[2].value}, n[3].value)
	case "skew":
		fits = count <= 2 && angles
		one[4] = slope_of(x.value)
		one[1] = slope_of(y.value)
	case "skewx":
		fits = count == 1 && angles
		one[4] = slope_of(x.value)
	case "skewy":
		fits = count == 1 && angles
		one[1] = slope_of(x.value)
	case "perspective":
		fits = count == 1 && lengths && x.part == 0 && x.value >= 0
		one = matrix_view(x.value)
	case "matrix":
		if count != 6 || !numbers {
			return false
		}
		fits = true
		for to, i in PLANE {
			one[to] = n[i].value * (zoom if i >= 4 else 1)
		}
	case "matrix3d":
		if count != 16 || !numbers {
			return false
		}
		fits = true
		for &v, i in one {
			v = n[i].value * zoom if i >= 12 && i < 15 else n[i].value / zoom if i < 12 && i & 3 == 3 else n[i].value
		}
	}
	all^ = matrix_join(one, all^) // the last one is the innermost
	return fits
}

// Of a skew by an angle, which is the same after each half turn. One that stands upright would be endless.
// https://www.w3.org/TR/css-transforms-1/#funcdef-transform-skewx
@(private = "file")
slope_of :: proc "contextless" (angle: f32) -> f32 {
	left := math.mod(angle, math.PI)
	if left > math.PI / 2 + 1e-4 {
		left -= math.PI
	} else if left < -math.PI / 2 - 1e-4 {
		left += math.PI
	}
	return math.tan(clamp(left, -1.55, 1.55))
}

// https://www.w3.org/TR/css-transforms-2/#individual-transforms
@(private = "file")
single_apply :: proc "contextless" (c: ^Sheets, p: Others, text: Span, sizes: ^Sizes, w, h: f32, m: ^Matrix) -> bool {
	if text.count == 0 {
		return true
	}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	n: [4]Argument
	axis: [3]f32
	count := 0
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if t.kind == .Ident && p == .Rotate && axis == {} {
			name := text_of(c, t.text)
			if len(name) != 1 || html.lower(name[0]) < 'x' || html.lower(name[0]) > 'z' {
				return false
			}
			axis[html.lower(name[0]) - 'x'] = 1
			continue
		}
		if t.kind == .Function {
			block_skip(&r)
		}
		if count == len(n) {
			return false
		}
		n[count] = argument_read(c, int(t.at), r.at, sizes) or_return
		count += 1
	}
	one := MATRIX_ONE
	#partial switch p {
	case .Translate:
		if count > 3 || n[2].part != 0 {
			return false
		}
		one[12], one[13], one[14] = n[0].value + n[0].part * w, n[1].value + n[1].part * h, n[2].value
	case .Scale:
		if count > 3 {
			return false
		}
		one[0] = n[0].value + n[0].part // a percentage is one of 1
		one[5] = n[1].value + n[1].part if count > 1 else one[0]
		one[10] = n[2].value + n[2].part if count > 2 else 1
	case:
		angle := n[0]
		if count == 4 && axis == {} { // the angle can be in front of the axis or behind it
			first := 0 if n[3].is_angle && n[0].is_number else 1
			angle = n[3] if first == 0 else n[0]
			for i in 0 ..< 3 {
				if !n[first + i].is_number {
					return false
				}
				axis[i] = n[first + i].value
			}
		} else if count != 1 {
			return false
		} else if axis == {} {
			axis.z = 1
		}
		if !angle.is_angle {
			return false
		}
		one = matrix_turn(axis, angle.value)
	}
	m^ = matrix_join(m^, one)
	return count > 0
}
