#+vet !unused-procedures
package css

import "lib:encoding/hex"
import "lib:math"
import "lib:strings"
import "lib:web/html"

// Values of properties. https://www.w3.org/TR/css-values-4/

Unit :: enum u8 {
	Px, Em, Rem, Ex, Cap, Ch, Ic, Lh, Rex, Rcap, Rch, Ric, Rlh, Vw, Vh, Vmin, Vmax, Cqw, Cqh, Cqi, Cqb, Cqmin, Cqmax, Pt, Pc, In, Cm, Mm, Q,
}

@(private, rodata)
unit_names := [Unit]string {
	.Px = "px", .Em = "em", .Rem = "rem", .Ex = "ex", .Cap = "cap", .Ch = "ch", .Ic = "ic", .Lh = "lh",
	.Rex = "rex", .Rcap = "rcap", .Rch = "rch", .Ric = "ric", .Rlh = "rlh", .Vw = "vw", .Vh = "vh", .Vmin = "vmin",
	.Vmax = "vmax", .Cqw = "cqw", .Cqh = "cqh", .Cqi = "cqi", .Cqb = "cqb", .Cqmin = "cqmin", .Cqmax = "cqmax", .Pt = "pt", .Pc = "pc", .In = "in", .Cm = "cm", .Mm = "mm", .Q = "q",
}

@(private)
unit_find :: proc "contextless" (name: string) -> (Unit, bool) {
	for known, unit in unit_names {
		if html.same(known, name) {
			return unit, true
		}
	}
	// https://www.w3.org/TR/css-values-4/#viewport-variants: here all of them are the same.
	if len(name) == 3 && (html.lower(name[0]) == 's' || html.lower(name[0]) == 'l' || html.lower(name[0]) == 'd') {
		return .Vw if html.same(name[1:], "vw") else .Vh, html.same(name[1:], "vw") || html.same(name[1:], "vh")
	}
	return .Px, false
}

// What relative lengths are relative to
@(private)
Sizes :: struct {
	font, root: f32,
	line:   f32, // or the size of the font whose lines are as it wants them, below 0
	of_root: Root_Font, // but its size is `root`. Without a size here there is no such element
	zoom:   f32, // Style.zoom, or 0 for none. Those above have it in them
	near: [2]u16, // Style.near
	color:  u32, // what currentcolor is
	tint:   u16, // and its Style.tint
	origin: ^Source_Color, // what the names of its parts stand for in a calculation, if there is one
	family: Family, // of the font
	own:    Own_Font,
	anchors: ^Anchors, // if the value can speak of them
	turns:  bool, // an angle is a part of a whole turn, as a percentage is: in a conic-gradient()
	size:   ^Sum, // what `size` is, inside of a calc-size()
	whole:  f32, // what a percentage is of, if `has_whole`
	has_whole: bool,
	bare:   bool, // there is nothing that a percentage could be of
}

@(private)
zoom_of :: #force_inline proc "contextless" (s: ^Sizes) -> f32 {
	return s.zoom if s != nil && s.zoom > 0 else 1
}

// https://www.w3.org/TR/css-values-4/#lengths
@(private)
in_pixels :: proc "contextless" (c: ^Sheets, number: f32, unit: Unit, s: ^Sizes) -> f32 {
	number := number
	if unit == .Px || unit >= .Pt {
		number *= c.zoom
	}
	#partial switch unit {
	case .Em ..= .Rlh:
	case: number *= zoom_of(s)
	}
	switch unit {
	case .Px:  return number
	case .Em:  return number * s.font
	case .Rem: return number * s.root
	case .Ex, .Cap, .Ch, .Ic: return number * letter_size(c, unit, s.family, s.own, s.font)
	case .Rex, .Rcap, .Rch, .Ric: return number * letter_size(c, unit, s.of_root.family, s.of_root.own, s.root)
	case .Lh: return number * (s.line if s.line >= 0 else letter_size(c, unit, s.family, s.own, -s.line))
	case .Rlh:
		line, family, own := s.of_root.line, s.of_root.family, s.of_root.own
		if s.of_root.size == 0 {
			line, family, own = s.line, s.family, s.own
		}
		return number * (line if line >= 0 else letter_size(c, unit, family, own, -line))
	case .Vw:  return number * c.width / 100
	case .Vh:  return number * c.height / 100
	case .Vmin: return number * min(c.width, c.height) / 100
	case .Vmax: return number * max(c.width, c.height) / 100
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax:
		w, h := near_size(c, s.near)
		#partial switch unit {
		case .Cqw, .Cqi: return number * w / 100
		case .Cqh, .Cqb: return number * h / 100
		case .Cqmin: return number * min(w, h) / 100
		}
		return number * max(w, h) / 100
	case .Pt:  return number * 4 / 3
	case .Pc:  return number * 16
	case .In:  return number * 96
	case .Cm:  return number * 96 / 2.54
	case .Mm:  return number * 96 / 25.4
	case .Q:   return number * 96 / 101.6
	}
	return number
}

// What is assumed where a font does not say it. https://www.w3.org/TR/css-values-4/#font-relative-lengths
@(private)
letter_sizes_assumed :: proc "contextless" (size: f32) -> Letter_Sizes {
	return {high = size / 2, capital = size * 0.7, wide = size / 2, full = size, line = size * 1.15}
}

// One of the units that a font says, for letters of that size
@(private)
letter_size :: proc "contextless" (c: ^Sheets, unit: Unit, family: Family, own: Own_Font, size: f32) -> f32 {
	m := c.letters(c.user_ptr, family, own, size) if c.letters != nil else letter_sizes_assumed(size)
	#partial switch unit {
	case .Ex, .Rex:   return m.high
	case .Cap, .Rcap: return m.capital
	case .Ch, .Rch:   return m.wide
	case .Ic, .Ric:   return m.full
	}
	return m.line
}

// How wide a letter of East Asia is, which is the unit `ic`
letter_full :: proc "contextless" (c: ^Sheets, s: ^Style) -> f32 {
	return letter_size(c, .Ic, s.family, s.own, s.size)
}

// -- Colors: https://www.w3.org/TR/css-color-4/ --

COLOR_BYTES_MOST :: 256 // our choice: no color takes more to write

// A color that stands alone, as 0xAARRGGBB: #hex, a name, or a function.
color_parse :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	if len(text) > COLOR_BYTES_MOST {
		return
	}
	is_word := true // most are one, or #hex, and need none of what is below
	for i in 0 ..< len(text) {
		is_word &&= html.is_letter(text[i])
	}
	if is_word {
		return color_named(text)
	}
	if text[0] == '#' {
		if color, ok = color_hex(text[1:]); ok {
			return
		}
	}
	return color_parse_any(text)
}

// Apart, as it takes much of the stack
@(private = "file")
color_parse_any :: #force_no_inline proc "contextless" (text: string) -> (color: u32, ok: bool) {
	c: Sheets
	c.bytes, c.used = transmute([]u8)text, len(text)
	r := Reader{&c, 0, len(text)}
	t := next_solid(&r)
	tint := tint_read(&r, &t, nil) or_return
	return color_of(tint), next_solid(&r).kind == .End
}

@(private)
color_named :: proc "contextless" (name: string) -> (u32, bool) {
	folded: [24]u8
	if len(name) > len(folded) {
		return 0, false
	}
	for i in 0 ..< len(name) {
		folded[i] = html.lower(name[i])
	}
	key := string(folded[:len(name)])
	from, to := 0, len(NAMED_COLORS)
	for from < to {
		middle := (from + to) / 2
		if NAMED_COLORS[middle].name < key {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from < len(NAMED_COLORS) && NAMED_COLORS[from].name == key {
		return NAMED_COLORS[from].color, true
	}
	if key == "transparent" {
		return 0, true
	}
	// https://www.w3.org/TR/css-color-4/#css-system-colors
	switch key {
	case "canvas", "field", "buttonface": return 0xFF_FFFFFF if key != "buttonface" else 0xFF_EFEFEF, true
	case "canvastext", "fieldtext", "buttontext", "windowtext", "text": return 0xFF_000000, true
	case "graytext": return 0xFF_808080, true
	case "linktext": return 0xFF_0000EE, true
	}
	return 0, false
}

// https://www.w3.org/TR/css-color-4/#hex-notation
@(private)
color_hex :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	digits: [8]u32
	n := len(text)
	if n != 3 && n != 4 && n != 6 && n != 8 {
		return
	}
	for i in 0 ..< n {
		digit := hex.digit_value(text[i])
		if digit > 15 {
			return
		}
		digits[i] = u32(digit)
	}
	part: [4]u32
	part[3] = 255
	for i in 0 ..< (n if n < 5 else n / 2) {
		part[i] = digits[i] * 17 if n < 5 else digits[2 * i] << 4 | digits[2 * i + 1]
	}
	return part[3] << 24 | part[0] << 16 | part[1] << 8 | part[2], true
}

// A color from an old attribute. https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-a-legacy-colour-value
color_legacy :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	name := text
	for name != "" && html.is_space(name[0]) {
		name = name[1:]
	}
	for name != "" && html.is_space(name[len(name) - 1]) {
		name = name[:len(name) - 1]
	}
	if name == "" || html.same(name, "transparent") {
		return
	}
	if color, ok = color_named(name); ok {
		return
	}
	if len(name) == 4 && name[0] == '#' {
		if color, ok = color_hex(name[1:]); ok {
			return
		}
	}
	name = name[1:] if name[0] == '#' else name
	digits: [128]u32
	n := min(len(name), len(digits))
	for i in 0 ..< n {
		digit := hex.digit_value(name[i])
		digits[i] = u32(digit) if digit < 16 else 0
	}
	size := max((n + 2) / 3, 1)
	skip := max(size - 8, 0)
	keep_ := size - skip
	for keep_ > 2 && digits[skip] == 0 && digits[size + skip] == 0 && digits[(2 * size + skip) % 128] == 0 {
		skip += 1
		keep_ -= 1
	}
	color = 0xFF
	for i in 0 ..< 3 {
		at := i * size + skip
		value := digits[at] if at < 128 else 0
		if keep_ > 1 {
			value = value << 4 | (digits[at + 1] if at + 1 < 128 else 0)
		}
		color = color << 8 | value
	}
	return color, true
}

// -- Properties --

// One part of a value, with whatever functions it had read already
@(private)
Piece :: struct {
	d:     Decl, // only its value
	comma: bool, // one was in front of it
	slash: bool,
	name:  Span, // of a word, or of a function that is not known here
	text:  Span, // all of it
}

@(private)
PIECES_MOST :: 48

// All that they were read from
@(private)
pieces_text :: proc "contextless" (pieces: []Piece) -> Span {
	last := pieces[len(pieces) - 1].text
	return span(int(pieces[0].text.at), int(last.at + last.count))
}

@(private)
pieces_read :: proc "contextless" (c: ^Sheets, from, to: int, s: ^Sizes, pieces: ^[PIECES_MOST]Piece) -> (count: int, ok: bool) {
	r := Reader{c, from, to}
	comma, slash := false, false
	for {
		t := next_solid(&r)
		p := Piece{comma = comma, slash = slash, name = t.text}
		#partial switch t.kind {
		case .End: return count, count > 0 && !comma && !slash // something has to be behind those
		case .Comma:
			comma = true
			continue
		case .Delim:
			if t.char != '/' {
				return
			}
			slash = true
			continue
		case .Ident:
			name := text_of(c, t.text)
			p.d.kind = .Word
			p.d.word = word_find(name)
			if html.same(name, "currentcolor") {
				p.d.kind = .Current
			} else if color, is_color := color_named(name); is_color {
				p.d.kind, p.d.color, p.d.span = .Color, color, t.text // the name is for block.odin
			}
		case .Hash:
			p.d.kind = .Color
			p.d.color = color_hex(text_of(c, t.text)) or_return
		case .String, .Url: p.d.kind, p.d.span = .Text, t.text
			if t.kind == .String {
				p.d.unit = .Q // says that it was one
			}
		case .Number:  p.d.kind, p.d.number = .Number, t.number
		case .Percent: p.d.kind, p.d.number = .Percent, t.number
		case .Dimension:
			unit, known := unit_find(text_of(c, t.text))
			p.d.kind, p.d.number, p.d.unit = .Length if known else .Nothing, t.number, unit
			c.passed_over |= !known
		case .Function:
			name := text_of(c, t.text)
			if math_is(name) && s != nil {
				sum := function_read(&r, s, name, 0)
				if !sum.ok || sum.type > .Number {
					return
				}
				if s.anchors != nil && s.anchors.used {
					s.anchors.used = false
					if sum.type != .Length {
						return
					}
					p.d.kind, p.d.span = .Anchored, span(int(t.at), r.at)
					break
				}
				p.d.kind, p.d.number, p.d.unit, p.d.computed = .Number if sum.type == .Number else .Length, sum.px, .Px, true
				if p.d.kind == .Length { // in pixels of the sheet, as all others
					p.d.number /= max(c.zoom * zoom_of(s), 1e-6)
				}
				if sum.percent != 0 {
					p.d.kind, p.d.number = .Percent, sum.percent
					p.d.color = transmute(u32)sum.px // both of them: see length_make
				}
			} else if tint, is_color := tint_function(&r, name, s); is_color {
				p.d.kind, p.d.color = .Color, color_of(tint)
				if tint.modern {
					p.d.unit = .Q // says so to a gradient
					p.d.more = span(int(t.at), r.at) // for tint_keep
				}
			} else {
				p.d.kind = .Nothing // a picture, a counter, or passed over: attr()
				r.at = int(t.text.at + t.text.count) + 1
				_, is_picture := pick_read(&r, &t)
				if !is_picture {
					if picture_is(name) {
						return
					}
					r.at = int(t.text.at + t.text.count) + 1
					block_skip(&r)
				}
				p.d.span = t.text if is_picture else {}
				c.passed_over |= !is_picture && !counter_function_is(name)
			}
		case: return
		}
		if count == PIECES_MOST {
			return
		}
		p.text = span(int(t.at), r.at)
		pieces[count] = p
		count += 1
		comma, slash = false, false
	}
}

