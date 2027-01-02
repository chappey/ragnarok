#+vet !unused-procedures
package css

import "lib:draw/outline"
import "lib:math"
import "lib:strings"
import "lib:web/html"

/*
What a property has on its way from one value to another. https://drafts.csswg.org/css-values-4/#combining-values

Both are texts, in the one form that value_text gives: all lengths in pixels, all angles in degrees and all colors as rgb(), or in a space that the page named. They are
gone through side by side. Where both have a number of the same kind, there is one between them, and all else has to be the same,
or there is no way from one to the other.
*/

VALUE_BYTES :: 1024 // our choice: bytes of one value. A longer one changes at once

@(private)
Writer :: struct {
	into:  []u8,
	count: int,
	full:  bool,
}

@(private)
write :: proc "contextless" (w: ^Writer, text: string) {
	count := copy(w.into[w.count:], text)
	w.count += count
	w.full |= count < len(text)
}

@(private)
written :: #force_inline proc "contextless" (w: ^Writer) -> string {
	return string(w.into[:w.count])
}

// With six digits, or all of those in front of the point
@(private)
write_number :: proc "contextless" (w: ^Writer, number: f64) {
	size := min(abs(number), 1e15)
	if !(size >= 0) {
		size = 0
	}
	places := 6
	for limit := 10.0; places > 0 && size >= limit; limit *= 10 {
		places -= 1
	}
	scale := i64(1)
	for _ in 0 ..< places {
		scale *= 10
	}
	all := i64(size * f64(scale) + 0.5)
	if number < 0 && all != 0 {
		write(w, "-")
	}
	digits: [32]u8
	at := len(digits)
	whole, part := all / scale, all % scale
	if part != 0 {
		for _ in 0 ..< places {
			if at < len(digits) || part % 10 != 0 {
				at -= 1
				digits[at] = u8('0' + part % 10)
			}
			part /= 10
		}
		at -= 1
		digits[at] = '.'
	}
	for {
		at -= 1
		digits[at] = u8('0' + whole % 10)
		whole /= 10
		if whole == 0 {
			break
		}
	}
	write(w, string(digits[at:]))
}

@(private)
write_color :: proc "contextless" (w: ^Writer, color: u32) {
	alpha := color >> 24
	write(w, "rgb(" if alpha == 255 else "rgba(")
	for shift in ([3]u32{16, 8, 0}) {
		write_number(w, f64(color >> shift & 255))
		write(w, ", " if shift != 0 || alpha != 255 else "")
	}
	if alpha != 255 {
		part := f64(int(f64(alpha) * 100 / 255 + 0.5)) / 100
		write_number(w, part if u32(part * 255 + 0.5) == alpha else f64(int(f64(alpha) * 1000 / 255 + 0.5)) / 1000)
	}
	write(w, ")")
}

// -- One form for all --

// Whether the words of a value can be names of colors
@(private = "file")
has_colors :: proc "contextless" (p: Property) -> bool {
	if int(p) < P_OTHERS {
		return false
	}
	#partial switch Others(int(p) - P_OTHERS) {
	case .Fill, .Stroke, .Filter, .Backdrop_Filter, .Rule_Color, .Row_Rule_Color: return true
	}
	return false
}

// Writes a value as it stands in a sheet, for an element with that style.
@(private)
plain_put :: proc "contextless" (c: ^Sheets, s: ^Style, w: ^Writer, p: Property, text: Span) {
	sizes := sizes_of(c, s)
	used := c.used // a name with an escape in it is a copy
	defer c.used = used
	zoom := max(c.zoom * s.zoom, 1e-3)
	r := Reader{c, int(text.at), int(text.at + text.count)}
	spaced, first := false, true
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End: return
		case .Space:
			spaced = !first
			continue
		case .Comma:
			write(w, ", ")
			spaced, first = false, true
			continue
		}
		write(w, " " if spaced && t.kind != .Close else "")
		spaced, first = false, false
		source := string(c.bytes[t.at:r.at])
		#partial switch t.kind {
		case .Number: write_number(w, f64(t.number))
		case .Percent:
			write_number(w, f64(t.number))
			write(w, "%")
		case .Dimension:
			name := text_of(c, t.text)
			if unit, is_length := unit_find(name); is_length {
				write_number(w, f64(in_pixels(c, t.number, unit, &sizes) / zoom))
				write(w, "px")
			} else if turn := angle_unit(name); turn != 0 {
				write_number(w, f64(t.number) * f64(turn) * 180 / math.PI)
				write(w, "deg")
			} else {
				write(w, source)
			}
		case .Hash, .Ident:
			if tint, ok := tint_read(&r, &t, &sizes); ok && has_colors(p) {
				write_color(w, color_of(tint))
			} else {
				write(w, source)
			}
		case .Function:
			name := text_of(c, t.text)
			inside := r.at
			if tint, ok := tint_function(&r, name, &sizes); ok && has_colors(p) {
				write_color(w, color_of(tint))
				continue
			}
			r.at = inside
			if math_is(name) {
				sum := function_read(&r, &sizes, name, 0)
				#partial switch sum.type {
				case .Number: write_number(w, f64(sum.px))
				case .Angle:
					write_number(w, f64(sum.px))
					write(w, "deg")
				case: length_put(w, {kind = .Length, px = f64(sum.px / zoom), percent = f64(sum.percent), has_percent = sum.percent != 0})
				}
				continue
			}
			write(w, source)
			first = true
		case .Open:
			write(w, source)
			first = true
		case: write(w, source)
		}
	}
}

