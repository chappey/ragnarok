#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

// What round corners look like, and borders that go along a shape: https://drafts.csswg.org/css-borders-4/
// Left out: the shorthands for a side and for one corner, such as corner-top-shape and corner-top-left.

@(private = "file")
SHARP :: 1000 // stands for infinity where it is drawn: a superellipse is a corner long before that

@(private)
is_corner :: proc "contextless" (p: Property) -> bool {
	return p >= of_other(.Corner_Top_Left) && p <= of_other(.Corner_Bottom_Left)
}

// https://drafts.csswg.org/css-borders-4/#corner-shape-shorthand
@(private)
corners_shape_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int) -> bool {
	r := Reader{c, from, to}
	all: [4]Span
	count := 0
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if count == (4 if short == .Corner_Shape else 1) {
			return false
		}
		if t.kind == .Function {
			block_skip(&r)
		}
		all[count] = span(int(t.at), r.at)
		curve_read(c, all[count]) or_return
		count += 1
	}
	if count == 0 {
		return false
	}
	if short != .Corner_Shape {
		put(c, property, {kind = .Text, span = all[0]})
		return true
	}
	for i in 0 ..< 4 {
		at := i if i < count else i - 2 if i - 2 >= 0 && i - 2 < count else 0
		put(c, of_other(.Corner_Top_Left) + Property(i), {kind = .Text, span = all[at]})
	}
	return true
}

// The parameter of its superellipse. https://drafts.csswg.org/css-borders-4/#typedef-corner-shape-value
@(private = "file")
curve_read :: proc "contextless" (c: ^Sheets, text: Span) -> (curve: f32, ok: bool) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next_solid(&r)
	name := text_of(c, t.text)
	if t.kind == .Ident {
		switch {
		case html.same(name, "round"):    return 1, true
		case html.same(name, "squircle"): return 2, true
		case html.same(name, "square"):   return f32(math.INF), true
		case html.same(name, "bevel"):    return 0, true
		case html.same(name, "scoop"):    return -1, true
		case html.same(name, "notch"):    return f32(-math.INF), true
		}
		return
	}
	if t.kind != .Function || !html.same(name, "superellipse") {
		return
	}
	t = next_solid(&r)
	#partial switch t.kind {
	case .Number: curve = t.number
	case .Ident:
		name = text_of(c, t.text)
		curve = f32(math.INF) if html.same(name, "infinity") else f32(-math.INF)
		if curve < 0 && !html.same(name, "-infinity") {
			return
		}
	case: return
	}
	if t = next_solid(&r); t.kind != .Close && t.kind != .End {
		return
	}
	return curve, true
}

// How a corner bends, from the upper left one on: 1 is round, 0 is straight, and below that it goes inward.
corner_curve :: proc "contextless" (c: ^Sheets, s: ^Style, i: int) -> f32 {
	text := rare_of(c, s).corners[i]
	return clamp(curve_read(c, text) or_else 1, -SHARP, SHARP) if text.count > 0 else 1
}

// The computed value: always a superellipse(). https://drafts.csswg.org/css-borders-4/#typedef-corner-shape-value
@(private)
curve_put :: proc "contextless" (c: ^Sheets, w: ^Writer, text: Span) {
	curve_write(w, f64(curve_read(c, text) or_else 1))
}

@(private = "file")
curve_write :: proc "contextless" (w: ^Writer, curve: f64) {
	write(w, "superellipse(")
	if math.is_inf(curve) {
		write(w, "-infinity" if curve < 0 else "infinity")
	} else {
		write_number(w, curve)
	}
	write(w, ")")
}

// Not the parameter is what goes on evenly, but the place where the curve crosses the diagonal of its corner: 0 is the inner end,
// and 1 the tip. https://drafts.csswg.org/css-borders-4/#corner-shape-interpolation
@(private)
curves_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Span, part: f64) -> bool {
	from, to := f64(curve_read(c, a) or_return), f64(curve_read(c, b) or_return)
	if part == 0 || part == 1 { // as it is, and not rounded by the way there and back
		curve_write(w, from if part == 0 else to)
		return true
	}
	crossing :: proc "contextless" (curve: f64) -> f64 {
		if math.is_inf(curve) {
			return 0 if curve < 0 else 1
		}
		outward := math.pow(0.5, math.exp2(-abs(curve)))
		return 1 - outward if curve < 0 else outward
	}
	at := math.lerp(crossing(from), crossing(to), part)
	switch {
	case at <= 0: curve_write(w, -math.INF)
	case at >= 1: curve_write(w, math.INF)
	case:
		curve := -math.log2(-math.log2(max(at, 1 - at)))
		curve_write(w, -curve if at < 0.5 else curve)
	}
	return true
}

// One shape whose line the border follows, or two that it lies between. None: 0. Each is a function, with its box behind it.
// https://drafts.csswg.org/css-borders-4/#border-shape
@(private)
border_shapes_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (shapes: [2]Shape, count: int, ok: bool) {
	r := Reader{c, from, to}
	start := from
	has_basic, has_box := false, false
	boxes: [2]bool
	for {
		t := next_solid(&r)
		is_new := t.kind == .Function && has_basic || t.kind == .Ident && has_box
		if t.kind == .End || is_new {
			if count == 2 {
				return
			}
			end := int(t.at) if is_new else to
			shapes[count] = shape_read(c, start, end, true) or_return
			#partial switch shapes[count].kind {
			case .None: return {}, 0, count == 0 && !is_new
			case .Link: return
			}
			boxes[count] = has_box
			count += 1
			start, has_basic, has_box = end, false, false
			if t.kind == .End {
				break
			}
		}
		if t.kind == .Function {
			has_basic = true
			block_skip(&r)
		} else if t.kind == .Ident {
			if !has_basic && !html.same(text_of(c, t.text), "none") {
				return
			}
			has_box = true
		}
	}
	if !boxes[0] {
		shapes[0].box = .Half_Border if count == 1 else .Border
	}
	if count == 2 && !boxes[1] {
		shapes[1].box = .Padding
	}
	return shapes, count, true
}

has_border_shape :: #force_inline proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return s.rare != 0 && rare_of(c, s).border_shape.count > 0
}

border_shapes :: proc "contextless" (c: ^Sheets, s: ^Style) -> (shapes: [2]Shape, count: int) {
	text := rare_of(c, s).border_shape
	shapes, count, _ = border_shapes_read(c, int(text.at), int(text.at + text.count))
	return
}
