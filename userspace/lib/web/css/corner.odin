#+vet !unused-procedures
package css

import "lib:web/html"

// What round corners look like, and borders that go along a shape: https://drafts.csswg.org/css-borders-4/
// Left out: the shorthands for a side and for one corner, such as corner-top-shape and corner-top-left.

@(private = "file")
SHARP :: 1000 // stands for infinity: a superellipse is a corner long before that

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
		case html.same(name, "square"):   return SHARP, true
		case html.same(name, "bevel"):    return 0, true
		case html.same(name, "scoop"):    return -1, true
		case html.same(name, "notch"):    return -SHARP, true
		}
		return
	}
	if t.kind != .Function || !html.same(name, "superellipse") {
		return
	}
	t = next_solid(&r)
	#partial switch t.kind {
	case .Number: curve = clamp(t.number, -SHARP, SHARP)
	case .Ident:
		name = text_of(c, t.text)
		curve = SHARP if html.same(name, "infinity") else -SHARP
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
	return curve_read(c, text) or_else 1 if text.count > 0 else 1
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