@(private)
shadows_put :: proc "contextless" (c: ^Sheets, s: ^Style, w: ^Writer, text: Span, of_text: bool) {
	all: [SHADOWS_MOST]Shadow
	count := shadows_all(c, s, text, &all)
	shadows_write(w, all[:count], of_text, max(c.zoom * s.zoom, 1e-3))
}

@(private = "file")
shadows_write :: proc "contextless" (w: ^Writer, all: []Shadow, of_text: bool, zoom: f32) {
	for one, i in all {
		write(w, ", " if i > 0 else "")
		write_color(w, one.color)
		lengths := [4]f32{one.x, one.y, one.blur, one.spread}
		for v in lengths[:3 if of_text else 4] {
			write(w, " ")
			write_number(w, f64(v / zoom))
			write(w, "px")
		}
		write(w, " inset" if one.inset else "")
	}
	write(w, "none" if len(all) == 0 else "")
}

// -- Numbers --

@(private = "file")
Amount :: struct {
	kind: enum u8 {
		None, // it is no number
		Number,
		Length, // or a percentage, or both
		Other, // of `unit`
	},
	has_percent: bool,
	px, percent: f64,
	unit: Span,
}

@(private = "file")
length_put :: proc "contextless" (w: ^Writer, a: Amount) {
	if !a.has_percent {
		write_number(w, a.px)
		write(w, "px")
		return
	}
	write(w, "calc(" if a.px != 0 else "")
	write_number(w, a.percent)
	write(w, "%")
	if a.px != 0 {
		write(w, " - " if a.px < 0 else " + ")
		write_number(w, abs(a.px))
		write(w, "px)")
	}
}

@(private = "file")
amount_read :: proc "contextless" (r: ^Reader, t: ^Token) -> (a: Amount) {
	#partial switch t.kind {
	case .Number:  return {kind = .Number, px = f64(t.number)}
	case .Percent: return {kind = .Length, percent = f64(t.number), has_percent = true}
	case .Dimension:
		if html.same(text_of(r.c, t.text), "px") {
			return {kind = .Length, px = f64(t.number)}
		}
		return {kind = .Other, px = f64(t.number), unit = t.text}
	case .Function:
		if name := text_of(r.c, t.text); math_is(name) {
			sizes := Sizes{font = 16, root = 16, line = 18}
			sum := function_read(r, &sizes, name, 0)
			if sum.ok && sum.type == .Length {
				return {kind = .Length, px = f64(sum.px / max(r.c.zoom, 1e-3)), percent = f64(sum.percent), has_percent = sum.percent != 0}
			}
		}
	}
	return
}

// A percentage or a length in the form of plain_put, from the other end of what it is a part of
@(private)
from_end_put :: proc "contextless" (c: ^Sheets, w: ^Writer, text: Span) -> bool {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next_solid(&r)
	a := amount_read(&r, &t)
	if a.kind != .Length && (a.kind != .Number || a.px != 0) {
		return false
	}
	length_put(w, {kind = .Length, px = -a.px, percent = 100 - a.percent, has_percent = true})
	return true
}

// A calc() that goes by nothing but itself has only one sum left. False for any other, and then nothing is written.
// https://www.w3.org/TR/css-values-4/#calc-simplification
@(private)
sum_put :: proc "contextless" (c: ^Sheets, w: ^Writer, text: Span) -> bool {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next_solid(&r)
	if t.kind != .Function || !html.same(text_of(c, t.text), "calc") {
		return false
	}
	inside := r
	has_percent := false
	for one := next_solid(&inside); one.kind != .End; one = next_solid(&inside) {
		#partial switch one.kind {
		case .Percent: has_percent = true
		case .Number, .Delim, .Open, .Close:
		case .Dimension:
			unit := unit_find(text_of(c, one.text)) or_return
			if unit != .Px && unit < .Pt { // it goes by a font or a window
				return false
			}
		case: return false
		}
	}
	a := amount_read(&r, &t)
	if a.kind != .Length || next_solid(&r).kind != .End {
		return false
	}
	a.has_percent = has_percent
	is_sum := a.has_percent && a.px != 0 // has its calc() already
	write(w, "" if is_sum else "calc(")
	length_put(w, a)
	write(w, "" if is_sum else ")")
	return true
}

@(private = "file")
colors_between :: proc "contextless" (a, b: Tint, part: f64) -> u32 {
	mixed := tints_mix(a, b, f32(clamp(part, -10, 10)), {space = .Srgb})
	for &one in mixed.parts[:3] {
		one += 1e-5 // as in amounts_put
	}
	return color_of(mixed)
}

@(private = "file")
Limits :: struct {
	above_zero: bool, // what is less is 0, as when a curve goes too far
	whole:      bool,
	typed:      bool, // a 0 without a unit is a number there, and no length
	is_weight:  bool, // from 1 to 1000: https://www.w3.org/TR/css-fonts-4/#font-weight-prop
	in_list:    bool, // of functions, which can have others that do nothing than those with a 0
	rest:       f64, // the number that changes nothing: 1 for a scale
}

