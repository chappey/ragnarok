#+vet !unused-procedures
package css

import "lib:strconv"
import "lib:strings"
import "lib:web/html"

/*
The value that a property has for an element, as a script reads it. https://drafts.csswg.org/cssom/#resolved-values
What depends on the layout is for the caller: width, height, margins, paddings and insets. Left out: properties that we only keep
as they are in the sheet are given like that, and most shorthands are empty.
*/

// What pages ask for that is not known here has the value that it begins with, as scripts take it apart. In the order of
// how often they do.
@(private = "file", rodata)
CONSTANT := [?][2]string {
	{"cursor", "auto"}, {"user-select", "auto"}, {"resize", "none"},
	{"touch-action", "auto"}, {"scroll-behavior", "auto"}, {"scroll-snap-type", "none"}, {"scroll-padding-top", "auto"}, {"scroll-margin-top", "0px"},
	{"isolation", "auto"}, {"appearance", "none"},
	{"color-scheme", "normal"},
	{"overflow-anchor", "auto"},
}

@(private = "file")
Text :: struct {
	into:  []u8,
	count: int,
	zoom:  f32,
}

@(private = "file")
put :: proc "contextless" (t: ^Text, text: string) {
	t.count += copy(t.into[t.count:], text)
}

// At most three digits after the point
@(private = "file")
number_put :: proc "contextless" (t: ^Text, value: f32) {
	value := value
	if value < 0 {
		value = -value
		if value >= 0.0005 {
			put(t, "-")
		}
	}
	thousands := u64(min(f64(value), 1e15) * 1000 + 0.5)
	digits: [20]u8
	put(t, strconv.format_u64(&digits, thousands / 1000))
	if rest := thousands % 1000; rest != 0 {
		point := [4]u8{'.', '0' + u8(rest / 100), '0' + u8(rest / 10 % 10), '0' + u8(rest % 10)}
		end := 4
		for point[end - 1] == '0' {
			end -= 1
		}
		put(t, string(point[:end]))
	}
}

@(private = "file")
pixels_put :: proc "contextless" (t: ^Text, pixels: f32) {
	number_put(t, pixels / t.zoom)
	put(t, "px")
}

// Pixels of the window as a script reads them for an element
pixels_text :: proc "contextless" (c: ^Sheets, s: ^Style, pixels: f32, into: []u8) -> string {
	t := Text{into = into, zoom = max(c.zoom * s.zoom, 1e-3)}
	pixels_put(&t, pixels)
	return string(into[:t.count])
}

@(private = "file")
length_put :: proc "contextless" (t: ^Text, v: Len) {
	switch v.kind {
	case .Auto:        put(t, "auto")
	case .None:        put(t, "none")
	case .Min_Content: put(t, "min-content")
	case .Max_Content: put(t, "max-content")
	case .Fit_Content: put(t, "fit-content")
	case .Stretch:     put(t, "stretch")
	case .Stretch_To, .Fit_To:
		put(t, "stretch(" if v.kind == .Stretch_To else "fit-content(")
		length_put(t, {px = v.px, part = v.part})
		put(t, ")")
	case .Normal:      put(t, "normal")
	case .Spaces:      number_put(t, v.px)
	case .Length:
		if v.part == 0 {
			pixels_put(t, v.px)
			return
		}
		if v.px != 0 {
			put(t, "calc(")
		}
		number_put(t, f32(v.part) / 100)
		put(t, "%")
		if v.px != 0 {
			put(t, " + ")
			pixels_put(t, v.px)
			put(t, ")")
		}
	}
}

// https://drafts.csswg.org/css-color/#serializing-sRGB-values
@(private = "file")
color_put :: proc "contextless" (t: ^Text, color: u32) {
	alpha := color >> 24
	put(t, "rgb(" if alpha == 255 else "rgba(")
	for shift in ([3]u32{16, 8, 0}) {
		number_put(t, f32(color >> shift & 255))
		if shift != 0 || alpha != 255 {
			put(t, ", ")
		}
	}
	if alpha != 255 { // two digits, or three if those are not enough to tell which one it was
		part := f32(int(f32(alpha) * 100 / 255 + 0.5)) / 100
		number_put(t, part if u32(part * 255 + 0.5) == alpha else f32(alpha) / 255)
	}
	put(t, ")")
}

// A color of a style, in the space that the page named
@(private = "file")
style_color_put :: proc "contextless" (c: ^Sheets, t: ^Text, s: ^Style, p: Colors) {
	if s.tint[p] == 0 {
		color_put(t, s.color[p])
		return
	}
	w := Writer{into = t.into[t.count:]}
	write_tint(&w, c.tints[s.tint[p]])
	t.count += w.count
}

// https://drafts.csswg.org/cssom/#serialize-a-string
@(private = "file")
string_put :: proc "contextless" (t: ^Text, text: string) {
	put(t, "\"")
	for i in 0 ..< len(text) {
		put(t, "\\" if text[i] == '"' || text[i] == '\\' else "")
		put(t, text[i:][:1])
	}
	put(t, "\"")
}

@(private = "file")
span_put :: proc "contextless" (c: ^Sheets, t: ^Text, s: Span, other: string) {
	text := strings.trim(text_of(c, s))
	put(t, text if text != "" else other)
}

@(private = "file")
address_put :: proc "contextless" (t: ^Text, address: string) {
	put(t, "url(\"")
	from := 0
	for i in 0 ..< len(address) {
		if address[i] == '"' || address[i] == '\\' {
			put(t, address[from:i])
			put(t, "\\")
			from = i
		}
	}
	put(t, address[from:])
	put(t, "\")")
}

