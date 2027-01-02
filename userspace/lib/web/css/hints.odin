package css

import "lib:strings"
import "lib:web/html"

// What old attributes say about the looks of an element, as if a sheet in front of all others of the page said it.
// https://html.spec.whatwg.org/multipage/rendering.html#presentational-hints

@(private)
hints_add :: proc "contextless" (c: ^Sheets, id: Id) {
	d := c.d
	n := &d.nodes[id]
	if n.space == .Svg { // https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes, of which the others only count in the drawing
		if value, ok := html.attr(d, id, "pointer-events"); ok {
			if word := word_find(strings.trim_controls(value)); word_fits(.Pointer_Events, word) {
				put(c, of_word(.Pointer_Events), {kind = .Word, word = word})
			}
		}
	}
	#partial switch n.tag {
	case .Body, .Table, .Thead, .Tbody, .Tfoot, .Tr, .Td, .Th, .Img, .Hr, .Font, .Div, .P, .H1, .H2, .H3, .H4, .H5, .H6, .Pre, .Br,
	     .Caption, .Col, .Colgroup, .Iframe, .Object, .Embed, .Video, .Canvas, .Input, .Ol, .Ul, .Li, .A, .Marquee:
	case .Svg: // https://www.w3.org/TR/SVG2/geometry.html#Sizing
		for name, i in ([2]string{"width", "height"}) {
			value := html.attr(d, id, name) or_continue
			property := of_length(.Width if i == 0 else .Height)
			if number, _, ok := number_read(value); ok && number >= 0 && value[len(value) - 1] >= '0' && value[len(value) - 1] <= '9' {
				put(c, property, {kind = .Length, number = number})
			} else if s := keep(c, value); s.count > 0 {
				value_read(c, property, .None, int(s.at), int(s.at + s.count), nil)
			}
		}
		return
	case: return
	}
	for a in d.attrs[n.attrs:][:n.attr_count] {
		value := html.text_of(d, a.value)
		switch html.text_of(d, a.name) {
		case "bgcolor":
			#partial switch n.tag {
			case .Body, .Table, .Thead, .Tbody, .Tfoot, .Tr, .Td, .Th, .Marquee: color_hint(c, .Background_Color, value)
			}
		case "text":
			if n.tag == .Body {
				color_hint(c, .Color, value)
			}
		case "color":
			if n.tag == .Font {
				color_hint(c, .Color, value)
			} else if n.tag == .Hr {
				color_hint(c, .Background_Color, value)
				border_hint(c, 0, .None)
			}
		case "background":
			#partial switch n.tag {
			case .Body, .Table, .Tr, .Td, .Th:
				if kept := keep(c, value); kept.count > 0 {
					put(c, of_other(.Background_Image), {kind = .Text, span = kept})
				}
			}
		case "width":
			#partial switch n.tag {
			case .Table, .Td, .Th, .Col, .Colgroup, .Img, .Iframe, .Object, .Embed, .Video, .Hr: length_hint(c, .Width, value, n.tag == .Table || n.tag == .Td || n.tag == .Th)
			case .Input:
				if html.control_of(d, id) == .Image {
					length_hint(c, .Width, value, false)
				}
			}
		case "height":
			#partial switch n.tag {
			case .Table, .Tr, .Td, .Th, .Img, .Iframe, .Object, .Embed, .Video: length_hint(c, .Height, value, n.tag != .Img)
			}
		case "size":
			if n.tag == .Font {
				font_size_hint(c, value)
			} else if n.tag == .Hr {
				length_hint(c, .Height, value, false)
			}
		case "face":
			if n.tag == .Font {
				if s := keep(c, value); s.count > 0 {
					value_read(c, of_other(.Font_Family), .None, int(s.at), int(s.at + s.count), nil)
				}
			}
		case "align": align_hint(c, n.tag, value)
		case "valign":
			if word := word_find(value); word_fits(.Vertical_Align, word) {
				put(c, of_word(.Vertical_Align), {kind = .Word, word = word})
			}
		case "nowrap":
			if n.tag == .Td || n.tag == .Th {
				put(c, of_word(.White_Space), {kind = .Word, word = .Nowrap})
				put(c, of_word(.Text_Wrap_Mode), {kind = .Word, word = .Nowrap})
			}
		case "cellspacing":
			if n.tag == .Table {
				length_hint(c, .Spacing_X, value, false)
				length_hint(c, .Spacing_Y, value, false)
			}
		case "border":
			if n.tag == .Table || n.tag == .Img {
				if width, _, ok := number_read(value); ok || n.tag == .Table {
					border_hint(c, width if ok else 1, .Outset if n.tag == .Table else .Solid)
				}
			}
		case "hspace":
			if has_space_around(d, id) {
				length_hint(c, .Margin_Left, value, false)
				length_hint(c, .Margin_Right, value, false)
			}
		case "vspace":
			if has_space_around(d, id) {
				length_hint(c, .Margin_Top, value, false)
				length_hint(c, .Margin_Bottom, value, false)
			}
		case "marginwidth", "leftmargin":
			if n.tag == .Body {
				length_hint(c, .Margin_Left, value, false)
				length_hint(c, .Margin_Right, value, false)
			}
		case "marginheight", "topmargin":
			if n.tag == .Body {
				length_hint(c, .Margin_Top, value, false)
				length_hint(c, .Margin_Bottom, value, false)
			}
		case "clear":
			if n.tag == .Br {
				word := word_find(value)
				if word == .All {
					word = .Both
				}
				if word_fits(.Clear, word) {
					put(c, of_word(.Clear), {kind = .Word, word = word})
				}
			}
		case "noshade": border_hint(c, 1, .Solid)
		case "type":
			if n.tag == .Ol || n.tag == .Ul || n.tag == .Li {
				word := word_find(value)
				switch value {
				case "1": word = .Decimal
				case "a": word = .Lower_Alpha
				case "A": word = .Upper_Alpha
				case "i": word = .Lower_Roman
				case "I": word = .Upper_Roman
				}
				if word_fits(.List_Style_Type, word) {
					put(c, of_word(.List_Style_Type), {kind = .Word, word = word})
				}
			}
		}
	}
	// What the table says about all of its cells
	if n.tag == .Td || n.tag == .Th {
		table := n.parent
		for table != 0 && d.nodes[table].tag != .Table {
			table = d.nodes[table].parent
		}
		if table != 0 {
			if value, ok := html.attr(d, table, "cellpadding"); ok {
				for p in Lengths.Padding_Top ..= Lengths.Padding_Left {
					length_hint(c, p, value, false)
				}
			}
			if value, ok := html.attr(d, table, "border"); ok {
				if width, _, fine := number_read(value); !fine || width > 0 {
					border_hint(c, 1, .Inset)
				}
			}
		}
	}
	if n.tag == .A { // the colors that <body> gives to links
		name := "link"
		if c.is_visited != nil && c.is_visited(c.user_ptr, id) {
			name = "vlink"
		}
		if _, ok := html.attr(d, id, "href"); ok && d.body != 0 {
			if value, has := html.attr(d, d.body, name); has {
				color_hint(c, .Color, value)
			}
		}
	}
}