// How much of each of two values there is. All that is missing to 1 is taken from Limits.rest.
@(private = "file")
Weights :: [2]f64

@(private = "file")
SUM :: Weights{1, 1}

// A curve comes a little too near or far, which is not to be seen in a number that is in the middle of two others
@(private = "file")
near :: proc "contextless" (a, b: f64, by: Weights, rest: f64) -> f64 {
	return math.floor((a * by[0] + b * by[1] + rest * (1 - by[0] - by[1])) * 1e4 + 0.5) / 1e4
}

@(private = "file")
amounts_put :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Amount, by: Weights, limits: Limits) -> bool {
	a, b := a, b
	if limits.typed {
	} else if a.kind == .Number && b.kind == .Length && a.px == 0 {
		a = {kind = .Length}
	} else if b.kind == .Number && a.kind == .Length && b.px == 0 {
		b = {kind = .Length}
	}
	if a.kind != b.kind || a.kind == .Other && !html.same(text_of(c, a.unit), text_of(c, b.unit)) {
		return false
	}
	px := near(a.px, b.px, by, limits.rest if a.kind == .Number else 0)
	percent := near(a.percent, b.percent, by, limits.rest * 100)
	has_percent := a.has_percent || b.has_percent
	if limits.above_zero && (!has_percent || px == 0) {
		px, percent = max(px, 0), max(percent, 0)
	}
	if limits.is_weight {
		px = clamp(px, 1, 1000)
	}
	#partial switch a.kind {
	case .Length: length_put(w, {kind = .Length, px = px, percent = percent, has_percent = has_percent})
	case:
		write_number(w, math.floor(px + 0.5) if limits.whole else px)
		write(w, text_of(c, a.unit) if a.kind == .Other else "")
	}
	return true
}

@(private = "file")
limits_of :: proc "contextless" (p: Property) -> (limits: Limits) {
	at := int(p)
	if at < P_WORDS {
		#partial switch Lengths(at) {
		case .Top, .Right, .Bottom, .Left, .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left, .Background_X, .Background_Y,
		     .Vertical_Shift, .Text_Indent, .Letter_Spacing, .Word_Spacing:
		case: limits.above_zero = true
		}
		return
	}
	if at < P_OTHERS {
		return
	}
	#partial switch Others(at - P_OTHERS) {
	case .Transform: limits.in_list = true
	case .Scale: limits.rest = 1
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset: limits.above_zero, limits.typed = true, true
	case .Order, .Z_Index: limits.whole = true
	case .Orphans, .Widows, .Columns_Count, .Max_Lines, .Flex_Line_Count: limits.above_zero, limits.whole = true, true
	case .Font_Weight: limits.is_weight, limits.whole = true, true
	case .Font_Size, .Font_Width, .Font_Size_Adjust, .Line_Height, .Flex_Grow, .Flex_Shrink, .Opacity, .Outline_Width, .Rule_Width, .Row_Rule_Width, .Columns_Width, .Columns_Height,
	     .Background_Size, .Mask_Size, .Shape_Margin, .Shape_Threshold, .Perspective, .Stroke_Width, .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows,
	     .Intrinsic_Width, .Intrinsic_Height, .Aspect_Ratio, .Filter, .Backdrop_Filter: limits.above_zero = true
	}
	return
}

// -- Borders of pictures --

// The value of one of the properties of `border-image` or `mask-border` but the first, for an element with that style. `whole`: with all four sides, so that there
// is a way between any two. https://www.w3.org/TR/css-backgrounds-3/#border-images
@(private)
border_image_put :: proc "contextless" (c: ^Sheets, s: ^Style, w: ^Writer, p: Others, whole := false) {
	part, _ := border_part(of_other(p))
	text := rare_text(rare_of(c, s), p)^
	sizes := sizes_of(c, s)
	zoom := max(c.zoom * s.zoom, 1e-3)
	pieces: [PIECES_MOST]Piece
	n, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces)
	if !ok {
		n = 0
	}
	if part == .Mode {
		write(w, "luminance" if n > 0 && html.same(text_of(c, pieces[0].name), "luminance") else "alpha")
		return
	}
	if part == .Repeat && n > 0 {
		write(w, word_names[pieces[0].d.word])
		if pieces[n - 1].d.word != pieces[0].d.word {
			write(w, " ")
			write(w, word_names[pieces[n - 1].d.word])
		}
		return
	}
	sides: [4]Amount // one of no kind is `auto`
	count := 0
	filled := false
	for &piece in pieces[:n] {
		d := &piece.d
		a: Amount
		#partial switch d.kind {
		case .Number:  a = {kind = .Number, px = f64(d.number)}
		case .Length:  a = {kind = .Length, px = f64(in_pixels(c, d.number, d.unit, &sizes) / zoom)}
		case .Percent: a = {kind = .Length, percent = f64(d.number), px = f64(transmute(f32)d.color / zoom), has_percent = true}
		case .Word:
			if d.word != .Auto {
				filled = true
				continue
			}
		}
		if !a.has_percent || a.px == 0 {
			a.px, a.percent = max(a.px, 0), max(a.percent, 0)
		}
		if count < len(sides) {
			sides[count] = a
			count += 1
		}
	}
	if count == 0 {
		if !whole || part == .Repeat {
			write(w, border_part_initial(of_other(p)))
			return
		}
		#partial switch p {
		case .Border_Image_Slice: sides[0] = {kind = .Length, percent = 100, has_percent = true}
		case .Border_Image_Width: sides[0] = {kind = .Number, px = 1}
		case .Mask_Border_Width: // auto
		case: sides[0] = {kind = .Number}
		}
		count = 1
	}
	for i in count ..< len(sides) {
		sides[i] = sides[max(i - 2, 0)]
	}
	for side, i in sides[:4 if whole else sides_needed(sides)] {
		write(w, " " if i > 0 else "")
		#partial switch side.kind {
		case .None:   write(w, "auto")
		case .Number: write_number(w, side.px)
		case:         length_put(w, side)
		}
	}
	write(w, " fill" if filled else "")
}

