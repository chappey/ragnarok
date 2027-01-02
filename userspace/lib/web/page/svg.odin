package page

import "lib:draw/svg"
import "lib:dsa"
import "lib:encoding/hex"
import "lib:web/css"
import "lib:web/html"
import "lib:web/layout"

/*
Drawings that stand in the page itself. For lib:draw/svg they become a text again, with what the sheets of the page say about
their parts, and with the parts of other drawings in the page that they use.
https://html.spec.whatwg.org/multipage/embedded-content-other.html#svg-0
*/

@(private)
LINKS_MOST :: 32 // our choice: parts from elsewhere
@(private = "file")
DRAWING_MOST :: 512 << 10 // our choice: the text of one that a pointer is over

@(private)
Svg_Text :: struct {
	p:          ^Page,
	into:       []u8,
	used:       int,
	is_full:    bool,
	root:       Id,
	size:       [2]int, // in which it is drawn
	links:      [LINKS_MOST]Id,
	link_count: int,
	is_asked:   bool, // it is for a pointer and not to be seen, see drawing_at
	want:       int, // then: where the element begins that is looked for, or -1
	found:      Id, // and that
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
	w := Svg_Text{p = p, into = into, root = node, size = size}
	return drawing_write(&w)
}

@(private = "file")
drawing_write :: proc "contextless" (w: ^Svg_Text) -> (text: string, ok: bool) {
	node_write(w, w.root, true, w.size)
	if w.link_count > 0 {
		w.used -= len("</svg>")
		put(w, "<defs>")
		for i := 0; i < w.link_count; i += 1 { // more can be found on the way
			node_write(w, w.links[i], is_styled(w.p, w.links[i]))
		}
		put(w, "</defs></svg>")
	}
	return string(w.into[:w.used]), !w.is_full
}

// The element at a place of the page in the drawing that `out` shows, or 0 if none of them takes the pointer there. `steps` is what
// it took. The memory is what is free behind `outs`, as in paint.
drawing_at :: proc "contextless" (p: ^Page, out: int, x, y: f32, backs := false) -> (node: Id, steps: int) {
	o := &p.outs[out]
	if o.kind != .Picture || p.d.nodes[o.node].tag != .Svg {
		return
	}
	at, there := local(p, o.frame, {x, y}, backs)
	size := [2]int{int(o.w + 0.5), int(o.h + 0.5)}
	if !there || size.x < 1 || size.y < 1 {
		return
	}
	rest := p.outs[p.l.out_count:]
	a := dsa.Arena{memory = ([^]u8)(raw_data(rest))[:len(rest) * size_of(layout.Out)]}
	d := (^svg.Drawing)(raw_data(dsa.arena_reserve(&a, size_of(svg.Drawing), 16)))
	into := dsa.arena_reserve(&a, DRAWING_MOST, 1)
	if d == nil || into == nil {
		return
	}
	w := Svg_Text{p = p, into = into, root = o.node, size = size, is_asked = true, want = -1}
	text, ok := drawing_write(&w)
	steps = len(text)
	if !ok || svg.open(d, text) != .None {
		return
	}
	fonts := &p.type.fonts
	d.fonts = {.Sans = &fonts[.Sans], .Serif = &fonts[.Serif], .Mono = &fonts[.Mono]}
	begin, has := svg.pick(d, {f64(at.x - o.x), f64(at.y - o.y)}, size.x, size.y, a.memory[a.used:])
	if !has {
		return
	}
	// Written once more, it says whose text begins there
	w = {p = p, into = into, root = o.node, size = size, is_asked = true, want = begin}
	node_write(&w, o.node, true, size)
	return w.found, 2 * steps
}

