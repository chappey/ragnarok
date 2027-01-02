#+vet !unused-procedures
package layout

import "lib:web/css"
import "lib:web/html"

/*
Where an element is, for scripts: https://drafts.csswg.org/cssom-view/#extension-to-the-element-interface
What is drawn does not tell, as it leaves out what is hidden or see-through, so this goes by the boxes.
*/

// The box of an element, or 0 if it has none: it is not shown, or it is a part of lines. Scripts mostly ask for one element
// after the other in the order of the page, and so are the boxes: it goes on from the last one. `steps`: what it has cost
box_of :: proc "contextless" (l: ^Layout, id: Id) -> (box: u32, steps: int) {
	count := u32(l.box_count)
	if id == 0 || count < 2 || l.d.nodes[id].user == 0 || l.c.styles[l.d.nodes[id].user].word[.Display] == .None {
		return
	}
	start := l.last_found if l.last_found > 0 && l.last_found < count else 1
	at := start
	for {
		steps += 1
		if b := &l.boxes[at]; b.node == id && (b.style == l.d.nodes[id].user || b.plain != 0 && b.plain == l.d.nodes[id].user) && b.kind != .Lines {
			l.last_found = at
			return at, steps
		}
		at = at + 1 if at + 1 < count else 1
		if at == start {
			return 0, steps
		}
	}
}

// The border box in the coordinates of the layout, and the frame that it is in. `piece`: see rect_place.
box_place :: proc "contextless" (l: ^Layout, box: u32, piece: ^u32 = nil) -> (r: Rect, frame: u16) {
	r = rect_place(l, box, {0, 0, l.boxes[box].w, l.boxes[box].h}, false, 0, piece = piece)
	at := box
	for at != 0 && !l.boxes[at].is_shown {
		at = l.boxes[at].parent
	}
	frame = l.boxes[at].frame
	if at == box && inner_frame(l, box) != 0 {
		frame = l.frames[frame].outer
	}
	return
}

// Where a rectangle in a box is on the page, or from the corner of `stop`, which is around it. With `stop_item`, columns of `stop`
// itself do not count. If columns cut it, that is the rectangle around all parts, or with `piece` only the part in that slice, where
// 0 is the first one. Then `piece` is the slice of the next part, or 0. `whole`: it is not cut, and is where something at `line` is.
@(private)
rect_place :: proc "contextless" (l: ^Layout, box: u32, rect: Rect, whole: bool, line: f32, stop := u32(0), stop_item := u32(0), piece: ^u32 = nil) -> (r: Rect) {
	r = rect
	whole, line, piece := whole, line, piece
	by_x, by_y: f32 // each part is moved by itself
	held, holder, item := false, u32(0), u32(0) // by a box around some columns: then these do not count
	for at := box; at != 0; at = l.boxes[at].parent {
		b := &l.boxes[at]
		if l.strip_count > 1 {
			is_beside := held && (at != holder || item == 0) // what a box with columns holds itself does not stand in them
			held &&= at != holder
			if at != box && b.strip != 0 && l.strips[b.strip].first != 0 && !is_beside && (at != stop || stop_item == 0) {
				r, line = rect_out(l, b.strip, r, whole, line, piece)
				r.x += by_x
				r.y += by_y
				by_x, by_y = 0, 0
				whole ||= piece != nil
				piece = nil
			}
		}
		if at == stop {
			break
		}
		if l.strip_count > 1 && b.out && !held {
			holder, item = holder_of(l, at)
			held = true
		}
		whole ||= b.whole
		line = b.y if b.whole else line + b.y
		r.x += b.x
		r.y += b.y
		by_y += b.raised
		if b.kind == .Lines { // as in box_begin
			continue
		}
		if s := style(l, at); b.item != 0 || s.word[.Position] == .Relative {
			around := l.boxes[b.parent].parent if l.boxes[b.parent].kind == .Lines else b.parent
			dx, dy := moved_by(l, b.item, around)
			if s.word[.Position] == .Relative {
				x, y := relative_by(l, s, around)
				dx, dy = dx + x, dy + y
			}
			by_x += dx
			by_y += dy
		}
	}
	if piece != nil {
		piece^ = 0
	}
	r.x += by_x
	r.y += by_y
	return
}
// The frame that a box makes for what is in it, if that can be scrolled at least by a script, or 0
inner_frame :: proc "contextless" (l: ^Layout, box: u32) -> u16 {
	b := &l.boxes[box]
	f := &l.frames[b.frame]
	return b.frame if b.is_shown && b.frame != 0 && b.node != 0 && f.node == b.node && (f.kind == .Cut || f.kind == .Scroll) else 0
}

