package layout

import "lib:web/css"
import "lib:web/html"

/*
Positioned boxes that go by where another element is. https://drafts.csswg.org/css-anchor-position-1/

An anchor has to have its place before the box that asks for it. All that is not positioned has, once the boxes in
Layout.waiting get theirs. Which of the positioned ones come first is said by `is_acceptable`, and one of those that is
still waiting is laid out when it is asked for.
*/

// An element that has an anchor-name
@(private)
Anchor :: struct {
	box:  u32, // its own, or the lines that it begins in
	item: u32, // if it is an inline element
}

@(private)
ANCHORS_MOST :: 1024 // our choice: those behind them cannot be found
@(private)
ANCHOR_DEPTH_MOST :: 16 // our choice, for the stack: anchors that wait for their own anchors

@(private = "file")
Asking :: struct {
	l:            ^Layout,
	box:          u32, // that is placed
	holder, item: u32, // see holder_of
	area:         Rect, // that it is placed in
	flipped:      [2]bool, // see anchors_use
	name:         string, // of the last anchor that was looked for
	rect:         Rect, // and where that is
	found:        bool,
	anchor:       u32, // its box
}

@(private)
anchors_note :: proc "contextless" (l: ^Layout) {
	l.anchor_count, l.anchor_depth = 0, 0
	if !l.c.has_anchored {
		return
	}
	for box in 1 ..< u32(l.box_count) {
		b := &l.boxes[box]
		if b.kind != .Lines {
			if b.node != 0 && is_anchor(l, b.style) {
				anchor_note(l, {box, 0})
			}
			continue
		}
		for item := b.item; item != 0; item = l.items[item].next {
			if i := &l.items[item]; i.kind == .Open && !i.again && is_anchor(l, i.style) {
				anchor_note(l, {box, item})
			}
		}
	}
}

@(private = "file")
is_anchor :: proc "contextless" (l: ^Layout, number: u32) -> bool {
	s := &l.c.styles[number]
	return s.rare != 0 && css.rare_of(l.c, s).anchor_name.count > 0
}

@(private = "file")
anchor_note :: proc "contextless" (l: ^Layout, anchor: Anchor) {
	if l.anchor_count < len(l.anchors) {
		l.anchors[l.anchor_count] = anchor
		l.anchor_count += 1
	}
}

// Works out the lengths of a box that go by an anchor, in the area that it is placed in. If that is flipped, all in it is seen
// in a mirror. A position-area gives it another area, and then `ok` is set.
@(private)
anchors_use :: proc "contextless" (l: ^Layout, box, holder, item: u32, area: Rect, option: css.Option) -> (part: Part, ok: bool) {
	l.boxes[box].in_part = false
	if !l.c.has_anchored {
		return
	}
	l.boxes[box].follows, l.boxes[box].along = 0, {}
	a := Asking{l = l, box = box, holder = holder, item = item, area = area, flipped = option.flips}
	if part, ok = part_find(&a, option); ok {
		a.area = part.area
		l.boxes[box].follows, l.boxes[box].along = a.anchor, {true, true}
	}
	l.boxes[box].in_part = ok
	if css.anchors_apply(l.c, style(l, box), answer, &a) {
		l.boxes[box].sized = false
	}
	return
}

// Where a position-area puts a box
@(private)
Part :: struct {
	area:   Rect, // on the page
	// In the mirror, if it is flipped, by axis:
	whole:  [2][2]f32, // from where to where the containing block is without it
	middle: [2]f32, // of the anchor
	lines:  [2][2]u8, // between which of the four lines it is: the containing block, the anchor, and the containing block again
}

