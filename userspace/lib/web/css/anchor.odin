#+vet !unused-procedures
package css

import "lib:web/html"

/*
Lengths that go by where another element is, or by how large it is. https://drafts.csswg.org/css-anchor-position-1/

Only the layout knows that, and only for a box that is positioned. So a style has the length that comes out if there is no
such element, and the text is kept in Rare.anchored, for the layout to work it out again with `anchors_apply`.

Left out: anchor-center, anchor-scope, and of position-try-fallbacks all but areas and the flips across an axis: so
flip-start and @position-try. Which one is taken is not decided again when something is scrolled.
*/

@(private)
Anchor_Function :: enum u8 {
	Side, // anchor()
	Size, // anchor-size()
}

// https://drafts.csswg.org/css-anchor-position-1/#typedef-anchor-side
Anchor_Side :: enum u8 {
	Part, // of the way from the start to the end
	Inside, Outside, Top, Left, Right, Bottom, Start, End, Self_Start, Self_End,
}

// https://drafts.csswg.org/css-anchor-position-1/#typedef-anchor-size
Anchor_Size :: enum u8 {
	Same, // that on the axis of the property
	Width, Height, Block, Inline, Self_Block, Self_Inline,
}

@(private = "file", rodata)
side_names := [Anchor_Side]string {
	.Part = "center", .Inside = "inside", .Outside = "outside", .Top = "top", .Left = "left", .Right = "right", .Bottom = "bottom",
	.Start = "start", .End = "end", .Self_Start = "self-start", .Self_End = "self-end",
}

@(private = "file", rodata)
size_names := [Anchor_Size]string {
	.Same = "", .Width = "width", .Height = "height", .Block = "block", .Inline = "inline", .Self_Block = "self-block", .Self_Inline = "self-inline",
}

// What one of the functions wants to know
Anchor_Ask :: struct {
	property: Lengths,
	name:     string, // or "" for the one that position-anchor says
	is_size:  bool,
	side:     Anchor_Side,
	part:     f32, // in percent
	size:     Anchor_Size,
}

// Not ok: there is no such element, or that side is on the other axis.
Anchor_Find :: #type proc "contextless" (user_ptr: rawptr, ask: ^Anchor_Ask) -> (px: f32, ok: bool)

// Of the value that is being read
@(private)
Anchors :: struct {
	takes:    bit_set[Anchor_Function; u8],
	used:     bool, // one of them is in it
	decides:  bool, // an anchor has to be found, or else its fallback counts. If not, only the syntax does
	property: Lengths,
	find:     Anchor_Find, // nil: there is none
	user_ptr: rawptr,
}

@(private)
is_dashed :: proc "contextless" (name: string) -> bool {
	return len(name) > 2 && name[:2] == "--"
}

// Which of the functions a property takes. https://drafts.csswg.org/css-anchor-position-1/#anchor-valid and #anchor-size-valid
@(private)
anchors_taken :: proc "contextless" (property: Property, short: Short) -> bit_set[Anchor_Function; u8] {
	#partial switch short {
	case .None:
		if in_four(.Top, property) {
			return {.Side, .Size}
		}
		return {.Size} if property <= of_length(.Margin_Left) && !in_four(.Padding_Top, property) else {}
	case .Inset, .Inset_Block, .Inset_Inline:    return {.Side, .Size}
	case .Margin, .Margin_Block, .Margin_Inline: return {.Size}
	}
	return {}
}

// Behind the ( of one of the two, up to and with its )
@(private)
anchor_read :: proc "contextless" (r: ^Reader, s: ^Sizes, function: Anchor_Function, depth: int) -> (all: Sum) {
	a := s.anchors
	if a == nil || function not_in a.takes {
		return
	}
	a.used = true
	ask := Anchor_Ask{property = a.property, is_size = function == .Size}
	has_place := false
	falls := false // to what stands there without a comma, as nothing is in front of it
	before := r^
	t := next_solid(r)
	for t.kind != .Comma && t.kind != .Close && t.kind != .End {
		word := text_of(r.c, t.text) if t.kind == .Ident else ""
		switch {
		case is_dashed(word) && ask.name == "": ask.name = word
		case has_place: return
		case word != "":
			has_place = place_named(&ask, word)
			if !has_place {
				return
			}
		case ask.is_size:
			if ask.name != "" {
				return
			}
			falls = true
		case t.kind == .Percent: ask.part, has_place = t.number, true
		case t.kind == .Function:
			s.anchors = nil // none in there
			sum := arguments_read(r, s, math_find(text_of(r.c, t.text)), depth + 1)
			s.anchors = a
			if !sum.ok || sum.type != .Length || sum.px != 0 {
				return
			}
			ask.part, has_place = sum.percent, true
		case: return
		}
		if falls {
			r^ = before
			break
		}
		t = next_solid(r)
	}
	if !ask.is_size && !has_place {
		return
	}
	if t.kind == .Comma { // there has to be something in front of it
		falls = ask.name != "" || has_place
		if !falls {
			return
		}
	}
	if a.decides && a.find != nil {
		if px, ok := a.find(a.user_ptr, &ask); ok {
			if falls {
				block_skip(r)
			}
			return {px = px, type = .Length, ok = true}
		}
	}
	if !falls {
		return {type = .Length, ok = !a.decides}
	}
	before = r^
	#partial switch t = next_solid(r); t.kind {
	case .Number: all = {type = .Length, ok = t.number == 0}
	case .Percent, .Dimension, .Function:
		r^ = before
		all = term_read(r, s, depth)
	}
	if end := next_solid(r); end.kind != .Close && end.kind != .End || all.type != .Length {
		return {}
	}
	return
}