// The pictures of a background, as they are in the sheet but for gradients, image() and image-set(), in which an address can
// be a string, and a density can have any unit or none. https://www.w3.org/TR/css-images-4/#image-set-notation
@(private = "file")
pictures_put :: proc "contextless" (c: ^Sheets, t: ^Text, style: ^Style, s: Span) {
	sizes := sizes_of(c, style)
	text := strings.trim(text_of(c, s))
	if text == "" {
		put(t, "none")
		return
	}
	used := c.used // a name or a string with an escape in it is a copy
	defer c.used = used
	r := Reader{c, int(s.at), int(s.at + s.count)}
	from := int(next_solid(&r).at)
	r.at = from
	to := from + len(text)
	for {
		one := next(&r)
		if one.kind == .End {
			break
		}
		if one.kind != .Function {
			continue
		}
		name := text_of(c, one.text)
		if !gradient_is(name) && !is_set(name) && !html.same(name, "image") {
			block_skip(&r)
			continue
		}
		put(t, string(c.bytes[from:int(one.at)]))
		picture_put(c, t, &r, &one, &sizes)
		from = r.at
	}
	put(t, string(c.bytes[from:max(to, from)]))
}

// One that begins with `one`, which is a good one
@(private = "file")
picture_put :: proc "contextless" (c: ^Sheets, t: ^Text, r: ^Reader, one: ^Token, sizes: ^Sizes, depth := 0) {
	name := text_of(c, one.text) if one.kind == .Function else ""
	if one.kind == .Url || one.kind == .String {
		address_put(t, text_of(c, one.text))
		return
	}
	if gradient_is(name) {
		before := r^
		w := Writer{into = t.into[t.count:]}
		if gradient_write(&w, r, name, sizes, t.zoom) {
			t.count += w.count
			return
		}
		r^ = before
	}
	is_image := html.same(name, "image")
	if !is_image && !is_set(name) || depth == 8 {
		if one.kind == .Function {
			block_skip(r)
		}
		put(t, string(c.bytes[one.at:r.at]))
		return
	}
	if is_image { // an address, a color, or both
		put(t, "image(")
		part := next_solid(r)
		if part.kind == .Url || part.kind == .String {
			address_put(t, text_of(c, part.text))
			part = next_solid(r)
			if part.kind == .Comma {
				put(t, ", ")
				part = next_solid(r)
			}
		}
		if part.kind != .Close && part.kind != .End {
			if tint, ok := tint_read(r, &part, sizes); ok {
				color_put(t, color_of(tint))
			}
			block_skip(r)
		}
		put(t, ")")
		return
	}
	put(t, "image-set(")
	for {
		part := next_solid(r)
		if part.kind == .End {
			break
		}
		picture_put(c, t, r, &part, sizes, depth + 1)
		density := f32(1)
		type: Span
		has_type := false
		for part = next_solid(r); part.kind != .Comma && part.kind != .Close && part.kind != .End; part = next_solid(r) {
			word := text_of(c, part.text)
			switch {
			case part.kind == .Dimension: density = part.number * dots_unit(word)
			case part.kind != .Function:
			case html.same(word, "type"):
				type, has_type = next_solid(r).text, true
				block_skip(r)
			case math_is(word): density = max(function_read(r, sizes, word, 0).px, 0)
			case: block_skip(r)
			}
		}
		put(t, " ")
		number_put(t, density)
		put(t, "dppx")
		if has_type {
			put(t, " type(\"")
			put(t, text_of(c, type))
			put(t, "\")")
		}
		if part.kind != .Comma {
			break
		}
		put(t, ", ")
	}
	put(t, ")")
}

@(private = "file")
SIDES :: [Side]string{.Top = "top", .Right = "right", .Bottom = "bottom", .Left = "left"}