// -- Values --

// What a property has part of the way from one text to another, or not ok if there is no way between them.
@(private)
values_mix :: proc "contextless" (c: ^Sheets, p: Property, from, to: string, part: f64, into: []u8) -> (text: string, ok: bool) {
	if p == CUSTOM || p == of_other(.Background_Image) || p == of_other(.Border_Image_Source) || p == of_other(.Mask_Border_Source) || p == of_other(.Mask) { // our choice: pictures do not fade over
		return
	}
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	w := Writer{into = into}
	a, b := keep(c, from), keep(c, to)
	if c.cut {
		return
	}
	limits := limits_of(p)
	if p == of_word(.Visibility) { // https://drafts.csswg.org/web-animations-1/#animating-visibility
		if from != "visible" && to != "visible" {
			return
		}
		write(&w, from if part <= 0 else to if part >= 1 else "visible")
		return written(&w), true
	}
	if is_sizing(p) && (has_fold(from, "calc-size(") || has_fold(to, "calc-size(")) {
		calcs_mix(c, &w, p, a, b, {1 - part, part}) or_return
		return written(&w), true
	}
	#partial switch Others(max(int(p) - P_OTHERS, 0)) if int(p) >= P_OTHERS else .Quotes {
	case .Box_Shadow, .Text_Shadow: shadows_mix(c, &w, p == of_other(.Text_Shadow), a, b, part) or_return
	case .Transform, .Translate, .Rotate, .Scale, .Filter, .Backdrop_Filter:
		for pair in ([2][2]^Span{{&a, &b}, {&b, &a}}) { // `none` is as if there was the same, but without any effect
			if html.same(text_of(c, pair[0]^), "none") {
				at := c.used
				still_put(c, pair[1]^, p == of_other(.Scale)) or_return
				pair[0]^ = span(at, c.used)
			}
		}
		if p == of_other(.Transform) && (is_flattened(c, a) || is_flattened(c, b)) {
			return
		}
		if !texts_mix(c, &w, a, b, {1 - part, part}, limits) {
			if p != of_other(.Transform) { // https://drafts.csswg.org/css-transforms-1/#interpolation-of-transforms
				return
			}
			w.count = 0
			matrix_ := lists_mix(c, a, b, f32(part)) or_return
			zoom := max(c.zoom, 1e-3)
			if is_plane(matrix_) {
				write(&w, "matrix(")
				for from, i in PLANE {
					write(&w, ", " if i > 0 else "")
					write_number(&w, f64(matrix_[from] if i < 4 else matrix_[from] / zoom))
				}
			} else {
				write(&w, "matrix3d(")
				for v, i in matrix_ {
					write(&w, ", " if i > 0 else "")
					write_number(&w, f64(v / zoom if i >= 12 && i < 15 else v))
				}
			}
			write(&w, ")")
		}
	case .Offset_Path, .Offset_Distance, .Offset_Position, .Offset_Anchor, .Offset_Rotate: texts_mix(c, &w, a, b, {1 - part, part}, limits) or_return
	case .Shape_Outside, .Clip_Path:
		shapes_mix(c, &w, p, a, b, {1 - part, part}, limits) or_return
	case .Background_Size: layers_mix(c, &w, a, b, {1 - part, part}, limits) or_return
	case .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left: curves_mix(c, &w, a, b, part) or_return
	case: texts_mix(c, &w, a, b, {1 - part, part}, limits) or_return
	}
	return written(&w), !w.full && !c.cut
}

// The same for all: what has no way between is as one of them, and changes in the middle.
// https://drafts.csswg.org/web-animations-1/#animating-properties
value_between :: proc "contextless" (c: ^Sheets, p: Property, from, to: string, part: f64, into: []u8) -> string {
	if text, fits := values_mix(c, p, from, to, part, into); fits {
		return text
	}
	if p == of_word(.Display) || p == of_other(.Content_Visibility) { // https://drafts.csswg.org/css-display-4/#display-animation
		hidden := "none" if p == of_word(.Display) else "hidden"
		if from == hidden || to == hidden {
			return from if part <= 0 else to if part >= 1 else to if from == hidden else from
		}
	}
	return from if part < 0.5 else to
}

