package layout

import "lib:css"

// Blocks one below the other, with floats. https://www.w3.org/TR/CSS22/visuren.html#normal-flow

// A block formatting context: https://www.w3.org/TR/CSS22/visuren.html#block-formatting
// Its coordinates begin at the corner of the content of the box that made it.
@(private)
Flow :: struct {
	y:          f32, // where the last box ended
	more, less: f32, // the margins since then, largest and most negative. They collapse
	committed:  bool, // a box has begun since this was cleared
	at:         f32, // where
	floats:     int, // the first of its floats
	width:      f32,
}

// https://www.w3.org/TR/CSS22/box.html#collapsing-margins
@(private)
margin_add :: proc "contextless" (f: ^Flow, margin: f32) {
	if margin >= 0 {
		f.more = max(f.more, margin)
	} else {
		f.less = min(f.less, margin)
	}
}

@(private)
commit :: proc "contextless" (f: ^Flow) -> f32 {
	f.y += f.more + f.less
	f.more, f.less = 0, 0
	if !f.committed {
		f.committed, f.at = true, f.y
	}
	return f.y
}

// Whether a box keeps its floats and margins to itself
@(private)
is_apart :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	s := style(l, box)
	return b.kind != .Block && b.kind != .Lines || s.word[.Overflow_X] != .Visible || s.word[.Overflow_Y] != .Visible ||
		s.word[.Display] == .Flow_Root || b.floats || b.out || b.has_legend || contains(l, b) != .None
}

// Lays out a box whose width is `w`, or is to be found in `around`, as if it was the only one. Its place is not set.
@(private)
lay_alone :: proc "contextless" (l: ^Layout, box: u32, around: f32, w := f32(-1), h := f32(-1), height_around := f32(-1)) {
	b := &l.boxes[box]
	l.laid += 1
	edges_make(l, box, around)
	w := w
	if w < 0 {
		ok: bool
		w, ok = width_from(l, box, .Width, around)
		if !ok {
			w, ok = width_ratio(l, box, h, height_around, around)
		}
		if !ok {
			w = around - across(b.margin)
			if b.floats || b.out || b.line_wide || b.kind == .Table {
				w = shrink(l, box, w)
			}
		}
		w = width_limit(l, box, w, around)
	}
	b.w = w
	#partial switch b.kind {
	case .Picture, .Control:
		pw, ph := picture_measure(l, box, around, height_around)
		b.w, b.h = pw, ph
		if h >= 0 {
			b.h = h
		}
		return
	case .Table:
		table_lay(l, box, h)
		return
	case .Flex:
		flex_lay(l, box, h, height_around)
		return
	case .Grid:
		if grid_lay(l, box, h, height_around) {
			return
		} // without room for its tracks, it is a block
	}
	known, is_known := height_from(l, box, .Height, height_around)
	if h >= 0 {
		known, is_known = h, true
	}
	gives := false
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, w), true
		gives = height_gives(l, box)
	}
	if is_known && h < 0 {
		known = height_limit(l, box, known, height_around)
	}
	if b.has_legend { // https://html.spec.whatwg.org/multipage/rendering.html#the-fieldset-and-legend-elements
		legend := b.first
		k := &l.boxes[legend]
		lay_alone(l, legend, w - across(b.pad), shrink(l, legend, w - across(b.pad)))
		border := s_top(l, box)
		k.x, k.y = b.pad[.Left] + k.margin[.Left], 0
		if k.h > border {
			b.above = (k.h - border) / 2
			b.pad[.Top] += k.h - border
		}
	}
	f := Flow{floats = l.float_count, width = w - across(b.pad)}
	inside := max(known - upright(b.pad), 0) if is_known else f32(-1)
	if b.node == l.d.html && b.node != 0 {
		inside = l.height // https://www.w3.org/TR/CSS22/visudet.html#containing-block-details
	}
	children_lay(l, box, &f, 0, f.width, inside, true)
	commit(&f)
	bottom := f.y
	for one in l.floats[f.floats:l.float_count] { // https://www.w3.org/TR/CSS22/visudet.html#root-height
		bottom = max(bottom, one.y1)
	}
	l.float_count = f.floats
	if contains(l, b) == .Both {
		bottom = 0
	}
	b.h = known if is_known else bottom + upright(b.pad)
	if gives {
		b.h = max(b.h, bottom + upright(b.pad))
	}
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
}

