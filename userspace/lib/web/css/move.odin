#+vet !unused-procedures
package css

import "lib:web/html"
import "lib:math"

/*
What moves a box after it has its place. Services 64.7

Transforms 1, of February 2019     https://www.w3.org/TR/css-transforms-1/#two-d-transform-functions
Transforms 2, for the single ones  https://www.w3.org/TR/css-transforms-2/#individual-transforms

Functions for three dimensions count with the part of them that is in the plane. Left out: perspective, and turning
around the other two axes.
*/
// [doc:services/64#64]

// a, b, c, d, e, f: x becomes a * x + c * y + e, and y becomes b * x + d * y + f
Matrix :: [6]f32

MATRIX_ONE :: Matrix{1, 0, 0, 1, 0, 0}

// First `inner`, then `outer`
matrix_join :: proc "contextless" (inner, outer: Matrix) -> Matrix {
	i, o := inner, outer
	return {
		o[0] * i[0] + o[2] * i[1], o[1] * i[0] + o[3] * i[1],
		o[0] * i[2] + o[2] * i[3], o[1] * i[2] + o[3] * i[3],
		o[0] * i[4] + o[2] * i[5] + o[4], o[1] * i[4] + o[3] * i[5] + o[5],
	}
}

// Whether an element is moved so, also if it is to nowhere: such a one is a place to hold on to for those in it.
moves :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	r := rare_of(c, s)
	return r.transform.count | r.translate.count | r.rotate.count | r.scale.count != 0
}

// Whether what is fixed in an element stays in it. https://www.w3.org/TR/css-position-3/#fixed-cb
holds_fixed :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return moves(c, s) || rare_of(c, s).filter.count > 0
}

// For a border box of that size, from its upper left corner
moved :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> Matrix {
	r := rare_of(c, s)
	sizes := sizes_of(c, s)
	m := MATRIX_ONE
	list_apply(c, r.transform, &sizes, w, h, &m)
	single_apply(c, .Scale, r.scale, &sizes, w, h, &m)
	single_apply(c, .Rotate, r.rotate, &sizes, w, h, &m)
	single_apply(c, .Translate, r.translate, &sizes, w, h, &m)
	at := origin_of(c, s, w, h)
	m = matrix_join(matrix_join({1, 0, 0, 1, -at.x, -at.y}, m), {1, 0, 0, 1, at.x, at.y})
	for v in m {
		if !(abs(v) < 1e6) { // also what is no number
			return MATRIX_ONE
		}
	}
	return m
}

// `transform` alone, as if all of it was around the corner of the box
@(private)
transform_of :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> Matrix {
	sizes := sizes_of(c, s)
	m := MATRIX_ONE
	list_apply(c, rare_of(c, s).transform, &sizes, w, h, &m)
	return m
}