@(private = "file")
place_named :: proc "contextless" (ask: ^Anchor_Ask, word: string) -> bool {
	if ask.is_size {
		for name, size in size_names {
			if html.same(name, word) {
				ask.size = size
				return true
			}
		}
		return false
	}
	for name, side in side_names {
		if html.same(name, word) {
			ask.side, ask.part = side, 50
			return true
		}
	}
	return false
}

// What anchor-name and position-anchor can have. An empty text stands for what they are at first.
@(private)
anchor_names_read :: proc "contextless" (c: ^Sheets, from, to: int, is_list: bool) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	for count := 0; ; count += 1 {
		t := next_solid(&r)
		if t.kind != .Ident {
			return
		}
		end := next_solid(&r).kind
		if name := text_of(c, t.text); !is_dashed(name) {
			is_first := html.same(name, "none" if is_list else "normal")
			ok = count == 0 && end == .End && (is_first || !is_list && (html.same(name, "none") || html.same(name, "auto")))
			return {} if is_first else span(from, to), ok
		}
		if end == .End {
			return span(from, to), true
		}
		if end != .Comma || !is_list {
			return
		}
	}
}

// Whether an element has that name for others
anchor_has_name :: proc "contextless" (c: ^Sheets, s: ^Style, name: string) -> bool {
	used := c.used // an escape in a name can take some
	defer c.used = used
	all := rare_of(c, s).anchor_name
	r := Reader{c, int(all.at), int(all.at + all.count)}
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return false
		}
		if t.kind == .Ident && text_of(c, t.text) == name {
			return true
		}
	}
}

// The name of the anchor for functions that say none, or ""
anchor_default :: proc "contextless" (c: ^Sheets, s: ^Style) -> string {
	r := rare_of(c, s).position_anchor
	return text_of(c, r) if is_dashed(text_of(c, r)) else ""
}

// https://www.w3.org/TR/css-multicol-1/#multi-column-container
has_columns :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	r := rare_of(c, s)
	return r.column_width > 0 || r.column_count > 0 || r.column_height > 0
}

// https://drafts.csswg.org/css-anchor-position-1/#typedef-position-try-fallbacks-try-tactic
Flip :: enum u8 {
	Block, Inline, X, Y,
}

@(private = "file", rodata)
flip_names := [Flip]string{.Block = "flip-block", .Inline = "flip-inline", .X = "flip-x", .Y = "flip-y"}

// What position-try-fallbacks can have. An empty text stands for `none`.
@(private)
fallbacks_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	if t := next_solid(&r); t.kind == .Ident && html.same(text_of(c, t.text), "none") {
		return {}, next_solid(&r).kind == .End
	}
	r.at = from
	for {
		_, _, is_last := option_read(&r) or_return
		if is_last {
			return span(from, to), true
		}
	}
}

// One of position-try-fallbacks: flips, or a position-area
@(private = "file")
option_read :: proc "contextless" (r: ^Reader) -> (flips: bit_set[Flip; u8], area: Area, is_last, ok: bool) {
	before := r^
	if flips, is_last, ok = flips_read(r); ok {
		return
	}
	r^ = before
	area, is_last, ok = area_read(r)
	return {}, area, is_last, ok
}

// Their shortest form, or nothing if there is no area in it, or no room.
@(private)
fallbacks_text :: proc "contextless" (c: ^Sheets, text: Span, is_computed: bool, into: []u8) -> string {
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	w := Writer{into = into}
	has_area := false
	for {
		from := r
		flips, area, is_last, ok := option_read(&r)
		if !ok {
			return ""
		}
		if flips == {} {
			has_area = true
			area_write(&w, area, is_computed)
		}
		for count := 0; flips != {}; count += 1 { // in the order of the sheet
			word := text_of(c, next_solid(&from).text)
			for name, flip in flip_names {
				if html.same(name, word) {
					flips -= {flip}
					write(&w, " " if count > 0 else "")
					write(&w, name)
				}
			}
		}
		if is_last {
			return written(&w) if has_area && !w.full else ""
		}
		write(&w, ", ")
	}
}