@(private)
s_top :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	return style(l, box).length[.Border_Top_Width].px
}

// The boxes in a box, whose content begins at `x` in the flow. Their places are from the corner of the parent, but for
// `y`, which is in the flow until the parent knows where it is itself.
@(private)
children_lay :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, x, w, inside: f32, alone := false) {
	b := &l.boxes[box]
	b.baseline, b.last_line = -1, -1
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if b.has_legend && child == b.first {
			continue
		}
		if k.out {
			k.x, k.y = b.pad[.Left], f.y + f.more + f.less
			wait(l, child)
		} else if k.floats {
			lay_alone(l, child, w, height_around = inside)
			float_place(l, child, f, x, w, f.y + f.more + f.less)
			k.x += b.pad[.Left] - x
		} else if k.kind == .Lines {
			if !k.solid {
				lines_lay(l, child, f, x, w, inside) // only floats and what is positioned
				k.x, k.y, k.w, k.h = b.pad[.Left], f.y + f.more + f.less, w, 0
				continue
			}
			k.y = commit(f)
			lines_lay(l, child, f, x, w, inside)
			k.x = b.pad[.Left]
			f.y = k.y + k.h
			baseline_take(b, k)
		} else {
			block_lay(l, child, f, x, w, inside)
			k.x += b.pad[.Left] - x
			baseline_take(b, k)
		}
	}
	if alone { // the corner of the flow is that of its content
		for child := l.boxes[b.first].next if b.has_legend else b.first; child != 0; child = l.boxes[child].next {
			l.boxes[child].y += b.pad[.Top]
		}
		if b.baseline >= 0 {
			b.baseline += b.pad[.Top]
			b.last_line += b.pad[.Top]
		}
	}
}

@(private)
baseline_take :: proc "contextless" (b, child: ^Box) {
	if child.baseline >= 0 {
		if b.baseline < 0 {
			b.baseline = child.y + child.baseline
		}
		b.last_line = child.y + child.last_line
	}
}