@(private)
put :: proc "contextless" (c: ^Sheets, p: Property, d: Decl) {
	d := d
	d.property = p
	decl_add(c, d)
}

// Reads the value of a property and adds what it sets. `s` is there once the element is known.
@(private)
value_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, s: ^Sizes) -> bool {
	// https://www.w3.org/TR/css-values-4/#common-keywords
	word := word_find(string(c.bytes[from:to]))
	#partial switch word {
	case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer:
		kind := Value_Kind.Inherit if word == .Inherit else .Initial if word == .Initial else .Unset
		if short == .None {
			put(c, property, {kind = kind, word = word})
			return true
		}
		for p in 0 ..< Property(PROPERTIES) {
			if covers(short, p) {
				put(c, p, {kind = kind, word = word})
			}
		}
		return true
	}
	if grid_is(property, short) {
		return grid_read(c, property, short, from, to, s)
	}
	if short == .None && property >= of_other(.Transform) && property <= of_other(.Perspective_Origin) {
		return move_read(c, property, from, to)
	}
	if short == .None && property >= of_other(.Offset_Path) && property <= of_other(.Offset_Rotate) {
		return motion_read(c, property, from, to)
	}
	if short == .None && (property == of_other(.Filter) || property == of_other(.Backdrop_Filter)) {
		return filter_read(c, property, from, to)
	}
	if rule_is(property, short) && rule_is_list(c, from, to) {
		return rule_list_read(c, property, short, from, to, s)
	}
	if ground_is(property, short) {
		return ground_read(c, property, short, from, to)
	}
	if short == .None && property == of_word(.Clip) {
		return clip_read(c, property, from, to)
	}
	if short == .Container {
		return container_read(c, from, to)
	}
	if short == .Corner_Shape || short == .None && is_corner(property) {
		return corners_shape_read(c, property, short, from, to)
	}
	if short == .None && property == of_other(.Border_Shape) {
		_, count := border_shapes_read(c, from, to) or_return
		c.has_border_shapes ||= count > 0
		put(c, property, {kind = .Text, span = span(from, to) if count > 0 else {}})
		return true
	}
	if short == .None && property == of_other(.Container_Type) {
		type := contain_read(c, from, to) or_return
		put(c, property, {kind = .Number, number = f32(type)})
		return true
	}
	if short == .None && property == of_other(.Container_Name) {
		names := names_check(c, from, to, false) or_return
		put(c, property, {kind = .Text, span = names})
		return true
	}
	if short == .None && property >= of_other(.Counter_Reset) && property <= of_other(.Counter_Set) {
		names := names_check(c, from, to, true, property == of_other(.Counter_Reset)) or_return
		put(c, property, {kind = .Text, span = names})
		return true
	}
	if short == .None && (property == of_other(.Anchor_Name) || property == of_other(.Position_Anchor)) {
		names := anchor_names_read(c, from, to, property == of_other(.Anchor_Name)) or_return
		put(c, property, {kind = .Text, span = names})
		return true
	}
	if short == .None && property == of_other(.Will_Change) {
		put(c, property, {kind = .Text, span = will_read(c, from, to) or_return})
		return true
	}
	if short == .None && property == of_other(.Mix_Blend_Mode) {
		put(c, property, {kind = .Text, span = blend_mode_read(c, from, to) or_return})
		return true
	}
	if short == .None && property == of_other(.View_Transition_Name) {
		put(c, property, {kind = .Text, span = view_name_read(c, from, to) or_return})
		return true
	}
	if short == .None && property == of_other(.Shape_Outside) {
		shape := shape_read(c, from, to) or_return
		put(c, property, {kind = .Text, span = span(from, to) if shape.kind != .None else {}})
		return true
	}
	if short == .None && property == of_other(.Clip_Path) {
		shape := shape_read(c, from, to, true) or_return
		put(c, property, {kind = .Text, span = span(from, to) if shape.kind != .None else {}})
		return true
	}
	if short == .None && property == of_other(.Position_Area) {
		put(c, property, {kind = .Text, span = area_check(c, from, to) or_return})
		return true
	}
	if short == .None && property == of_other(.Position_Try_Order) {
		put(c, property, {kind = .Text, span = try_order_read(c, from, to) or_return})
		return true
	}
	if short == .None && property == of_other(.Position_Try_Fallbacks) {
		put(c, property, {kind = .Text, span = fallbacks_read(c, from, to) or_return})
		return true
	}
	if short == .Animation || short == .None && animation_is(property) {
		return animation_read(c, property, short, from, to)
	}
	if short == .None && (property <= of_length(.Max_Height) || property == of_length(.Flex_Basis)) {
		if fits, is_one := calc_check(c, Lengths(property), from, to, s); is_one {
			if fits {
				put(c, property, {kind = .Calc_Size, span = span(from, to)})
			}
			return fits
		}
		if d, is_function := size_read(c, Lengths(property), from, to, s); is_function {
			if d.kind != .Nothing {
				put(c, property, d)
			}
			return d.kind != .Nothing
		}
	}
	if short == .Transition || short == .None && transition_is(property) {
		return transition_read(c, property, short, from, to, s)
	}
	if short == .None && property == of_other(.Font_Family) && !families_fit(c, from, to) {
		return false
	}
	if short == .Border_Image || short == .Mask_Border || short == .None && is_border_part(property) {
		return border_image_read(c, property, short, from, to, s)
	}
	pieces: [PIECES_MOST]Piece
	anchors := Anchors{takes = anchors_taken(property, short)}
	if s != nil && anchors.takes != {} {
		s.anchors = &anchors
	}
	if s != nil {
		s.bare = short == .None && is_bare(property)
	}
	count, ok := pieces_read(c, from, to, s, &pieces)
	if s != nil {
		s.anchors, s.bare = nil, false
	}
	if !ok && !(property == of_other(.Font_Family) && short == .None) {
		return false
	}
	if short == .None {
		if property == of_other(.Background_Image) && has_picture(pieces[:count]) {
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		if property == of_other(.Content) {
			if !content_fits(c, from, to) {
				return false
			}
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		if property == of_other(.Quotes) {
			marks := 0
			for piece in pieces[:count] {
				marks += int(piece.d.kind == .Text && piece.d.unit == .Q)
			}
			is_word := count == 1 && pieces[0].d.kind == .Word && (pieces[0].d.word == .None || pieces[0].d.word == .Auto)
			if !is_word && (count == 0 || count % 2 == 1 || marks != count) {
				return false
			}
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		return longhand_read(c, property, pieces[:count])
	}
	if short == .Background { // the part that needs its text
		layer := ground_layer(c, from, to)
		put(c, of_other(.Background_Size), {kind = .Text, span = layer.size})
		put(c, of_other(.Background_Origin), {kind = .Text, span = layer.origin})
		put(c, of_other(.Background_Clip), {kind = .Text, span = layer.clip})
		return background_read(c, pieces[:count], span(from, to), s)
	}
	if short == .Background_Position {
		return position_put(c, pieces[:count], s)
	}
	return shorthand_read(c, short, pieces[:count])
}

// Whether a percentage has no meaning there, not even within a function whose result is none, like sign().
// https://www.w3.org/TR/css-values-4/#calc-type-checking
@(private = "file")
is_bare :: proc "contextless" (p: Property) -> bool {
	return p == of_length(.Tab_Size) || p == of_other(.Font_Weight) || p >= of_length(.Border_Top_Width) && p <= of_length(.Border_Left_Width)
}

// Whether counter() and counters() have in them what they can have. https://www.w3.org/TR/css-lists-3/#counter-functions
@(private)
content_fits :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return true
		}
		if t.kind != .Function || !counter_function_is(text_of(c, t.text)) {
			continue
		}
		begins := r.at
		block_skip(&r)
		inner := Reader{c, begins, max(r.at - 1, begins)}
		if next_solid(&inner).kind != .Ident {
			return false
		}
		after := next_solid(&inner)
		if t.text.count == len("counters") {
			if after.kind != .Comma || next_solid(&inner).kind != .String {
				return false
			}
			after = next_solid(&inner)
		}
		if after.kind == .Comma {
			if style := next_solid(&inner); style.kind != .Ident && style.kind != .String && style.kind != .Function {
				return false
			}
			after = next_solid(&inner)
		}
		if after.kind != .End {
			return false
		}
	}
}

// How pages keep a text only for those who hear it, until it has the keyboard. https://www.w3.org/TR/css-masking-1/#funcdef-clip-rect
@(private)
clip_read :: proc "contextless" (c: ^Sheets, property: Property, from, to: int) -> bool {
	text := strings.trim(string(c.bytes[from:to]))
	if html.same(text, "auto") {
		put(c, property, {kind = .Word, word = .Visible})
		return true
	}
	if clip_hides(text, "rect(") {
		put(c, property, {kind = .Word, word = .Hidden})
		return true
	}
	return false
}

// What a `clip-path` leaves, as far as its text alone says it
@(private)
clips_of :: proc "contextless" (c: ^Sheets, text: Span) -> Clips {
	if text.count == 0 {
		return .None
	}
	return .All if clip_hides(strings.trim(text_of(c, text)), "inset(") else .Part
}

// Whether such a shape leaves nothing
@(private = "file")
clip_hides :: proc "contextless" (text, name: string) -> bool {
	if len(text) < len(name) || !html.same(text[:len(name)], name) {
		return false
	}
	sides: [4]int // whole numbers are enough
	count := 0
	percent := true
	for i := len(name); i < len(text) && text[i] != ')' && count < 4; {
		if text[i] < '0' || text[i] > '9' {
			if text[i] == '-' || text[i] == '.' || html.lower(text[i]) == 'a' {
				return false
			}
			i += 1
			continue
		}
		for ; i < len(text) && text[i] >= '0' && text[i] <= '9'; i += 1 {
			sides[count] = min(sides[count] * 10 + int(text[i] - '0'), 1000)
		}
		percent &&= i < len(text) && text[i] == '%'
		count += 1
	}
	if name == "inset(" {
		return count > 0 && percent && sides[0] >= 50 && sides[2 if count > 2 else 0] >= 50
	}
	return count == 4 && sides[1] - sides[3] <= 1 && sides[2] - sides[0] <= 1
}

// nowrap | [ wrap | wrap-reverse ] || balance: https://drafts.csswg.org/css-flexbox-2/#flex-wrap-property
@(private)
flex_wrap_read :: proc "contextless" (pieces: []Piece) -> (word: Word, ok: bool) {
	for piece in pieces {
		if piece.d.kind != .Word || piece.comma || piece.slash || !word_fits(.Flex_Wrap, piece.d.word) {
			return
		}
	}
	switch len(pieces) {
	case 1: return pieces[0].d.word, true
	case 2:
		first, second := pieces[0].d.word, pieces[1].d.word
		if second != .Balance {
			first, second = second, first
		}
		if second == .Balance && (first == .Wrap || first == .Wrap_Reverse) {
			return .Balance if first == .Wrap else .Wrap_Reverse_Balance, true
		}
	}
	return
}

// collapse | preserve | preserve-breaks | break-spaces, as the word for white-space that wraps, or .None_Such. Left out: discard and
// preserve-spaces. https://drafts.csswg.org/css-text-4/#white-space-collapsing
@(private = "file")
collapse_find :: proc "contextless" (name: string) -> Word {
	switch {
	case html.same(name, "collapse"):        return .Normal
	case html.same(name, "preserve"):        return .Pre_Wrap
	case html.same(name, "preserve-breaks"): return .Pre_Line
	case html.same(name, "break-spaces"):    return .Break_Spaces
	}
	return .None_Such
}

// The other way around
@(private)
collapse_name :: proc "contextless" (white: Word) -> string {
	#partial switch white {
	case .Pre, .Pre_Wrap: return "preserve"
	case .Pre_Line:       return "preserve-breaks"
	case .Break_Spaces:   return "break-spaces"
	}
	return "collapse"
}

// The word for white-space says the same as text-wrap-mode, which can come from another declaration. Two kinds of spaces
// have no word for lines that are not broken, so that only text-wrap-mode says it.
@(private)
white_settle :: proc "contextless" (s: ^Style) {
	nowrap := s.word[.Text_Wrap_Mode] == .Nowrap
	#partial switch s.word[.White_Space] {
	case .Normal, .Nowrap: s.word[.White_Space] = .Nowrap if nowrap else .Normal
	case .Pre, .Pre_Wrap:  s.word[.White_Space] = .Pre if nowrap else .Pre_Wrap
	}
}