// https://drafts.csswg.org/css-anchor-position-1/#position-try-order-property
Try_Order :: enum u8 {
	Normal, Most_Width, Most_Height, Most_Block, Most_Inline,
}

@(private = "file", rodata)
order_names := [Try_Order]string {
	.Normal = "normal", .Most_Width = "most-width", .Most_Height = "most-height", .Most_Block = "most-block-size", .Most_Inline = "most-inline-size",
}

@(private = "file")
order_named :: proc "contextless" (word: string) -> (order: Try_Order, ok: bool) {
	for name, one in order_names {
		if html.same(name, word) {
			return one, true
		}
	}
	return
}

// What position-try-order can have. An empty text stands for `normal`.
@(private)
try_order_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Ident || next_solid(&r).kind != .End {
		return
	}
	order := order_named(text_of(c, t.text)) or_return
	return span(from, to) if order != .Normal else {}, true
}

try_order_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Try_Order {
	text := rare_of(c, s).try_order if s.rare != 0 else {}
	if text.count == 0 {
		return .Normal
	}
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	order, _ := order_named(text_of(c, next_solid(&r).text))
	return order
}

@(private = "file")
flips_read :: proc "contextless" (r: ^Reader) -> (flips: bit_set[Flip; u8], is_last, ok: bool) {
	for {
		t := next_solid(r)
		#partial switch t.kind {
		case .Ident:
			word, before := text_of(r.c, t.text), flips
			for name, flip in flip_names {
				if html.same(name, word) && flip not_in flips {
					flips += {flip}
				}
			}
			if flips == before {
				return
			}
		case .Comma: return flips, false, flips != {}
		case .End:   return flips, true, flips != {}
		case:        return
		}
	}
}

// One way to place a box
Option :: struct {
	flips:    [2]bool, // across and down
	has_area: bool, // instead of its position-area
	area:     Area,
}

// What to try for a box that does not fit, in the order of the sheet
fallbacks_of :: proc "contextless" (c: ^Sheets, s: ^Style, all: []Option, is_upright: bool) -> (count: int) {
	text := rare_of(c, s).fallbacks if s.rare != 0 else {}
	if text.count == 0 {
		return
	}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	for count < len(all) {
		flips, area, is_last, ok := option_read(&r)
		if !ok {
			break
		}
		across, down := Flip.Block if is_upright else .Inline, Flip.Inline if is_upright else .Block
		all[count] = { // twice is not at all
			flips = {(across in flips) != (.X in flips), (down in flips) != (.Y in flips)}, has_area = flips == {}, area = area,
		}
		count += 1
		if is_last {
			break
		}
	}
	return
}

// Keeps the text of a length, and gives the length without an anchor.
@(private)
anchored_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Lengths, text: Span, sizes: ^Sizes) {
	if r, ok := rare_make(c, s); ok {
		r.anchored[int(p)] = text
		c.has_anchored = true
	}
	anchored_apply(c, s, p, text, sizes, nil, nil)
}

// Works out all such lengths of a style. False if it has none.
anchors_apply :: proc "contextless" (c: ^Sheets, s: ^Style, find: Anchor_Find, user_ptr: rawptr) -> (has: bool) {
	if s.rare == 0 {
		return
	}
	sizes := sizes_of(c, s)
	for text, i in rare_of(c, s).anchored {
		if text.count > 0 {
			has = true
			anchored_apply(c, s, Lengths(i), text, &sizes, find, user_ptr)
		}
	}
	return
}

@(private = "file")
anchored_apply :: proc "contextless" (c: ^Sheets, s: ^Style, p: Lengths, text: Span, sizes: ^Sizes, find: Anchor_Find, user_ptr: rawptr) {
	used := c.used
	defer c.used = used
	anchors := Anchors{takes = {.Side, .Size}, decides = true, property = p, find = find, user_ptr = user_ptr}
	sizes.anchors = &anchors
	defer sizes.anchors = nil
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next_solid(&r)
	sum := function_read(&r, sizes, text_of(c, t.text), 0)
	if !sum.ok { // https://drafts.csswg.org/css-anchor-position-1/#anchor-valid: it is as if nobody had set it
		s.length[p] = c.styles[0].length[p]
		return
	}
	d := Decl{kind = .Percent, number = sum.percent, color = transmute(u32)sum.px}
	s.length[p] = length_make(c, &d, sizes)
	if p <= .Max_Height && sum.percent == 0 { // https://www.w3.org/TR/css-values-4/#calc-range
		s.length[p].px = max(sum.px, 0)
	}
}