// Whether `hspace` and `vspace` say something about this element.
// https://html.spec.whatwg.org/multipage/rendering.html#attributes-for-embedded-content-and-images
@(private = "file")
has_space_around :: proc "contextless" (d: ^html.Document, id: Id) -> bool {
	#partial switch d.nodes[id].tag {
	case .Embed, .Img, .Object, .Marquee: return true
	case .Input: return html.control_of(d, id) == .Image
	}
	return false
}

@(private)
color_hint :: proc "contextless" (c: ^Sheets, p: Colors, value: string) {
	if color, ok := color_legacy(value); ok {
		put(c, of_color(p), {kind = .Color, color = color})
	}
}

// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-dimension-values
@(private)
number_read :: proc "contextless" (text: string) -> (value: f32, percent, ok: bool) {
	at := 0
	for at < len(text) && html.is_space(text[at]) {
		at += 1
	}
	if at < len(text) && text[at] == '+' {
		at += 1
	}
	for at < len(text) && strings.is_digit(text[at]) {
		value = min(value * 10 + f32(text[at] - '0'), 1e6)
		at += 1
		ok = true
	}
	if ok && at + 1 < len(text) && text[at] == '.' {
		part := f32(0.1)
		for at += 1; at < len(text) && strings.is_digit(text[at]); at += 1 {
			value += part * f32(text[at] - '0')
			part /= 10
		}
	}
	return value, at < len(text) && text[at] == '%', ok
}