// Lists with one value for each picture. Both begin again until they end at the same place.
// https://drafts.csswg.org/web-animations-1/#repeatable-list
@(private = "file")
layers_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Span, by: Weights, limits: Limits) -> bool {
	count, other := ground_list_count(c, a), ground_list_count(c, b)
	for i := 0; i == 0 || i % count != 0 || i % other != 0; i += 1 {
		write(w, ", " if i > 0 else "")
		texts_mix(c, w, ground_list_at(c, a, i), ground_list_at(c, b, i), by, limits) or_return
		if w.full {
			return false
		}
	}
	return true
}

@(private = "file")
texts_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Span, by: Weights, limits: Limits) -> bool {
	limits := limits
	is_way := abs(by[0] + by[1] - 1) < 1e-6 // from one to the other, and no sum
	r, q := Reader{c, int(a.at), int(a.at + a.count)}, Reader{c, int(b.at), int(b.at + b.count)}
	depth, first := 0, true
	in_path := false
	for {
		t, u := next_solid(&r), next_solid(&q)
		if t.kind == .End && u.kind == .End {
			return !first
		}
		write(w, " " if !first && t.kind != .Comma && t.kind != .Close else "")
		first = false
		is_color := proc "contextless" (c: ^Sheets, t: ^Token) -> bool {
			if t.kind != .Function {
				return false
			}
			name := text_of(c, t.text)
			for known in ([?]string{"rgb", "rgba", "color", "lab", "lch", "oklab", "oklch", "hsl", "hwb"}) {
				if html.same(name, known) {
					return true
				}
			}
			return false
		}
		if is_color(c, &t) && is_color(c, &u) {
			one := tint_function(&r, text_of(c, t.text), nil) or_return
			other := tint_function(&q, text_of(c, u.text), nil) or_return
			if !is_way { // left out
				return false
			}
			if one.modern || other.modern { // https://www.w3.org/TR/css-color-4/#interpolation-space
				mixed := tints_mix(one, other, f32(clamp(by[1], -10, 10)), {space = .Oklab})
				mixed.parts[ALPHA] = max(mixed.parts[ALPHA], 0)
				write_tint(w, mixed)
				continue
			}
			write_color(w, colors_between(one, other, by[1]))
			continue
		}
		x, y := amount_read(&r, &t), amount_read(&q, &u)
		if x.kind != .None && y.kind != .None {
			amounts_put(c, w, x, y, by, limits) or_return
			continue
		}
		if in_path && t.kind == .String && u.kind == .String {
			paths_mix(w, text_of(c, t.text), text_of(c, u.text), by) or_return
			continue
		}
		if t.kind != u.kind || t.char != u.char || !html.same(text_of(c, t.text), text_of(c, u.text)) {
			return false
		}
		in_path = t.kind == .Function && html.same(text_of(c, t.text), "path") || in_path && t.kind != .Close
		#partial switch t.kind {
		case .Bad, .End: return false
		case .Function, .Open:
			depth += 1
			first = true
			if name := text_of(c, t.text); limits.in_list && t.kind == .Function {
				if html.same(name, "perspective") {
					views_mix(w, &r, &q, by) or_return
					depth -= 1
					first = false
					continue
				}
				if !is_way && has_fold(name, "matrix") { // it is not by its numbers that one is added to another
					return false
				}
				limits.rest = 1 if has_fold(name, "scale") else 0
			}
		case .Close: depth -= 1
		}
		write(w, string(c.bytes[t.at:r.at]))
	}
}

// The texts of two path(), if they have the same commands. https://www.w3.org/TR/css-shapes-1/#basic-shape-interpolation
@(private = "file")
paths_mix :: proc "contextless" (w: ^Writer, from, to: string, by: Weights) -> bool {
	r, q := outline.Reader{text = from}, outline.Reader{text = to}
	command := u8(0)
	count := 0 // of the numbers behind it
	write(w, "\"")
	for {
		outline.gap_skip(&r)
		outline.gap_skip(&q)
		if r.at == len(from) || q.at == len(to) {
			write(w, "\"")
			return r.at == len(from) && q.at == len(to)
		}
		if a := from[r.at]; strings.is_letter(a) {
			if a != to[q.at] {
				return false
			}
			write(w, " " if command != 0 else "")
			write(w, from[r.at:][:1])
			r.at += 1
			q.at += 1
			command, count = a, 0
			continue
		}
		v: f64
		if (command == 'a' || command == 'A') && (count % 7 == 3 || count % 7 == 4) { // what is no 0 is a yes
			x, y := outline.flag_next(&r) or_return, outline.flag_next(&q) or_return
			v = 1 if (by[0] if x else 0) + (by[1] if y else 0) > 0 else 0
		} else {
			x, y := outline.number_next(&r) or_return, outline.number_next(&q) or_return
			v = x * by[0] + y * by[1]
		}
		count += 1
		write(w, " ")
		write_number(w, v)
	}
}

// -- Rectangles --

