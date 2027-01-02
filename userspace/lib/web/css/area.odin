#+vet !unused-procedures
package css

import "lib:web/html"

/*
position-area: which of the nine parts that the edges of an anchor cut its containing block into a box is placed in.
https://drafts.csswg.org/css-anchor-position-1/#position-area

What they are on the page is worked out by lib:web/layout/anchor.odin.
*/

Area_Axis :: enum u8 {
	All, Center, // of any axis
	Side_X, Side_Y, // left and right, top and bottom
	X, Y, Block, Inline,
	Either, // the first is the block axis, and the second the inline one
}

// What one of the two keywords says
Area_Side :: struct {
	axis:   Area_Axis,
	spans:  bool, // with the part in the middle
	own:    bool, // by the direction of the box itself, and not of its containing block
	is_end: bool,
}

// Both of them, in the order in which they are written out
Area :: [2]Area_Side

@(private = "file", rodata)
axis_names := [Area_Axis]string{.All = "span-all", .Center = "center", .Side_X = "", .Side_Y = "", .X = "x-", .Y = "y-", .Block = "block-", .Inline = "inline-", .Either = ""}

@(private = "file")
AREA_ACROSS :: bit_set[Area_Axis; u16]{.Side_X, .X}
@(private = "file")
AREA_DOWN   :: bit_set[Area_Axis; u16]{.Side_Y, .Y}
@(private = "file")
AREA_ANY    :: bit_set[Area_Axis; u16]{.All, .Center}
@(private = "file")
AREA_LOOSE  :: bit_set[Area_Axis; u16]{.All, .Center, .Either} // no axis without the other keyword

@(private = "file")
without :: proc "contextless" (word: ^string, before: string) -> bool {
	if len(word) < len(before) || !html.same(word[:len(before)], before) {
		return false
	}
	word^ = word[len(before):]
	return true
}

@(private = "file")
side_read :: proc "contextless" (word: string) -> (side: Area_Side, ok: bool) {
	for axis in AREA_ANY {
		if html.same(word, axis_names[axis]) {
			return {axis = axis}, true
		}
	}
	rest := word
	side.spans = without(&rest, "span-")
	side.own = without(&rest, "self-")
	side.axis = .Either
	for axis in Area_Axis.X ..= Area_Axis.Inline {
		if without(&rest, axis_names[axis]) {
			side.axis = axis
			break
		}
	}
	switch {
	case html.same(rest, "start"): return side, true
	case html.same(rest, "end"):   side.is_end = true; return side, true
	}
	if side.own || side.axis != .Either {
		return
	}
	switch {
	case html.same(rest, "left"):   side.axis = .Side_X
	case html.same(rest, "right"):  side.axis, side.is_end = .Side_X, true
	case html.same(rest, "top"):    side.axis = .Side_Y
	case html.same(rest, "bottom"): side.axis, side.is_end = .Side_Y, true
	case: return
	}
	return side, true
}

// Whether the two can stand together
@(private = "file")
sides_fit :: proc "contextless" (a, b: Area_Side) -> bool {
	switch {
	case a.axis in AREA_ANY || b.axis in AREA_ANY: return true
	case a.axis in AREA_ACROSS: return b.axis in AREA_DOWN
	case a.axis in AREA_DOWN:   return b.axis in AREA_ACROSS
	case a.own != b.own:        return false
	case a.axis == .Block:      return b.axis == .Inline
	case a.axis == .Inline:     return b.axis == .Block
	}
	return b.axis == .Either
}

// Up to the end, or with the comma behind it. Not `ok`: that is no area. `none` is none either.
@(private)
area_read :: proc "contextless" (r: ^Reader) -> (area: Area, is_last, ok: bool) {
	c := r.c
	t := next_solid(r)
	if t.kind != .Ident {
		return
	}
	area[0] = side_read(text_of(c, t.text)) or_return
	t = next_solid(r)
	#partial switch t.kind {
	case .End, .Comma: // the other one is the same if it can be, and span-all if not
		area[1] = area[0] if area[0].axis in AREA_ANY || area[0].axis == .Either else {axis = .All}
	case .Ident:
		area[1] = side_read(text_of(c, t.text)) or_return
		t = next_solid(r)
		if t.kind != .End && t.kind != .Comma || !sides_fit(area[0], area[1]) {
			return
		}
	case: return
	}
	FIRST  :: AREA_ACROSS + {.Block}
	SECOND :: AREA_DOWN + {.Inline}
	if area[0].axis in SECOND || area[1].axis in FIRST {
		area = {area[1], area[0]}
	}
	return area, t.kind == .End, true
}

// What position-area can have. An empty text stands for `none`.
@(private)
area_check :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	if t := next_solid(&r); t.kind == .Ident && html.same(text_of(c, t.text), "none") {
		return {}, next_solid(&r).kind == .End
	}
	r.at = from
	_, is_last := area_read(&r) or_return
	return span(from, to), is_last
}

// The area that a style asks for
area_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> (area: Area, ok: bool) {
	if s.rare == 0 {
		return
	}
	text := rare_of(c, s).area
	if text.count == 0 {
		return
	}
	used := c.used // an escape in a word can take some
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	area, _, ok = area_read(&r)
	return
}

@(private)
AREA_BYTES :: 64 // two of the longest keywords, and what is between them

// The shortest way to write an area, or nothing if it is none. Computed, the axes are left out where the order says them.
// https://drafts.csswg.org/css-anchor-position-1/#position-area-computed
@(private)
area_text :: proc "contextless" (c: ^Sheets, text: Span, is_computed: bool, into: ^[AREA_BYTES]u8) -> string {
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	area, _, ok := area_read(&r)
	if !ok {
		return ""
	}
	w := Writer{into = into[:]}
	area_write(&w, area, is_computed)
	return written(&w)
}

@(private)
area_write :: proc "contextless" (w: ^Writer, area: Area, is_computed: bool) {
	area := area
	if is_computed {
		has_all := area[0].axis == .All || area[1].axis == .All
		for &side, i in area {
			#partial switch side.axis {
			case .Either:         side.axis = (.Block if i == 0 else .Inline) if has_all else .Either
			case .Block, .Inline: side.axis = side.axis if has_all else .Either
			}
		}
	}
	switch {
	case area[0] == area[1]: side_write(w, area[0])
	case area[0].axis == .All && area[1].axis not_in AREA_LOOSE: side_write(w, area[1])
	case area[1].axis == .All && area[0].axis not_in AREA_LOOSE: side_write(w, area[0])
	case:
		side_write(w, area[0])
		write(w, " ")
		side_write(w, area[1])
	}
}

@(private = "file")
side_write :: proc "contextless" (w: ^Writer, side: Area_Side) {
	if side.spans {
		write(w, "span-")
	}
	if side.own {
		write(w, "self-")
	}
	write(w, axis_names[side.axis])
	#partial switch side.axis {
	case .All, .Center:
	case .Side_X: write(w, "right" if side.is_end else "left")
	case .Side_Y: write(w, "bottom" if side.is_end else "top")
	case:         write(w, "end" if side.is_end else "start")
	}
}