// Left out: white-space-trim. https://drafts.csswg.org/css-text-4/#white-space-property
@(private = "file")
white_space_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	white, mode := Word.None_Such, Word.None_Such
	for piece in pieces {
		word := piece.d.word
		kind := collapse_find(text_of(c, piece.name))
		switch {
		case piece.d.kind != .Word && kind == .None_Such || piece.comma || piece.slash: return false
		case len(pieces) == 1 && word_fits(.White_Space, word) && word != .Nowrap:
			white, mode = word, .Nowrap if word == .Pre else .Wrap
		case kind != .None_Such && white == .None_Such: white = kind
		case word_fits(.Text_Wrap_Mode, word) && mode == .None_Such: mode = word
		case: return false
		}
	}
	put(c, of_word(.White_Space), {kind = .Word, word = white if white != .None_Such else .Normal})
	put(c, of_word(.Text_Wrap_Mode), {kind = .Word, word = mode if mode != .None_Such else .Wrap})
	return true
}

// https://drafts.csswg.org/css-text-4/#text-wrap-shorthand
@(private = "file")
text_wrap_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	mode, look := Word.None_Such, Word.None_Such
	for piece in pieces {
		word := piece.d.word
		switch {
		case piece.d.kind != .Word || piece.comma || piece.slash: return false
		case word_fits(.Text_Wrap_Mode, word) && mode == .None_Such:  mode = word
		case word_fits(.Text_Wrap_Style, word) && look == .None_Such: look = word
		case: return false
		}
	}
	put(c, of_word(.Text_Wrap_Mode), {kind = .Word, word = mode if mode != .None_Such else .Wrap})
	put(c, of_word(.Text_Wrap_Style), {kind = .Word, word = look if look != .None_Such else .Auto})
	return true
}

// normal | [ row | column ] [ fill-reverse || track-reverse ]?: https://drafts.csswg.org/css-grid-3/#grid-lanes-direction
@(private)
lanes_direction_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (word: Word, ok: bool) {
	word = pieces[0].d.word
	if pieces[0].d.kind != .Word || word != .Normal && word != .Row && word != .Column || word == .Normal && len(pieces) > 1 {
		return
	}
	fill, track := false, false
	for piece in pieces[1:] {
		switch name := text_of(c, piece.name); {
		case piece.comma || piece.slash: return
		case html.same(name, "fill-reverse") && !fill: fill = true
		case html.same(name, "track-reverse") && !track: track = true
		case: return
		}
	}
	switch {
	case fill && track: word = .Row_Both_Reverse if word == .Row else .Column_Both_Reverse
	case fill: word = .Row_Fill_Reverse if word == .Row else .Column_Fill_Reverse
	case track: word = .Row_Track_Reverse if word == .Row else .Column_Track_Reverse
	}
	return word, true
}

// How a box stands among others and what is in it, in any order, as the one word that means both, or .None_Such. Left out: run-in, and
// list items but those that are blocks. https://www.w3.org/TR/css-display-3/#the-display-properties
@(private = "file")
display_join :: proc "contextless" (first, second: string) -> Word {
	outer, inner := first, second
	if html.same(inner, "block") || html.same(inner, "inline") {
		outer, inner = inner, outer
	}
	in_line := html.same(outer, "inline")
	if !in_line && !html.same(outer, "block") {
		return .None_Such
	}
	if html.same(inner, "flow") {
		return .Inline if in_line else .Block
	}
	#partial switch word_find(inner) {
	case .Flow_Root:  return .Inline_Block if in_line else .Flow_Root
	case .Flex:       return .Inline_Flex if in_line else .Flex
	case .Grid:       return .Inline_Grid if in_line else .Grid
	case .Grid_Lanes: return .Inline_Grid_Lanes if in_line else .Grid_Lanes
	case .Table:      return .Inline_Table if in_line else .Table
	case .Ruby:       return .Ruby if in_line else .Block_Ruby
	case .List_Item:  return .None_Such if in_line else .List_Item
	}
	return .None_Such
}

// Left out: punctuation, insert and replace. https://drafts.csswg.org/css-text-4/#text-autospace-property
@(private = "file")
autospace_join :: proc "contextless" (first, second: string) -> Word {
	one, other := word_find(first), word_find(second)
	if one == .Ideograph_Alpha && other == .Ideograph_Numeric || one == .Ideograph_Numeric && other == .Ideograph_Alpha {
		return .Ideograph_Alpha_Numeric
	}
	return .None_Such
}

@(private)
longhand_read :: proc "contextless" (c: ^Sheets, property: Property, pieces: []Piece) -> bool {
	if len(pieces) == 0 {
		return false
	}
	pieces := pieces
	at := int(property)
	if property == of_word(.Flex_Wrap) {
		word := flex_wrap_read(pieces) or_return
		put(c, property, {kind = .Word, word = word})
		return true
	}
	if property == of_word(.White_Space) {
		white := collapse_find(text_of(c, pieces[0].name))
		if len(pieces) > 1 || white == .None_Such {
			return false
		}
		put(c, property, {kind = .Word, word = white})
		return true
	}
	if len(pieces) == 2 && in_four(.Radius_Top_Left, property) { // across and down
		d, down := pieces[0].d, pieces[1].d
		if pieces[1].comma || pieces[1].slash {
			return false
		}
		length_fits(Lengths(at), &d) or_return
		length_fits(Lengths(at), &down) or_return
		d.more = pieces[1].text
		put(c, property, d)
		return true
	}
	if property == of_word(.Font_Style) {
		style, used := font_style_take(c, pieces)
		if used != len(pieces) {
			return false
		}
		put(c, property, style)
		return true
	}
	if property == of_word(.Lanes_Direction) {
		word := lanes_direction_read(c, pieces) or_return
		put(c, property, {kind = .Word, word = word})
		return true
	}
	if property == of_word(.Text_Box_Edge) {
		word := text_edge_read(pieces) or_return
		put(c, property, {kind = .Word, word = word})
		return true
	}
	if property == of_word(.Margin_Trim) && len(pieces) == 2 { // https://drafts.csswg.org/css-box-4/#margin-trim
		a, b := pieces[0].d.word, pieces[1].d.word
		if a == .Block_Start && b == .Block_End || a == .Block_End && b == .Block_Start {
			put(c, property, {kind = .Word, word = .Block})
			return true
		}
	}
	if len(pieces) == 2 && at >= P_WORDS && at < P_COLORS { // https://www.w3.org/TR/css-align-3/#overflow-values
		#partial switch Words(at - P_WORDS) {
		case .Justify_Content, .Align_Items, .Align_Self, .Align_Content, .Justify_Items, .Justify_Self:
			switch text_of(c, pieces[0].name) {
			case "safe":
				pieces = pieces[1:]
				#partial switch pieces[0].d.word {
				case .Center: pieces[0].d.word = .Safe_Center
				case .End, .Flex_End, .Self_End, .Right: pieces[0].d.word = .Safe_End
				case .Flex_Start: pieces[0].d.word = .Safe_Flex_Start
				}
			case "unsafe":
				pieces = pieces[1:]
				if property == of_word(.Align_Content) { // that of a block is safe if it does not say this
					#partial switch pieces[0].d.word {
					case .Center: pieces[0].d.word = .Unsafe_Center
					case .End, .Flex_End: pieces[0].d.word = .Unsafe_End
					}
				}
			case "first": pieces = pieces[1:]
			case "last": // as we do for one that stands alone: https://www.w3.org/TR/css-align-3/#baseline-values
				if pieces[1].d.word == .Baseline {
					pieces = pieces[1:]
					pieces[0].d.word = .End // the baselines are those of the container, wherever the item itself begins
				}
			}
		}
	}
	if len(pieces) == 2 && (property == of_word(.Display) || property == of_word(.Text_Autospace)) {
		if pieces[1].comma || pieces[1].slash {
			return false
		}
		first, second := text_of(c, pieces[0].name), text_of(c, pieces[1].name)
		word := display_join(first, second) if property == of_word(.Display) else autospace_join(first, second)
		if word == .None_Such {
			return false
		}
		put(c, property, {kind = .Word, word = word})
		return true
	}
	if property == of_word(.Background_Repeat) && len(pieces) > 1 { // one for each picture
		for piece, i in pieces {
			if piece.comma != (i > 0) || piece.slash || piece.d.kind != .Word || !word_fits(.Background_Repeat, piece.d.word) {
				return false
			}
		}
		put(c, property, {kind = .Word, word = pieces[0].d.word, more = pieces_text(pieces)})
		return true
	}
	if at >= P_WORDS && at < P_OTHERS && len(pieces) != 1 {
		return false
	}
	d := pieces[0].d
	if property == of_word(.Display) && d.kind == .Nothing && html.same(text_of(c, pieces[0].name), "layout") {
		r := Reader{c, int(pieces[0].name.at + pieces[0].name.count) + 1, c.used} // behind its (
		if next_solid(&r).kind != .Ident || next_solid(&r).kind != .Close {
			return false
		}
		d = {kind = .Word, word = .Layout} // https://www.w3.org/TR/css-layout-api-1/#layout-api-containers
	}
	switch {
	case at < P_WORDS:
		if len(pieces) != 1 {
			return false
		}
		length_fits(Lengths(at), &d) or_return
	case at < P_COLORS:
		if d.kind == .Word && d.word == .Break_Word && property == of_word(.Word_Break) {
			property_ := of_word(.Overflow_Wrap) // https://www.w3.org/TR/css-text-3/#word-break-property
			put(c, property_, {kind = .Word, word = .Anywhere})
			return true
		}
		if d.kind == .Word && d.word == .None && property == of_word(.Ruby_Overhang) { // as it was called: https://drafts.csswg.org/css-ruby-1/#ruby-overhang
			d.word = .Spaces
		}
		if d.kind != .Word || !word_fits(Words(at - P_WORDS), d.word) {
			return false
		}
	case at < P_OTHERS:
		if d.kind != .Color && d.kind != .Current {
			return false
		}
	case:
		return other_read(c, Others(at - P_OTHERS), pieces)
	}
	put(c, property, d)
	return true
}

// The words for a size that all of those properties can have. https://drafts.csswg.org/css-sizing-4/#sizing-values
@(private)
size_word :: proc "contextless" (word: Word) -> bool {
	#partial switch word {
	case .Min_Content, .Max_Content, .Fit_Content, .Stretch, .Webkit_Fill_Available: return true
	}
	return false
}

// Reads a size that is one of the functions stretch() and fit-content(): the length in it, with the name as its word, or
// .Nothing if that is not valid. https://drafts.csswg.org/css-sizing-4/#sizing-values
@(private)
size_read :: proc "contextless" (c: ^Sheets, p: Lengths, from, to: int, s: ^Sizes) -> (d: Decl, is_function: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Function {
		return
	}
	word := word_find(text_of(c, t.text))
	if word != .Stretch && word != .Fit_Content {
		return
	}
	first := r.at
	block_skip(&r)
	last := r.at
	if next_solid(&r).kind != .End {
		return {kind = .Nothing}, true
	}
	if last > first && c.bytes[last - 1] == ')' { // else the sheet ends before it
		last -= 1
	}
	pieces: [PIECES_MOST]Piece
	count, ok := pieces_read(c, first, last, s, &pieces)
	d = pieces[0].d
	if !ok || count != 1 || d.kind == .Word || d.kind == .Anchored || !length_fits(p, &d) {
		return {kind = .Nothing}, true
	}
	d.word = word
	return d, true
}

// Whether a property can have this length, or number, or word
@(private)
length_fits :: proc "contextless" (p: Lengths, d: ^Decl) -> bool {
	if p == .Tab_Size { // https://www.w3.org/TR/css-text-3/#tab-size-property
		if d.kind != .Length && d.kind != .Number || d.number < 0 && !d.computed {
			return false
		}
		d.number = max(d.number, 0)
		return true
	}
	#partial switch d.kind {
	case .Length, .Percent:
		if d.computed && d.kind == .Length && d.number < 0 { // https://www.w3.org/TR/css-values-4/#calc-range
			#partial switch p {
			case .Top, .Right, .Bottom, .Left, .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left, .Background_X, .Background_Y,
			     .Vertical_Shift, .Text_Indent, .Letter_Spacing, .Word_Spacing:
			case: d.number = 0
			}
		}
		#partial switch p {
		case .Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width: return d.kind == .Length && d.number >= 0
		case .Width, .Height, .Min_Width, .Min_Height, .Max_Width, .Max_Height, .Padding_Top, .Padding_Right, .Padding_Bottom,
		     .Padding_Left, .Flex_Basis, .Row_Gap, .Column_Gap, .Fit_Tolerance: return d.number >= 0 || d.kind == .Percent && d.color != 0
		}
		return true
	case .Anchored: return true // see anchors_taken
	case .Number:
		d.kind, d.unit = .Length, .Px
		if d.number == 0 {
			return true
		}
		// https://quirks.spec.whatwg.org/#the-unitless-length-quirk
		#partial switch p {
		case .Flex_Basis, .Row_Gap, .Column_Gap, .Fit_Tolerance: return false
		}
		return false
	case .Word:
		#partial switch p {
		case .Width, .Height, .Min_Width, .Min_Height, .Flex_Basis:
			return d.word == .Auto || size_word(d.word) || (d.word == .Content && p == .Flex_Basis)
		case .Max_Width, .Max_Height: return d.word == .None || size_word(d.word)
		case .Top, .Right, .Bottom, .Left, .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left: return d.word == .Auto
		case .Row_Gap, .Column_Gap: return d.word == .Normal
		case .Background_X, .Background_Y: // https://www.w3.org/TR/css-backgrounds-4/#background-position-longhands
			is_far := d.word == (.Right if p == .Background_X else .Bottom)
			ok := is_far || d.word == .Center || d.word == (.Left if p == .Background_X else .Top)
			d.kind, d.number = .Percent, 100 if is_far else 50 if d.word == .Center else 0
			return ok
		case .Fit_Tolerance: return d.word == .Normal || d.word == .Infinite
		case .Letter_Spacing, .Word_Spacing:
			ok := d.word == .Normal
			d.kind, d.number, d.unit = .Length, 0, .Px
			return ok
		case .Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width:
			// https://www.w3.org/TR/css-backgrounds-3/#border-width
			ok := d.word == .Thin || d.word == .Medium || d.word == .Thick
			d.kind, d.unit = .Length, .Px
			d.number = 1 if d.word == .Thin else 3 if d.word == .Medium else 5
			return ok
		}
	}
	return false
}