// One block in the flow. https://www.w3.org/TR/CSS22/visudet.html#blockwidth
@(private)
block_lay :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, x, around, height_around: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	edges_make(l, box, around)
	if clear := s.word[.Clear]; clear == .None || !clear_pass(l, f, clear, b.margin[.Top]) {
		margin_add(f, b.margin[.Top])
	}
	apart := is_apart(l, box)
	w, sized := width_from(l, box, .Width, around)
	if !sized {
		w, sized = width_ratio(l, box, -1, height_around, around)
	}
	place_x, room := x, around
	if apart { // it stands beside floats. https://www.w3.org/TR/CSS22/visuren.html#bfc-next-to-float
		y := commit(f)
		least := f32(0)
		if sized {
			least = width_limit(l, box, w, around)
		} else if b.kind == .Table || b.kind == .Flex || b.kind == .Grid || b.kind == .Picture || b.kind == .Control {
			widths_find(l, box)
			edges_make(l, box, around)
			least = b.least
		}
		for {
			left, right, until := beside(l, f, y, y + 1, x, x + around)
			place_x, room = left, right - left
			if least + across(b.margin) <= room || until <= y || (left <= x && right >= x + around) {
				break
			}
			y = until
		}
		f.y = y
		f.at = y if f.at == y else f.at
	}
	if !sized {
		w = room - across(b.margin)
		if b.kind == .Table || b.kind == .Picture || b.kind == .Control {
			w = shrink(l, box, w)
			edges_make(l, box, around)
		}
	}
	if b.kind == .Picture || b.kind == .Control {
		w, _ = picture_measure(l, box, around, height_around)
	} else {
		w = width_limit(l, box, w, around)
	}
	spare := around - w - across(b.margin)
	left_auto, right_auto := s.length[.Margin_Left].kind == .Auto, s.length[.Margin_Right].kind == .Auto
	above := l.boxes[b.parent]
	centered := above.kind != .Flex && above.kind != .Grid && above.node != 0 && l.c.styles[above.style].word[.Text_Align] == .Center && is_centering(l, above.node)
	if left_auto && spare > 0 {
		b.margin[.Left] = spare / 2 if right_auto else spare
	} else if centered && !right_auto && spare > 0 && b.margin[.Left] == 0 && b.margin[.Right] == 0 {
		b.margin[.Left] = spare / 2
	}
	b.x = place_x + b.margin[.Left]
	if apart {
		b.y = f.y
		lay_alone(l, box, around, w, height_around = height_around)
		b.margin[.Left] = b.x - place_x
		f.y += b.h
		margin_add(f, b.margin[.Bottom])
		return
	}
	b.w = w
	outer_committed, outer_at := f.committed, f.at
	f.committed = false
	if b.pad[.Top] > 0 {
		commit(f)
		f.y += b.pad[.Top]
	}
	known, is_known := height_from(l, box, .Height, height_around)
	gives := false
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, w), true
		gives = height_gives(l, box)
	}
	inside := max(height_limit(l, box, known, height_around) - upright(b.pad), 0) if is_known else f32(-1)
	children_lay(l, box, f, b.x + b.pad[.Left], w - across(b.pad), inside)
	if gives && f.committed {
		known = max(known, f.y + b.pad[.Bottom] - f.at)
	}
	least_height := height_limit(l, box, upright(b.pad), height_around)
	if is_known || b.pad[.Bottom] > 0 {
		commit(f)
	} else if least_height > upright(b.pad) {
		if !f.committed {
			commit(f)
		} else if f.y - f.at < least_height { // the last margin ends in the empty part of the box
			f.more, f.less = 0, 0
		}
	}
	top := f.at if f.committed else f.y + f.more + f.less
	if is_known {
		known = height_limit(l, box, known, height_around)
		b.h = known
		f.y = top + b.h
	} else if f.committed {
		b.h = height_limit(l, box, f.y + b.pad[.Bottom] - top, height_around)
		f.y = top + b.h
	} else {
		b.h = 0
	}
	b.y = top
	for child := b.first; child != 0; child = l.boxes[child].next {
		l.boxes[child].y -= top
	}
	if b.baseline >= 0 {
		b.baseline -= top
		b.last_line -= top
	}
	margin_add(f, b.margin[.Bottom])
	if outer_committed {
		f.committed, f.at = true, outer_at
	}
}

// Elements that put the blocks in them into their middle, not only their text.
// https://html.spec.whatwg.org/multipage/rendering.html#align-descendants
@(private)
is_centering :: proc "contextless" (l: ^Layout, id: Id) -> bool {
	n := &l.d.nodes[id]
	if n.tag == .Center {
		return true
	}
	if n.tag != .Div && n.tag != .Td && n.tag != .Th && n.tag != .Tr {
		return false
	}
	value, _ := attr_of(l, id, "align")
	return value == "center" || value == "CENTER" || value == "middle"
}

// -- Floats: https://www.w3.org/TR/CSS22/visuren.html#floats --

// The free space between the floats from y0 to y1, and where the first of them ends
@(private)
beside :: proc "contextless" (l: ^Layout, f: ^Flow, y0, y1, x0, x1: f32) -> (left, right, until: f32) {
	left, right, until = x0, x1, y0
	for one in l.floats[f.floats:l.float_count] {
		if one.y0 >= y1 || one.y1 <= y0 || one.y1 <= one.y0 {
			continue
		}
		if one.left {
			if one.x1 <= left {
				continue
			}
			left = one.x1
		} else {
			if one.x0 >= right {
				continue
			}
			right = one.x0
		}
		until = one.y1 if until <= y0 else min(until, one.y1)
	}
	return
}