// What inset(), xywh() and rect() all are in the end. https://drafts.csswg.org/css-shapes-1/#basic-shape-computed-values
@(private = "file")
Inset :: struct {
	sides: [4]Amount, // from the top one on
	radii: [2][4]Amount, // across and down, from the upper left one on
	box:   Span, // the word beside it, if there is one
}

// Reads a value in the form of plain_put. Not ok if it is no such function.
@(private = "file")
inset_read :: proc "contextless" (c: ^Sheets, text: Span) -> (inset: Inset, ok: bool) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return inset, ok
		case .Ident:
			if inset.box.count > 0 {
				return {}, false
			}
			inset.box = t.text
		case .Function:
			if ok {
				return {}, false
			}
			inset_inside(&r, text_of(c, t.text), &inset) or_return
			ok = true
		case: return {}, false
		}
	}
}

// Behind its ( and up to its )
@(private = "file")
inset_inside :: proc "contextless" (r: ^Reader, name: string, inset: ^Inset) -> bool {
	is_rect, is_inset := html.same(name, "rect"), html.same(name, "inset")
	if !is_rect && !is_inset && !html.same(name, "xywh") {
		return false
	}
	lists := [3][]Amount{inset.sides[:], inset.radii[0][:], inset.radii[1][:]}
	counts: [3]int
	list := 0
	for {
		t := next_solid(r)
		if t.kind == .Close || t.kind == .End {
			break
		}
		word := text_of(r.c, t.text) if t.kind == .Ident else ""
		if list == 0 && html.same(word, "round") || list == 1 && t.kind == .Delim && t.char == '/' {
			list += 1
			continue
		}
		at := counts[list]
		if at == 4 {
			return false
		}
		a := amount_read(r, &t)
		if is_rect && list == 0 && html.same(word, "auto") {
			a = {kind = .Length, percent = 100 if at == 1 || at == 2 else 0, has_percent = true}
		} else if a.kind == .Number && a.px == 0 {
			a.kind = .Length
		}
		if a.kind != .Length {
			return false
		}
		lists[list][at] = a
		counts[list] += 1
	}
	if counts[0] == 0 || !is_inset && counts[0] != 4 {
		return false
	}
	for count, i in counts {
		if i == 2 && count == 0 {
			inset.radii[1] = inset.radii[0]
			break
		}
		for k in count ..< 4 {
			lists[i][k] = lists[i][k - 2] if k >= 2 else lists[i][0]
			lists[i][k].kind = .Length
		}
	}
	from_end :: proc "contextless" (a: Amount) -> Amount {
		return {kind = .Length, px = -a.px, percent = 100 - a.percent, has_percent = true}
	}
	v := inset.sides
	switch {
	case is_inset:
	case is_rect: inset.sides = {v[0], from_end(v[1]), from_end(v[2]), v[3]}
	case:
		right, bottom := from_end(v[2]), from_end(v[3])
		inset.sides = {v[1], {.Length, true, right.px - v[0].px, right.percent - v[0].percent, {}}, {.Length, true, bottom.px - v[1].px, bottom.percent - v[1].percent, {}}, v[0]}
	}
	return true
}

// As short as it can be. https://www.w3.org/TR/css-shapes-1/#basic-shape-serialization
@(private = "file")
inset_put :: proc "contextless" (c: ^Sheets, w: ^Writer, inset: ^Inset) {
	four_put :: proc "contextless" (w: ^Writer, v: ^[4]Amount) {
		count := 4 if v[3] != v[1] else 3 if v[2] != v[0] else 2 if v[1] != v[0] else 1
		for one, i in v[:count] {
			write(w, " " if i > 0 else "")
			length_put(w, one)
		}
	}
	is_round := false
	for &side in inset.radii {
		for one in side {
			is_round ||= one.px != 0 || one.percent != 0
		}
	}
	write(w, "inset(")
	four_put(w, &inset.sides)
	if is_round {
		write(w, " round ")
		four_put(w, &inset.radii[0])
		if inset.radii[1] != inset.radii[0] {
			write(w, " / ")
			four_put(w, &inset.radii[1])
		}
	}
	write(w, ")")
	if inset.box.count > 0 {
		write(w, " ")
		write(w, text_of(c, inset.box))
	}
}

@(private = "file")
insets_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Span, by: Weights) -> bool {
	between :: proc "contextless" (x, y: Amount, by: Weights) -> Amount {
		return {kind = .Length, px = near(x.px, y.px, by, 0), percent = near(x.percent, y.percent, by, 0), has_percent = x.has_percent || y.has_percent}
	}
	from, to := inset_read(c, a) or_return, inset_read(c, b) or_return
	if !html.same(text_of(c, from.box), text_of(c, to.box)) {
		return false
	}
	for &one, i in from.sides {
		one = between(one, to.sides[i], by)
	}
	for &side, k in from.radii {
		for &one, i in side {
			one = between(one, to.radii[k][i], by)
			if !one.has_percent || one.px == 0 { // as in amounts_put
				one.px, one.percent = max(one.px, 0), max(one.percent, 0)
			}
		}
	}
	inset_put(c, w, &from)
	return true
}

