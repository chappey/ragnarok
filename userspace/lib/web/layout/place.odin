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
		if b := &l.boxes[at]; b.node == id && b.style == l.d.nodes[id].user && b.kind != .Lines {
			l.last_found = at
			return at, steps
		}
		at = at + 1 if at + 1 < count else 1
		if at == start {
			return 0, steps
		}
	}
}

// The border box in the coordinates of the layout, and the frame that it is in
box_place :: proc "contextless" (l: ^Layout, box: u32) -> (r: Rect, frame: u16) {
	r.w, r.h = l.boxes[box].w, l.boxes[box].h
	held, holder := false, u32(0) // by a box around some columns: then these do not count
	for at := box; at != 0; at = l.boxes[at].parent {
		if held && at == holder {
			held = false
		}
		if l.strip_count > 1 && at != box && l.boxes[at].strip != 0 && !held {
			r = rect_out(l, l.boxes[at].strip, r)
		}
		if l.strip_count > 1 && l.boxes[at].out && !held {
			holder, _ = holder_of(l, at)
			held = true
		}
		b := &l.boxes[at]
		r.x += b.x
		r.y += b.y + b.raised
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
			r.x += dx
			r.y += dy
		}
	}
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
		p.over = true
		r, frame = box_place(l, p.box)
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
		base, from, to: f32
		for p.frag < b.frag_count {
			f := &l.frags[b.frag_first + p.frag]
			p.steps += 1
			if f.kind == .Back && f.box == 0 || f.kind == .Text && f.text == "" || !is_of(l, f.above, p) {
				p.frag += 1
				continue
			}
			y := f.y + f.h if f.box != 0 else f.y + f.ascent
			if ok && (f.x < to - 1 && f.box == 0 && abs(y - base) > 1 || f.x < from) { // that is the next line
				break
			}
			if !ok {
				dx, dy := moved_by(l, f.above, b.parent)
				place, _ := box_place(l, p.box)
				r.x, r.y = place.x + dx, place.y + dy
				from, base, ok = f.x, y, true
			} else if f.box == 0 {
				base = y
			}
			to = max(to, f.x + f.w)
			p.frag += 1
		}
		if ok {
			_, frame = box_place(l, p.box)
			ascent, descent := l.metrics(l.user_ptr, s)
			left, right, _, _ := inline_edges(s, l.boxes[b.parent].w)
			top := length(s.length[.Padding_Top], b.w) + s.length[.Border_Top_Width].px
			bottom := length(s.length[.Padding_Bottom], b.w) + s.length[.Border_Bottom_Width].px
			r = {r.x + from - left, r.y + base - ascent - top, to - from + left + right, ascent + descent + top + bottom}
			return
		}
	}
	p.over = true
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

/*
How far what is in a box reaches from its padding edge, also if nothing of it can be seen. A script opens a box by this,
whose height is 0 until then. https://drafts.csswg.org/cssom-view/#dom-element-scrollwidth
*/
extent_of :: proc "contextless" (l: ^Layout, box: u32) -> (w, h: f32, steps: int) {
	s := style(l, box)
	b := &l.boxes[box]
	left, top := s.length[.Border_Left_Width].px, s.length[.Border_Top_Width].px
	w, h = max(b.w - left - s.length[.Border_Right_Width].px, 0), max(b.h - top - s.length[.Border_Bottom_Width].px, 0)
	below := b.pad[.Bottom] - s.length[.Border_Bottom_Width].px
	x, y := -left, -top
	is_open :: proc "contextless" (l: ^Layout, box: u32) -> bool {
		s := style(l, box)
		return l.boxes[box].kind == .Lines || s.word[.Overflow_X] == .Visible && s.word[.Overflow_Y] == .Visible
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
			w = max(w, x + k.w)
			more := below if !k.out else 0
			if k.parent == box && !k.out {
				more += max(k.margin[.Bottom], 0)
			}
			if k.h > 0 {
				h = max(h, y + k.h + more)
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
