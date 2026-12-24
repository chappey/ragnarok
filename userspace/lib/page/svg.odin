package page

import "lib:css"
import "lib:html"

/*
Drawings that stand in the page itself. For lib:svg they become a text again, with what the sheets of the page say about
their parts, and with the parts of other drawings in the page that they use.
https://html.spec.whatwg.org/multipage/embedded-content-other.html#svg-0
*/

@(private)
LINKS_MOST :: 32 // our choice: parts from elsewhere

@(private)
Svg_Text :: struct {
	p:          ^Page,
	into:       []u8,
	used:       int,
	is_full:    bool,
	root:       Id,
	links:      [LINKS_MOST]Id,
	link_count: int,
}

// The size of its own coordinates. Not ok if it does not say.
@(private)
svg_box :: proc "contextless" (p: ^Page, node: Id) -> (size: [2]f32, ok: bool) {
	text := html.attr(&p.d, node, "viewbox") or_return
	at := 0
	for i in 0 ..< 4 {
		for at < len(text) && (html.is_space(text[at]) || text[at] == ',') {
			at += 1
		}
		value, step, is_minus, any := f32(0), f32(1), false, false
		if at < len(text) && (text[at] == '-' || text[at] == '+') {
			is_minus = text[at] == '-'
			at += 1
		}
		for in_part := false; at < len(text); at += 1 {
			if text[at] == '.' && !in_part {
				in_part = true
				continue
			}
			if text[at] < '0' || text[at] > '9' {
				break
			}
			any = true
			value = value * 10 + f32(text[at] - '0')
			step *= 10 if in_part else 1
		}
		if !any {
			return
		}
		if i >= 2 {
			size[i - 2] = -value if is_minus else value / step
		}
	}
	return size, size.x > 0 && size.y > 0 && size.x < 1e7 && size.y < 1e7
}

// Writes one as SVG, to be drawn with that many pixels. Not ok if there is not enough room.
svg_text :: proc "contextless" (p: ^Page, node: Id, size: [2]int, into: []u8) -> (text: string, ok: bool) {
	w := Svg_Text{p = p, into = into, root = node}
	node_write(&w, node, true, size)
	if w.link_count > 0 {
		w.used -= len("</svg>")
		put(&w, "<defs>")
		for i := 0; i < w.link_count; i += 1 { // more can be found on the way
			node_write(&w, w.links[i], is_styled(p, w.links[i]))
		}
		put(&w, "</defs></svg>")
	}
	return string(into[:w.used]), !w.is_full
}

@(private)
put :: proc "contextless" (w: ^Svg_Text, text: string) {
	if w.used + len(text) > len(w.into) {
		w.is_full = true
		return
	}
	w.used += copy(w.into[w.used:], text)
}

// Text, or a value in " "
@(private)
put_safe :: proc "contextless" (w: ^Svg_Text, text: string) {
	from := 0
	for i in 0 ..< len(text) {
		sign := "&amp;" if text[i] == '&' else "&lt;" if text[i] == '<' else "'" if text[i] == '"' else ""
		if sign != "" {
			put(w, text[from:i])
			put(w, sign)
			from = i + 1
		}
	}
	put(w, text[from:])
}

@(private)
put_number :: proc "contextless" (w: ^Svg_Text, value: int) {
	text: [20]u8
	at := len(text)
	left := max(value, 0)
	for {
		at -= 1
		text[at] = '0' + u8(left % 10)
		left /= 10
		if left == 0 {
			break
		}
	}
	put(w, string(text[at:]))
}

@(private)
put_color :: proc "contextless" (w: ^Svg_Text, color: u32) {
	text: [9]u8
	text[0] = '#'
	digits := "0123456789abcdef"
	all := color << 8 | color >> 24
	for i in 0 ..< uint(8) {
		text[i + 1] = digits[all >> (28 - 4 * i) & 15]
	}
	put(w, string(text[:]))
}

// Whether the sheets were asked about an element: they are not about what is in a hidden one.
@(private)
is_styled :: proc "contextless" (p: ^Page, node: Id) -> bool {
	for at := p.d.nodes[node].parent; at != 0; at = p.d.nodes[at].parent {
		if n := &p.d.nodes[at]; n.kind == .Element && (n.user == 0 || p.styles[n.user].word[.Display] == .None) {
			return false
		}
	}
	return true
}

// Names lose their capitals in HTML, and those of SVG get them back.
// https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes
@(private)
capital_name :: proc "contextless" (name: string) -> string {
	NAMES := [?]string{
		"viewBox", "preserveAspectRatio", "linearGradient", "radialGradient", "clipPath", "clipPathUnits", "gradientUnits",
		"gradientTransform", "spreadMethod", "textLength", "lengthAdjust", "textPath", "foreignObject",
	}
	for one in NAMES {
		if html.same(one, name) {
			return one
		}
	}
	return name
}