// https://drafts.csswg.org/css-anchor-position-1/#resolving-spans
@(private = "file")
part_find :: proc "contextless" (a: ^Asking, option: css.Option) -> (part: Part, ok: bool) {
	l := a.l
	s := style(l, a.box)
	sides := option.area
	if !option.has_area {
		sides = css.area_of(l.c, s) or_return
	}
	name := css.anchor_default(l.c, s)
	if name == "" {
		return
	}
	r := anchor_find(a, name) or_return
	around := &l.c.styles[l.boxes[a.holder if a.holder != 0 else 1].style]
	first_x := false // whether the first of the two is the one across
	switch sides[0].axis {
	case .Side_X, .X: first_x = true
	case .Side_Y, .Y: // never the first: see css.Area
	case .Inline:     // nor is that
	case .Block, .Either: first_x = is_upright(s if sides[0].own else around)
	case .All, .Center:
		#partial switch sides[1].axis {
		case .Side_Y, .Y: first_x = true
		case:             first_x = is_upright(s if sides[1].own else around)
		}
	}
	from, size := [2]f32{a.area.x, a.area.y}, [2]f32{a.area.w, a.area.h}
	at, large := [2]f32{r.x, r.y}, [2]f32{r.w, r.h}
	begin, end: [2]f32
	for side, i in sides {
		is_x := (i == 0) == first_x
		axis := 0 if is_x else 1
		lines := [2]u8{0, 3}
		if side.axis == .Center {
			lines = {1, 2}
		} else if side.axis != .All {
			is_end := side.is_end
			if side.axis != .Side_X && side.axis != .Side_Y {
				is_end = is_end != begins_behind(s if side.own else around, is_x)
			}
			lines = {1 if side.spans else 2, 3} if is_end else {0, 2 if side.spans else 1}
		}
		part.lines[axis] = lines
		if a.flipped[axis] {
			lines = {3 - lines[1], 3 - lines[0]}
		}
		edges := [4]f32{min(from[axis], at[axis]), at[axis], at[axis] + large[axis], max(from[axis] + size[axis], at[axis] + large[axis])}
		begin[axis], end[axis] = edges[lines[0]], edges[lines[1]]
		part.whole[axis] = {from[axis], from[axis] + size[axis]}
		part.middle[axis] = at[axis] + large[axis] / 2
		if a.flipped[axis] {
			both := begin[axis] + end[axis]
			part.whole[axis] = {both - part.whole[axis][1], both - part.whole[axis][0]}
			part.middle[axis] = both - part.middle[axis]
		}
	}
	part.area = {begin.x, begin.y, end.x - begin.x, end.y - begin.y}
	return part, true
}

// Where a box of that size with its margins begins between its insets, if it has a position-area. What does not fit is moved
// back into the containing block. https://drafts.csswg.org/css-anchor-position-1/#position-area-alignment
@(private)
part_place :: proc "contextless" (l: ^Layout, box, holder: u32, part: ^Part, axis: int, room: [2]f32, size: f32, own: css.Word) -> f32 {
	around := &l.c.styles[l.boxes[holder if holder != 0 else 1].style]
	spare := room[1] - room[0] - size
	back := begins_behind(around, axis == 0)
	at := room[0]
	word := aligned(own, spare)
	#partial switch word {
	case .Auto, .Normal: // towards the anchor
		switch part.lines[axis] {
		case {0, 3}: at = part.middle[axis] - size / 2
		case {1, 2}: at += spare / 2
		case {0, 1}, {0, 2}: at += spare
		}
	case .Center: at += spare / 2
	case .Left:
	case .Right: at += spare
	case .Self_Start, .Self_End: at += spare if (word == .Self_End) != begins_behind(style(l, box), axis == 0) else 0
	case: at += spare if (word == .End || word == .Flex_End) != back else 0
	}
	if own == .Unsafe_Center || own == .Unsafe_End {
		return at
	}
	limit := room
	if spare < 0 {
		limit = {min(room[0], part.whole[axis][0]), max(room[1], part.whole[axis][1])}
	}
	if back {
		return min(max(at, limit[0]), limit[1] - size)
	}
	return max(min(at, limit[1] - size), limit[0])
}