// `w` and `h` are those of the border box, for a transform. Not `known`: no property has that name, and it is as if it was
// not asked for.
computed :: proc "contextless" (c: ^Sheets, s: ^Style, name: string, w, h: f32, into: []u8) -> (text: string, known: bool) {
	t := Text{into = into, zoom = max(c.zoom * s.zoom, 1e-3)}
	if len(name) > 2 && name[:2] == "--" {
		c.find_left = FIND_STEPS_MOST
		value, at, has := custom_find(c, name, s.scope, true)
		if !has || !has_fold(text_of(c, value), "var(") {
			return strings.trim(text_of(c, value)), true
		}
		used := c.used // https://www.w3.org/TR/css-variables-1/#substitute-a-var
		defer c.used = used
		c.replaced = 0
		if replaced(c, value, at, true, 0, used + TEXT_MOST) {
			whole := strings.trim(string(c.bytes[used:c.used]))
			#partial switch word_find(whole) {
			case .Initial, .Revert, .Revert_Layer: // the browser itself has no variables
			case: put(&t, whole)
			}
		}
		return string(into[:t.count]), true
	}
	p, short, ok := property_find(name)
	if !ok {
		for one in CONSTANT {
			if one[0] == name {
				return one[1], true
			}
		}
		return
	}
	turns := from_right(s) && is_flow_name(name)
	#partial switch short {
	case .None: property_put(c, s, &t, turned(p) if turns else p, w, h)
	case .Margin:        sides_put(c, s, &t, int(Lengths.Margin_Top))
	case .Padding:       sides_put(c, s, &t, int(Lengths.Padding_Top))
	case .Inset:         sides_put(c, s, &t, int(Lengths.Top))
	case .Border_Width:  sides_put(c, s, &t, int(Lengths.Border_Top_Width))
	case .Border_Radius: radii_put(c, s, &t)
	case .Corner_Shape:  sides_put(c, s, &t, P_OTHERS + int(Others.Corner_Top_Left))
	case .Border_Style:  sides_put(c, s, &t, P_WORDS + int(Words.Border_Top_Style))
	case .Border_Color:  sides_put(c, s, &t, P_COLORS + int(Colors.Border_Top_Color))
	case .Border, .Border_Top, .Border_Right, .Border_Bottom, .Border_Left:
		side := 0 if short == .Border else int(short) - int(Short.Border_Top)
		side = side_turned(side) if turns else side
		if short == .Border {
			for one in rare_of(c, s).border_image {
				if one.count > 0 { // there is no way to say that
					return "", true
				}
			}
			for i in 1 ..< 4 {
				if s.length[Lengths(int(Lengths.Border_Top_Width) + i)] != s.length[.Border_Top_Width] || s.word[Words(int(Words.Border_Top_Style) + i)] != s.word[.Border_Top_Style] ||
				   s.color[Colors(int(Colors.Border_Top_Color) + i)] != s.color[.Border_Top_Color] {
					return "", true
				}
			}
		}
		pixels_put(&t, s.length[Lengths(int(Lengths.Border_Top_Width) + side)].px)
		put(&t, " ")
		put(&t, word_names[s.word[Words(int(Words.Border_Top_Style) + side)]])
		put(&t, " ")
		style_color_put(c, &t, s, Colors(int(Colors.Border_Top_Color) + side))
	case .Border_Image, .Mask_Border:
		own: [VALUE_BYTES]u8
		parts := Text{into = own[:], zoom = t.zoom}
		texts: [MASK_BORDER_PARTS]string
		first, count := border_parts(short)
		for &one, i in texts[:count] {
			from := parts.count
			property_put(c, s, &parts, first + Property(i), w, h)
			one = string(own[from:parts.count])
		}
		joined := Writer{into = t.into[t.count:]}
		border_image_join(&joined, short, texts[:count])
		t.count += joined.count
	case .Line_Clamp, .Webkit_Line_Clamp:
		if s.continues == .Normal && s.max_lines == 0 && s.dots == .None {
			put(&t, "none")
			break
		}
		if short == .Webkit_Line_Clamp {
			if s.max_lines > 0 && !s.max_auto && s.dots == .Three && s.continues == .Legacy {
				number_put(&t, f32(s.max_lines))
			}
			break
		}
		if s.continues != .Collapse && s.continues != .Legacy { // there is no way to say that
			break
		}
		property_put(c, s, &t, of_other(.Max_Lines), w, h)
		if s.dots != .Three {
			put(&t, " ")
			property_put(c, s, &t, of_other(.Block_Ellipsis), w, h)
		}
		put(&t, " -webkit-legacy" if s.continues == .Legacy else "")
	case .Page_Break_Before, .Page_Break_After, .Page_Break_Inside: put(&t, page_break_text(short, s.word[page_break_of(short)]))
	case .Overflow: pair_put(c, s, &t, P_WORDS + int(Words.Overflow_X), P_WORDS + int(Words.Overflow_Y))
	case .Gap:      pair_put(c, s, &t, int(Lengths.Row_Gap), int(Lengths.Column_Gap))
	case .Intrinsic_Size: pair_put(c, s, &t, P_OTHERS + int(Others.Intrinsic_Width), P_OTHERS + int(Others.Intrinsic_Height))
	case .Decoration_Inset: pair_put(c, s, &t, P_OTHERS + int(Others.Line_Inset_Start), P_OTHERS + int(Others.Line_Inset_End))
	case .Text_Decoration: property_put(c, s, &t, Property(P_OTHERS + int(Others.Decoration)), w, h)
	case .White_Space:
		white := s.word[.White_Space]
		is_apart := s.word[.Text_Wrap_Mode] == .Nowrap && (white == .Pre_Line || white == .Break_Spaces) // no one word says both
		put(&t, collapse_name(white) if is_apart else word_names[white])
		put(&t, " nowrap" if is_apart else "")
	case .Text_Wrap:
		mode, look := s.word[.Text_Wrap_Mode], s.word[.Text_Wrap_Style]
		if mode == .Nowrap || look == .Auto {
			put(&t, word_names[mode])
			put(&t, " " if look != .Auto else "")
		}
		put(&t, word_names[look] if look != .Auto else "")
	case .Text_Box:
		trim, edge := s.word[.Text_Box_Trim], s.word[.Text_Box_Edge]
		switch {
		case trim == .None && edge == .Auto: put(&t, "normal")
		case trim == .Trim_Both && edge != .Auto: put(&t, word_names[edge])
		case:
			put(&t, word_names[trim])
			put(&t, " " if edge != .Auto else "")
			put(&t, word_names[edge] if edge != .Auto else "")
		}
	case .Text_Emphasis:
		property_put(c, s, &t, of_other(.Emphasis_Style), w, h)
		put(&t, " ")
		property_put(c, s, &t, of_other(.Emphasis_Color), w, h)
	case .Font_Variant:
		is_plain := s.word[.Font_Caps] == .Normal && s.word[.Font_Position] == .Normal
		if s.ligatures == LIGATURES_NONE && !is_plain { // there is no way to say that
			break
		}
		if s.ligatures != {} || is_plain {
			property_put(c, s, &t, of_other(.Font_Ligatures), w, h)
		}
		for part in ([2]Words{.Font_Caps, .Font_Position}) {
			if s.word[part] != .Normal {
				put(&t, " " if t.count > 0 else "")
				property_put(c, s, &t, of_word(part), w, h)
			}
		}
	case .Font_Synthesis:
		if s.word[.Synthesis_Style] == .Oblique_Only { // there is no way to say that
			break
		}
		for look, i in ([4]string{"weight", "style", "small-caps", "position"}) {
			if s.word[Words(int(Words.Synthesis_Weight) + i)] == .Auto {
				put(&t, " " if t.count > 0 else "")
				put(&t, look)
			}
		}
		put(&t, "none" if t.count == 0 else "")
	case .Transition: t.count += len(transition_text(c, s, -1, t.into[t.count:]))
	case .Vertical_Align, .Baseline_Shift:
		if s.word[.Vertical_Align] == .Baseline && s.length[.Vertical_Shift] != {} {
			length_put(&t, s.length[.Vertical_Shift])
		} else {
			put(&t, word_names[s.word[.Vertical_Align]])
		}
	}
	return string(into[:t.count]), true
}