// https://www.w3.org/TR/CSS22/visuren.html#propdef-clear
@(private)
clear_pass :: proc "contextless" (l: ^Layout, f: ^Flow, clear: css.Word, margin := f32(0)) -> bool {
	bottom := f32(-1e9)
	for one in l.floats[f.floats:l.float_count] {
		if clear == .Both || (clear == .Left) == one.left {
			bottom = max(bottom, one.y1)
		}
	}
	if bottom <= f.y + max(f.more, margin) + min(f.less, margin) {
		return false
	}
	commit(f) // the box around begins where it would have
	f.y = max(f.y, bottom)
	return true
}

// Finds a place for a float that is laid out, not higher than `y`. https://www.w3.org/TR/CSS22/visuren.html#float-position
@(private)
float_place :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, x, around, y: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	is_left := s.word[.Float] == .Left
	y := y
	for one in l.floats[f.floats:l.float_count] {
		y = max(y, one.y0)
		if clear := s.word[.Clear]; clear == .Both || (clear == .Left && one.left) || (clear == .Right && !one.left) {
			y = max(y, one.y1)
		}
	}
	w, h := b.w + across(b.margin), b.h + upright(b.margin)
	left, right: f32
	for tries := 0; ; tries += 1 {
		until: f32
		left, right, until = beside(l, f, y, y + max(h, 1), x, x + around)
		if w <= right - left + 0.01 || until <= y || tries > 64 { // our choice
			break
		}
		y = until
	}
	at := left if is_left else right - w
	b.x, b.y = at + b.margin[.Left], y + b.margin[.Top]
	if l.float_count == len(l.floats) {
		l.cut = true
		return
	}
	l.floats[l.float_count] = {is_left, at, at + w, y, y + h}
	l.float_count += 1
}

// -- Positioned boxes: https://www.w3.org/TR/css-position-3/#abspos-layout --

// Its place is now where it would have stood; the rest has to wait until all others are done.
@(private)
wait :: proc "contextless" (l: ^Layout, box: u32) {
	l.boxes[box].fixed = false
	if l.waiting_count < len(l.waiting) && !l.boxes[box].waits { // a box can be laid out more than once
		l.boxes[box].waits = true
		l.waiting[l.waiting_count] = box
		l.waiting_count += 1
	}
}

@(private)
page_place :: proc "contextless" (l: ^Layout, box: u32) -> (x, y: f32) {
	for at := box; at != 0; at = l.boxes[at].parent {
		x += l.boxes[at].x
		y += l.boxes[at].y
	}
	return
}

// The box that a positioned one is placed in, or 0 for the window, and the inline element in that box if it is one.
// https://www.w3.org/TR/css-position-3/#def-cb
@(private)
holder_of :: proc "contextless" (l: ^Layout, box: u32) -> (holder, item: u32) {
	is_fixed := style(l, box).word[.Position] == .Fixed
	for inner := box; inner != 0; inner = holder {
		holder = l.boxes[inner].parent
		if l.boxes[holder].kind == .Lines {
			holder = l.boxes[holder].parent
		}
		for item = l.boxes[inner].item; item != 0 && !is_fixed; item = l.items[item].above {
			if l.c.styles[l.items[item].style].word[.Position] != .Static {
				return
			}
		}
		if holder == 0 {
			break
		}
		if s := style(l, holder); !is_fixed && s.word[.Position] != .Static || css.moves(l.c, s) {
			return holder, 0
		}
	}
	return 0, 0
}

// The padding boxes of an inline element, from the first to the last. https://www.w3.org/TR/css-position-3/#def-cb
@(private)
inline_area :: proc "contextless" (l: ^Layout, holder, item: u32) -> (area: Rect, ok: bool) {
	node, style_ := l.items[item].node, l.items[item].style
	right, bottom: f32
	for child := l.boxes[holder].first; child != 0; child = l.boxes[child].next {
		b := &l.boxes[child]
		if b.kind != .Lines {
			continue
		}
		for &frag in l.frags[b.frag_first:][:b.frag_count] {
			if frag.kind != .Back || frag.node != node || frag.style != style_ {
				continue
			}
			x, y := b.x + frag.x, b.y + frag.y
			if !ok {
				area, ok = {x = x, y = y}, true
			}
			right, bottom = x + frag.w, y + frag.h
		}
	}
	s := &l.c.styles[style_]
	area.x += s.length[.Border_Left_Width].px
	area.y += s.length[.Border_Top_Width].px
	area.w = max(right - s.length[.Border_Right_Width].px - area.x, 0)
	area.h = max(bottom - s.length[.Border_Bottom_Width].px - area.y, 0)
	return
}