@(private = "file")
answer :: proc "contextless" (user_ptr: rawptr, ask: ^css.Anchor_Ask) -> (px: f32, ok: bool) {
	a := (^Asking)(user_ptr)
	l := a.l
	s := style(l, a.box)
	name := ask.name if ask.name != "" else css.anchor_default(l.c, s)
	if name == "" {
		return
	}
	around := &l.c.styles[l.boxes[a.holder if a.holder != 0 else 1].style]
	is_x := true
	#partial switch ask.property {
	case .Height, .Min_Height, .Max_Height, .Top, .Bottom, .Margin_Top, .Margin_Bottom: is_x = false
	}
	if ask.is_size {
		r := anchor_find(a, name) or_return
		wide := is_x
		switch ask.size {
		case .Same:
		case .Width:       wide = true
		case .Height:      wide = false
		case .Block:       wide = is_upright(around)
		case .Inline:      wide = !is_upright(around)
		case .Self_Block:  wide = is_upright(s)
		case .Self_Inline: wide = !is_upright(s)
		}
		return r.w if wide else r.h, true
	}
	is_end := ask.property == .Right || ask.property == .Bottom
	part := f32(0) // of the way from the left to the right, or down
	switch ask.side {
	case .Left, .Right:
		if !is_x {
			return
		}
		part = 1 if ask.side == .Right else 0
	case .Top, .Bottom:
		if is_x {
			return
		}
		part = 1 if ask.side == .Bottom else 0
	case .Inside:  part = 1 if is_end else 0
	case .Outside: part = 0 if is_end else 1
	case .Part, .Start, .End, .Self_Start, .Self_End:
		is_own := ask.side == .Self_Start || ask.side == .Self_End
		part = ask.part / 100 if ask.side == .Part else 1 if ask.side == .End || ask.side == .Self_End else 0
		part = 1 - part if begins_behind(s if is_own else around, is_x) else part
	}
	r := anchor_find(a, name) or_return
	if name == css.anchor_default(l.c, s) { // only that one is followed
		b := &l.boxes[a.box]
		b.follows = a.anchor
		b.along[0 if is_x else 1] = true
	}
	if a.flipped.x {
		r.x = 2 * a.area.x + a.area.w - r.x - r.w
	}
	if a.flipped.y {
		r.y = 2 * a.area.y + a.area.h - r.y - r.h
	}
	if is_x {
		at := r.x + part * r.w
		return a.area.x + a.area.w - at if is_end else at - a.area.x, true
	}
	at := r.y + part * r.h
	return a.area.y + a.area.h - at if is_end else at - a.area.y, true
}

// Whether lines run down. Text never does that here, but the names of the sides go by it.
@(private)
is_upright :: proc "contextless" (s: ^css.Style) -> bool {
	return s.word[.Writing_Mode] != .Horizontal_Tb && s.word[.Writing_Mode] != .None_Such
}

// Whether the start is at the right, or at the bottom. https://www.w3.org/TR/css-writing-modes-4/#logical-to-physical
@(private)
begins_behind :: proc "contextless" (s: ^css.Style, is_x: bool) -> bool {
	mode := s.word[.Writing_Mode]
	switch {
	case !is_upright(s): return is_x && from_right(s)
	case is_x: return mode == .Vertical_Rl || mode == .Sideways_Rl
	}
	return from_right(s) != (mode == .Sideways_Lr)
}