@(private = "file")
sides_put :: proc "contextless" (c: ^Sheets, s: ^Style, t: ^Text, first: int) {
	starts: [5]int
	starts[0] = t.count
	for i in 0 ..< 4 {
		property_put(c, s, t, Property(first + i), 0, 0)
		put(t, " ")
		starts[i + 1] = t.count
	}
	part :: proc "contextless" (t: ^Text, starts: ^[5]int, i: int) -> string {
		return string(t.into[starts[i]:max(starts[i + 1] - 1, starts[i])])
	}
	count := 4
	if part(t, &starts, 3) == part(t, &starts, 1) {
		count = 3
		if part(t, &starts, 2) == part(t, &starts, 0) {
			count = 2 if part(t, &starts, 1) != part(t, &starts, 0) else 1
		}
	}
	t.count = max(starts[count] - 1, starts[0])
}

// https://www.w3.org/TR/css-backgrounds-3/#border-radius
@(private = "file")
radii_put :: proc "contextless" (c: ^Sheets, s: ^Style, t: ^Text) {
	all: [2][4]Len
	for i in 0 ..< 4 {
		all[0][i], all[1][i] = s.length[Lengths(int(Lengths.Radius_Top_Left) + i)], radius_down(c, s, i)
	}
	for &v, k in all {
		if k == 1 && v == all[0] {
			return
		}
		put(t, " / " if k == 1 else "")
		count := 4 if v[3] != v[1] else 3 if v[2] != v[0] else 2 if v[1] != v[0] else 1
		for one, i in v[:count] {
			put(t, " " if i > 0 else "")
			length_put(t, one)
		}
	}
}

@(private = "file")
pair_put :: proc "contextless" (c: ^Sheets, s: ^Style, t: ^Text, first, second: int) {
	property_put(c, s, t, Property(first), 0, 0)
	middle := t.count
	put(t, " ")
	property_put(c, s, t, Property(second), 0, 0)
	if middle < t.count && string(t.into[:middle]) == string(t.into[middle + 1:t.count]) {
		t.count = middle
	}
}

