#+vet !unused-procedures
package css

import "lib:web/html"

// Marks over or under each letter of a text. https://www.w3.org/TR/css-text-decor-4/#emphasis-marks

// How those of an element look. All of it is inherited.
Emphasis :: struct {
	text:      Span, // for the shape Text
	color:     u32,
	has_color: bool, // else it is that of the text
	shape:     Emphasis_Shape,
	is_open:   bool, // else it is filled
	sides:     bit_set[Emphasis_Side; u8],
}

Emphasis_Shape :: enum u8 {
	None,
	Plain, // the page only says whether it is filled: a circle, or a sesame in vertical text
	Dot,
	Circle,
	Double_Circle,
	Triangle,
	Sesame,
	Text, // what the page gives
}

Emphasis_Side :: enum u8 {
	Under, // else over the text, if its lines run across
	Left, // else at the right, if they run down
	Auto, // the page leaves it to the language, which the other two then follow
}

@(private = "file", rodata)
shape_names := [Emphasis_Shape]string {
	.None = "none", .Plain = "", .Dot = "dot", .Circle = "circle", .Double_Circle = "double-circle", .Triangle = "triangle", .Sesame = "sesame", .Text = "",
}

@(private = "file", rodata)
shape_marks := [Emphasis_Shape][2]string { // filled and open
	.None = {}, .Plain = {}, .Dot = {"\u2022", "\u25E6"}, .Circle = {"\u25CF", "\u25CB"}, .Double_Circle = {"\u25C9", "\u25CE"},
	.Triangle = {"\u25B2", "\u25B3"}, .Sesame = {"\uFE45", "\uFE46"}, .Text = {},
}

// What stands at each letter, or "" if nothing does
emphasis_mark :: proc "contextless" (c: ^Sheets, s: ^Style) -> string {
	e := &s.emphasis
	return text_of(c, e.text) if e.shape == .Text else shape_marks[shape_of(s)][int(e.is_open)]
}

// Whether the marks are on the side of a line that is under the text when the line runs across, which all lines here do
emphasis_is_under :: proc "contextless" (s: ^Style) -> bool {
	#partial switch s.word[.Writing_Mode] {
	case .Vertical_Rl, .Vertical_Lr, .Sideways_Rl: return .Left in s.emphasis.sides
	case .Sideways_Lr: return .Left not_in s.emphasis.sides
	}
	return .Under in s.emphasis.sides
}

// How the marks are written: half as large, and without what is for the letters of the text alone
emphasis_style :: proc "contextless" (s: ^Style) -> (like: Style) {
	like = s^
	like.size /= 2
	like.length[.Letter_Spacing], like.length[.Word_Spacing] = {}, {}
	like.word[.Font_Caps], like.word[.Font_Position] = .Normal, .Normal
	return
}

@(private = "file")
shape_of :: proc "contextless" (s: ^Style) -> Emphasis_Shape {
	if s.emphasis.shape != .Plain {
		return s.emphasis.shape
	}
	return .Sesame if s.word[.Writing_Mode] == .Vertical_Rl || s.word[.Writing_Mode] == .Vertical_Lr else .Circle
}

// `none`, a string, or a shape and whether it is filled, in any order
// https://www.w3.org/TR/css-text-decor-4/#text-emphasis-style-property
@(private)
emphasis_shape_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (d: Decl, ok: bool) {
	if len(pieces) == 1 && pieces[0].d.kind == .Text && pieces[0].d.unit == .Q {
		return {kind = .Text, span = pieces[0].d.span}, true
	}
	shape: Emphasis_Shape
	is_open, is_filled: bool
	for piece in pieces {
		name := text_of(c, piece.name)
		if piece.comma || piece.slash || piece.d.kind != .Word {
			return
		}
		switch {
		case html.same(name, "none") && len(pieces) == 1: return {kind = .Number}, true
		case html.same(name, "open") && !is_open && !is_filled: is_open = true
		case html.same(name, "filled") && !is_open && !is_filled: is_filled = true
		case shape == .None:
			for known in Emphasis_Shape.Dot ..= Emphasis_Shape.Sesame {
				shape = known if html.same(name, shape_names[known]) else shape
			}
			if shape == .None {
				return
			}
		case: return
		}
	}
	shape = .Plain if shape == .None else shape
	return {kind = .Number, number = f32(int(shape) << 1 | int(is_open))}, len(pieces) > 0
}