// The pieces of an element, one for each line that it is in, or its box
Parts :: struct {
	id:    Id,
	style: u32,
	box:   u32, // the only one, or where to go on
	frag:  u32,
	alone, over: bool,
	slice: u32, // where to go on with the only one, if columns cut it
	steps: int,
}

parts_of :: proc "contextless" (l: ^Layout, id: Id) -> (p: Parts) {
	p.id = id
	p.box, p.steps = box_of(l, id)
	p.alone = p.box != 0
	p.style = l.d.nodes[id].user if id != 0 else 0
	p.over = p.style == 0 || !p.alone && l.c.styles[p.style].word[.Display] != .Inline
	p.box = max(p.box, 1)
	return
}

@(private)
is_of :: proc "contextless" (l: ^Layout, item: u32, p: ^Parts) -> bool {
	for at := item; at != 0; at = l.items[at].above {
		p.steps += 1
		if l.items[at].node == p.id && l.items[at].style == p.style {
			return true
		}
	}
	return false
}

part_next :: proc "contextless" (l: ^Layout, p: ^Parts) -> (r: Rect, frame: u16, ok: bool) {
	if p.over {
		return
	}
	if p.alone {
		r, frame = box_place(l, p.box, &p.slice)
		p.over = p.slice == 0
		return r, frame, true
	}
	s := &l.c.styles[p.style]
	for ; int(p.box) < l.box_count; p.box, p.frag = p.box + 1, 0 {
		b := &l.boxes[p.box]
		p.steps += 1
		if b.kind != .Lines {
			if b.item != 0 && !b.floats && !b.out && l.boxes[b.parent].kind != .Lines && is_of(l, b.item, p) { // a block in an inline element
				r, frame = box_place(l, p.box)
				p.box += 1
				return r, frame, true
			}
			continue
		}
		if b.axes.down {
			if r, frame, ok = part_down(l, p); ok {
				return
			}
			continue
		}
		base, from, to, line: f32
		dx, dy: f32
		own: f32 // the baseline of its own text: what is in an element inside of it can be higher or lower
		has_own := false
		in_note := l.d.nodes[p.id].user != 0 && l.c.styles[l.d.nodes[p.id].user].ruby == .Notes // else what is over the text of an element is not in its box
		for p.frag < b.frag_count {
			f := &l.frags[b.frag_first + p.frag]
			p.steps += 1
			note := note_of(l, f.part) if f.part != 0 && !in_note else 0
			for note != 0 && !(l.items[note].base != 0 && is_of(l, l.items[note].above, p)) { // or in one that is in it
				note = note_of(l, f.part, note)
			}
			if f.kind == .Back && f.box == 0 || f.kind == .Text && f.text == "" || !is_of(l, f.above, p) || note != 0 {
				p.frag += 1
				continue
			}
			y := f.y + f.h if f.box != 0 else f.y + f.ascent
			if ok && (f.x < to - 1 && f.box == 0 && abs(y - base) > 1 || f.x < from) { // that is the next line
				break
			}
			if !ok {
				dx, dy = moved_by(l, f.above, b.parent)
				line = f.top + f.over + f.pushed
				from, base, ok = f.x, y, true
			} else if f.box == 0 {
				base = y
			}
			if at := &l.items[f.above]; f.box == 0 && at.node == p.id && at.style == p.style {
				own, has_own = y, true
			}
			to = max(to, f.x + f.w)
			p.frag += 1
		}
		if ok {
			base = own if has_own else base
			_, frame = box_place(l, p.box)
			ascent, descent := l.metrics(l.user_ptr, s)
			left, right, _, _ := inline_edges(s, l.boxes[b.parent].w)
			top := length(s.length[.Padding_Top], b.w) + s.length[.Border_Top_Width].px
			bottom := length(s.length[.Padding_Bottom], b.w) + s.length[.Border_Bottom_Width].px
			r = rect_place(l, p.box, {from - left, base - ascent - top, to - from + left + right, ascent + descent + top + bottom}, true, line)
			r.x += dx
			r.y += dy
			return
		}
	}
	p.over = true
	return
}