// Writes the elements of that `kind` with these ids, such as "filter", as a drawing, with all that they use. Not ok if one is not in
// the page, or if there is not enough room.
@(private)
parts_text :: proc "contextless" (p: ^Page, names: []string, kind: string, into: []u8) -> (text: string, ok: bool) {
	w := Svg_Text{p = p, into = into}
	for name in names {
		if name == "" {
			continue
		}
		id := html.named(&p.d, name)
		if id == 0 || p.d.nodes[id].space != .Svg || html.element_name(&p.d, id).local != kind || w.link_count == LINKS_MOST {
			return
		}
		w.links[w.link_count] = id
		w.link_count += 1
	}
	put(&w, "<svg><defs>")
	for i := 0; i < w.link_count; i += 1 {
		put(&w, "<g color-interpolation-filters=\"")
		put_safe(&w, space_of(&p.d, w.links[i]))
		put(&w, "\">")
		node_write(&w, w.links[i], is_styled(p, w.links[i]))
		put(&w, "</g>")
	}
	put(&w, "</defs></svg>")
	return string(into[:w.used]), !w.is_full
}

// What an element inherits as its color-interpolation-filters, if one around it has that as an attribute
@(private = "file")
space_of :: proc "contextless" (d: ^html.Document, id: Id) -> string {
	for at := d.nodes[id].parent; at != 0; at = d.nodes[at].parent {
		n := &d.nodes[at]
		for a in d.attrs[n.attrs:][:n.attr_count] {
			if html.text_of(d, a.name) == "color-interpolation-filters" {
				return html.text_of(d, a.value)
			}
		}
	}
	return ""
}