@(private)
length_hint :: proc "contextless" (c: ^Sheets, p: Lengths, value: string, not_zero: bool) {
	if number, percent, ok := number_read(value); ok && (number > 0 || !not_zero) {
		put(c, of_length(p), {kind = .Percent if percent else .Length, number = number})
	}
}

@(private)
border_hint :: proc "contextless" (c: ^Sheets, width: f32, style: Word) {
	for i in 0 ..< Property(4) {
		put(c, of_length(.Border_Top_Width) + i, {kind = .Length, number = width})
		put(c, of_word(.Border_Top_Style) + i, {kind = .Word, word = style})
	}
}

// https://html.spec.whatwg.org/multipage/rendering.html#rules-for-parsing-a-legacy-font-size
@(private)
font_size_hint :: proc "contextless" (c: ^Sheets, value: string) {
	text := value
	for text != "" && html.is_space(text[0]) {
		text = text[1:]
	}
	if text == "" {
		return
	}
	sign := text[0]
	if sign == '+' || sign == '-' {
		text = text[1:]
	}
	number, _, ok := number_read(text)
	if !ok {
		return
	}
	size := int(number)
	if sign == '+' {
		size = 3 + size
	} else if sign == '-' {
		size = 3 - size
	}
	@(static, rodata) words := [7]Word{.X_Small, .Small, .Medium, .Large, .X_Large, .Xx_Large, .Xxx_Large}
	put(c, of_other(.Font_Size), {kind = .Word, word = words[clamp(size, 1, 7) - 1]})
}

@(private)
align_hint :: proc "contextless" (c: ^Sheets, tag: html.Tag, value: string) {
	word := word_find(value)
	if html.same(value, "middle") || html.same(value, "absmiddle") {
		word = .Middle
	}
	#partial switch tag {
	case .Img, .Iframe, .Object, .Embed, .Input:
		if word == .Left || word == .Right {
			put(c, of_word(.Float), {kind = .Word, word = word})
		} else if word_fits(.Vertical_Align, word) {
			put(c, of_word(.Vertical_Align), {kind = .Word, word = word})
		}
	case .Table:
		if word == .Left || word == .Right {
			put(c, of_word(.Float), {kind = .Word, word = word})
		} else if word == .Center {
			put(c, of_length(.Margin_Left), {kind = .Word, word = .Auto})
			put(c, of_length(.Margin_Right), {kind = .Word, word = .Auto})
		}
	case .Hr:
		put(c, of_length(.Margin_Left), {kind = .Length} if word == .Left else {kind = .Word, word = .Auto})
		put(c, of_length(.Margin_Right), {kind = .Length} if word == .Right else {kind = .Word, word = .Auto})
	case .Caption:
		if word == .Top || word == .Bottom {
			put(c, of_word(.Caption_Side), {kind = .Word, word = word})
		}
	case:
		if word == .Middle {
			word = .Center
		}
		if word_fits(.Text_Align, word) {
			put(c, of_word(.Text_Align), {kind = .Word, word = word})
			// Blocks in it move too. https://html.spec.whatwg.org/multipage/rendering.html#align-descendants
			if tag == .Div || tag == .Td || tag == .Th || tag == .Tr || tag == .Tbody {
				put(c, of_length(.Text_Indent), {kind = .Length})
			}
		}
	}
}