@(private)
other_read :: proc "contextless" (c: ^Sheets, p: Others, pieces: []Piece) -> bool {
	d := pieces[0].d if len(pieces) > 0 else Decl{}
	switch p {
	case .Font_Size:
		#partial switch d.kind {
		case .Length, .Percent: if d.number < 0 {
				return false
			}
		case .Number:
			if d.number != 0 {
				return false
			}
			d.kind = .Length
		case .Word:
			#partial switch d.word {
			case .Xx_Small, .X_Small, .Small, .Medium, .Large, .X_Large, .Xx_Large, .Xxx_Large, .Smaller, .Larger:
			case: return false
			}
		case: return false
		}
	case .Font_Weight: // https://www.w3.org/TR/css-fonts-4/#font-weight-prop
		if d.kind == .Word {
			#partial switch d.word {
			case .Normal: d.kind, d.number = .Number, 400
			case .Bold:   d.kind, d.number = .Number, 700
			case .Bolder, .Lighter:
			case: return false
			}
		} else if d.kind != .Number || d.number < 1 || d.number > 1000 {
			return false
		}
	case .Font_Width:
		if len(pieces) != 1 {
			return false
		}
		if d.kind == .Length && d.computed && d.number == 0 && strings.contains_byte(text_of(c, pieces[0].text), '%') {
			d.kind = .Percent // calc(0%) comes as no pixels
		}
		d = width_read(d) or_return
	case .Font_Family:
		family, behind, rule, ok := family_find(c, pieces) // names that nobody knows are valid as well
		c.passed_over = false // families_fit has seen all of it, and pieces_read does not know generic()
		d = {kind = .Number, number = f32(family) if ok else FAMILY_AROUND, color = u32(rule) | u32(behind) << 8}
	case .Line_Height:
		if d.kind == .Word && d.word == .Normal {
			d.kind, d.number = .Number, LINE_NORMAL
		} else if (d.kind != .Length && d.kind != .Percent && d.kind != .Number) || d.number < 0 {
			return false
		}
	case .Flex_Grow, .Flex_Shrink, .Opacity:
		if p == .Opacity && d.kind == .Percent {
			d.kind, d.number = .Number, d.number / 100
		}
		if d.kind != .Number || (d.number < 0 && p != .Opacity) {
			return false
		}
	case .Zoom: // https://drafts.csswg.org/css-viewport/#zoom-property
		if d.kind == .Word && d.word == .Normal {
			d = {kind = .Number, number = 1}
		} else if d.kind == .Percent {
			d.kind, d.number = .Number, d.number / 100
		}
		if len(pieces) != 1 || d.kind != .Number || d.number < 0 && !d.computed {
			return false
		}
	case .Order, .Z_Index:
		if d.kind == .Word && d.word == .Auto && p == .Z_Index {
			d.kind = .Word
		} else if d.kind != .Number {
			return false
		}
	case .Flex_Line_Count: // https://drafts.csswg.org/css-flexbox-2/#flex-line-count-property
		if len(pieces) != 1 || d.kind != .Number || !d.computed && (d.number < 1 || d.number != f32(int(min(d.number, 1e6)))) {
			return false
		}
	case .Max_Lines: // [ <integer [1,inf]> || auto ], see https://drafts.csswg.org/css-overflow-4/#max-lines
		clamps: Clamps
		for &piece in pieces {
			clamps_take(c, &clamps, &piece) or_return
		}
		if len(pieces) == 0 || clamps.dots != {} || clamps.is_legacy {
			return false
		}
		d = clamps.lines
	case .Block_Ellipsis:
		clamps: Clamps
		if len(pieces) != 1 || !clamps_take(c, &clamps, &pieces[0]) || clamps.dots == {} {
			return false
		}
		d = clamps.dots
	case .Continue:
		if len(pieces) != 1 || d.kind != .Word {
			return false
		}
		continues := Continue.Normal
		switch name := text_of(c, pieces[0].name); {
		case html.same(name, "normal"):
		case html.same(name, "discard"):        continues = .Discard
		case html.same(name, "collapse"):       continues = .Collapse
		case html.same(name, "-webkit-legacy"): continues = .Legacy
		case: return false
		}
		d = {kind = .Number, number = f32(continues)}
	case .Decoration: // https://www.w3.org/TR/css-text-decor-3/#text-decoration-line-property
		bits: bit_set[Decoration; u8]
		known := false
		for piece in pieces {
			#partial switch piece.d.word {
			case .None:         known = true
			case .Underline:    known = true; bits += {.Underline}
			case .Overline:     known = true; bits += {.Overline}
			case .Line_Through: known = true; bits += {.Through}
			}
		}
		if !known {
			return false
		}
		d = {kind = .Number, number = f32(transmute(u8)bits)}
	case .Decoration_Color:
		if len(pieces) != 1 || d.kind != .Color && d.kind != .Current {
			return false
		}
	case .Decoration_Style:
		if _, known := line_style_of(d.word); len(pieces) != 1 || !known {
			return false
		}
	case .Decoration_Thickness, .Underline_Offset:
		return len(pieces) == 1 && line_measure_read(c, p, &pieces[0])
	case .Line_Inset_Start, .Line_Inset_End: // https://drafts.csswg.org/css-text-decor-4/#text-decoration-inset-property
		if len(pieces) != 1 || !(d.word == .Auto if d.kind == .Word else length_fits(.Top, &d)) {
			return false
		}
	case .Font_Ligatures:
		ligatures := ligatures_read(c, pieces) or_return
		d = {kind = .Number, number = f32(transmute(u8)ligatures)}
	case .Font_Size_Adjust: d = adjust_read(c, pieces) or_return
	case .Font_Variation: d = axes_read(c, pieces) or_return
	case .Skip_Ink, .Skip_Spaces:
		skips := skips_read(c, p, pieces) or_return
		d = {kind = .Number, number = f32(transmute(u8)skips)}
	case .Emphasis_Style:    d = emphasis_shape_read(c, pieces) or_return
	case .Emphasis_Position: d = emphasis_sides_read(pieces) or_return
	case .Emphasis_Color:
		if len(pieces) != 1 || d.kind != .Color && d.kind != .Current {
			return false
		}
	case .Background_Image:
		if d.kind == .Word && d.word == .None || d.kind == .Nothing {
			d = {kind = .Text}
		} else if d.kind != .Text {
			return false
		}
	case .Outline_Style, .Outline_Width, .Outline_Offset, .Outline_Color:
		if len(pieces) != 1 {
			return false
		}
		outline_fits(c, p, &pieces[0], &d) or_return
	case .Rule_Style, .Rule_Width, .Rule_Color, .Row_Rule_Style, .Row_Rule_Width, .Row_Rule_Color:
		if len(pieces) != 1 {
			return false
		}
		rule_fits(p, &d) or_return
	case .Column_Inset_Cap_Start, .Column_Inset_Cap_End, .Column_Inset_Junction_Start, .Column_Inset_Junction_End,
	     .Row_Inset_Cap_Start, .Row_Inset_Cap_End, .Row_Inset_Junction_Start, .Row_Inset_Junction_End:
		if len(pieces) != 1 {
			return false
		}
		inset_fits(&d) or_return
	case .Columns_Width, .Columns_Count, .Columns_Height, .Orphans, .Widows:
		if len(pieces) != 1 {
			return false
		}
		columns_fit(p, &d) or_return
	case .Contain:
		keeps := keeps_read(c, pieces) or_return
		d = {kind = .Number, number = f32(transmute(u8)keeps)}
	case .Content_Visibility:
		if len(pieces) != 1 || d.kind != .Word || d.word != .Visible && d.word != .Auto && d.word != .Hidden {
			return false
		}
	case .Intrinsic_Width, .Intrinsic_Height:
		rest: []Piece
		d, rest = intrinsic_take(pieces) or_return
		if len(rest) > 0 {
			return false
		}
	case .Aspect_Ratio: return ratio_read(c, pieces)
	case .Clip_Margin: d = clip_margin_read(pieces) or_return
	case .Shape_Margin: // https://www.w3.org/TR/css-shapes-1/#shape-margin-property
		if len(pieces) != 1 || d.kind == .Word || !length_fits(.Padding_Top, &d) {
			return false
		}
	case .Perspective: // https://www.w3.org/TR/css-transforms-2/#perspective-property
		if d.kind == .Number && d.number == 0 {
			d.kind, d.unit = .Length, .Px
		}
		if len(pieces) != 1 || d.kind != .Length && (d.kind != .Word || d.word != .None) || d.kind == .Length && d.number < 0 && !d.computed {
			return false
		}
	case .Shape_Threshold: // https://www.w3.org/TR/css-shapes-1/#shape-image-threshold-property
		if len(pieces) != 1 || d.kind != .Number && d.kind != .Percent {
			return false
		}
		d = {kind = .Number, number = clamp(d.number / (100 if d.kind == .Percent else 1), 0, 1)}
	case .Content, .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows, .Grid_Areas, .Column_Start, .Column_End,
	     .Row_Start, .Row_End, .Background_Size, .Mask, .Mask_Size, .Mask_Position, .Mask_Repeat, .Fill, .Stroke, .Stroke_Width,
	     .Offset_Path, .Offset_Distance, .Offset_Position, .Offset_Anchor, .Offset_Rotate,
	     .Transform, .Translate, .Rotate, .Scale, .Transform_Origin, .Perspective_Origin, .Box_Shadow, .Object_Fit, .Object_Position, .Background_Origin, .Background_Clip,
	     .Counter_Reset, .Counter_Increment, .Counter_Set, .Container_Type, .Container_Name, .Quotes, .Text_Shadow,
	     .Animation_Name, .Animation_Duration, .Animation_Delay, .Animation_Count, .Animation_Direction, .Animation_Fill, .Animation_Timing, .Animation_Compose, .Animation_Play,
	     .Transition_Property, .Transition_Duration, .Transition_Delay, .Transition_Timing, .Transition_Behavior,
	     .Anchor_Name, .Position_Anchor, .Position_Area, .Position_Try_Fallbacks, .Position_Try_Order, .Filter, .Backdrop_Filter, .Mix_Blend_Mode, .Will_Change, .View_Transition_Name, .Shape_Outside, .Clip_Path,
	     .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left, .Border_Shape,
	     .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat,
	     .Mask_Border_Source, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset, .Mask_Border_Repeat, .Mask_Border_Mode:
		return false // see value_read
	}
	put(c, of_other(p), d)
	return true
}

// The parts of `line-clamp`, which come in any order
@(private)
Clamps :: struct {
	lines, dots: Decl,
	is_legacy:   bool,
}

@(private)
clamps_take :: proc "contextless" (c: ^Sheets, clamps: ^Clamps, piece: ^Piece) -> bool {
	d := piece.d
	if piece.comma || piece.slash {
		return false
	}
	#partial switch d.kind {
	case .Number:
		if !d.computed && (d.number < 1 || d.number != f32(int(min(d.number, 1e6)))) || clamps.lines.number > 0 {
			return false
		}
		clamps.lines.kind, clamps.lines.number = .Number, max(d.number, 1)
		return true
	case .Text:
		if d.unit != .Q || clamps.dots != {} {
			return false
		}
		clamps.dots = {kind = .Text, span = d.span}
		return true
	case .Word:
		name := text_of(c, piece.name)
		is_none := html.same(name, "no-ellipsis")
		switch {
		case d.word == .Auto && clamps.lines.word != .Auto:
			clamps.lines.kind, clamps.lines.word = .Number, .Auto
			return true
		case (is_none || d.word == .Ellipsis) && clamps.dots == {}:
			clamps.dots = {kind = .Number, number = 0 if is_none else 1}
			return true
		case html.same(name, "-webkit-legacy") && !clamps.is_legacy:
			clamps.is_legacy = true
			return true
		}
	}
	return false
}

// https://drafts.csswg.org/css-overflow-4/#line-clamp and #webkit-line-clamp, which is only for a number of lines
@(private)
line_clamp_read :: proc "contextless" (c: ^Sheets, pieces: []Piece, is_old: bool) -> bool {
	clamps := Clamps{lines = {kind = .Number}}
	continues := Continue.Normal
	if len(pieces) != 1 || pieces[0].d.kind != .Word || pieces[0].d.word != .None {
		if is_old && (len(pieces) != 1 || pieces[0].d.kind != .Number) {
			return false
		}
		clamps.lines = {}
		for &piece, i in pieces {
			if clamps.is_legacy { // that comes last
				return false
			}
			clamps_take(c, &clamps, &piece) or_return
			if clamps.is_legacy && i == 0 {
				return false
			}
		}
		clamps.lines.kind = .Number
		if clamps.dots == {} {
			clamps.dots = {kind = .Number, number = 1}
		}
		continues = .Legacy if clamps.is_legacy || is_old else .Collapse
	} else {
		clamps.dots = {kind = .Number}
	}
	put(c, of_other(.Max_Lines), clamps.lines)
	put(c, of_other(.Block_Ellipsis), clamps.dots)
	put(c, of_other(.Continue), {kind = .Number, number = f32(continues)})
	return true
}