// Whether all links of a `filter` lead to one, as else none of it counts. https://www.w3.org/TR/filter-effects-1/#typedef-filter-url
@(private = "file")
filters_lead :: proc "contextless" (p: ^Page, s: ^css.Style) -> bool {
	list: [css.FILTERS_MOST]css.Filter
	for &one in list[:css.filters_of(&p.c, s, css.rare_of(&p.c, s).filter, &list)] {
		if one.kind != .Url {
			continue
		}
		link := css.text_of(&p.c, one.link)
		if len(link) < 2 || link[0] != '#' {
			return false
		}
		if id := html.named(&p.d, link[1:]); id == 0 || p.d.nodes[id].space != .Svg || html.element_name(&p.d, id).local != "filter" {
			return false
		}
	}
	return true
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
	hex.format(text[1:], u64(color << 8 | color >> 24))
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
			name := html.element_name(d, id).local
			switch name {
			case "style", "script", "title", "desc", "metadata", "foreignObject", "mask": skip = true
			}
			if !skip {
				if w.is_asked && w.used == w.want {
					w.found = id
				}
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
	put(w, html.element_name(&w.p.d, id).local)
	put(w, ">")
}

@(private)
attributes_write :: proc "contextless" (w: ^Svg_Text, id: Id, size: [2]int, styled: bool) {
	d := &w.p.d
	n := &d.nodes[id]
	style, has_box := "", false
	for a in d.attrs[n.attrs:][:n.attr_count] {
		name, value := html.text_of(d, a.name), html.text_of(d, a.value)
		if called := html.key_name(n.space, name); called.space == html.XLINK_SPACE && called.local == "href" {
			name = "xlink:href" // whatever prefix a script gave it
		} else if called.space != "" && called.space != html.XML_SPACE {
			continue
		}
		if name == "style" {
			style = value
			continue
		}
		has_box |= name == "viewbox"
		if (name == "width" || name == "height") && rect_length(w, id, name == "height", styled) >= 0 { // the sheet counts more
			continue
		}
		put(w, " ")
		put(w, html.capital_name(.Svg, name))
		put(w, "=\"")
		put_safe(w, value)
		put(w, "\"")
		links_find(w, value, name == "href" || name == "xlink:href")
	}
	if id == w.root && !has_box && size != {} { // a pixel of the sheet is one of it
		zoom := w.p.c.zoom * w.p.styles[n.user].zoom
		put(w, " viewBox=\"0 0 ")
		put_number(w, int(f32(size.x) / zoom + 0.5))
		put(w, " ")
		put_number(w, int(f32(size.y) / zoom + 0.5))
		put(w, "\"")
	}
	for name, i in ([2]string{" width=\"", " height=\""}) {
		if length := rect_length(w, id, i == 1, styled); length >= 0 {
			put(w, name)
			put_decimal(w, length)
			put(w, "\"")
		}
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
		if w.is_asked {
			put(w, ";pointer-events:")
			put(w, css.word_name(s.word[.Pointer_Events]))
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
	if styled && n.user != 0 {
		filter := css.text_of(&w.p.c, css.rare_of(&w.p.c, &w.p.styles[n.user]).filter)
		if id == w.root { // these are done to its box: see filter.odin
			put(w, ";filter:none;clip-path:none")
		} else if filter != "" && !filters_lead(w.p, &w.p.styles[n.user]) {
			put(w, ";filter:none")
		} else if filter != "" {
			put(w, ";filter:")
			put_safe(w, filter)
			links_find(w, filter, false)
		}
	}
	if styled && n.user != 0 && id != w.root {
		if clip := css.text_of(&w.p.c, css.rare_of(&w.p.c, &w.p.styles[n.user]).clip); clip != "" {
			put(w, ";clip-path:")
			put_safe(w, clip)
			links_find(w, clip, false)
		}
		moves_write(w, id)
	}
	put(w, "\"")
}

// The width or height that a sheet gives a <rect>, in its own pixels, or -1. https://www.w3.org/TR/SVG2/geometry.html#Sizing
@(private = "file")
rect_length :: proc "contextless" (w: ^Svg_Text, id: Id, is_height, styled: bool) -> f32 {
	n := &w.p.d.nodes[id]
	if !styled || n.user == 0 || html.element_name(&w.p.d, id).local != "rect" {
		return -1
	}
	s := &w.p.styles[n.user]
	length := s.length[.Height if is_height else .Width]
	return length.px / (w.p.c.zoom * s.zoom) if length.kind == .Length && length.part == 0 else -1
}

@(private)
put_decimal :: proc "contextless" (w: ^Svg_Text, value: f32) {
	put(w, " -" if value < 0 else " ")
	whole := u64(min(abs(f64(value)), 1e9) * 1e6 + 0.5)
	put_number(w, int(whole / 1e6))
	put(w, ".")
	for step := u64(1e5); step > 0; step /= 10 {
		put_number(w, int(whole / step % 10))
	}
}

// What the sheets say of how a part of a drawing is moved. https://www.w3.org/TR/css-transforms-1/#svg-transform
@(private)
moves_write :: proc "contextless" (w: ^Svg_Text, id: Id) {
	d, c := &w.p.d, &w.p.c
	s := &w.p.styles[d.nodes[id].user]
	around: ^css.Style
	room: [2]f32
	if above := d.nodes[id].parent; above == w.root && d.nodes[above].user != 0 {
		around, room = &w.p.styles[d.nodes[above].user], {f32(w.size.x), f32(w.size.y)}
	}
	moves := css.part_moves(c, s, around, room)
	for one, i in ([2]css.Part_Move{moves.list, moves.single}) {
		if moves.has_list if i == 0 else moves.has_single {
			put(w, ";" + svg.PAGE_TRANSFORM + ":" if i == 0 else ";" + svg.PAGE_SINGLE + ":")
			for v in one {
				put_decimal(w, v)
			}
		}
	}
	if zoom := c.zoom * s.zoom; zoom > 1e-3 {
		ground := css.Motion_Ground{size = {f32(w.size.x), f32(w.size.y)}, d = d}
		if offset, ok := css.part_offset(c, s, &ground); ok {
			put(w, ";" + svg.PAGE_OFFSET + ":")
			for v in offset {
				put_decimal(w, v)
			}
		}
	}
	if moves.has_origin {
		put(w, ";transform-origin:")
		for one in moves.origin {
			put_decimal(w, f32(one.part) / 100 if one.part != 0 else one.px)
			put(w, "%" if one.part != 0 else "")
		}
	}
	#partial switch s.word[.Transform_Box] {
	case .Fill_Box, .Content_Box:  put(w, ";transform-box:fill-box")
	case .Stroke_Box, .Border_Box: put(w, ";transform-box:stroke-box")
	}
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