@(private)
waiting_lay :: proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	s := style(l, box)
	holder, item := holder_of(l, box)
	area := Rect{0, 0, l.width, l.height}
	px, py := page_place(l, b.parent)
	if item != 0 {
		x, y := page_place(l, holder)
		ok: bool
		if area, ok = inline_area(l, holder, item); ok {
			area.x += x
			area.y += y
		} else { // nothing is in it that makes a line
			area = {px + b.x, py + b.y, 0, 0}
		}
	} else if holder != 0 {
		h := &l.boxes[holder]
		hs := &l.c.styles[h.style]
		area.x, area.y = page_place(l, holder)
		left, top := hs.length[.Border_Left_Width].px, hs.length[.Border_Top_Width].px
		area.x += left
		area.y += top
		area.w = h.w - left - hs.length[.Border_Right_Width].px
		area.h = h.h - top - hs.length[.Border_Bottom_Width].px
	}
	parent := &l.boxes[b.parent]
	static := Rect{px + b.x, py + b.y, 0, 0}
	word := [2]css.Word{.Start, .Start} // how it stands in there
	if parent.kind == .Grid || parent.kind == .Flex {
		static = {px + parent.pad[.Left], py + parent.pad[.Top], parent.w - across(parent.pad), parent.h - upright(parent.pad)}
		word = static_words(l, b.parent, box)
	}
	if b.fixed { // the holder is a grid: see areas_give
		area = {area.x + b.flexed, area.y + b.base, b.w, b.h}
		static = area if holder == b.parent else static
	}
	edges_make(l, box, area.w)
	own := [2]css.Word{s.word[.Justify_Self], s.word[.Align_Self]}
	brings := b.kind == .Picture || b.kind == .Control
	size := [2]f32{-1, -1}
	insets := [2][2]css.Len{{s.length[.Left], s.length[.Right]}, {s.length[.Top], s.length[.Bottom]}}
	stretches: [2]bool
	for i in 0 ..< 2 {
		first, last := css.Lengths.Margin_Left if i == 0 else .Margin_Top, css.Lengths.Margin_Right if i == 0 else .Margin_Bottom
		held := !is_auto(insets[i][0]) && !is_auto(insets[i][1])
		normal := own[i] == .Auto || own[i] == .Normal
		stretches[i] = held && !brings && b.kind != .Table && (normal || own[i] == .Stretch && !is_auto(s.length[first]) && !is_auto(s.length[last]))
	}
	x0, x1 := area.x + length(insets[0][0], area.w), area.x + area.w - length(insets[0][1], area.w)
	y0, y1 := area.y + length(insets[1][0], area.h), area.y + area.h - length(insets[1][1], area.h)
	// https://www.w3.org/TR/css-position-3/#abspos-auto-size
	ratio := ratio_of(l, box)
	_, by_height := height_from(l, box, .Height, area.h)
	by_height &&= ratio > 0 // the width follows from it
	if is_auto(s.length[.Width]) && !brings && !by_height {
		if stretches[0] {
			size[0] = width_limit(l, box, max(x1 - x0 - across(b.margin), 0), area.w)
		} else if s.length[.Width].kind == .Auto {
			room := x1 - x0
			if is_auto(insets[0][0]) && is_auto(insets[0][1]) { // from where it stands to the edge
				#partial switch word[0] {
				case .Center, .Safe_Center: room = 2 * min(static.x + static.w / 2 - area.x, area.x + area.w - static.x - static.w / 2)
				case .End, .Safe_End: room = static.x + static.w - area.x
				case:         room = area.x + area.w - static.x
				}
			}
			if ratio == 0 || is_auto(s.length[.Height]) && !stretches[1] {
				size[0] = shrink(l, box, max(room - across(b.margin), 0))
				edges_make(l, box, area.w)
				size[0] = width_limit(l, box, size[0], area.w)
			}
		}
	}
	if is_auto(s.length[.Height]) && stretches[1] && (ratio == 0 || size[0] < 0 && is_auto(s.length[.Width])) {
		size[1] = height_limit(l, box, max(y1 - y0 - upright(b.margin), 0), area.h)
	}
	lay_alone(l, box, area.w, size[0], size[1], area.h)
	x := abs_place(insets[0], {x0, x1}, {static.x, static.x + static.w}, b.w, own[0], word[0], s.length[.Margin_Left], s.length[.Margin_Right], &b.margin[.Left], &b.margin[.Right])
	y := abs_place(insets[1], {y0, y1}, {static.y, static.y + static.h}, b.h, own[1], word[1], s.length[.Margin_Top], s.length[.Margin_Bottom], &b.margin[.Top], &b.margin[.Bottom], true)
	b.x, b.y = x - px, y - py
}