@(private = "file")
property_put :: proc "contextless" (c: ^Sheets, s: ^Style, t: ^Text, p: Property, w, h: f32) {
	at := int(p)
	if at < P_WORDS {
		v := s.length[Lengths(at)]
		if Lengths(at) == .Letter_Spacing && v == {} {
			put(t, "normal")
		} else if Lengths(at) == .Fit_Tolerance && v.kind == .None {
			put(t, "infinite")
		} else if v.calc != .No {
			t.count += len(calc_text(c, v, t.zoom, t.into[t.count:]))
		} else {
			length_put(t, v)
			if in_four(.Radius_Top_Left, p) {
				if down := radius_down(c, s, at - int(Lengths.Radius_Top_Left)); down != v {
					put(t, " ")
					length_put(t, down)
				}
			}
		}
		return
	}
	if at < P_COLORS {
		word := s.word[Words(at - P_WORDS)] if at != int(of_word(.Display)) else display_of(s)
		if at == int(of_word(.White_Space)) {
			put(t, collapse_name(word))
			return
		}
		put(t, word_names[word] if word != .None_Such else "none")
		if at == int(of_word(.Font_Style)) && word == .Oblique && s.lean != LEAN_USUAL {
			put(t, " ")
			number_put(t, s.lean)
			put(t, "deg")
		}
		return
	}
	if at < P_OTHERS {
		style_color_put(c, t, s, Colors(at - P_COLORS))
		return
	}
	rare := rare_of(c, s)
	switch Others(at - P_OTHERS) {
	case .Font_Size:   pixels_put(t, s.size)
	case .Font_Weight: number_put(t, f32(s.weight))
	case .Font_Width:
		number_put(t, s.wide)
		put(t, "%")
	case .Font_Family:
		switch s.family {
		case .Sans, .Icons: put(t, "sans-serif")
		case .Serif:        put(t, "serif")
		case .Mono:         put(t, "monospace")
		}
	case .Line_Height:
		switch {
		case s.line_factor == LINE_NORMAL: put(t, "normal")
		case s.line_factor != 0:           pixels_put(t, s.line_factor * s.size)
		case:                              pixels_put(t, s.line)
		}
	case .Flex_Grow:   number_put(t, s.grow)
	case .Flex_Shrink: number_put(t, s.shrink)
	case .Flex_Line_Count: number_put(t, f32(max(rare.flex_lines, 1)))
	case .Order:       number_put(t, f32(s.order))
	case .Opacity:     number_put(t, s.opacity)
	case .Zoom:        number_put(t, s.own_zoom)
	case .Z_Index:
		if s.z_auto {
			put(t, "auto")
		} else {
			number_put(t, f32(s.z))
		}
	case .Decoration:
		names := [Decoration]string{.Underline = "underline", .Overline = "overline", .Through = "line-through"}
		from := t.count
		for name, line in names {
			if line in s.decoration {
				put(t, " " if t.count > from else "")
				put(t, name)
			}
		}
		put(t, "none" if t.count == from else "")
	case .Decoration_Color: color_put(t, s.look.color if s.look.has_color else s.color[.Color])
	case .Decoration_Style: put(t, "solid")
	case .Decoration_Thickness, .Underline_Offset: put(t, "auto")
	case .Line_Inset_Start: length_put(t, rare.line_inset[0])
	case .Line_Inset_End:   length_put(t, rare.line_inset[1])
	case .Font_Ligatures:
		into: [LIGATURES_BYTES]u8
		put(t, ligatures_text(s.ligatures, &into))
	case .Font_Variation: span_put(c, t, s.axes.text, "normal")
	case .Font_Size_Adjust:
		if !s.adjust.is_on {
			put(t, "none")
			return
		}
		if s.adjust.by != .Ex_Height { // that is what it is without a name
			put(t, adjust_names[s.adjust.by])
			put(t, " ")
		}
		number_put(t, s.adjust.number)
	case .Skip_Ink: put(t, "all" if .Ideographs in s.skips else "auto" if .Ink in s.skips else "none")
	case .Skip_Spaces:
		switch {
		case .Spaces in s.skips:            put(t, "all")
		case s.skips >= {.Start, .End}:     put(t, "start end")
		case .Start in s.skips:             put(t, "start")
		case .End in s.skips:               put(t, "end")
		case:                               put(t, "none")
		}
	case .Background_Image: pictures_put(c, t, s, s.picture)
	case .Mask:             span_put(c, t, rare.mask, "none")
	case .Content:          span_put(c, t, s.content, "normal")
	case .Grid_Columns:     span_put(c, t, rare.columns, "none")
	case .Grid_Rows:        span_put(c, t, rare.rows, "none")
	case .Grid_Auto_Columns: span_put(c, t, rare.auto_columns, "auto")
	case .Grid_Auto_Rows:   span_put(c, t, rare.auto_rows, "auto")
	case .Grid_Areas:       span_put(c, t, rare.areas, "none")
	case .Column_Start:     span_put(c, t, rare.lines[0], "auto")
	case .Column_End:       span_put(c, t, rare.lines[1], "auto")
	case .Row_Start:        span_put(c, t, rare.lines[2], "auto")
	case .Row_End:          span_put(c, t, rare.lines[3], "auto")
	case .Background_Size:  span_put(c, t, rare.ground_size, "auto")
	case .Mask_Size:        span_put(c, t, rare.mask_size, "auto")
	case .Mask_Position:    span_put(c, t, rare.mask_at, "0% 0%")
	case .Mask_Repeat:      span_put(c, t, rare.mask_repeat, "repeat")
	case .Fill:             span_put(c, t, rare.fill, "rgb(0, 0, 0)")
	case .Stroke:           span_put(c, t, rare.stroke, "none")
	case .Stroke_Width:     span_put(c, t, rare.stroke_width, "1px")
	case .Transform: // https://drafts.csswg.org/css-transforms-1/#serialization-of-the-computed-value
		if rare.transform.count == 0 {
			put(t, "none")
			return
		}
		m := transform_of(c, s, w, h)
		if !is_plane(m) {
			put(t, "matrix3d(")
			for one, i in m {
				put(t, ", " if i > 0 else "")
				number_put(t, one / t.zoom if i >= 12 && i < 15 else one * t.zoom if i < 12 && i & 3 == 3 else one)
			}
			put(t, ")")
			return
		}
		put(t, "matrix(")
		for from, i in PLANE {
			put(t, ", " if i > 0 else "")
			number_put(t, m[from] if i < 4 else m[from] / t.zoom)
		}
		put(t, ")")
	case .Translate: span_put(c, t, rare.translate, "none")
	case .Rotate:    span_put(c, t, rare.rotate, "none")
	case .Scale:     span_put(c, t, rare.scale, "none")
	case .Offset_Path:     span_put(c, t, rare.offset_path, "none")
	case .Offset_Distance: span_put(c, t, rare.offset_distance, "0px")
	case .Offset_Position: span_put(c, t, rare.offset_position, "normal")
	case .Offset_Anchor:   span_put(c, t, rare.offset_anchor, "auto")
	case .Offset_Rotate:   span_put(c, t, rare.offset_rotate, "auto")
	case .Transform_Origin:
		point := origin_of(c, s, w, h)
		pixels_put(t, point.x)
		put(t, " ")
		pixels_put(t, point.y)
		if point.z != 0 {
			put(t, " ")
			pixels_put(t, point.z)
		}
	case .Perspective_Origin:
		point := view_origin(c, s, w, h)
		pixels_put(t, point.x)
		put(t, " ")
		pixels_put(t, point.y)
	case .Perspective:
		if rare.has_view {
			pixels_put(t, rare.perspective)
		} else {
			put(t, "none")
		}
	case .Box_Shadow:        span_put(c, t, rare.shadow, "none")
	case .Text_Shadow:       span_put(c, t, s.text_shadow, "none")
	case .Object_Fit:        span_put(c, t, rare.fit, "fill")
	case .Object_Position:   span_put(c, t, rare.fit_at, "50% 50%")
	case .Background_Origin: span_put(c, t, rare.ground_origin, "padding-box")
	case .Background_Clip:   span_put(c, t, rare.ground_clip, "border-box")
	case .Container_Type:    put(t, "normal" if rare.contains == .None else "size" if rare.contains == .Both else "inline-size")
	case .Container_Name:    span_put(c, t, rare.container_name, "none")
	case .Aspect_Ratio:
		if rare.ratio == 0 {
			put(t, "auto")
		} else {
			put(t, "auto " if rare.ratio_auto else "")
			number_put(t, rare.ratio)
			put(t, " / 1")
		}
	case .Counter_Reset:     span_put(c, t, rare.counter_reset, "none")
	case .Counter_Increment: span_put(c, t, rare.counter_increment, "none")
	case .Counter_Set:       span_put(c, t, rare.counter_set, "none")
	case .Filter:            span_put(c, t, rare.filter, "none")
	case .Backdrop_Filter:   span_put(c, t, rare.backdrop_filter, "none")
	case .Mix_Blend_Mode:    span_put(c, t, rare.blend, "normal")
	case .Will_Change:       span_put(c, t, rare.will_change, "auto")
	case .View_Transition_Name: span_put(c, t, rare.view_name, "none")
	case .Shape_Outside, .Clip_Path:
		into: [VALUE_BYTES]u8
		text := rare.shape if p == of_other(.Shape_Outside) else rare.clip
		if inset := inset_text(c, s, p, text, into[:]); inset != "" {
			put(t, inset)
		} else if shape := shape_text(c, s, p, text, .Computed, into[:]); shape != "" {
			put(t, shape)
		} else {
			span_put(c, t, text, "none")
		}
	case .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left:
		w := Writer{into = t.into[t.count:]}
		curve_put(c, &w, rare.corners[at - int(of_other(.Corner_Top_Left))])
		t.count += w.count
	case .Border_Shape:      span_put(c, t, rare.border_shape, "none")
	case .Border_Image_Source: pictures_put(c, t, s, rare.border_image[0])
	case .Mask_Border_Source: pictures_put(c, t, s, rare.mask_border[0])
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat,
	     .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset, .Mask_Border_Repeat, .Mask_Border_Mode:
		w := Writer{into = t.into[t.count:]}
		border_image_put(c, s, &w, Others(at - P_OTHERS))
		t.count += w.count
	case .Clip_Margin:
		margin := rare.clip_margin
		named := margin.box != .None_Such && margin.box != .Padding_Box
		put(t, word_names[margin.box] if named else "")
		put(t, " " if named && margin.out != 0 else "")
		if !named || margin.out != 0 {
			pixels_put(t, margin.out)
		}
	case .Shape_Margin:      length_put(t, rare.shape_margin)
	case .Shape_Threshold:   number_put(t, rare.shape_threshold)
	case .Anchor_Name:       span_put(c, t, rare.anchor_name, "none")
	case .Position_Anchor:   span_put(c, t, rare.position_anchor, "normal")
	case .Position_Area:
		into: [AREA_BYTES]u8
		area := area_text(c, rare.area, true, &into)
		put(t, area if area != "" else "none")
	case .Position_Try_Fallbacks:
		into: [VALUE_BYTES]u8
		if all := fallbacks_text(c, rare.fallbacks, true, into[:]); all != "" {
			put(t, all)
		} else {
			span_put(c, t, rare.fallbacks, "none")
		}
	case .Position_Try_Order: span_put(c, t, rare.try_order, "normal")
	case .Outline_Style:     put(t, word_names[rare.outline.style] if rare.outline.style != .None_Such else "none")
	case .Outline_Width:     pixels_put(t, rare.outline.width)
	case .Outline_Offset:    pixels_put(t, rare.outline.offset)
	case .Outline_Color:     color_put(t, rare.outline.color)
	case .Quotes:            put(t, "auto")
	// Of an animation only the end is shown, so it is over: animate.odin
	case .Animation_Name, .Animation_Fill: put(t, "none")
	case .Animation_Duration, .Animation_Delay: put(t, "0s")
	case .Animation_Count:     put(t, "1")
	case .Animation_Direction: put(t, "normal")
	case .Animation_Timing:    put(t, "ease")
	case .Animation_Compose:   put(t, "replace")
	case .Animation_Play:      put(t, "running")
	case .Transition_Property, .Transition_Duration, .Transition_Delay, .Transition_Timing, .Transition_Behavior:
		t.count += len(transition_text(c, s, at - P_OTHERS - int(Others.Transition_Property), t.into[t.count:]))
	case .Max_Lines:
		if s.max_lines > 0 {
			number_put(t, f32(s.max_lines))
		}
		if s.max_auto || s.max_lines == 0 {
			put(t, " auto" if s.max_lines > 0 else "auto")
		}
	case .Block_Ellipsis:
		switch s.dots {
		case .None:  put(t, "no-ellipsis")
		case .Three: put(t, "ellipsis")
		case .Text:  string_put(t, text_of(c, rare.block_ellipsis))
		}
	case .Emphasis_Style:
		if s.emphasis.shape == .Text {
			string_put(t, text_of(c, s.emphasis.text))
			break
		}
		open, shape := emphasis_names(s)
		put(t, open)
		put(t, shape)
	case .Emphasis_Color: color_put(t, emphasis_color(s))
	case .Emphasis_Position:
		put(t, "auto" if .Auto in s.emphasis.sides else "under" if .Under in s.emphasis.sides else "over")
		put(t, " left" if .Left in s.emphasis.sides else "")
	case .Continue:
		names := [Continue]string{.Normal = "normal", .Discard = "discard", .Collapse = "collapse", .Legacy = "-webkit-legacy"}
		put(t, names[s.continues])
	case .Columns_Width:
		if rare.column_width == 0 {
			put(t, "auto")
		} else {
			pixels_put(t, rare.column_width)
		}
	case .Columns_Height:
		if rare.column_height == 0 {
			put(t, "auto")
		} else {
			pixels_put(t, rare.column_height)
		}
	case .Columns_Count:
		if rare.column_count == 0 {
			put(t, "auto")
		} else {
			number_put(t, f32(rare.column_count))
		}
	case .Content_Visibility:
		names := [Seen]string{.Visible = "visible", .Auto = "auto", .Hidden = "hidden"}
		put(t, names[rare.seen])
	case .Intrinsic_Width, .Intrinsic_Height:
		one := rare.intrinsic[int(Others(at - P_OTHERS) == .Intrinsic_Height)]
		put(t, "auto " if one.remembers else "")
		if one.known {
			pixels_put(t, one.size)
		} else {
			put(t, "none")
		}
	case .Orphans:    number_put(t, f32(s.orphans))
	case .Widows:     number_put(t, f32(s.widows))
	case .Rule_Style, .Rule_Width, .Rule_Color, .Row_Rule_Style, .Row_Rule_Width, .Row_Rule_Color:
		axis, part := gap_part(Others(at - P_OTHERS), .Rule_Style, 3)
		rule := &rare.rules[axis]
		switch {
		case rare.rule_lists[axis][part].count > 0: span_put(c, t, rare.rule_lists[axis][part], "")
		case part == 0: put(t, word_names[rule.style] if rule.style != .None_Such else "none")
		case part == 1: pixels_put(t, rule.width if rule_shows(rare, axis) else 0)
		case: color_put(t, rule.color if rule.style != .None_Such else s.color[.Color])
		}
	case .Column_Inset_Cap_Start, .Column_Inset_Cap_End, .Column_Inset_Junction_Start, .Column_Inset_Junction_End,
	     .Row_Inset_Cap_Start, .Row_Inset_Cap_End, .Row_Inset_Junction_Start, .Row_Inset_Junction_End:
		axis, part := gap_part(Others(at - P_OTHERS), .Column_Inset_Cap_Start, 4)
		if inset := rare.rule_insets[axis][part]; inset.kind == .Auto {
			put(t, word_names[.Overlap_Join])
		} else {
			length_put(t, inset)
		}
	case .Contain:
		names := [Keep]string{.Width = "inline-size", .Height = "", .Layout = "layout", .Style = "style", .Paint = "paint"}
		switch rare.keeps {
		case {}: put(t, "none")
		case {.Width, .Height, .Layout, .Style, .Paint}: put(t, "strict")
		case {.Layout, .Style, .Paint}: put(t, "content")
		case:
			from := t.count
			for name, one in names {
				if one in rare.keeps && one != .Height {
					put(t, " " if t.count > from else "")
					put(t, "size" if one == .Width && .Height in rare.keeps else name)
				}
			}
		}
	}
}