// https://www.w3.org/TR/css-shapes-1/#basic-shape-interpolation: there is no way between radii that go by a side
@(private = "file")
shapes_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, p: Property, a, b: Span, by: Weights, limits: Limits) -> bool {
	for one in ([2]Span{a, b}) {
		if text := text_of(c, one); has_fold(text, "closest-side") || has_fold(text, "farthest-side") {
			return false
		}
	}
	start := w.count
	if !texts_mix(c, w, a, b, by, limits) {
		w.count = start
		return insets_mix(c, w, a, b, by)
	}
	mixed := keep(c, string(w.into[start:w.count]))
	if c.cut || w.full {
		return false
	}
	w.count = start
	if !shape_put(c, w, p, mixed, .Mixed) { // a curve that goes too far can have brought a radius below 0
		w.count = start
		write(w, text_of(c, mixed))
	}
	return true
}

// The computed value of a shape that is a rectangle, or nothing if it is another one.
@(private)
inset_text :: proc "contextless" (c: ^Sheets, s: ^Style, p: Property, text: Span, into: []u8) -> string {
	if text.count == 0 {
		return ""
	}
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	plain := Writer{into = into}
	plain_put(c, s, &plain, p, text)
	kept := keep(c, written(&plain))
	if plain.full || c.cut {
		return ""
	}
	inset, ok := inset_read(c, kept)
	if !ok {
		return ""
	}
	for &one in inset.sides { // percentages are less exact than what they are taken from
		one.px, one.percent = near(one.px, 0, {1, 0}, 0), near(one.percent, 0, {1, 0}, 0)
	}
	for &side in inset.radii {
		for &one in side {
			if !one.has_percent || one.px == 0 { // as in amounts_put
				one.px, one.percent = max(one.px, 0), max(one.percent, 0)
			}
		}
	}
	if html.same(text_of(c, inset.box), "border-box" if p == of_other(.Clip_Path) else "margin-box") { // as without one
		inset.box = {}
	}
	w := Writer{into = into}
	inset_put(c, &w, &inset)
	return written(&w) if !w.full else ""
}

// Two perspective(), behind their names. Not the distance is what goes on evenly, but its part in the matrix, and `none` has a 0 there.
// https://drafts.csswg.org/css-transforms-2/#interpolation-of-transform-functions
@(private = "file")
views_mix :: proc "contextless" (w: ^Writer, r, q: ^Reader, by: Weights) -> bool {
	near := 0.0
	for one, i in ([2]^Reader{r, q}) {
		t := next_solid(one)
		if a := amount_read(one, &t); a.kind == .Length && !a.has_percent || a.kind == .Number && a.px == 0 {
			near += by[i] / max(a.px, 1)
		} else if t.kind != .Ident || !html.same(text_of(one.c, t.text), "none") {
			return false
		}
		if next_solid(one).kind != .Close {
			return false
		}
	}
	write(w, "perspective(")
	if near > 1e-9 {
		write_number(w, 1 / near)
		write(w, "px)")
	} else {
		write(w, "none)")
	}
	return true
}

// Puts a value on top of the one that is there without it. What cannot be added takes its place.
// https://drafts.csswg.org/web-animations-1/#animation-composition
@(private)
value_blend :: proc "contextless" (c: ^Sheets, p: Property, under, value: string, how: Compose, into: []u8) -> string {
	if how == .Replace || p == CUSTOM || p == of_other(.Background_Image) || p == of_other(.Border_Image_Source) || p == of_other(.Mask_Border_Source) || p == of_other(.Mask) || int(p) >= P_WORDS && int(p) < P_OTHERS {
		return value
	}
	if is_corner(p) { // our choice: there is no sum of two curves
		return value
	}
	is_list := p == of_other(.Transform) || p == of_other(.Filter) || p == of_other(.Backdrop_Filter)
	if is_list || p == of_other(.Translate) || p == of_other(.Rotate) || p == of_other(.Scale) {
		if under == "none" {
			return value
		}
		if value == "none" {
			return under
		}
	}
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	w := Writer{into = into}
	if !is_list || how == .Accumulate {
		a, b := keep(c, under), keep(c, value)
		limits := limits_of(p)
		limits.above_zero, limits.whole, limits.is_weight = false, false, false // only what comes out in the end has those
		if p == of_other(.Scale) && how == .Add {
			return written(&w) if !c.cut && scales_multiply(c, &w, a, b) else value
		}
		if is_sizing(p) && (has_fold(under, "calc-size(") || has_fold(value, "calc-size(")) {
			return written(&w) if !c.cut && calcs_mix(c, &w, p, a, b, SUM) else value
		}
		if p == of_other(.Shape_Outside) || p == of_other(.Clip_Path) {
			return written(&w) if !c.cut && shapes_mix(c, &w, p, a, b, SUM, limits) && !w.full else value
		}
		mix := layers_mix if p == of_other(.Background_Size) else texts_mix
		if !c.cut && mix(c, &w, a, b, SUM, limits) && !w.full {
			return written(&w)
		}
		w.count = 0
	}
	if !is_list {
		return value
	}
	write(&w, under)
	write(&w, " ")
	write(&w, value)
	return written(&w) if !w.full else value
}