// The point of a box that stays where it is. https://www.w3.org/TR/css-transforms-1/#transform-origin-property
@(private)
origin_of :: proc "contextless" (c: ^Sheets, s: ^Style, w, h: f32) -> (at: [2]f32) {
	r := rare_of(c, s)
	sizes := sizes_of(c, s)
	at = {w / 2, h / 2}
	pieces: [PIECES_MOST]Piece
	if r.origin.count > 0 {
		if count, ok := pieces_read(c, int(r.origin.at), int(r.origin.at + r.origin.count), &sizes, &pieces); ok {
			if both, fits := position_take(c, pieces[:min(count, 2)], &sizes); fits {
				for i in 0 ..< 2 {
					l := length_make(c, &both[i], &sizes)
					at[i] = l.px + f32(l.part) * (w if i == 0 else h) / 10000
				}
			}
		}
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
	value:    f32,
	part:     f32, // of a size, on top of it
	is_angle: bool,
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
		a = {sum.px, sum.percent / 100, sum.type == .Angle || sum.type == .Number && sum.px == 0}
		return a, sum.ok && next_solid(&r).kind == .End
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, to, sizes, &pieces) or_return
	if count != 1 {
		return
	}
	#partial switch pieces[0].d.kind {
	case .Number: return {value = pieces[0].d.number, is_angle = pieces[0].d.number == 0}, true
	case .Length, .Percent:
		l := length_make(c, &pieces[0].d, sizes)
		return {value = l.px, part = f32(l.part) / 10000}, true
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
				n[count] = argument_read(c, from, int(one.at), sizes) or_return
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
		row0, row1 := [2]f32{m[0], m[1]}, [2]f32{m[2], m[3]}
		size := m[0] * m[3] - m[1] * m[2]
		if size == 0 {
			return
		}
		p.x, p.y = m[4], m[5]
		p.wide, p.high = math.sqrt(row0.x * row0.x + row0.y * row0.y), math.sqrt(row1.x * row1.x + row1.y * row1.y)
		if size < 0 { // one of them is mirrored
			if m[0] < m[3] {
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
	m = matrix_join({n.m11, n.m12, n.m21, n.m22, 0, 0}, {cosine, sine, -sine, cosine, n.x, n.y})
	return matrix_join({n.wide, 0, 0, n.high, 0, 0}, m), true
}

// `zoom` is how large a pixel of the sheet is, for numbers that stand for some.
// https://www.w3.org/TR/css-transforms-1/#two-d-transform-functions
@(private = "file")
function_apply :: proc "contextless" (name: string, n: []Argument, w, h, zoom: f32, all: ^Matrix) -> bool {
	x, y := n[0], n[1] if len(n) > 1 else Argument{}
	one := MATRIX_ONE
	count := len(n)
	switch name {
	case "translate", "translate3d", "translateX", "translatex":
		one[4], one[5] = x.value + x.part * w, y.value + y.part * h
	case "translateY", "translatey": one[5] = x.value + x.part * h
	case "translateZ", "translatez", "perspective", "scaleZ", "scalez":
	case "scale":             one[0], one[3] = x.value, y.value if count > 1 else x.value
	case "scale3d":           one[0], one[3] = x.value, y.value
	case "scaleX", "scalex":  one[0] = x.value
	case "scaleY", "scaley":  one[3] = x.value
	case "rotate", "rotateZ", "rotatez":
		if !x.is_angle {
			return false
		}
		sine, cosine := math.sincos(x.value)
		one = {cosine, sine, -sine, cosine, 0, 0}
	case "skew", "skewX", "skewx":
		one[2] = math.tan(clamp(x.value, -1.55, 1.55))
		one[1] = math.tan(clamp(y.value, -1.55, 1.55))
	case "skewY", "skewy":    one[1] = math.tan(clamp(x.value, -1.55, 1.55))
	case "matrix":
		if count != 6 {
			return false
		}
		for &v, i in one {
			v = n[i].value * (zoom if i >= 4 else 1)
		}
	case "matrix3d": // https://www.w3.org/TR/css-transforms-2/#funcdef-matrix3d
		if count != 16 {
			return false
		}
		one = {n[0].value, n[1].value, n[4].value, n[5].value, n[12].value * zoom, n[13].value * zoom}
	case: return false
	}
	all^ = matrix_join(one, all^) // the last one is the innermost
	return true
}

// https://www.w3.org/TR/css-transforms-2/#individual-transforms
@(private = "file")
single_apply :: proc "contextless" (c: ^Sheets, p: Others, text: Span, sizes: ^Sizes, w, h: f32, m: ^Matrix) -> bool {
	if text.count == 0 {
		return true
	}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	n: [3]Argument
	count := 0
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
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
	case .Translate: one[4], one[5] = n[0].value + n[0].part * w, n[1].value + n[1].part * h
	case .Scale:
		one[0] = n[0].value + n[0].part // a percentage is one of 1
		one[3] = n[1].value + n[1].part if count > 1 else one[0]
	case:
		if !n[0].is_angle || count != 1 {
			return false
		}
		sine, cosine := math.sincos(n[0].value)
		one = {cosine, sine, -sine, cosine, 0, 0}
	}
	m^ = matrix_join(m^, one)
	return count > 0
}