// The next part of an element in lines that run down: its box in one of them, or what its texts take there if it is not drawn
@(private = "file")
part_down :: proc "contextless" (l: ^Layout, p: ^Parts) -> (r: Rect, frame: u16, ok: bool) {
	b := &l.boxes[p.box]
	dx, dy: f32
	is_box := false
	for ; p.frag < b.frag_count; p.frag += 1 {
		f := &l.frags[b.frag_first + p.frag]
		p.steps += 1
		if f.kind == .Back && f.node == p.id && f.style == p.style {
			if !ok {
				r, ok, is_box = {f.x, f.y, f.w, f.h}, true, true
				dx, dy = moved_by(l, f.above, b.parent)
				continue
			}
			break
		}
		if is_box || f.kind != .Text || f.text == "" || !is_of(l, f.above, p) {
			continue
		}
		if !ok {
			r, ok = {f.x, f.y, f.w, f.h}, true
			dx, dy = moved_by(l, f.above, b.parent)
			continue
		}
		if f.x >= r.x + r.w || f.x + f.w <= r.x { // that is the next line
			break
		}
		x, y := min(r.x, f.x), min(r.y, f.y)
		r = {x, y, max(r.x + r.w, f.x + f.w) - x, max(r.y + r.h, f.y + f.h) - y}
	}
	if ok {
		_, frame = box_place(l, p.box)
		r = rect_place(l, p.box, r, true, r.y)
		r.x, r.y = r.x + dx, r.y + dy
	}
	return
}

// The box that an element is laid out in, whether it has one itself, which is `box`, or is a part of lines. 0 is the window.
@(private)
around_of :: proc "contextless" (l: ^Layout, id: Id, box: u32) -> (around: u32, steps: int, ok: bool) {
	if box != 0 {
		around = l.boxes[box].parent
		return l.boxes[around].parent if l.boxes[around].kind == .Lines else around, 0, true
	}
	for at := id; at != 0 && l.d.nodes[at].user != 0; at = html.flat_parent(l.d, at) {
		steps += 1
		if display := l.c.styles[l.d.nodes[at].user].word[.Display]; display != .Inline && (display != .Contents || at == id) {
			more: int
			around, more = box_of(l, at)
			return around, steps + more, around != 0
		}
	}
	return
}

// What `top` and the others of a positioned element come to, in the order of css.Side. Not `ok`: they are as in its style.
// https://drafts.csswg.org/cssom/#resolved-value-special-case-property-like-top
insets_of :: proc "contextless" (l: ^Layout, id: Id) -> (insets: [css.Side]css.Len, steps: int, ok: bool) {
	if id == 0 || l.d.nodes[id].user == 0 {
		return
	}
	s := &l.c.styles[l.d.nodes[id].user]
	position := s.word[.Position]
	if position == .Static {
		return
	}
	box: u32
	box, steps = box_of(l, id)
	w, h: f32
	other: [css.Side]f32 // what one that is auto comes to
	flipped: [2]bool // and then the others do as well
	if position == .Absolute || position == .Fixed {
		b := &l.boxes[box]
		if box == 0 || !b.waits {
			return
		}
		x, y := page_place(l, box)
		w, h, flipped = b.least, b.most, b.flipped
		other = {
			.Top    = y - b.margin[.Top] - b.base,
			.Right  = b.flexed + w - x - b.w - b.margin[.Right],
			.Bottom = b.base + h - y - b.h - b.margin[.Bottom],
			.Left   = x - b.margin[.Left] - b.flexed,
		}
		other = {} if b.in_part else other
	} else {
		around, more, has := around_of(l, id, box)
		steps += more
		if !has {
			return
		}
		if position == .Sticky { // of the box that it stays in sight of
			for around != 0 {
				b, a := &l.boxes[around], style(l, around)
				if b.kind != .Lines && b.node != l.d.html && b.node != l.d.body && (scrolls(a.word[.Overflow_X]) || scrolls(a.word[.Overflow_Y])) {
					break
				}
				around = b.parent
				steps += 1
			}
		} else {
			x, y := relative_by(l, s, around)
			other = {.Top = y, .Right = -x, .Bottom = -y, .Left = x}
		}
		w, h = inside_of(l, around)
		if position == .Relative && around != 0 && is_auto(style(l, around).length[.Height]) {
			h = -1
		}
	}
	for &inset, side in insets {
		v := s.length[css.Lengths(int(css.Lengths.Top) + int(side))]
		value, is_known := height_of(v, h if side == .Top || side == .Bottom else w)
		is_flipped := flipped.y if side == .Top || side == .Bottom else flipped.x
		switch {
		case is_known && !is_flipped: inset = {px = value}
		case position == .Sticky: inset = v
		case: inset = {px = other[side]}
		}
	}
	return insets, steps, true
}