// https://drafts.csswg.org/css-transforms-2/#individual-transforms
@(private = "file")
scales_multiply :: proc "contextless" (c: ^Sheets, w: ^Writer, a, b: Span) -> bool {
	all: [2][3]f64
	most := 0
	for one, i in ([2]Span{a, b}) {
		r := Reader{c, int(one.at), int(one.at + one.count)}
		count := 0
		for t := next_solid(&r); t.kind != .End; t = next_solid(&r) {
			if count == 3 || t.kind != .Number && t.kind != .Percent {
				return false
			}
			all[i][count] = f64(t.number) / (100 if t.kind == .Percent else 1)
			count += 1
		}
		if count == 0 {
			return false
		}
		all[i][1] = all[i][1] if count > 1 else all[i][0]
		all[i][2] = all[i][2] if count > 2 else 1
		most = max(most, count)
	}
	for i in 0 ..< max(most, 2) {
		write(w, " " if i > 0 else "")
		write_number(w, all[0][i] * all[1][i])
	}
	return !w.full
}

// Whether a matrix3d() in a list has no inverse. There is no way from or to such a one.
// https://drafts.csswg.org/css-transforms-2/#interpolation-of-3d-matrices
@(private = "file")
is_flattened :: proc "contextless" (c: ^Sheets, list: Span) -> bool {
	r := Reader{c, int(list.at), int(list.at + list.count)}
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return false
		}
		if t.kind != .Function || !html.same(text_of(c, t.text), "matrix3d") {
			continue
		}
		m: [4][4]f64
		count := 0
		for t = next_solid(&r); t.kind != .Close && t.kind != .End; t = next_solid(&r) {
			if t.kind == .Number && count < 16 {
				m[count / 4][count % 4] = f64(t.number)
				count += 1
			}
		}
		for i in 0 ..< 4 { // to a triangle: with a 0 on its long side there is no inverse
			most := i
			for row in i + 1 ..< 4 {
				most = row if abs(m[row][i]) > abs(m[most][i]) else most
			}
			if abs(m[most][i]) < 1e-9 {
				return true
			}
			m[i], m[most] = m[most], m[i]
			for row in i + 1 ..< 4 {
				by := m[row][i] / m[i][i]
				for k in i ..< 4 {
					m[row][k] -= by * m[i][k]
				}
			}
		}
	}
}

// Adds what has the same functions as a list, but none of their effects. https://drafts.csswg.org/css-transforms-1/#none-transform-animation
@(private = "file")
still_put :: proc "contextless" (c: ^Sheets, list: Span, is_scale: bool) -> bool {
	r := Reader{c, int(list.at), int(list.at + list.count)}
	rest := f32(1 if is_scale else 0)
	is_matrix, is_first := false, true
	number := 0
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return !c.cut
		case .Function:
			name := text_of(c, t.text)
			if math_is(name) {
				block_skip(&r)
				keep(c, " 0px")
				continue
			}
			if html.same(name, "rgb") || html.same(name, "rgba") {
				block_skip(&r)
				keep(c, " rgba(0, 0, 0, 0)")
				continue
			}
			if html.same(name, "matrix3d") || html.same(name, "rotate3d") {
				return false
			}
			if html.same(name, "perspective") {
				block_skip(&r)
				keep(c, "perspective(none)" if is_first else " perspective(none)")
				is_first = false
				continue
			}
			is_matrix, number = html.same(name, "matrix"), 0
			rest = 0
			for one in ([?]string{"scale", "scalex", "scaley", "scalez", "scale3d", "brightness", "contrast", "opacity", "saturate"}) {
				rest = 1 if html.same(name, one) else rest
			}
		}
		keep(c, " " if !is_first && t.kind != .Close && t.kind != .Comma else "")
		is_first = t.kind == .Function
		#partial switch t.kind {
		case .Number:
			keep(c, "1" if rest == 1 || is_matrix && (number == 0 || number == 3) else "0")
			number += 1
		case .Percent:   keep(c, "100%" if rest == 1 else "0%")
		case .Dimension: keep(c, "0deg" if html.same(text_of(c, t.text), "deg") else "0px")
		case .Url: return false
		case: keep(c, string(c.bytes[t.at:r.at]))
		}
	}
}

// One by one, where a list that is shorter has shadows that are not seen. https://drafts.csswg.org/css-backgrounds-3/#shadow-lists
@(private = "file")
shadows_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, of_text: bool, a, b: Span, part: f64) -> bool {
	from, to: [SHADOWS_MOST]Shadow
	s := &c.styles[0]
	count, other := shadows_all(c, s, a, &from), shadows_all(c, s, b, &to)
	part := f32(part)
	for i in 0 ..< max(count, other) {
		if i >= count {
			from[i].inset = to[i].inset
		} else if i >= other {
			to[i].inset = from[i].inset
		}
		x, y := from[i], to[i]
		if x.inset != y.inset {
			return false
		}
		from[i] = {
			inset = x.inset, color = colors_between(tint_of(x.color), tint_of(y.color), f64(part)),
			x = math.lerp(x.x, y.x, part), y = math.lerp(x.y, y.y, part),
			blur = max(math.lerp(x.blur, y.blur, part), 0), spread = math.lerp(x.spread, y.spread, part),
		}
	}
	shadows_write(w, from[:max(count, other)], of_text, max(c.zoom, 1e-3))
	return true
}