// https://www.w3.org/TR/css-text-decor-3/#text-decoration-style-property
@(private)
line_style_of :: proc "contextless" (word: Word) -> (style: Line_Style, ok: bool) {
	#partial switch word {
	case .Solid:  return .Solid, true
	case .Double: return .Double, true
	case .Dotted: return .Dotted, true
	case .Dashed: return .Dashed, true
	case .Wavy:   return .Wavy, true
	}
	return
}

// https://www.w3.org/TR/css-text-decor-4/#text-decoration-skip-ink-property and #text-decoration-skip-spaces-property
@(private)
skips_read :: proc "contextless" (c: ^Sheets, p: Others, pieces: []Piece) -> (skips: bit_set[Line_Skip; u8], ok: bool) {
	for piece in pieces {
		if piece.d.kind != .Word {
			return
		}
		one: bit_set[Line_Skip; u8]
		name := text_of(c, piece.name)
		switch {
		case html.same(name, "none"):
		case html.same(name, "all"):  one = {.Ink, .Ideographs} if p == .Skip_Ink else {.Start, .End, .Spaces}
		case p == .Skip_Ink:
			if !html.same(name, "auto") {
				return
			}
			one = {.Ink}
		case html.same(name, "start"): one = {.Start}
		case html.same(name, "end"):   one = {.End}
		case: return
		}
		if len(pieces) > 1 && (card(one) != 1 || p == .Skip_Ink || one <= skips) { // only `start end` is two words
			return
		}
		skips += one
	}
	return skips, len(pieces) > 0
}

// What a font says about it is what we take as `auto`.
// https://www.w3.org/TR/css-text-decor-4/#text-decoration-thickness-property and #underline-offset
@(private)
line_measure_read :: proc "contextless" (c: ^Sheets, p: Others, piece: ^Piece) -> bool {
	d := piece.d
	#partial switch d.kind {
	case .Word:
		if d.word != .Auto && !(p == .Decoration_Thickness && html.same(text_of(c, piece.name), "from-font")) {
			return false
		}
	case .Number:
		if d.number != 0 {
			return false
		}
		d.kind = .Length
	case .Length, .Percent:
	case: return false
	}
	put(c, of_other(p), d)
	return true
}

// Its parts in any order. https://www.w3.org/TR/css-text-decor-4/#text-decoration-property
@(private)
text_decoration_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	bits: bit_set[Decoration; u8]
	has: bit_set[Others; [2]u128]
	put(c, of_other(.Decoration_Color), {kind = .Current})
	put(c, of_other(.Decoration_Style), {kind = .Word, word = .Solid})
	put(c, of_other(.Decoration_Thickness), {kind = .Word, word = .Auto})
	for &piece in pieces {
		of := Others.Decoration
		#partial switch piece.d.kind {
		case .Color, .Current: of = .Decoration_Color
		case .Word:
			#partial switch piece.d.word {
			case .Underline:    bits += {.Underline}
			case .Overline:     bits += {.Overline}
			case .Line_Through: bits += {.Through}
			case .None, .Blink:
			case .Solid, .Double, .Dotted, .Dashed, .Wavy: of = .Decoration_Style
			case: of = .Decoration_Thickness
			}
		case: of = .Decoration_Thickness
		}
		if of == .Decoration {
			continue
		}
		if of in has {
			return false
		}
		has += {of}
		single := [1]Piece{piece}
		other_read(c, of, single[:]) or_return
	}
	put(c, of_other(.Decoration), {kind = .Number, number = f32(transmute(u8)bits)})
	return true
}

// https://www.w3.org/TR/css-ui-4/#outline-props
@(private)
outline_fits :: proc "contextless" (c: ^Sheets, p: Others, piece: ^Piece, d: ^Decl) -> bool {
	#partial switch p {
	case .Outline_Style: return d.kind == .Word && (d.word == .Auto || d.word != .Hidden && word_fits(.Border_Top_Style, d.word))
	case .Outline_Width: return length_fits(.Border_Top_Width, d)
	case .Outline_Offset: return d.kind != .Percent && d.kind != .Word && length_fits(.Text_Indent, d)
	}
	if name := text_of(c, piece.name); html.same(name, "auto") || html.same(name, "invert") {
		d^ = {kind = .Current}
	}
	return d.kind == .Color || d.kind == .Current
}

COLUMNS_MOST :: 1000 // our choice

// https://www.w3.org/TR/css-multicol-1/#the-number-and-width-of-columns https://www.w3.org/TR/css-break-3/#widows-orphans
@(private)
columns_fit :: proc "contextless" (p: Others, d: ^Decl) -> bool {
	#partial switch d.kind {
	case .Word: return d.word == .Auto && p != .Orphans && p != .Widows
	case .Length: return (p == .Columns_Width || p == .Columns_Height) && (d.computed || d.number >= 0)
	case .Number:
		if p == .Columns_Width || p == .Columns_Height {
			if d.number == 0 {
				d.kind, d.unit = .Length, .Px
			}
			return d.number == 0
		}
		return d.computed || d.number >= 1 && d.number == f32(int(min(d.number, 1e6)))
	}
	return false
}

// https://www.w3.org/TR/css-multicol-1/#columns
@(private)
columns_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	auto := Decl{kind = .Word, word = .Auto}
	width, count, height := auto, auto, auto
	pieces := pieces
	if last := len(pieces) - 1; last > 0 && pieces[last].slash { // https://drafts.csswg.org/css-multicol-2/#columns
		height = pieces[last].d
		columns_fit(.Columns_Height, &height) or_return
		pieces = pieces[:last]
	}
	if len(pieces) > 2 {
		return false
	}
	for piece in pieces {
		d := piece.d
		switch {
		case piece.slash: return false
		case d.kind == .Word && d.word == .Auto:
		case d.kind == .Number && !(d.number == 0 && !d.computed) && count == auto && columns_fit(.Columns_Count, &d): count = d
		case width == auto && columns_fit(.Columns_Width, &d): width = d
		case: return false
		}
	}
	put(c, of_other(.Columns_Width), width)
	put(c, of_other(.Columns_Count), count)
	put(c, of_other(.Columns_Height), height)
	put(c, of_word(.Column_Wrap), auto)
	return true
}

// https://www.w3.org/TR/css-contain-2/#contain-property
@(private)
keeps_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (keeps: Keeps, ok: bool) {
	for piece in pieces {
		add: Keeps
		alone := false
		switch name := text_of(c, piece.name); {
		case html.same(name, "none"):        alone = true
		case html.same(name, "strict"):      add, alone = {.Width, .Height, .Layout, .Style, .Paint}, true
		case html.same(name, "content"):     add, alone = {.Layout, .Style, .Paint}, true
		case html.same(name, "size"):        add = {.Width, .Height}
		case html.same(name, "inline-size"): add = {.Width}
		case html.same(name, "layout"):      add = {.Layout}
		case html.same(name, "style"):       add = {.Style}
		case html.same(name, "paint"):       add = {.Paint}
		case: return
		}
		if keeps & add != {} || alone && len(pieces) > 1 {
			return
		}
		keeps += add
	}
	return keeps, true
}

// auto? [ none | <length [0,∞]> ], the first of them: `auto` is in Decl.color.
// https://www.w3.org/TR/css-sizing-4/#propdef-contain-intrinsic-width
@(private)
intrinsic_take :: proc "contextless" (pieces: []Piece) -> (d: Decl, rest: []Piece, ok: bool) {
	rest = pieces
	remembers := len(rest) > 0 && rest[0].d.kind == .Word && rest[0].d.word == .Auto
	rest = rest[1:] if remembers else rest
	if len(rest) == 0 || pieces[0].comma || pieces[0].slash || rest[0].comma || rest[0].slash {
		return
	}
	d, rest = rest[0].d, rest[1:]
	#partial switch d.kind {
	case .Word: ok = d.word == .None
	case .Length:
		d.number = max(d.number, 0) if d.computed else d.number
		ok = d.number >= 0
	case .Number:
		d.kind, d.unit = .Length, .Px
		ok = d.number == 0 && !d.computed
	}
	d.color = u32(remembers)
	return
}

@(private)
is_intrinsic :: #force_inline proc "contextless" (p: Property) -> bool {
	return p == of_other(.Intrinsic_Width) || p == of_other(.Intrinsic_Height)
}

// <visual-box> || <length>, the former in Decl.color. https://www.w3.org/TR/css-overflow-3/#overflow-clip-margin
@(private)
clip_margin_read :: proc "contextless" (pieces: []Piece) -> (d: Decl, ok: bool) {
	d = {kind = .Length, unit = .Px}
	box := Word.None_Such
	has_length := false
	for &piece in pieces {
		if piece.comma || piece.slash {
			return
		}
		if word := piece.d.word; piece.d.kind == .Word {
			if box != .None_Such || word != .Border_Box && word != .Padding_Box && word != .Content_Box {
				return
			}
			box = word
			continue
		}
		if has_length || piece.d.kind == .Percent || !length_fits(.Text_Indent, &piece.d) {
			return
		}
		d, has_length = piece.d, true
	}
	d.color = u32(box)
	return d, box != .None_Such || has_length
}

RATIO_MOST :: 1e5 // our choice

// auto || <ratio>, in which auto is a word beside the number. https://www.w3.org/TR/css-sizing-4/#aspect-ratio
@(private)
ratio_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	d := Decl{kind = .Number}
	numbers := 0
	for piece, i in pieces {
		#partial switch piece.d.kind {
		case .Word:
			if piece.d.word != .Auto || d.word == .Auto || numbers > 0 && i != len(pieces) - 1 {
				return false
			}
			d.word = .Auto
		case .Number:
			n := piece.d.number
			if n < 0 || piece.slash != (numbers == 1) || numbers == 2 || numbers == 1 && pieces[i - 1].d.kind != .Number {
				return false
			}
			// One with a 0 is as auto. https://www.w3.org/TR/css-values-4/#ratios
			d.number = n if numbers == 0 else d.number / n if n > 0 else 0
			numbers += 1
		case: return false
		}
	}
	d.number = 0 if d.number == 0 else clamp(d.number, 1 / f32(RATIO_MOST), RATIO_MOST)
	put(c, of_other(.Aspect_Ratio), d)
	return numbers > 0 || d.word == .Auto
}

@(private)
FAMILY_AROUND :: f32(-1) // in a Decl: that of what is around the element

// Whether that is a list of names, each of them a string or words. A word alone cannot be one that all properties have.
// https://www.w3.org/TR/css-fonts-4/#font-family-prop https://www.w3.org/TR/css-values-4/#custom-idents
@(private)
families_fit :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		first := next_solid(&r)
		if first.kind == .Function && html.same(text_of(c, first.text), "generic") {
			if script := next_solid(&r); script.kind != .Ident || !is_generic_script(text_of(c, script.text)) || next_solid(&r).kind != .Close {
				return false
			}
		} else if first.kind != .String && first.kind != .Ident {
			return false
		}
		words := 1
		t := next_solid(&r)
		for first.kind == .Ident && t.kind == .Ident {
			words += 1
			t = next_solid(&r)
		}
		if first.kind == .Ident && words == 1 {
			name := text_of(c, first.text)
			#partial switch word_find(name) {
			case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return false
			}
			if html.same(name, "default") {
				return false
			}
		}
		if t.kind != .Comma {
			return t.kind == .End
		}
	}
}

// What can stand in generic(). https://drafts.csswg.org/css-fonts-4/#generic-font-families
@(private = "file")
is_generic_script :: proc "contextless" (name: string) -> bool {
	return html.same(name, "fangsong") || html.same(name, "kai") || html.same(name, "khmer-mul") || html.same(name, "nastaliq")
}

// The first of the names that says which of the three fonts comes near, and Own_Font.rule if the page has some for that name or for one
// before it that comes near none. If there is only such a rule, it is not `ok`. `behind` is for the letters that the rule is not for: what
// the names behind it say, or the same one.
// https://www.w3.org/TR/css-fonts-4/#font-family-prop
@(private)
family_find :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (family, behind: Family, rule: u8, ok: bool) {
	nameless: u8 // the first rule for a name that comes near none
	for i := 0; i < len(pieces); i += 1 {
		is_alone := (i == 0 || pieces[i].comma) && (i + 1 == len(pieces) || pieces[i + 1].comma)
		if is_alone && pieces[i].d.kind != .Text {
			if family, ok = family_generic(text_of(c, pieces[i].name)); ok {
				return family, family, nameless, true
			}
		}
		if i == 0 || pieces[i].comma {
			end := i + 1
			for end < len(pieces) && !pieces[end].comma {
				end += 1
			}
			is_known := false
			if !is_alone || pieces[i].d.kind == .Text || !is_font_keyword(text_of(c, pieces[i].name)) {
				rule, is_known = font_face_find(c, pieces[i:end])
			}
			if rule != 0 && c.font_faces[rule - 1].has_family {
				family = c.font_faces[rule - 1].family
				behind = family
				if other, _, _, known := family_find(c, pieces[end:]); known {
					behind = other
				}
				return family, behind, nameless if nameless != 0 else rule, true
			}
			nameless = rule if nameless == 0 else nameless
			if is_known {
				i = end - 1
				continue
			}
		}
		name := text_of(c, pieces[i].name if pieces[i].d.kind != .Text else pieces[i].d.span)
		if family, ok = family_named(name); ok && !is_single_font(name) {
			return family, family, nameless, true
		}
	}
	return {}, {}, nameless, false
}