@(private)
node_write :: proc "contextless" (w: ^Svg_Text, top: Id, styled: bool, size := [2]int{}) {
	d := &w.p.d
	hidden := Id(0) // the element whose inside has no styles
	for id := top; id != 0 && !w.is_full; {
		n := &d.nodes[id]
		skip := false
		if n.kind == .Text {
			put_safe(w, html.text_of(d, n.text))
		} else if n.kind == .Element {
			name := capital_name(html.name_of(d, id))
			switch name {
			case "style", "script", "title", "desc", "metadata", "foreignObject", "filter", "mask", "pattern": skip = true
			}
			if !skip {
				put(w, "<")
				put(w, name)
				has_style := styled && hidden == 0
				attributes_write(w, id, size if id == top else {}, has_style)
				put(w, ">")
				if has_style && (n.user == 0 || w.p.styles[n.user].word[.Display] == .None) {
					hidden = id
				}
				if n.first != 0 {
					id = n.first
					continue
				}
				close_write(w, id)
			}
		}
		// On to the next one, and out of all that end here
		for {
			if id == top {
				return
			}
			if id == hidden {
				hidden = 0
			}
			if next := d.nodes[id].next; next != 0 {
				id = next
				break
			}
			id = d.nodes[id].parent
			close_write(w, id)
		}
	}
}

@(private)
close_write :: proc "contextless" (w: ^Svg_Text, id: Id) {
	put(w, "</")
	put(w, capital_name(html.name_of(&w.p.d, id)))
	put(w, ">")
}

@(private)
attributes_write :: proc "contextless" (w: ^Svg_Text, id: Id, size: [2]int, styled: bool) {
	d := &w.p.d
	n := &d.nodes[id]
	style, has_box := "", false
	for a in d.attrs[n.attrs:][:n.attr_count] {
		name, value := html.text_of(d, a.name), html.text_of(d, a.value)
		if name == "style" {
			style = value
			continue
		}
		has_box |= name == "viewbox"
		put(w, " ")
		put(w, capital_name(name))
		put(w, "=\"")
		put_safe(w, value)
		put(w, "\"")
		links_find(w, value, name == "href" || name == "xlink:href")
	}
	if id == w.root && !has_box && size != {} { // a pixel of the sheet is one of it
		put(w, " viewBox=\"0 0 ")
		put_number(w, int(f32(size.x) / w.p.c.zoom + 0.5))
		put(w, " ")
		put_number(w, int(f32(size.y) / w.p.c.zoom + 0.5))
		put(w, "\"")
	}
	put(w, " style=\"")
	put_safe(w, style)
	links_find(w, style, false)
	if styled && n.user != 0 {
		s := &w.p.styles[n.user]
		c := &w.p.c
		if id != w.root {
			if s.word[.Display] == .None {
				put(w, ";display:none")
			}
			if above := &w.p.styles[d.nodes[n.parent].user]; above.color[.Color] != s.color[.Color] {
				put(w, ";color:")
				put_color(w, s.color[.Color])
			}
		}
		if s.word[.Visibility] != .Visible {
			put(w, ";visibility:hidden")
		}
		if s.opacity < 1 {
			put(w, ";opacity:")
			put_number(w, int(s.opacity * 100 + 0.5))
			put(w, "%")
		}
		rare := css.rare_of(c, s)
		for span, i in ([3]html.Span{rare.fill, rare.stroke, rare.stroke_width}) {
			if span.count > 0 {
				put(w, ";fill:" if i == 0 else ";stroke:" if i == 1 else ";stroke-width:")
				value := css.text_of(c, span)
				put_safe(w, value)
				links_find(w, value, false)
			}
		}
	}
	put(w, "\"")
}

// Notes what a value names that is somewhere else in the page.
@(private)
links_find :: proc "contextless" (w: ^Svg_Text, value: string, is_link: bool) {
	name := ""
	if is_link && len(value) > 1 && value[0] == '#' {
		name = value[1:]
	} else {
		for i in 0 ..< len(value) {
			if value[i] == '#' && i >= 4 && (value[i - 1] == '(' || value[i - 1] == '"' || value[i - 1] == '\'') {
				end := i + 1
				for end < len(value) && value[end] != ')' && value[end] != '"' && value[end] != '\'' {
					end += 1
				}
				name = value[i + 1:end]
				break
			}
		}
	}
	if name == "" || w.link_count == LINKS_MOST {
		return
	}
	d := &w.p.d
	node := html.named(d, name)
	if node == 0 || d.nodes[node].space != .Svg {
		return
	}
	for at := node; at != 0; at = d.nodes[at].parent {
		if at == w.root {
			return
		}
		for known in w.links[:w.link_count] {
			if known == at {
				return
			}
		}
	}
	w.links[w.link_count] = node
	w.link_count += 1
}