// https://www.w3.org/TR/css-text-decor-4/#text-emphasis-position-property
@(private)
emphasis_sides_read :: proc "contextless" (pieces: []Piece) -> (d: Decl, ok: bool) {
	sides: bit_set[Emphasis_Side; u8]
	is_up, is_across: bool // it is said
	for piece in pieces {
		#partial switch piece.d.word {
		case .Auto:
			sides = {.Auto}
			ok = len(pieces) == 1
			return {kind = .Number, number = f32(transmute(u8)sides)}, ok
		case .Over, .Under:
			if is_up {
				return
			}
			is_up = true
			sides += {.Under} if piece.d.word == .Under else {}
		case .Left, .Right:
			if is_across {
				return
			}
			is_across = true
			sides += {.Left} if piece.d.word == .Left else {}
		case: return
		}
	}
	return {kind = .Number, number = f32(transmute(u8)sides)}, is_up
}

// Its style and its color, in any order. The side stays as it is.
// https://www.w3.org/TR/css-text-decor-4/#text-emphasis-property
@(private)
emphasis_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	color := Decl{kind = .Current}
	from, to := 0, len(pieces)
	is_color :: proc "contextless" (piece: Piece) -> bool {
		return piece.d.kind == .Color || piece.d.kind == .Current
	}
	switch {
	case to == 0: return false
	case is_color(pieces[0]):
		color = pieces[0].d
		from = 1
	case is_color(pieces[to - 1]):
		color = pieces[to - 1].d
		to -= 1
	}
	shape := Decl{kind = .Number}
	if from < to {
		shape = emphasis_shape_read(c, pieces[from:to]) or_return
	}
	put(c, of_other(.Emphasis_Style), shape)
	put(c, of_other(.Emphasis_Color), color)
	return true
}

@(private)
emphasis_put :: proc "contextless" (s: ^Style, p: Others, d: ^Decl) {
	e := &s.emphasis
	#partial switch p {
	case .Emphasis_Style:
		e.text, e.shape, e.is_open = {}, .Text, false
		if d.kind == .Text {
			e.text = d.span
		} else {
			e.shape, e.is_open = Emphasis_Shape(clamp(int(d.number) >> 1, 0, len(Emphasis_Shape) - 1)), int(d.number) & 1 == 1
		}
	case .Emphasis_Color:    e.color, e.has_color = d.color if d.kind == .Color else 0, d.kind == .Color
	case .Emphasis_Position: e.sides = transmute(bit_set[Emphasis_Side; u8])u8(d.number)
	}
}

@(private)
emphasis_copy :: proc "contextless" (s, from: ^Style, p: Others) {
	e, other := &s.emphasis, &from.emphasis
	#partial switch p {
	case .Emphasis_Style:    e.text, e.shape, e.is_open = other.text, other.shape, other.is_open
	case .Emphasis_Color:    e.color, e.has_color = other.color, other.has_color
	case .Emphasis_Position: e.sides = other.sides
	}
}

// With `auto`, the marks are under a text in Chinese, and over all others.
@(private)
emphasis_settle :: proc "contextless" (c: ^Sheets, s: ^Style) {
	if .Auto not_in s.emphasis.sides {
		return
	}
	s.emphasis.sides = {.Auto}
	for at := c.made_for; at != 0 && c.d.nodes[at].kind == .Element; at = c.d.nodes[at].parent {
		if lang, ok := html.attr(c.d, at, "lang"); ok {
			if len(lang) >= 2 && html.same(lang[:2], "zh") && (len(lang) == 2 || lang[2] == '-') {
				s.emphasis.sides += {.Under}
			}
			return
		}
	}
}

emphasis_color :: #force_inline proc "contextless" (s: ^Style) -> u32 {
	return s.emphasis.color if s.emphasis.has_color else s.color[.Color]
}

// The names for the computed value of its style, which is not enough for a string
@(private)
emphasis_names :: proc "contextless" (s: ^Style) -> (open, shape: string) {
	return "open " if s.emphasis.is_open else "", shape_names[shape_of(s)]
}