/*
The computed value of a property as a text that the same property can be read from again, in the one form that mix.odin takes apart.
https://drafts.csswg.org/css-cascade-5/#computed-value
*/
@(private)
value_text :: proc "contextless" (c: ^Sheets, s: ^Style, p: Property, into: []u8) -> string {
	w := Writer{into = into}
	at := int(p)
	zoom := max(c.zoom * s.zoom, 1e-3)
	pixels :: proc "contextless" (w: ^Writer, pixels: f32) {
		write_number(w, f64(pixels))
		write(w, "px")
	}
	length :: proc "contextless" (w: ^Writer, l: Len, zoom: f32) {
		if l.part == 0 {
			pixels(w, l.px / zoom)
			return
		}
		write(w, "calc(" if l.px != 0 else "")
		write_number(w, f64(l.part) / 100)
		write(w, "%")
		if l.px != 0 {
			write(w, " - " if l.px < 0 else " + ")
			pixels(w, abs(l.px) / zoom)
			write(w, ")")
		}
	}
	plain :: proc "contextless" (c: ^Sheets, s: ^Style, w: ^Writer, p: Property, text: Span, other: string) -> string {
		plain_put(c, s, w, p, text)
		write(w, other if w.count == 0 else "")
		return written(w)
	}
	switch {
	case at < P_WORDS:
		l := s.length[Lengths(at)]
		#partial switch Lengths(at) {
		case .Vertical_Shift:
			if s.word[.Vertical_Align] != .Baseline {
				return word_names[s.word[.Vertical_Align]]
			}
		case .Spacing_X:
			length(&w, l, zoom)
			write(&w, " ")
			length(&w, s.length[.Spacing_Y], zoom)
			return written(&w)
		}
		if l.calc != .No {
			return calc_text(c, l, zoom, into)
		}
		if l.kind == .Length {
			length(&w, l, zoom)
			if in_four(.Radius_Top_Left, p) {
				if down := radius_down(c, s, at - int(Lengths.Radius_Top_Left)); down != l {
					write(&w, " ")
					length(&w, down, zoom)
				}
			}
			return written(&w)
		}
	case p == of_word(.Clip):      return "auto" if s.word[.Clip] == .Visible else "rect(0px, 0px, 0px, 0px)" // see clip_read
	case at < P_COLORS:
	case at < P_OTHERS:
		if tint := s.tint[Colors(at - P_COLORS)]; tint != 0 {
			write_tint(&w, c.tints[tint])
		} else {
			write_color(&w, s.color[Colors(at - P_COLORS)])
		}
		return written(&w)
	case:
		r := rare_of(c, s)
		#partial switch o := Others(at - P_OTHERS); o {
		case .Line_Height:
			if s.line_factor > 0 {
				write_number(&w, f64(s.line_factor))
				return written(&w)
			}
		case .Opacity, .Flex_Grow, .Flex_Shrink, .Zoom, .Shape_Threshold:
			write_number(&w, f64(s.opacity if o == .Opacity else s.grow if o == .Flex_Grow else s.shrink if o == .Flex_Shrink else s.own_zoom if o == .Zoom else r.shape_threshold))
			return written(&w)
		case .Font_Size:
			pixels(&w, s.size / zoom)
			return written(&w)
		case .Decoration_Color:
			write_color(&w, s.look.color if s.look.has_color else s.color[.Color])
			return written(&w)
		case .Decoration_Style:
			names := [Line_Style]string{.Solid = "solid", .Double = "double", .Dotted = "dotted", .Dashed = "dashed", .Wavy = "wavy"}
			return names[s.look.style]
		case .Decoration_Thickness, .Underline_Offset:
			is_auto := .Thick in s.look.is_auto if o == .Decoration_Thickness else s.under == UNDER_AUTO
			if is_auto {
				return "auto"
			}
			pixels(&w, (s.look.thick if o == .Decoration_Thickness else s.under) / zoom)
			return written(&w)
		case .Line_Inset_Start:
			for inset, i in r.line_inset {
				if inset.kind == .Auto {
					return "auto"
				}
				write(&w, " " if i > 0 else "")
				length(&w, inset, zoom)
			}
			return written(&w)
		case .Outline_Color:
			write_color(&w, s.color[.Color] if r.outline.style == .None || r.outline.style == .None_Such else r.outline.color)
			return written(&w)
		case .Box_Shadow, .Text_Shadow:
			shadows_put(c, s, &w, r.shadow if o == .Box_Shadow else s.text_shadow, o == .Text_Shadow)
			return written(&w)
		case .Transform_Origin, .Perspective_Origin, .Object_Position:
			text := r.origin if o == .Transform_Origin else r.view_at if o == .Perspective_Origin else r.fit_at
			pieces: [PIECES_MOST]Piece
			sizes := sizes_of(c, s)
			both := [2]Decl{{kind = .Percent, number = 50}, {kind = .Percent, number = 50}}
			if count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces); ok && text.count > 0 {
				both = position_take(c, pieces[:min(count, 2)], &sizes) or_else both
			}
			for &d, i in both {
				write(&w, " " if i > 0 else "")
				length(&w, length_make(c, &d, &sizes), zoom)
			}
			if o == .Transform_Origin { // always all three, so that there is a way between any two
				write(&w, " ")
				pixels(&w, origin_of(c, s, 0, 0).z / zoom)
			}
			return written(&w)
		case .Background_Image: // nothing is between two pictures, so they stay as they are written
			write(&w, strings.trim(text_of(c, s.picture)) if s.picture.count > 0 else "none")
			return written(&w) if !w.full else ""
		case .Border_Image_Source, .Mask_Border_Source:
			text := rare_text(r, o)^
			write(&w, strings.trim(text_of(c, text)) if text.count > 0 else "none")
			return written(&w) if !w.full else ""
		case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset:
			border_image_put(c, s, &w, o, whole = true)
			return written(&w)
		case .Mask:
			pick := mask_pick(c, s)
			if pick.url.count == 0 {
				write(&w, strings.trim(text_of(c, pick.paint)))
				return written(&w) if !w.full else ""
			}
			t := Text{into = into}
			address_put(&t, text_of(c, pick.url))
			return string(into[:t.count]) if t.count < len(into) else ""
		case .Fill:             return plain(c, s, &w, p, r.fill, "rgb(0, 0, 0)")
		case .Stroke_Width:     return plain(c, s, &w, p, r.stroke_width, "1px")
		case .Background_Size, .Mask_Size, .Grid_Auto_Columns, .Grid_Auto_Rows: return plain(c, s, &w, p, rare_text(r, o)^, "auto")
		case .Mask_Position:    return plain(c, s, &w, p, r.mask_at, "0% 0%")
		case .Offset_Distance: return plain(c, s, &w, p, r.offset_distance, "0px")
		case .Offset_Position: return plain(c, s, &w, p, r.offset_position, "normal")
		case .Offset_Anchor, .Offset_Rotate: return plain(c, s, &w, p, rare_text(r, o)^, "auto")
		case .Offset_Path, .Transform, .Translate, .Rotate, .Scale, .Filter, .Backdrop_Filter, .Stroke, .Grid_Columns, .Grid_Rows, .Border_Shape:
			return plain(c, s, &w, p, rare_text(r, o)^, "none")
		case .Shape_Outside, .Clip_Path:
			text := rare_text(r, o)^
			if shape := shape_text(c, s, p, text, .Mixed, into); shape != "" {
				return shape
			}
			return plain(c, s, &w, p, text, "none")
		case .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left:
			curve_put(c, &w, rare_text(r, o)^)
			return written(&w)
		case .Rule_Width, .Rule_Color, .Row_Rule_Width, .Row_Rule_Color:
			axis, part := gap_part(o, .Rule_Style, 3)
			if r.rule_lists[axis][part].count > 0 {
				return plain(c, s, &w, p, r.rule_lists[axis][part], "")
			}
		}
	}
	t := Text{into = into, zoom = zoom}
	property_put(c, s, &t, p, 0, 0)
	return string(into[:t.count])
}

// Whether some style is still to be made anew
is_marked :: proc "contextless" (c: ^Sheets) -> bool {
	return c.marks.any
}