// Names that stand for some font in any case, unless they are in quotes. The others of them say what comes near by themselves.
// https://www.w3.org/TR/css-fonts-4/#generic-font-families
@(private)
family_generic :: proc "contextless" (name: string) -> (family: Family, ok: bool) {
	switch {
	case html.same(name, "cursive"), html.same(name, "math"), html.same(name, "fangsong"): return .Serif, true
	case html.same(name, "fantasy"), html.same(name, "ui-rounded"), html.same(name, "emoji"): return .Sans, true
	}
	return
}

// Whether that is how PostScript names one font of a family, which is no name for a family.
// https://www.w3.org/TR/css-fonts-4/#font-family-name-syntax https://www.w3.org/TR/css-fonts-4/#local-font-fallback
@(private = "file")
is_single_font :: proc "contextless" (name: string) -> bool {
	for end in ([?]string{"-regular", "-bold", "-italic", "-oblique", "-bolditalic", "-boldoblique"}) {
		if len(name) > len(end) && html.same(name[len(name) - len(end):], end) {
			return true
		}
	}
	return false
}

// What comes near a font of that name
family_named :: proc "contextless" (name: string) -> (family: Family, ok: bool) {
	switch {
	case name != "" && name[0] == '.': return // how systems call those that are not for pages
	case has_fold(name, "material icons"), has_fold(name, "material symbols"): return .Icons, true
	case has_fold(name, "mono"), has_fold(name, "courier"), has_fold(name, "consol"), has_fold(name, "menlo"), has_fold(name, "code"),
	     has_fold(name, "terminal"), has_fold(name, "fixed"): return .Mono, true
	case has_fold(name, "sans"), has_fold(name, "arial"), has_fold(name, "helvetica"), has_fold(name, "verdana"), has_fold(name, "tahoma"),
	     has_fold(name, "system-ui"), has_fold(name, "segoe"), has_fold(name, "roboto"), has_fold(name, "trebuchet"),
	     has_fold(name, "calibri"), has_fold(name, "geneva"), has_fold(name, "lucida"), has_fold(name, "inter"),
	     has_fold(name, "ubuntu"): return .Sans, true
	case has_fold(name, "serif"), has_fold(name, "georgia"), has_fold(name, "times"), has_fold(name, "palatino"), has_fold(name, "garamond"),
	     has_fold(name, "cambria"), has_fold(name, "charter"), has_fold(name, "libertine"), has_fold(name, "antiqua"),
	     has_fold(name, "bookman"), has_fold(name, "baskerville"): return .Serif, true
	}
	return
}

@(private)
has_fold :: proc "contextless" (text, part: string) -> bool {
	for i := 0; i + len(part) <= len(text); i += 1 {
		if html.same(text[i:][:len(part)], part) {
			return true
		}
	}
	return false
}

// -- Shorthands --

@(private)
in_four :: proc "contextless" (first: Lengths, p: Property) -> bool {
	return p >= of_length(first) && p < of_length(first) + 4
}

// Whether a shorthand sets a property. https://www.w3.org/TR/css-cascade-4/#shorthand
@(private)
covers :: proc "contextless" (short: Short, p: Property) -> bool {
	switch short {
	case .None: return false
	case .All:  return p != of_word(.Direction) && p != of_word(.Unicode_Bidi) // https://www.w3.org/TR/css-cascade-4/#all-shorthand
	case .Margin:         return in_four(.Margin_Top, p)
	case .Margin_Block:   return p == of_length(.Margin_Top) || p == of_length(.Margin_Bottom)
	case .Margin_Inline:  return p == of_length(.Margin_Left) || p == of_length(.Margin_Right)
	case .Padding:        return in_four(.Padding_Top, p)
	case .Padding_Block:  return p == of_length(.Padding_Top) || p == of_length(.Padding_Bottom)
	case .Padding_Inline: return p == of_length(.Padding_Left) || p == of_length(.Padding_Right)
	case .Inset:          return in_four(.Top, p)
	case .Inset_Block:    return p == of_length(.Top) || p == of_length(.Bottom)
	case .Inset_Inline:   return p == of_length(.Left) || p == of_length(.Right)
	case .Border_Block:   return covers(.Border_Top, p) || covers(.Border_Bottom, p)
	case .Border_Inline:  return covers(.Border_Left, p) || covers(.Border_Right, p)
	case .Border_Block_Width:  return p == of_length(.Border_Top_Width) || p == of_length(.Border_Bottom_Width)
	case .Border_Inline_Width: return p == of_length(.Border_Left_Width) || p == of_length(.Border_Right_Width)
	case .Border_Block_Style:  return p == of_word(.Border_Top_Style) || p == of_word(.Border_Bottom_Style)
	case .Border_Inline_Style: return p == of_word(.Border_Left_Style) || p == of_word(.Border_Right_Style)
	case .Border_Block_Color:  return p == of_color(.Border_Top_Color) || p == of_color(.Border_Bottom_Color)
	case .Border_Inline_Color: return p == of_color(.Border_Left_Color) || p == of_color(.Border_Right_Color)
	case .Border:         return covers(.Border_Width, p) || covers(.Border_Style, p) || covers(.Border_Color, p) || is_border_image(p)
	case .Border_Image:   return is_border_image(p)
	case .Mask_Border:    return is_mask_border(p)
	case .Border_Top, .Border_Right, .Border_Bottom, .Border_Left:
		side := Property(short) - Property(Short.Border_Top)
		return p == of_length(.Border_Top_Width) + side || p == of_word(.Border_Top_Style) + side || p == of_color(.Border_Top_Color) + side
	case .Border_Width:   return in_four(.Border_Top_Width, p)
	case .Border_Style:   return p >= of_word(.Border_Top_Style) && p <= of_word(.Border_Left_Style)
	case .Border_Color:   return p >= of_color(.Border_Top_Color) && p <= of_color(.Border_Left_Color)
	case .Border_Radius:  return in_four(.Radius_Top_Left, p)
	case .Corner_Shape:   return is_corner(p)
	case .Border_Spacing: return p == of_length(.Spacing_X) || p == of_length(.Spacing_Y)
	case .Background:
		return p == of_color(.Background_Color) || p == of_other(.Background_Image) || p == of_other(.Background_Size) || p == of_other(.Background_Origin) || p == of_other(.Background_Clip) || p == of_word(.Background_Repeat) || p == of_word(.Background_Attachment) || covers(.Background_Position, p)
	case .Mask: return p == of_other(.Mask) || p == of_other(.Mask_Size) || p == of_other(.Mask_Position) || p == of_other(.Mask_Repeat) || is_mask_border(p)
	case .Background_Position: return p == of_length(.Background_X) || p == of_length(.Background_Y)
	case .Font:
		return p == of_other(.Font_Size) || p == of_other(.Font_Weight) || p == of_other(.Font_Width) || p == of_other(.Font_Family) || p == of_other(.Line_Height) || p == of_word(.Font_Style) || p == of_word(.Font_Kerning) || p == of_other(.Font_Size_Adjust) || p == of_other(.Font_Variation) || covers(.Font_Variant, p)
	case .Font_Variant:   return p == of_word(.Font_Caps) || p == of_word(.Font_Position) || p == of_other(.Font_Ligatures)
	case .Font_Synthesis: return p >= of_word(.Synthesis_Weight) && p <= of_word(.Synthesis_Position)
	case .List_Style:     return p == of_word(.List_Style_Type) || p == of_word(.List_Style_Position)
	case .Flex:           return p == of_other(.Flex_Grow) || p == of_other(.Flex_Shrink) || p == of_length(.Flex_Basis)
	case .White_Space:    return p == of_word(.White_Space) || p == of_word(.Text_Wrap_Mode)
	case .Text_Wrap:      return p == of_word(.Text_Wrap_Mode) || p == of_word(.Text_Wrap_Style)
	case .Text_Box:       return p == of_word(.Text_Box_Trim) || p == of_word(.Text_Box_Edge)
	case .Flex_Flow:      return p == of_word(.Flex_Direction) || p == of_word(.Flex_Wrap)
	case .Gap:            return p == of_length(.Row_Gap) || p == of_length(.Column_Gap)
	case .Overflow:       return p == of_word(.Overflow_X) || p == of_word(.Overflow_Y)
	case .Text_Decoration: return p >= of_other(.Decoration) && p <= of_other(.Decoration_Thickness)
	case .Text_Emphasis:  return p == of_other(.Emphasis_Style) || p == of_other(.Emphasis_Color)
	case .Decoration_Inset: return p == of_other(.Line_Inset_Start) || p == of_other(.Line_Inset_End)
	case .Vertical_Align, .Baseline_Shift: return p == of_word(.Vertical_Align) || p == of_length(.Vertical_Shift)
	case .Place_Items:    return p == of_word(.Align_Items) || p == of_word(.Justify_Items)
	case .Place_Self:     return p == of_word(.Align_Self) || p == of_word(.Justify_Self)
	case .Grid_Column:    return p == of_other(.Column_Start) || p == of_other(.Column_End)
	case .Grid_Row:       return p == of_other(.Row_Start) || p == of_other(.Row_End)
	case .Grid_Area:      return p >= of_other(.Column_Start) && p <= of_other(.Row_End)
	case .Grid_Template:  return p == of_other(.Grid_Columns) || p == of_other(.Grid_Rows) || p == of_other(.Grid_Areas)
	case .Grid:           return p >= of_other(.Grid_Columns) && p <= of_other(.Grid_Areas) || p == of_word(.Grid_Flow)
	case .Outline:        return p == of_other(.Outline_Style) || p == of_other(.Outline_Width) || p == of_other(.Outline_Color)
	case .Container:      return p == of_other(.Container_Type) || p == of_other(.Container_Name)
	case .Place_Content:  return p == of_word(.Align_Content) || p == of_word(.Justify_Content)
	case .Animation:      return animation_is(p)
	case .Transition:     return transition_is(p)
	case .Line_Clamp, .Webkit_Line_Clamp: return p >= of_other(.Max_Lines) && p <= of_other(.Continue)
	case .Columns:        return p == of_other(.Columns_Width) || p == of_other(.Columns_Count) || p == of_other(.Columns_Height) || p == of_word(.Column_Wrap)
	case .Column_Rule, .Row_Rule, .Both_Rules, .Both_Styles, .Both_Widths, .Both_Colors, .Both_Breaks, .Both_Seen,
	     .Column_Insets, .Column_Insets_Start, .Column_Insets_End, .Column_Insets_Cap, .Column_Insets_Junction,
	     .Row_Insets, .Row_Insets_Start, .Row_Insets_End, .Row_Insets_Cap, .Row_Insets_Junction,
	     .Both_Insets, .Both_Insets_Start, .Both_Insets_End, .Both_Insets_Cap, .Both_Insets_Junction,
	     .Both_Cap_Start, .Both_Cap_End, .Both_Junction_Start, .Both_Junction_End: return gaps_cover(short, p)
	case .Intrinsic_Size: return is_intrinsic(p)
	case .Page_Break_Before: return p == of_word(.Break_Before)
	case .Page_Break_After:  return p == of_word(.Break_After)
	case .Page_Break_Inside: return p == of_word(.Break_Inside)
	}
	return false
}

// The older names of break-before and its like: https://www.w3.org/TR/css-break-3/#page-break-properties
@(private)
is_page_break :: proc "contextless" (short: Short) -> bool {
	return short >= .Page_Break_Before && short <= .Page_Break_Inside
}

@(private)
page_break_of :: proc "contextless" (short: Short) -> Words {
	return .Break_Before if short == .Page_Break_Before else .Break_After if short == .Page_Break_After else .Break_Inside
}

// What such a one says for a value of the newer property, or "" if it has no word for that.
// https://www.w3.org/TR/css-cascade-4/#legacy-shorthand
@(private)
page_break_text :: proc "contextless" (short: Short, word: Word) -> string {
	#partial switch word {
	case .Auto, .Avoid: return word_names[word]
	case .Left, .Right: return word_names[word] if short != .Page_Break_Inside else ""
	case .Page:         return word_names[.Always] if short != .Page_Break_Inside else ""
	}
	return ""
}

// One to four values for the sides, or one or two for a pair
@(private)
sides_put :: proc "contextless" (c: ^Sheets, first: Property, pieces: []Piece, step := 1, count := 4) -> bool {
	n := len(pieces)
	if n > count {
		return false
	}
	for i in 0 ..< count {
		at := i
		for at >= n {
			at = at - 2 if at >= 2 else 0
		}
		longhand_read(c, first + Property(i * step), pieces[at:][:1]) or_return
	}
	return true
}

// How far all corners reach across, and then how far they reach down. https://www.w3.org/TR/css-backgrounds-3/#border-radius
@(private = "file")
radii_put :: proc "contextless" (c: ^Sheets, across, down: []Piece) -> bool {
	if len(across) < 1 || len(across) > 4 || len(down) > 4 {
		return false
	}
	for i in 0 ..< 4 {
		pair: [2]Piece
		for side, k in ([2][]Piece{across, down}) {
			at := i
			for at >= len(side) {
				at = at - 2 if at >= 2 else 0
			}
			pair[k] = side[at]
			if pair[k].comma || pair[k].slash && (k == 0 || at > 0) {
				return false
			}
			pair[k].slash = false
		}
		longhand_read(c, of_length(.Radius_Top_Left) + Property(i), pair[:]) or_return
	}
	return true
}