// On which axes a box begins to be scrolled at its right or its bottom, as what is in it goes on to the left or to the top
// https://www.w3.org/TR/css-overflow-3/#scroll-origin
@(private)
scrolls_back :: proc "contextless" (l: ^Layout, box: u32) -> [2]bool {
	b := &l.boxes[box]
	back := b.axes.back
	if b.kind == .Flex {
		f := flex_new(l, box)
		// Its own axes may have changed places with those of the page
		main := 0 if f.is_row else 1
		back[main] = back[main] != f.backwards
		back[1 - main] = back[1 - main] != f.upside
	}
	return back
}

/*
How far what is in a box reaches from its padding edge, also if nothing of it can be seen. A script opens a box by this,
whose height is 0 until then. What is in its flow takes its margins and the padding of the box with it.
https://drafts.csswg.org/cssom-view/#dom-element-scrollwidth
*/
extent_of :: proc "contextless" (l: ^Layout, box: u32) -> (w, h: f32, steps: int) {
	s := style(l, box)
	b := &l.boxes[box]
	left, top := s.length[.Border_Left_Width].px, s.length[.Border_Top_Width].px
	w, h = max(b.w - left - s.length[.Border_Right_Width].px, 0), max(b.h - top - s.length[.Border_Bottom_Width].px, 0)
	room := [2]f32{w, h}
	back := scrolls_back(l, box)
	before := [2]f32{b.pad[.Left] - left, b.pad[.Top] - top}
	behind := [2]f32{b.pad[.Right] - s.length[.Border_Right_Width].px, b.pad[.Bottom] - s.length[.Border_Bottom_Width].px}
	x, y := -left, -top
	// The last margin in a box goes through its end. https://www.w3.org/TR/CSS22/box.html#collapsing-margins
	lets_out := b.kind == .Block && b.pad[.Bottom] == 0 && is_auto(s.length[.Height]) && !is_apart(l, box)
	is_open :: proc "contextless" (l: ^Layout, box: u32) -> bool {
		s := style(l, box)
		return l.boxes[box].kind == .Lines || s.word[.Overflow_X] == .Visible && s.word[.Overflow_Y] == .Visible
	}
	// How far something reaches on one axis, from the edge where the box begins to be scrolled
	reach :: proc "contextless" (from, to, room: f32, back: bool) -> f32 {
		return room - from if back else to
	}
	for at := b.first; at != 0; {
		k := &l.boxes[at]
		steps += 1
		x += k.x
		y += k.y
		counts := true
		if k.out && k.kind != .Lines {
			holder, _ := holder_of(l, at)
			counts = holder != 0 && l.boxes[holder].depth >= b.depth
		}
		if counts {
			w = max(w, reach(x, x + k.w, room.x, back.x))
			if k.h > 0 {
				h = max(h, reach(y, y + k.h, room.y, back.y))
			}
			if !k.out && (k.parent == box || l.boxes[k.parent].kind == .Lines && l.boxes[k.parent].parent == box) {
				m := k.margin
				if lets_out {
					m[.Bottom] = 0
				}
				w = max(w, reach(x - m[.Left] - before.x, x + k.w + m[.Right] + behind.x, room.x, back.x))
				if k.h > 0 {
					h = max(h, reach(y - m[.Top] - before.y, y + k.h + m[.Bottom] + behind.y, room.y, back.y))
				}
			}
			if k.first != 0 && is_open(l, at) {
				at = k.first
				continue
			}
		}
		for at != 0 {
			x -= l.boxes[at].x
			y -= l.boxes[at].y
			if next := l.boxes[at].next; next != 0 {
				at = next
				break
			}
			at = l.boxes[at].parent
			if at == box {
				return
			}
		}
	}
	return
}