// Where the border box begins in one direction, between `room` or in the place that it would have had.
// https://www.w3.org/TR/css-position-3/#abspos-margins https://www.w3.org/TR/css-position-3/#abspos-alignment
@(private)
abs_place :: proc "contextless" (inset: [2]css.Len, room, static: [2]f32, size: f32, own, word: css.Word, before, after: css.Len, margin, margin_after: ^f32, down := false) -> f32 {
	left, right := !is_auto(inset[0]), !is_auto(inset[1])
	if !left && !right {
		spare := static[1] - static[0] - size - margin^ - margin_after^
		to := aligned(word, spare)
		return static[0] + margin^ + (spare / 2 if to == .Center else spare if to == .End else 0)
	}
	if !left {
		return room[1] - margin_after^ - size
	}
	if !right {
		return room[0] + margin^
	}
	spare := room[1] - room[0] - size - margin^ - margin_after^
	switch {
	case is_auto(before) && is_auto(after): margin^ = spare / 2 if spare > 0 || down else 0
	case is_auto(before): margin^ = spare
	case is_auto(after):
	case:
		#partial switch aligned(own, spare) {
		case .Center: return room[0] + margin^ + max(spare, 0) / 2
		case .End, .Flex_End, .Self_End, .Right: return room[0] + margin^ + max(spare, 0)
		}
	}
	return room[0] + margin^
}

// How a positioned box would stand in a container if it was its only item: at the start, the middle or the end.
// https://www.w3.org/TR/css-flexbox-1/#abspos-items https://www.w3.org/TR/css-grid-1/#abspos-items
@(private)
static_words :: proc "contextless" (l: ^Layout, parent, box: u32) -> (words: [2]css.Word) {
	s := style(l, parent)
	cross := align_of(l, parent, box)
	main := justify_of(l, parent, box)
	is_flex := l.boxes[parent].kind == .Flex
	direction := s.word[.Flex_Direction]
	backwards := is_flex && (direction == .Row_Reverse || direction == .Column_Reverse)
	if is_flex {
		main = s.word[.Justify_Content]
		#partial switch main {
		case .Space_Around, .Space_Evenly: main = .Center
		case .Space_Between, .Stretch, .Normal: main = .Flex_Start
		case .Left, .Right: main = .Start if main == .Left || direction == .Column || direction == .Column_Reverse else .End
		}
		if s.word[.Flex_Wrap] == .Wrap_Reverse {
			cross = .Flex_End if cross == .Flex_Start || cross == .Normal || cross == .Stretch else .Flex_Start if cross == .Flex_End else cross
		}
	}
	one :: proc "contextless" (word: css.Word, backwards: bool) -> css.Word {
		#partial switch word {
		case .Center, .Safe_Center, .Safe_End: return word
		case .End, .Self_End, .Right: return .End
		case .Flex_End:   return .Start if backwards else .End
		case .Flex_Start: return .End if backwards else .Start
		}
		return .Start
	}
	words = {one(main, backwards), one(cross, false)}
	if is_flex && (direction == .Column || direction == .Column_Reverse) {
		words = {words[1], words[0]}
	}
	return
}