// One value for both ends, or one for each. https://www.w3.org/TR/css-logical-1/#inset-properties
@(private)
ends_put :: proc "contextless" (c: ^Sheets, start, end: Property, pieces: []Piece) -> bool {
	n := len(pieces)
	return n <= 2 && longhand_read(c, start, pieces[:1]) && longhand_read(c, end, pieces[n - 1:])
}

@(private)
shorthand_read :: proc "contextless" (c: ^Sheets, short: Short, pieces: []Piece) -> bool {
	n := len(pieces)
	switch short {
	case .None, .All, .Background, .Mask, .Container, .Grid, .Grid_Template, .Grid_Column, .Grid_Row, .Grid_Area, .Animation, .Transition, .Corner_Shape, .Border_Image, .Mask_Border: return false
	// https://www.w3.org/TR/css-align-3/#place-items-property https://www.w3.org/TR/css-align-3/#place-self-property
	case .Place_Items: return n <= 2 && longhand_read(c, of_word(.Align_Items), pieces[:1]) && longhand_read(c, of_word(.Justify_Items), pieces[n - 1:])
	case .Place_Self:  return n <= 2 && longhand_read(c, of_word(.Align_Self), pieces[:1]) && longhand_read(c, of_word(.Justify_Self), pieces[n - 1:])
	case .Margin:         return sides_put(c, of_length(.Margin_Top), pieces)
	case .Margin_Block:   return sides_put(c, of_length(.Margin_Top), pieces, 2, 2)
	case .Padding:        return sides_put(c, of_length(.Padding_Top), pieces)
	case .Padding_Block:  return sides_put(c, of_length(.Padding_Top), pieces, 2, 2)
	case .Margin_Inline:  return ends_put(c, of_length(.Margin_Left), of_length(.Margin_Right), pieces)
	case .Padding_Inline: return ends_put(c, of_length(.Padding_Left), of_length(.Padding_Right), pieces)
	case .Inset:          return sides_put(c, of_length(.Top), pieces)
	case .Inset_Block:    return ends_put(c, of_length(.Top), of_length(.Bottom), pieces)
	case .Inset_Inline:   return ends_put(c, of_length(.Left), of_length(.Right), pieces)
	case .Border_Block_Width:  return ends_put(c, of_length(.Border_Top_Width), of_length(.Border_Bottom_Width), pieces)
	case .Border_Inline_Width: return ends_put(c, of_length(.Border_Left_Width), of_length(.Border_Right_Width), pieces)
	case .Border_Block_Style:  return ends_put(c, of_word(.Border_Top_Style), of_word(.Border_Bottom_Style), pieces)
	case .Border_Inline_Style: return ends_put(c, of_word(.Border_Left_Style), of_word(.Border_Right_Style), pieces)
	case .Border_Block_Color:  return ends_put(c, of_color(.Border_Top_Color), of_color(.Border_Bottom_Color), pieces)
	case .Border_Inline_Color: return ends_put(c, of_color(.Border_Left_Color), of_color(.Border_Right_Color), pieces)
	case .Border_Width:   return sides_put(c, of_length(.Border_Top_Width), pieces)
	case .Border_Style:   return sides_put(c, of_word(.Border_Top_Style), pieces)
	case .Border_Color:   return sides_put(c, of_color(.Border_Top_Color), pieces)
	case .Border_Radius:
		for piece, i in pieces {
			if piece.slash {
				return radii_put(c, pieces[:i], pieces[i:])
			}
		}
		return sides_put(c, of_length(.Radius_Top_Left), pieces)
	case .Border_Spacing:
		return n <= 2 && longhand_read(c, of_length(.Spacing_X), pieces[:1]) && longhand_read(c, of_length(.Spacing_Y), pieces[n - 1:])
	case .Gap:            return n <= 2 && longhand_read(c, of_length(.Row_Gap), pieces[:1]) && longhand_read(c, of_length(.Column_Gap), pieces[n - 1:])
	case .Overflow:       return n <= 2 && longhand_read(c, of_word(.Overflow_X), pieces[:1]) && longhand_read(c, of_word(.Overflow_Y), pieces[n - 1:])
	case .Place_Content:  return n <= 2 && longhand_read(c, of_word(.Align_Content), pieces[:1]) && longhand_read(c, of_word(.Justify_Content), pieces[n - 1:])
	case .Text_Decoration: return text_decoration_read(c, pieces)
	case .Text_Emphasis:  return emphasis_read(c, pieces)
	case .Decoration_Inset: // https://www.w3.org/TR/css-text-decor-4/#text-decoration-inset-property
		if n == 2 && (pieces[0].d.kind == .Word || pieces[1].d.kind == .Word) { // `auto` is for both
			return false
		}
		return ends_put(c, of_other(.Line_Inset_Start), of_other(.Line_Inset_End), pieces)
	case .Vertical_Align, .Baseline_Shift:
		d := pieces[0].d
		if d.kind == .Word {
			put(c, of_length(.Vertical_Shift), {kind = .Length})
			return n == 1 && longhand_read(c, of_word(.Vertical_Align), pieces)
		}
		put(c, of_word(.Vertical_Align), {kind = .Word, word = .Baseline})
		return n == 1 && longhand_read(c, of_length(.Vertical_Shift), pieces)
	case .Border, .Border_Top, .Border_Right, .Border_Bottom, .Border_Left, .Border_Block, .Border_Inline:
		return border_read(c, short, pieces)
	case .Background_Position: return position_put(c, pieces, nil)
	case .Outline:
		width, style, color := Decl{kind = .Length, number = 3}, Decl{kind = .Word, word = .None}, Decl{kind = .Current}
		for &piece in pieces {
			d := piece.d
			switch {
			case outline_fits(c, .Outline_Style, &piece, &d): style = d
			case outline_fits(c, .Outline_Width, &piece, &d): width = d
			case outline_fits(c, .Outline_Color, &piece, &d): color = d
			case: return false
			}
		}
		put(c, of_other(.Outline_Style), style)
		put(c, of_other(.Outline_Width), width)
		put(c, of_other(.Outline_Color), color)
	case .Columns: return columns_read(c, pieces)
	case .Intrinsic_Size:
		width, rest := intrinsic_take(pieces) or_return
		height := width
		if len(rest) > 0 {
			height, rest = intrinsic_take(rest) or_return
		}
		put(c, of_other(.Intrinsic_Width), width)
		put(c, of_other(.Intrinsic_Height), height)
		return len(rest) == 0
	case .Line_Clamp, .Webkit_Line_Clamp: return line_clamp_read(c, pieces, short == .Webkit_Line_Clamp)
	case .Column_Rule, .Row_Rule, .Both_Rules, .Both_Styles, .Both_Widths, .Both_Colors, .Both_Breaks, .Both_Seen,
	     .Column_Insets, .Column_Insets_Start, .Column_Insets_End, .Column_Insets_Cap, .Column_Insets_Junction,
	     .Row_Insets, .Row_Insets_Start, .Row_Insets_End, .Row_Insets_Cap, .Row_Insets_Junction,
	     .Both_Insets, .Both_Insets_Start, .Both_Insets_End, .Both_Insets_Cap, .Both_Insets_Junction,
	     .Both_Cap_Start, .Both_Cap_End, .Both_Junction_Start, .Both_Junction_End: return gaps_read(c, short, pieces)
	case .Page_Break_Before, .Page_Break_After, .Page_Break_Inside:
		d := pieces[0].d
		#partial switch d.word {
		case .Auto, .Avoid:
		case .Left, .Right, .Always:
			if short == .Page_Break_Inside {
				return false
			}
			d.word = .Page if d.word == .Always else d.word
		case: return false
		}
		put(c, of_word(page_break_of(short)), d)
		return n == 1 && d.kind == .Word
	case .Font: return font_read(c, pieces)
	case .Font_Variant: return variant_read(c, pieces)
	case .Font_Synthesis: return synthesis_read(c, pieces)
	case .White_Space: return white_space_read(c, pieces)
	case .Text_Wrap: return text_wrap_read(c, pieces)
	case .Text_Box: return text_box_read(c, pieces)
	case .List_Style: // https://www.w3.org/TR/css-lists-3/#list-style-property
		type, position := Word.Disc, Word.Outside
		for piece in pieces {
			switch {
			case piece.d.kind == .Text:
			case word_fits(.List_Style_Type, piece.d.word): type = piece.d.word
			case word_fits(.List_Style_Position, piece.d.word): position = piece.d.word
			case: return false
			}
		}
		put(c, of_word(.List_Style_Type), {kind = .Word, word = type})
		put(c, of_word(.List_Style_Position), {kind = .Word, word = position})
	case .Flex_Flow:
		direction, wrap := Word.Row, Word.Nowrap
		rest := pieces // the words for flex-wrap stand together
		if word_fits(.Flex_Direction, pieces[0].d.word) {
			direction, rest = pieces[0].d.word, pieces[1:]
		} else if word_fits(.Flex_Direction, pieces[n - 1].d.word) {
			direction, rest = pieces[n - 1].d.word, pieces[:n - 1]
		}
		if len(rest) > 0 {
			wrap = flex_wrap_read(rest) or_return
		}
		put(c, of_word(.Flex_Direction), {kind = .Word, word = direction})
		put(c, of_word(.Flex_Wrap), {kind = .Word, word = wrap})
	case .Flex: // https://www.w3.org/TR/css-flexbox-1/#flex-property
		grow, shrink := f32(1), f32(1)
		basis := Decl{kind = .Percent}
		if n == 1 && pieces[0].d.kind == .Word {
			#partial switch pieces[0].d.word {
			case .None: grow, shrink = 0, 0
			case .Auto:
			case: return false
			}
			basis = {kind = .Word, word = .Auto}
		} else {
			numbers := 0
			for piece in pieces {
				if piece.d.kind == .Number && numbers < 2 {
					if numbers == 0 {
						grow = piece.d.number
					} else {
						shrink = piece.d.number
					}
					numbers += 1
				} else {
					basis = piece.d
					length_fits(.Flex_Basis, &basis) or_return
				}
			}
		}
		put(c, of_other(.Flex_Grow), {kind = .Number, number = max(grow, 0)})
		put(c, of_other(.Flex_Shrink), {kind = .Number, number = max(shrink, 0)})
		put(c, of_length(.Flex_Basis), basis)
	}
	return true
}

// https://www.w3.org/TR/css-backgrounds-3/#border-shorthands
@(private)
border_read :: proc "contextless" (c: ^Sheets, short: Short, pieces: []Piece) -> bool {
	width := Decl{kind = .Length, number = 3, word = .Medium}
	style := Decl{kind = .Word, word = .None}
	color := Decl{kind = .Current}
	for piece in pieces {
		d := piece.d
		switch {
		case d.kind == .Color || d.kind == .Current: color = d
		case d.kind == .Word && word_fits(.Border_Top_Style, d.word): style = d
		case length_fits(.Border_Top_Width, &d): width = d
		case: return false
		}
	}
	for i in 0 ..< Property(4) {
		if !covers(short, of_length(.Border_Top_Width) + i) {
			continue
		}
		put(c, of_length(.Border_Top_Width) + i, width)
		put(c, of_word(.Border_Top_Style) + i, style)
		put(c, of_color(.Border_Top_Color) + i, color)
	}
	if short == .Border { // it has no picture then
		border_image_set(c, .Border_Image, {})
	}
	return true
}

// https://www.w3.org/TR/css-values-4/#position, of up to four values
@(private)
position_put :: proc "contextless" (c: ^Sheets, pieces: []Piece, s: ^Sizes) -> bool {
	both := position_take(c, pieces, s, true) or_return
	both[0].more, both[1].more = {}, {}
	for &piece, i in pieces {
		if piece.comma { // the others are read again once they are drawn
			piece.comma = false
			position_take(c, pieces[i:], s, true) or_return
			both[0].more = pieces_text(pieces)
			both[1].more = both[0].more
		}
	}
	put(c, of_length(.Background_X), both[0])
	put(c, of_length(.Background_Y), both[1])
	return true
}