// The last one with that name that is acceptable. https://drafts.csswg.org/css-anchor-position-1/#target
@(private = "file")
anchor_find :: proc "contextless" (a: ^Asking, name: string) -> (r: Rect, ok: bool) {
	if a.name == name {
		return a.rect, a.found
	}
	l := a.l
	a.name, a.found = name, false
	#reverse for anchor in l.anchors[:l.anchor_count] {
		b := &l.boxes[anchor.box]
		s := &l.c.styles[l.items[anchor.item].style if anchor.item != 0 else b.style]
		if !css.anchor_has_name(l.c, s, name) || !is_acceptable(a, anchor.box) {
			continue
		}
		// Names count in one tree. https://drafts.csswg.org/css-anchor-position-1/#anchor-name-property
		node := l.items[anchor.item].node if anchor.item != 0 else b.node
		if html.root_of(l.d, node) != html.root_of(l.d, l.boxes[a.box].node) || !is_ready(l, anchor.box) {
			continue
		}
		a.rect, a.found = anchor_place(a, anchor)
		a.anchor = anchor.box
		return a.rect, a.found
	}
	return
}

// Whether a box is laid out before the one that asks: it is in the same containing block, and what holds it in there is
// not positioned, or stands in front. https://drafts.csswg.org/css-anchor-position-1/#acceptable-anchor-element
@(private = "file")
is_acceptable :: proc "contextless" (a: ^Asking, box: u32) -> bool {
	l := a.l
	last := u32(0)
	for at := box; at != a.holder; {
		if at == 0 || at == a.box {
			return false
		}
		last = at
		if l.boxes[at].out {
			at, _ = holder_of(l, at)
		} else {
			at = l.boxes[at].parent
		}
	}
	return last != 0 && (!l.boxes[last].out || last < a.box)
}

// Gives a box its place if it, or one around it, still waits for that.
@(private = "file")
is_ready :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for {
		outer := u32(0)
		for at := box; at != 0; at = l.boxes[at].parent {
			if l.boxes[at].out && !l.boxes[at].placed {
				outer = at
			}
		}
		if outer == 0 {
			return true
		}
		if b := &l.boxes[outer]; !b.waits || b.placing || l.anchor_depth == ANCHOR_DEPTH_MOST {
			return false
		}
		l.anchor_depth += 1
		waiting_lay(l, outer)
		l.anchor_depth -= 1
	}
}

// The border box of an anchor, on the page. What moves the containing block moves both, so that does not count. Columns that this
// one is in do not count either, as the box that asks is cut by them as well.
@(private = "file")
anchor_place :: proc "contextless" (a: ^Asking, anchor: Anchor) -> (r: Rect, ok: bool) {
	l := a.l
	if anchor.item == 0 {
		b := &l.boxes[anchor.box]
		r = rect_place(l, anchor.box, {0, 0, b.w, b.h}, false, 0, a.holder, a.item)
		ok = true
	} else {
		r, ok = inline_place(a, anchor)
	}
	if a.holder != 0 {
		x, y := page_place(l, a.holder)
		r.x += x
		r.y += y
		if a.item != 0 {
			dx, dy := moved_by(l, a.item, a.holder)
			r.x -= dx
			r.y -= dy
		}
	}
	return
}

// Around all pieces of an inline element
@(private = "file")
inline_place :: proc "contextless" (a: ^Asking, anchor: Anchor) -> (r: Rect, ok: bool) {
	l := a.l
	item := &l.items[anchor.item]
	right, bottom: f32
	for box := anchor.box; box != 0; box = l.boxes[box].next {
		b := &l.boxes[box]
		if b.kind != .Lines {
			continue
		}
		dx, dy := moved_by(l, anchor.item, b.parent)
		for &frag in l.frags[b.frag_first:][:b.frag_count] {
			if frag.kind != .Back || frag.node != item.node || frag.style != item.style {
				continue
			}
			one := rect_place(l, box, {frag.x, frag.y, frag.w, frag.h}, true, frag.top + frag.pushed, a.holder, a.item)
			x, y := one.x + dx, one.y + dy
			if !ok {
				r.x, r.y, right, bottom, ok = x, y, x + frag.w, y + frag.h, true
			}
			r.x, r.y = min(r.x, x), min(r.y, y)
			right, bottom = max(right, x + frag.w), max(bottom, y + frag.h)
		}
	}
	r.w, r.h = right - r.x, bottom - r.y
	return
}