// One or two are from the left and the top, but two words can stand in any order. With more, a length belongs to the side in
// front of it, and only a background can have three: `can_miss`. https://www.w3.org/TR/css-backgrounds-3/#typedef-bg-position
// How far something is from the right or the bottom needs sizes, so declarations_read has such a value read with its element.
@(private)
position_take :: proc "contextless" (c: ^Sheets, pieces: []Piece, s: ^Sizes, can_miss := false) -> (both: [2]Decl, ok: bool) {
	both = {{kind = .Percent, number = 50}, {kind = .Percent, number = 50}}
	count := 0
	for count < len(pieces) && !pieces[count].comma {
		count += 1
	}
	side_of :: proc "contextless" (d: ^Decl) -> (axis: int, is_far, ok: bool) { // the axis is -1 for the center
		if d.kind == .Word {
			#partial switch d.word {
			case .Left:   return 0, false, true
			case .Right:  return 0, true, true
			case .Top:    return 1, false, true
			case .Bottom: return 1, true, true
			case .Center: return -1, false, true
			}
		}
		return
	}
	if count == 0 || count > 4 || count == 3 && !can_miss {
		return
	}
	if count <= 2 {
		first, _, _ := side_of(&pieces[0].d)
		turned := first == 1
		if count == 2 {
			second, _, second_is := side_of(&pieces[1].d)
			turned = pieces[0].d.kind == .Word && pieces[1].d.kind == .Word && (turned || second_is && second == 0)
		}
		for piece, i in pieces[:count] {
			d := piece.d
			axis := 1 - i if turned else i
			if d.kind == .Word {
				own, is_far := side_of(&d) or_return
				if own >= 0 {
					if own != axis {
						return
					}
					both[axis].number = 100 if is_far else 0
				}
				continue
			}
			length_fits(.Background_X, &d) or_return
			both[axis] = d
		}
		return both, true
	}
	taken: [2]bool
	centers, lengths := 0, 0
	for i := 0; i < count; i += 1 {
		axis, is_far := side_of(&pieces[i].d) or_return
		if axis < 0 {
			centers += 1
			continue
		}
		if taken[axis] {
			return
		}
		taken[axis] = true
		both[axis].number = 100 if is_far else 0
		if i + 1 == count || pieces[i + 1].d.kind == .Word {
			continue
		}
		i += 1
		lengths += 1
		d := pieces[i].d
		length_fits(.Background_X, &d) or_return
		if !is_far {
			both[axis] = d
			continue
		}
		from_end := Decl{kind = .Percent, number = 100, computed = true}
		if d.kind == .Percent {
			from_end.number -= d.number
			from_end.color = transmute(u32)-transmute(f32)d.color // see length_make
		} else {
			sizes := s^ if s != nil else {font = 16, root = 16, line = 18}
			from_end.color = transmute(u32)-in_pixels(c, d.number, d.unit, &sizes)
		}
		both[axis] = from_end
	}
	return both, lengths == count - 2 && int(taken[0]) + int(taken[1]) + centers == 2
}
// https://www.w3.org/TR/css-backgrounds-3/#background: the color, and the place of the first picture
@(private)
has_picture :: proc "contextless" (pieces: []Piece) -> bool {
	for piece in pieces {
		if piece.d.kind == .Text || piece.d.kind == .Nothing && piece.d.span.count > 0 {
			return true
		}
	}
	return false
}

@(private)
background_read :: proc "contextless" (c: ^Sheets, pieces: []Piece, all: Span, s: ^Sizes) -> bool {
	color := Decl{kind = .Color}
	image := Decl{kind = .Text, span = all if has_picture(pieces) else {}}
	repeat, attached := Word.Repeat, Word.Scroll
	places: [4]Piece
	place_count, layer := 0, 0
	sized := false
	for piece in pieces {
		if piece.comma {
			layer += 1
		}
		sized |= piece.slash
		d := piece.d
		switch {
		case d.kind == .Color || d.kind == .Current: color = d
		case d.kind == .Text, d.kind == .Nothing: // a picture or a gradient
		case d.kind == .Word && word_fits(.Background_Repeat, d.word):
			repeat = d.word if layer == 0 else repeat
		case d.kind == .Word && word_fits(.Background_Attachment, d.word):
			attached = d.word if layer == 0 else attached
		case d.kind == .Word && (d.word == .Left || d.word == .Right || d.word == .Top || d.word == .Bottom || d.word == .Center),
		     d.kind == .Length, d.kind == .Percent, d.kind == .Number && d.number == 0:
			if layer == 0 && !sized && place_count < len(places) {
				places[place_count] = piece
				places[place_count].comma = false
				place_count += 1
			}
		case d.kind == .Word && d.word != .None_Such:
		case: return false
		}
	}
	put(c, of_color(.Background_Color), color)
	put(c, of_other(.Background_Image), image)
	put(c, of_word(.Background_Repeat), {kind = .Word, word = repeat})
	put(c, of_word(.Background_Attachment), {kind = .Word, word = attached})
	if place_count > 0 {
		return position_put(c, places[:place_count], s)
	}
	put(c, of_length(.Background_X), {kind = .Percent})
	put(c, of_length(.Background_Y), {kind = .Percent})
	return true
}

@(private, rodata)
ligature_names := [Ligature]string {
	.Common        = "common-ligatures",        .No_Common        = "no-common-ligatures",
	.Discretionary = "discretionary-ligatures", .No_Discretionary = "no-discretionary-ligatures",
	.Historical    = "historical-ligatures",    .No_Historical    = "no-historical-ligatures",
	.Contextual    = "contextual",              .No_Contextual    = "no-contextual",
}

@(private)
LIGATURES_BYTES :: 96 // the longest are the four that begin with no-

@(private)
ligatures_text :: proc "contextless" (ligatures: Ligatures, into: ^[LIGATURES_BYTES]u8) -> string {
	switch ligatures {
	case {}:             return "normal"
	case LIGATURES_NONE: return "none"
	}
	count := 0
	for name, one in ligature_names {
		if one in ligatures {
			count += copy(into[count:], " " if count > 0 else "")
			count += copy(into[count:], name)
		}
	}
	return string(into[:count])
}

// Adds one. False if that is no such name, or if its pair already has one.
@(private = "file")
ligature_take :: proc "contextless" (c: ^Sheets, ligatures: ^Ligatures, piece: ^Piece) -> bool {
	if piece.comma || piece.slash {
		return false
	}
	for name, one in ligature_names {
		if html.same(text_of(c, piece.name), name) {
			had := one in ligatures^ || Ligature(int(one) ~ 1) in ligatures^
			ligatures^ += {one}
			return !had
		}
	}
	return false
}

// https://www.w3.org/TR/css-fonts-4/#font-variant-ligatures-prop
@(private = "file")
ligatures_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (ligatures: Ligatures, ok: bool) {
	if len(pieces) == 1 && pieces[0].d.kind == .Word {
		#partial switch pieces[0].d.word {
		case .Normal: return {}, true
		case .None:   return LIGATURES_NONE, true
		}
	}
	for &piece in pieces {
		ligature_take(c, &ligatures, &piece) or_return
	}
	return ligatures, len(pieces) > 0
}

// The parts of it that are not here make it invalid. https://www.w3.org/TR/css-fonts-4/#font-variant-prop
@(private = "file")
variant_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	caps, position := Word.Normal, Word.Normal
	ligatures, alone := ligatures_read(c, pieces)
	if !alone {
		ligatures = {}
		for &piece in pieces {
			d := piece.d
			is_word := d.kind == .Word && d.word != .Normal && !piece.comma && !piece.slash
			if is_word && caps == .Normal && word_fits(.Font_Caps, d.word) {
				caps = d.word
			} else if is_word && position == .Normal && word_fits(.Font_Position, d.word) {
				position = d.word
			} else {
				ligature_take(c, &ligatures, &piece) or_return
			}
		}
	}
	put(c, of_word(.Font_Caps), {kind = .Word, word = caps})
	put(c, of_word(.Font_Position), {kind = .Word, word = position})
	put(c, of_other(.Font_Ligatures), {kind = .Number, number = f32(transmute(u8)ligatures)})
	return true
}

// Whether a value for `font` is the name of a font that the system has for its own texts.
// https://www.w3.org/TR/css-fonts-4/#system-family-name-value
@(private)
is_system_font :: proc "contextless" (name: string) -> bool {
	for one in ([?]string{"caption", "icon", "menu", "message-box", "small-caption", "status-bar"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
}

// none | [ weight || style || small-caps || position ]: https://www.w3.org/TR/css-fonts-4/#font-synthesis
@(private)
synthesis_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	names := [4]string{"weight", "style", "small-caps", "position"} // in the order of the properties
	makes: [4]bool
	if len(pieces) != 1 || pieces[0].d.kind != .Word || pieces[0].d.word != .None {
		each: for piece in pieces {
			if piece.comma || piece.slash {
				return false
			}
			for name, i in names {
				if !makes[i] && html.same(text_of(c, piece.name), name) {
					makes[i] = true
					continue each
				}
			}
			return false
		}
	}
	for made, i in makes {
		put(c, of_word(.Synthesis_Weight) + Property(i), {kind = .Word, word = .Auto if made else .None})
	}
	return true
}

// normal | italic | oblique <angle [-90deg,90deg]>?, and how many of the pieces that takes. The angle is in Decl.number, in degrees.
// https://www.w3.org/TR/css-fonts-4/#font-style-prop
@(private = "file")
font_style_take :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (style: Decl, used: int) {
	if len(pieces) == 0 || pieces[0].d.kind != .Word || !word_fits(.Font_Style, pieces[0].d.word) {
		return
	}
	style, used = {kind = .Word, word = pieces[0].d.word}, 1
	if style.word != .Oblique {
		return
	}
	style.number = LEAN_USUAL
	if len(pieces) > 1 && pieces[1].d.kind == .Nothing && !pieces[1].comma && !pieces[1].slash {
		text := pieces[1].text
		angle, ok := argument_read(c, int(text.at), int(text.at + text.count), nil)
		if degrees := angle.value * 180 / math.PI; ok && angle.is_angle && abs(degrees) <= 90.001 {
			style.number, used = clamp(degrees, -90, 90), 2
			c.passed_over = false // pieces_read knows no angles
		}
	}
	return
}

// normal | <percentage [0,inf]> | ultra-condensed | ... | ultra-expanded, in percent. Decl.word keeps the word that it was.
// https://www.w3.org/TR/css-fonts-4/#font-width-prop
@(private = "file")
width_read :: proc "contextless" (d: Decl) -> (width: Decl, ok: bool) {
	#partial switch d.kind {
	case .Percent:
		if d.color != 0 || d.number < 0 && !d.computed { // a length is in it
			return
		}
		return {kind = .Percent, number = max(d.number, 0)}, true
	case .Word:
		percent: f32
		#partial switch d.word {
		case .Ultra_Condensed: percent = 50
		case .Extra_Condensed: percent = 62.5
		case .Condensed:       percent = 75
		case .Semi_Condensed:  percent = 87.5
		case .Normal:          percent = 100
		case .Semi_Expanded:   percent = 112.5
		case .Expanded:        percent = 125
		case .Extra_Expanded:  percent = 150
		case .Ultra_Expanded:  percent = 200
		case: return
		}
		return {kind = .Percent, number = percent, word = d.word}, true
	}
	return
}

// https://www.w3.org/TR/css-fonts-4/#font-prop
@(private)
font_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	style, caps := Decl{kind = .Word, word = .Normal}, Word.Normal
	weight := Decl{kind = .Number, number = 400}
	width := Decl{kind = .Percent, number = 100, word = .Normal}
	put(c, of_other(.Font_Ligatures), {kind = .Number})
	put(c, of_word(.Font_Position), {kind = .Word, word = .Normal})
	put(c, of_other(.Font_Size_Adjust), {kind = .Word, word = .None})
	put(c, of_other(.Font_Variation), {kind = .Word, word = .Normal})
	if len(pieces) == 1 && is_system_font(text_of(c, pieces[0].name)) {
		put(c, of_other(.Font_Size), {kind = .Length, number = 13}) // our choice, as for form controls
		put(c, of_other(.Line_Height), {kind = .Number, number = LINE_NORMAL})
		put(c, of_other(.Font_Family), {kind = .Number, number = f32(Family.Sans)})
		put(c, of_word(.Font_Style), style)
		put(c, of_other(.Font_Weight), weight)
		put(c, of_other(.Font_Width), width)
		put(c, of_word(.Font_Caps), {kind = .Word, word = caps})
		put(c, of_word(.Font_Kerning), {kind = .Word, word = .Auto})
		return true
	}
	at, looks := 0, 0
	for ; at < len(pieces); at += 1 {
		d := pieces[at].d
		if d.kind == .Word && (d.word == .Italic || d.word == .Oblique) {
			used: int
			style, used = font_style_take(c, pieces[at:])
			at += used - 1
		} else if d.kind == .Word && (d.word == .Bold || d.word == .Bolder || d.word == .Lighter) || (d.kind == .Number && d.number >= 1) {
			first := c.decl_count
			other_read(c, .Font_Weight, pieces[at:][:1]) or_return
			weight = c.decls[max(c.decl_count - 1, 0)] if c.decl_count > first else weight
			c.decl_count = first
		} else if d.kind == .Word && d.word == .Small_Caps {
			caps = .Small_Caps
		} else if d.kind != .Word {
			break
		} else if d.word != .Normal { // only by its words: a percentage is the size
			wanted := width_read(d) or_break
			if width.word != .Normal {
				return false
			}
			width = wanted
		}
		looks += 1
	}
	if looks > 4 { // style, caps, weight and width, each of them once or `normal`
		return false
	}
	if at >= len(pieces) {
		return false
	}
	other_read(c, .Font_Size, pieces[at:][:1]) or_return
	at += 1
	if at < len(pieces) && pieces[at].slash {
		other_read(c, .Line_Height, pieces[at:][:1]) or_return
		at += 1
	} else {
		put(c, of_other(.Line_Height), {kind = .Number, number = LINE_NORMAL})
	}
	if at >= len(pieces) || pieces[at].comma || pieces[at].slash {
		return false
	}
	names := pieces_text(pieces[at:])
	if !families_fit(c, int(names.at), int(names.at + names.count)) {
		return false
	}
	other_read(c, .Font_Family, pieces[at:]) or_return
	put(c, of_other(.Font_Width), width)
	put(c, of_word(.Font_Style), style)
	put(c, of_other(.Font_Weight), weight)
	put(c, of_word(.Font_Caps), {kind = .Word, word = caps})
	put(c, of_word(.Font_Kerning), {kind = .Word, word = .Auto})
	return true
}
