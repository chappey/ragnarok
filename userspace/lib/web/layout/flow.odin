package layout

import "lib:math"
import "lib:web/css"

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
	is_placed:  bool, // no margin that comes later can move the box whose content this is
	is_loose:   bool, // but it can move the floats from `loose` on, which were put at `loose_y`
	loose:      int,
	loose_y:    f32,
	holds:      bool, // the margins since then went through a box with clearance, so they stay in the box around it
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

// Moves the floats in boxes that have no place yet to where these begin now. Such a box begins where the margins
// collapse to, also those of what comes behind the floats.
@(private)
floats_settle :: proc "contextless" (l: ^Layout, f: ^Flow, y: f32) {
	if !f.is_loose || y == f.loose_y {
		return
	}
	by := y - f.loose_y
	f.loose_y = y
	for &one in l.floats[min(f.loose, l.float_count):l.float_count] {
		one.y0 += by
		one.y1 += by
		l.boxes[one.box].y += by
	}
}

@(private)
commit :: proc "contextless" (l: ^Layout, f: ^Flow) -> f32 {
	f.y += f.more + f.less
	f.more, f.less = 0, 0
	floats_settle(l, f, f.y)
	f.is_placed, f.is_loose, f.holds = true, false, false
	if !f.committed {
		f.committed, f.at = true, f.y
	}
	return f.y
}

// Whether a box keeps its floats and margins to itself
@(private)
is_apart :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	return is_own_flow(l, box) || is_spanner(l, box)
}

// The same, but for what spans columns
@(private)
is_own_flow :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	s := style(l, box)
	// That of the body is for the window. https://www.w3.org/TR/css-overflow-3/#overflow-propagation
	is_cut := scrolls(s.word[.Overflow_X]) || scrolls(s.word[.Overflow_Y])
	return b.kind != .Block && b.kind != .Lines || is_cut && (b.node == 0 || b.node != l.d.body || keeps_page(l)) || is_fieldset(l, box) ||
		s.word[.Display] == .Flow_Root || is_upright(s) && is_aside(l, box) || s.clamps || s.word[.Display] == .Layout || b.kind == .Block && s.word[.Align_Content] != .Normal || b.floats || b.out || b.has_legend || contains(l, b) != .None ||
		s.rare != 0 && b.kind == .Block && (css.has_columns(l.c, s) || css.keeps_of(l.c, s) & {.Layout, .Paint} != {})
}

// https://html.spec.whatwg.org/multipage/rendering.html#the-fieldset-and-legend-elements
@(private)
is_fieldset :: #force_inline proc "contextless" (l: ^Layout, box: u32) -> bool {
	node := l.boxes[box].node
	return node != 0 && l.d.nodes[node].tag == .Fieldset
}

// Lays out a box whose width is `w`, or is to be found in `around`, as if it was the only one. Its place is not set.
@(private)
lay_alone :: proc "contextless" (l: ^Layout, box: u32, around: f32, w := f32(-1), h := f32(-1), height_around := f32(-1)) {
	b := &l.boxes[box]
	l.laid += 1
	around_clamp := l.clamp
	l.clamp = {}
	defer l.clamp = around_clamp
	defer if .Layout in keeps_of(l, box) { // https://www.w3.org/TR/css-contain-2/#containment-layout
		b.baseline, b.last_line = -1, -1
	}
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
			} else {
				w = width_own(l, box, w, around)
			}
		}
		w = width_limit(l, box, ratio_limit(l, box, w, height_around), around)
	}
	b.w = w
	b.inside, b.natural = -1, -1
	#partial switch b.kind {
	case .Picture, .Control:
		pw, ph := picture_measure(l, box, around, height_around)
		b.w, b.h = pw, ph
		if h >= 0 {
			b.h = h
		}
		l.content_h = b.h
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
	gives, by_ratio := false, f32(-1)
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, w), true
		gives = height_gives(l, box)
		by_ratio = known
	}
	if is_known && h < 0 {
		known = height_limit(l, box, known, height_around)
	}
	if b.has_legend { // https://html.spec.whatwg.org/multipage/rendering.html#the-fieldset-and-legend-elements
		legend := b.first
		k := &l.boxes[legend]
		edges_make(l, legend, w - across(b.pad))
		lay_alone(l, legend, w - across(b.pad), shrink(l, legend, w - across(b.pad)))
		border := s_top(l, box)
		k.x, k.y = b.pad[.Left] + k.margin[.Left], 0
		if from_right(style(l, box)) {
			k.x = w - b.pad[.Right] - k.margin[.Right] - k.w
		}
		if k.h > border {
			b.above = (k.h - border) / 2
			b.pad[.Top] += k.h - border
		}
	}
	f := Flow{floats = l.float_count, width = w - across(b.pad), is_placed = true}
	inside := max(known - upright(b.pad), 0) if is_known else f32(-1)
	if b.node == l.d.html && b.node != 0 {
		inside = l.height // https://www.w3.org/TR/CSS22/visudet.html#containing-block-details
	}
	b.inside = inside if b.kind == .Block else -1
	span := l.span
	strip, wide := strip_open(l, box, f.width, inside)
	l.span = f.width if strip != 0 else 0
	f.width = wide
	clamped := is_clamped(l, box)
	if strip == 0 && is_aside(l, box) {
		aside_lay(l, box, &f, inside)
	} else if clamped {
		clamped_lay(l, box, &f, inside, height_around)
	} else {
		children_lay(l, box, &f, 0, f.width, inside, true)
		commit(l, &f)
	}
	l.span = span
	bottom := f.y
	for one in l.floats[f.floats:l.float_count] { // https://www.w3.org/TR/CSS22/visudet.html#root-height
		bottom = max(bottom, one.y1) if !clamped else bottom // there they are cut off
	}
	l.float_count = f.floats
	if strip != 0 {
		strip_note(l, box)
		l.strips[strip].all = f.y
		bottom = strip_break(l, strip, 0, 0)
		baseline_out(l, box)
	}
	if contains(l, b) == .Both {
		bottom, _ = inner_size(l, b, 1)
		if b.has_legend { // it has made the padding larger for what is in the box, but not the box
			b.pad[.Top] -= max(l.boxes[b.first].h - s_top(l, box), 0)
		}
	}
	b.h = known if is_known else height_own(l, box, bottom + upright(b.pad), height_around)
	if gives {
		b.h = max(b.h, bottom + upright(b.pad))
	}
	l.content_h = bottom + upright(b.pad)
	b.natural = by_ratio if by_ratio >= 0 else l.content_h
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	if b.kind == .Block && strip == 0 && style(l, box).word[.Align_Content] != .Normal && (is_whole(l, box) || strip_of(l, box) == 0) { // our choice: what can be cut stays at the top
		content_align(l, box, b.h - l.content_h)
	}
}

/*
Whether the boxes in a block stand beside each other, as its lines would run down. https://www.w3.org/TR/css-writing-modes-4/#block-flow
Our choice, as text never runs down here: only if there is none, nothing floats, and the block and all in it have a size of their own.
So has a positioned box that goes by where it would have stood: see waiting_lay.
*/
@(private)
is_aside :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	is_held :: proc "contextless" (l: ^Layout, s: ^css.Style) -> bool {
		texts := &css.rare_of(l.c, s).anchored
		for p in ([2]css.Lengths{.Left, .Right}) {
			if !is_auto(s.length[p]) || s.rare != 0 && texts[p].count > 0 {
				return true
			}
		}
		return false
	}
	b := &l.boxes[box]
	s := style(l, box)
	if !is_upright(s) || b.kind != .Block || b.has_legend || s.clamps || !is_sized(l, box) || is_upright(style(l, b.parent)) || s.rare != 0 && css.has_columns(l.c, s) {
		return false
	}
	has_some := false
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.out {
			if !is_held(l, style(l, child)) {
				is_sized(l, child) or_return
				has_some = true
			}
			continue
		}
		if k.kind == .Lines && !k.solid {
			continue
		}
		if k.floats || k.kind == .Lines || !is_sized(l, child) && !is_sized_by_ratio(l, child) {
			return false
		}
		has_some = true
	}
	return has_some
}

// Whether a box says how large it is, whatever is in it or around it
@(private)
is_sized :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return is_fixed(s.length[.Width]) && is_fixed(s.length[.Height])
}

// Whether it says that of one side, and the other one follows from its ratio
@(private = "file")
is_sized_by_ratio :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	w, h := style(l, box).length[.Width], style(l, box).length[.Height]
	return ratio_of(l, box) > 0 && (is_fixed(w) && is_auto(h) || is_auto(w) && is_fixed(h))
}

@(private = "file")
is_fixed :: #force_inline proc "contextless" (v: css.Len) -> bool {
	return v.kind == .Length && v.part == 0
}

@(private = "file")
aside_lay :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, inside: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	b.baseline, b.last_line = -1, -1
	from_end, from_bottom := begins_behind(s, true), begins_behind(s, false)
	at: Flow // from the side where the first box is
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		k.hidden, k.is_flat = false, false
		if k.out || k.kind == .Lines {
			x := at.y + at.more + at.less
			k.x, k.y = b.pad[.Left] + (f.width - x if from_end else x), b.pad[.Top] + (inside if from_bottom else 0)
			if k.out {
				wait(l, child)
			} else {
				lines_lay(l, child, f, 0, f.width, inside)
				k.w, k.h = 0, 0
			}
			continue
		}
		edges_make(l, child, inside) // a part is one of the height here
		w, ok := width_from(l, child, .Width, inside)
		if !ok {
			w, _ = width_ratio(l, child, -1, inside, inside)
		}
		lay_alone(l, child, inside, width_limit(l, child, w, f.width), height_around = inside)
		margin_add(&at, k.margin[.Right if from_end else .Left])
		at.y += at.more + at.less
		at.more, at.less = 0, 0
		k.x = b.pad[.Left] + (f.width - at.y - k.w if from_end else at.y)
		at.y += k.w
		margin_add(&at, k.margin[.Left if from_end else .Right])
		margins := style(l, child).length
		spare := inside - k.h - upright(k.margin)
		top := k.margin[.Top]
		switch top_auto, bottom_auto := margins[.Margin_Top].kind == .Auto, margins[.Margin_Bottom].kind == .Auto; {
		case spare > 0 && top_auto: top = spare / 2 if bottom_auto else spare
		case from_bottom && !(spare > 0 && bottom_auto): top += spare
		}
		k.y = b.pad[.Top] + top
	}
	f.y = inside
}

// Moves all that is in a block, as it leaves `spare` free. Without `unsafe` nothing gets out of it above.
// https://www.w3.org/TR/css-align-3/#align-block
@(private)
content_align :: proc "contextless" (l: ^Layout, box: u32, spare: f32) {
	b := &l.boxes[box]
	by: f32
	#partial switch style(l, box).word[.Align_Content] {
	case .Center, .Safe_Center, .Space_Around, .Space_Evenly: by = max(spare, 0) / 2
	case .End, .Flex_End, .Safe_End, .Self_End, .Flow_End: by = max(spare, 0)
	case .Unsafe_Center: by = spare / 2
	case .Unsafe_End:    by = spare
	}
	if by == 0 {
		return
	}
	for child := l.boxes[b.first].next if b.has_legend else b.first; child != 0; child = l.boxes[child].next {
		l.boxes[child].y += by
	}
	if b.baseline >= 0 {
		b.baseline += by
		b.last_line += by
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
	behind: Flow // of what comes after a clamp point
	is_behind := false
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if b.has_legend && child == b.first {
			continue
		}
		k.hidden = false
		if l.clamp.done && !k.out { // it gets a place, but nothing goes by that
			if !is_behind {
				behind, is_behind = f^, true
			}
			clamp_, floats, baseline, last_line := l.clamp, l.float_count, b.baseline, b.last_line
			k.hidden = style(l, clamp_.root).continues != .Legacy || k.kind == .Lines || !is_own_flow(l, child) // the old way only counts and hides lines of its own flow
			l.clamp = {}
			child_lay(l, box, child, &behind, x, w, inside)
			l.clamp, l.float_count, b.baseline, b.last_line = clamp_, floats, baseline, last_line
			continue
		}
		child_lay(l, box, child, f, x, w, inside)
		if l.clamp.root != 0 && !l.clamp.done && flow_next(l, child) == child && flow_next(l, k.next) != 0 {
			clamp_point(l, f.y)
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
child_lay :: proc "contextless" (l: ^Layout, box, child: u32, f: ^Flow, x, w, inside: f32) {
	b, k := &l.boxes[box], &l.boxes[child]
	if k.out {
		k.x, k.y = b.pad[.Left] + (w if from_right(style(l, box)) else 0), f.y + f.more + f.less
		wait(l, child)
	} else if k.floats {
		lay_alone(l, child, w, height_around = inside)
		float_place(l, child, f, x, w, f.y + f.more + f.less)
		k.x += b.pad[.Left] - x
	} else if k.kind == .Lines {
		if !k.solid {
			lines_lay(l, child, f, x, w, inside) // only floats and what is positioned
			k.x, k.y, k.w, k.h = b.pad[.Left], f.y + f.more + f.less, w, 0
			return
		}
		k.y = commit(l, f)
		lines_lay(l, child, f, x, w, inside)
		k.x = b.pad[.Left]
		f.y = k.y + k.h
		baseline_take(b, k)
	} else {
		k.spans = l.span > 0 && is_spanner(l, child)
		if k.spans {
			block_lay(l, child, f, 0, l.span, inside)
		} else {
			block_lay(l, child, f, x, w, inside)
		}
		k.x += b.pad[.Left] - x
		baseline_take(b, k)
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
	more, less := f.more, f.less // without that of the box
	cleared := false
	if clear := s.word[.Clear] if !b.spans else .Both; clear != .None { // columns begin again behind what spans them, and so do floats
		ahead := Flow{}
		margins_ahead(l, &ahead, box, around)
		cleared = clear_pass(l, f, clear, max(f.more, ahead.more) + min(f.less, ahead.less))
		if cleared { // so that it begins there once its margins have collapsed
			f.y -= ahead.more + ahead.less
		}
	}
	margin_add(f, b.margin[.Top])
	apart := is_apart(l, box)
	w, sized := width_from(l, box, .Width, around)
	if !sized {
		w, sized = width_ratio(l, box, -1, height_around, around)
	}
	place_x, room := x, around
	is_beside := false
	least := f32(0)
	fills := s.length[.Width].kind == .Stretch
	outer_room := l.room
	defer l.room = outer_room
	if apart { // it stands beside floats. https://www.w3.org/TR/CSS22/visuren.html#bfc-next-to-float
		sized &&= !fills
		l.room = {box, 0, -1} // what fills the room can be as narrow as that makes it
		if sized {
			least = width_limit(l, box, w, around)
		} else if b.kind == .Table || b.kind == .Flex || b.kind == .Grid || b.kind == .Picture || b.kind == .Control {
			widths_find(l, box)
			edges_make(l, box, around)
			least = b.least if !fills else across(b.pad)
		}
		if f.is_loose && !cleared {
			// If it does not fit beside a float in the same margins, that is like clearance: the float keeps its place.
			y := f.y + f.more + f.less
			floats_settle(l, f, y)
			if _, _, _, fits := gap_find(l, f, b, y, 1, least, sized, x, around); !fits {
				f.more, f.less = more, less
			}
		}
		y := commit(l, f)
		place_x, room, y, is_beside = gap_take(l, f, b, y, 1, least, sized, x, around)
		f.y = y
		l.room.w = room + (max(across(b.margin), -room) if is_beside else 0)
	}
	if !sized {
		w = room - (across(b.margin) if !is_beside else 0)
		if (b.kind == .Table || b.kind == .Picture || b.kind == .Control || b.kind == .Flex && is_auto(s.length[.Width]) && flex_turns(l, box)) && !fills {
			w = shrink(l, box, w) // the last of them as its lines would stand beside each other: https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
			edges_make(l, box, around)
		} else {
			w = width_own(l, box, w, around)
		}
	}
	if b.kind == .Picture || b.kind == .Control {
		w, _ = picture_measure(l, box, around, height_around)
	} else {
		w = width_limit(l, box, ratio_limit(l, box, w, height_around), around)
	}
	spare := (room if is_beside else around) - w - across(b.margin)
	left_auto, right_auto := s.length[.Margin_Left].kind == .Auto, s.length[.Margin_Right].kind == .Auto
	above := l.boxes[b.parent]
	centered := above.kind != .Flex && above.kind != .Grid && above.node != 0 && l.c.styles[above.style].word[.Text_Align] == .Center && is_centering(l, above.node)
	if left_auto && spare > 0 {
		b.margin[.Left] = spare / 2 if right_auto else spare
	} else if centered && !right_auto && spare > 0 && b.margin[.Left] == 0 && b.margin[.Right] == 0 {
		b.margin[.Left] = spare / 2
	}
	b.x = place_x + (b.margin[.Left] if !is_beside || left_auto || centered else 0)
	// It stands at the right of the box around it, unless a margin is there to take the rest.
	at_right := from_right(&l.c.styles[above.style]) && (spare <= 0 || !left_auto && !right_auto && !(centered && b.margin[.Left] > 0))
	if at_right {
		b.x = place_x + room - w - (b.margin[.Right] if !is_beside else 0)
	}
	if apart {
		frags := l.frag_count
		lay_alone(l, box, around, w, height_around = height_around)
		for tries := 0; tries < 8 && l.float_count > f.floats; tries += 1 { // our choice. A float further down can be in its way
			left, room_now, y, narrow := gap_take(l, f, b, f.y, b.h, w if sized else least, sized, x, around)
			if y == f.y && (!narrow || left <= b.x && left + room_now >= b.x + b.w) {
				break
			}
			wide := w
			if !sized && b.kind == .Block {
				wide = width_limit(l, box, width_own(l, box, room_now - (across(b.margin) if !narrow else 0), around), around)
				if wide != w && !may_repeat(l) {
					break
				}
			}
			f.y = y
			b.x = left + (b.margin[.Left] if !narrow else 0)
			if left_auto && narrow {
				b.x = left + max(room_now - w - (b.margin[.Right] if !right_auto else 0), 0) / (2 if right_auto else 1)
			}
			if at_right {
				b.x = left + room_now - wide - (b.margin[.Right] if !narrow else 0)
			}
			if wide != w {
				w = wide
				l.frag_count = frags // those since then are all of this box
				lay_alone(l, box, around, w, height_around = height_around)
			}
		}
		if at_right { // a table can have got wider
			b.x -= b.w - w
		}
		b.y = f.y
		b.margin[.Left] = b.x - place_x
		f.y += b.h
		margin_add(f, b.margin[.Bottom])
		return
	}
	b.w = w
	l.laid += 1
	outer_committed, outer_at, outer_placed := f.committed, f.at, f.is_placed
	outer_holds := f.holds
	f.committed, f.is_placed, f.holds = false, false, false
	if b.pad[.Top] > 0 {
		commit(l, f)
		f.y += b.pad[.Top]
	}
	b.natural = -1
	known, is_known := height_from(l, box, .Height, height_around)
	gives, by_ratio := false, f32(-1)
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, w), true
		gives = height_gives(l, box)
		by_ratio = known
	}
	inside := max(height_limit(l, box, known, height_around) - upright(b.pad), 0) if is_known else f32(-1)
	b.inside = inside
	children_lay(l, box, f, b.x + b.pad[.Left], w - across(b.pad), inside)
	b.natural = f.y + b.pad[.Bottom] - f.at if f.committed else upright(b.pad)
	if gives && f.committed {
		known = max(known, b.natural)
	}
	b.natural = by_ratio if by_ratio >= 0 else b.natural // https://www.w3.org/TR/css-sizing-4/#aspect-ratio
	least_height := height_limit(l, box, upright(b.pad), height_around)
	is_calced := !is_known && s.length[.Height].calc == .Text // its lower side is not where what is in it ends
	if is_calced {
		least_height = height_limit(l, box, height_own(l, box, b.natural, height_around), height_around)
	}
	is_flat := is_known && height_limit(l, box, known, height_around) <= 0 && least_height <= 0 && !f.committed // margins go through it all the same
	if is_known && !is_flat || b.pad[.Bottom] > 0 || f.holds {
		commit(l, f)
	} else if least_height > upright(b.pad) {
		if !f.committed {
			commit(l, f)
		} else if f.y - f.at < least_height || is_calced { // the last margin ends in the empty part of the box
			f.more, f.less = 0, 0
		}
	}
	top := f.at if f.committed else f.y + f.more + f.less
	if !f.committed && outer_placed {
		floats_settle(l, f, top)
		f.is_loose = false
	}
	f.is_placed |= outer_placed
	if is_flat {
		b.h = 0
	} else if is_known {
		known = height_limit(l, box, known, height_around)
		b.h = known
		f.y = top + b.h
	} else if f.committed {
		b.h = height_limit(l, box, f.y + b.pad[.Bottom] - top, height_around) if !is_calced else least_height
		f.y = top + b.h
	} else {
		b.h = 0
	}
	b.y = top
	b.is_flat = !f.committed && !cleared
	f.holds |= outer_holds || cleared && !f.committed
	is_first := b.pad[.Top] == 0
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if is_first && !k.out && !k.floats && (k.kind != .Lines || k.solid) {
			is_first = k.is_flat
			if is_first { // its margins went through it and are those of this box
				k.y = top
			}
		}
		k.y -= top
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

// The free space between the floats from y0 to y1, and where the first of them ends, or where its shape can be another one.
// Only lines go by the shapes.
@(private)
beside :: proc "contextless" (l: ^Layout, f: ^Flow, y0, y1, x0, x1: f32, of_line := false) -> (left, right, until: f32) {
	left, right, until = x0, x1, y0
	for one in l.floats[f.floats:l.float_count] {
		if one.y0 >= y1 || one.y1 <= y0 || one.y1 <= one.y0 {
			continue
		}
		one := one
		if of_line && one.shaped {
			one.x0, one.x1 = shape_across(l, &one, y0, y1) or_continue
			if y0 >= one.y0 {
				one.y1 = min(one.y1, one.y0 + math.floor(y0 - one.y0) + 1) // one pixel after the other
			}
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

// The place beside the floats at `y` for a box that is `least` wide and `h` high. Its border must not touch them, but
// its margins can lie under them.
@(private)
gap_find :: proc "contextless" (l: ^Layout, f: ^Flow, b: ^Box, y, h, least: f32, sized: bool, x, around: f32) -> (left, right, until: f32, fits: bool) {
	left, right, until = beside(l, f, y, y + max(h, 1), x, x + around)
	if left <= x && right >= x + around {
		return left, right, until, true
	}
	inner := x + around - b.margin[.Right]
	left = max(left, x + b.margin[.Left]) if left > x else x + b.margin[.Left]
	right = min(right, inner) if right < x + around else max(inner, x + around) if sized else inner
	return left, right, until, left + least <= right + 0.01
}

// The first such place from `y` on, and whether that is beside a float. Then the margins are already in it.
@(private)
gap_take :: proc "contextless" (l: ^Layout, f: ^Flow, b: ^Box, y, h, least: f32, sized: bool, x, around: f32) -> (left, room, at: f32, is_beside: bool) {
	at = y
	for {
		right, until: f32
		fits: bool
		left, right, until, fits = gap_find(l, f, b, at, h, least, sized, x, around)
		if fits || until <= at {
			return left, max(right - left, 0), at, until > at
		}
		at = until
	}
}

// The next box in the flow from a child on, or 0
@(private)
flow_next :: proc "contextless" (l: ^Layout, child: u32) -> u32 {
	for at := child; at != 0; at = l.boxes[at].next {
		if k := &l.boxes[at]; !k.out && !k.floats && (k.kind != .Lines || k.solid) {
			return at
		}
	}
	return 0
}

// The margins that collapse with the upper one of a box: its own and those of the first boxes in it
@(private)
margins_ahead :: proc "contextless" (l: ^Layout, f: ^Flow, box: u32, around: f32) {
	at, around := box, around
	for {
		if at != box { // parts of its margin and padding are of the width of the one around, which is laid out later
			above := &l.boxes[l.boxes[at].parent]
			around = max(above.w - across(above.pad), 0)
			edges_make(l, at, around)
		}
		if !is_apart(l, at) {
			w, ok := width_from(l, at, .Width, around)
			if !ok {
				w = around - across(l.boxes[at].margin)
			}
			l.boxes[at].w = width_limit(l, at, w, around)
		}
		margin_add(f, l.boxes[at].margin[.Top])
		if l.boxes[at].pad[.Top] > 0 || is_apart(l, at) {
			return
		}
		next := flow_next(l, l.boxes[at].first)
		for next == 0 { // nothing is in it: does it keep the margins above and below it apart?
			b := &l.boxes[at]
			least := max(height_limit(l, at, 0, -1), height_of(style(l, at).length[.Height], -1) or_else 0)
			if at == box || b.pad[.Bottom] > 0 || least > 0 {
				return
			}
			margin_add(f, b.margin[.Bottom])
			next = flow_next(l, b.next)
			at = b.parent
		}
		if l.boxes[next].kind == .Lines || style(l, next).word[.Clear] != .None {
			return
		}
		at = next
	}
}
// Whether a box has to go below floats, and then it does. `margin` is what the margins at its top collapse to.
// https://www.w3.org/TR/CSS22/visuren.html#propdef-clear
@(private)
clear_pass :: proc "contextless" (l: ^Layout, f: ^Flow, clear: css.Word, margin: f32) -> bool {
	bottom := f32(-1e9)
	for one, i in l.floats[f.floats:l.float_count] {
		if clear == .Both || (clear == .Left) == one.left {
			moved := f.y + margin - f.loose_y if f.is_loose && f.floats + i >= f.loose else 0
			bottom = max(bottom, one.y1 + moved)
		}
	}
	if bottom <= f.y + margin {
		return false
	}
	commit(l, f) // the box around begins where it would have
	bottom = -1e9
	for one in l.floats[f.floats:l.float_count] {
		if clear == .Both || (clear == .Left) == one.left {
			bottom = max(bottom, one.y1)
		}
	}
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
	if !f.is_placed {
		if f.is_loose {
			floats_settle(l, f, f.y + f.more + f.less)
		} else {
			f.is_loose, f.loose, f.loose_y = true, l.float_count, f.y + f.more + f.less
		}
	}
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
	one := Float{left = is_left, box = box, x0 = at, x1 = at + w, y0 = y, y1 = y + h}
	float_shape(l, &one, around)
	l.floats[l.float_count] = one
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
	is_spanned := false // it is in a box that spans columns, and so far no other one holds it
	for inner := box; inner != 0; inner = holder {
		holder = l.boxes[inner].parent
		if l.boxes[holder].kind == .Lines {
			holder = l.boxes[holder].parent
		}
		for item = l.boxes[inner].item; item != 0; item = l.items[item].above {
			if s := &l.c.styles[l.items[item].style]; !is_fixed && s.word[.Position] != .Static || .Holds in css.effects_of(l.c, s) {
				return
			}
		}
		if holder == 0 {
			break
		}
		is_spanned = (is_spanned || l.boxes[inner].spans) && !is_multicol(l, holder)
		if is_spanned { // it goes by the box with the columns. https://www.w3.org/TR/css-multicol-1/#column-span
			continue
		}
		if s := style(l, holder); !is_fixed && s.word[.Position] != .Static || moves(l, holder) || .Holds in effects_of(l, holder) && l.boxes[holder].node != l.d.html || is_skipping(l, &l.boxes[holder]) {
			return holder, 0
		}
	}
	return 0, 0
}

// The padding boxes of an inline element, from the first to the last. https://www.w3.org/TR/css-position-3/#def-cb
@(private)
inline_area :: proc "contextless" (l: ^Layout, holder, item: u32) -> (area: Rect, ok: bool) {
	node, style_ := l.items[item].node, l.items[item].style
	s := &l.c.styles[style_]
	turned := from_right(style(l, holder)) // then the first of them says where the right edge is, and the last one where the left one is
	right, bottom: f32
	for child := l.boxes[holder].first; child != 0; child = l.boxes[child].next {
		b := &l.boxes[child]
		if b.kind != .Lines {
			if !ok && is_flowing(b) && is_in_item(l, b.item, node) { // it begins right above that one, without a line
				h := &l.boxes[holder]
				x := h.w - h.pad[.Right] if turned else h.pad[.Left]
				area, ok, right, bottom = {x = x, y = b.y}, true, x, b.y + b.h
			}
			continue
		}
		for &frag in l.frags[b.frag_first:][:b.frag_count] {
			if frag.kind != .Back || frag.node != node || frag.style != style_ {
				continue
			}
			x, y := b.x + frag.x, b.y + frag.y
			if !ok {
				area, ok = {x = x, y = y}, true
				right = x + frag.w
			}
			if turned {
				area.x = x
			} else {
				right = x + frag.w
			}
			bottom = y + frag.h
		}
	}
	area.x += s.length[.Border_Left_Width].px
	area.y += s.length[.Border_Top_Width].px
	area.w = max(right - s.length[.Border_Right_Width].px - area.x, 0)
	area.h = max(bottom - s.length[.Border_Bottom_Width].px - area.y, 0)
	return
}

// Whether an item is the one of an inline element, or in it
@(private = "file")
is_in_item :: proc "contextless" (l: ^Layout, item: u32, node: Id) -> bool {
	for at := item; at != 0; at = l.items[at].above {
		if l.items[at].node == node {
			return true
		}
	}
	return false
}

// How far `position: relative` moves what is between a fixed box and the one that holds it. All of that moves it when it is shown,
// but only counts for where it would have been. https://www.w3.org/TR/css-position-3/#staticpos-rect
@(private)
moved_between :: proc "contextless" (l: ^Layout, box, holder: u32) -> (x, y: f32) {
	if style(l, box).word[.Position] != .Fixed {
		return
	}
	for at := box; at != 0 && at != holder; at = l.boxes[at].parent {
		b := &l.boxes[at]
		if b.kind == .Lines {
			continue
		}
		around := l.boxes[b.parent].parent if l.boxes[b.parent].kind == .Lines else b.parent
		dx, dy := moved_by(l, b.item, around)
		if s := style(l, at); s.word[.Position] == .Relative {
			rx, ry := relative_by(l, s, around)
			dx, dy = dx + rx, dy + ry
		}
		x += dx
		y += dy
	}
	return
}

@(private)
waiting_lay :: proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	b.placing = true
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
	static.x, static.y = place_out(l, b.parent, holder, item, static.x, static.y, is_below(l, box))
	moved_x, moved_y := f32(0), f32(0)
	if item == 0 {
		moved_x, moved_y = moved_between(l, box, holder)
	}
	px, py = px + moved_x, py + moved_y
	static.x, static.y = static.x + moved_x, static.y + moved_y
	word := [2]css.Word{.Start, .Start} // how it stands in there
	back := false // and that begins at the right
	if parent.kind == .Grid || parent.kind == .Flex {
		static = {px + parent.pad[.Left], py + parent.pad[.Top], parent.w - across(parent.pad), parent.h - upright(parent.pad)}
		word, back = static_words(l, b.parent, box)
	} else {
		back = parent.from_right if parent.kind == .Lines else from_right(style(l, b.parent))
		if is_aside(l, b.parent) { // the next box there would begin at another side
			back = begins_behind(style(l, b.parent), true)
			word[1] = .End if begins_behind(style(l, b.parent), false) else .Start
		}
	}
	if b.fixed { // the holder is a grid: see areas_give
		area = {area.x + b.flexed, area.y + b.base, b.w, b.h}
		static = area if holder == b.parent else static
	}
	p := Placing{box, holder, item, px, py, area, area, {}, static, word, back, l.strip_count > 1 && !b.fixed && (parent.kind == .Grid || parent.kind == .Flex)}
	options: [FALLBACKS_MOST + 1]css.Option
	fits := placing_try(l, &p, {})
	if order := css.try_order_of(l.c, s); order != .Normal {
		// https://drafts.csswg.org/css-anchor-position-1/#position-try-order-property: what has the most room is tried first
		down := order == .Most_Height || order == (.Most_Inline if is_upright(s) else .Most_Block)
		count := 1 + css.fallbacks_of(l.c, s, options[1:], is_upright(s)) // the first is the box as it is
		rooms: [FALLBACKS_MOST + 1]f32
		for i in 0 ..< count {
			if i > 0 {
				if !may_repeat(l) {
					count = i
					break
				}
				placing_try(l, &p, options[i])
			}
			option, room := options[i], p.room[1 if down else 0]
			at := i
			for ; at > 0 && rooms[at - 1] < room; at -= 1 {
				options[at], rooms[at] = options[at - 1], rooms[at - 1]
			}
			options[at], rooms[at] = option, room
		}
		if count > 1 {
			fits = false
			for option in options[:count] {
				fits = placing_try(l, &p, option)
				if fits {
					break
				}
			}
			if !fits {
				placing_try(l, &p, {})
			}
		}
	} else if !fits { // https://drafts.csswg.org/css-anchor-position-1/#fallback-apply
		count := css.fallbacks_of(l.c, s, options[:FALLBACKS_MOST], is_upright(s))
		for option in options[:count] {
			if fits || !may_repeat(l) {
				break
			}
			fits = placing_try(l, &p, option)
		}
		if !fits && count > 0 {
			placing_try(l, &p, {})
		}
	}
	b.flexed, b.base, b.least, b.most = p.used.x, p.used.y, p.used.w, p.used.h // for insets_of
	b.placing, b.placed = false, true
	out_break(l, box, holder, item)
}

@(private = "file")
FALLBACKS_MOST :: 8 // our choice: the specification wants five

@(private = "file")
Placing :: struct {
	box, holder, item: u32,
	px, py:       f32, // where its parent is on the page
	area:         Rect, // that it is placed in
	used:         Rect, // the same, or what position-area makes of it
	room:         [2]f32, // between the insets
	static:       Rect,
	word:         [2]css.Word,
	back:         bool,
	in_strip:     bool, // `static` is a container that can be cut into columns, which the area is not in
}

// Whether a positioned box would have stood right below what is before it. If a column ends there, that is still in this column.
@(private = "file")
is_below :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if l.strip_count <= 1 || l.boxes[b.parent].kind != .Block {
		return false
	}
	for child := l.boxes[b.parent].first; child != 0 && child != box; child = l.boxes[child].next {
		if k := &l.boxes[child]; is_flowing(k) && k.h > 0 && abs(k.y + k.h - b.y) < 0.01 {
			return true
		}
	}
	return false
}

// How much room there is from where a box without insets stands to the edge of its area, which can be on both sides
@(private = "file")
static_room :: proc "contextless" (p: ^Placing, axis: int) -> f32 {
	at, size := p.static.x if axis == 0 else p.static.y, p.static.w if axis == 0 else p.static.h
	from, all := p.area.x if axis == 0 else p.area.y, p.area.w if axis == 0 else p.area.h
	#partial switch p.word[axis] {
	case .Center, .Safe_Center: return 2 * min(at + size / 2 - from, from + all - at - size / 2)
	}
	is_end := p.word[axis] == .End || p.word[axis] == .Safe_End
	return at + size - from if is_end != (p.back && axis == 0) else from + all - at
}

// Lays a positioned box out, and says whether it fits in between its insets. Flipped, that is done in a mirror, so that all
// that is said for the one side counts for the other.
@(private = "file")
placing_try :: proc "contextless" (l: ^Layout, p: ^Placing, option: css.Option) -> (fits: bool) {
	box, holder, area, static := p.box, p.holder, p.area, p.static
	b, s := &l.boxes[box], style(l, box)
	flipped := option.flips
	part, in_part := anchors_use(l, box, holder, p.item, area, option)
	if in_part {
		area = part.area
	}
	p.used = area
	edges_make(l, box, area.w)
	own := [2]css.Word{s.word[.Justify_Self], s.word[.Align_Self]}
	brings := b.kind == .Picture || b.kind == .Control
	size := [2]f32{-1, -1}
	insets := [2][2]css.Len{{s.length[.Left], s.length[.Right]}, {s.length[.Top], s.length[.Bottom]}}
	if in_part { // https://drafts.csswg.org/css-anchor-position-1/#position-area: no inset is auto then
		for &pair in insets {
			for &inset in pair {
				inset = {} if is_auto(inset) else inset
			}
		}
	}
	stretches: [2]bool
	for i in 0 ..< 2 {
		first, last := css.Lengths.Margin_Left if i == 0 else .Margin_Top, css.Lengths.Margin_Right if i == 0 else .Margin_Bottom
		held := !is_auto(insets[i][0]) && !is_auto(insets[i][1])
		normal := own[i] == .Auto || own[i] == .Normal
		stretches[i] = held && !brings && b.kind != .Table && (normal && !in_part || own[i] == .Stretch && (in_part || !is_auto(s.length[first]) && !is_auto(s.length[last])))
	}
	x0, x1 := area.x + length(insets[0][0], area.w), area.x + area.w - length(insets[0][1], area.w)
	y0, y1 := area.y + length(insets[1][0], area.h), area.y + area.h - length(insets[1][1], area.h)
	p.room = {x1 - x0, y1 - y0}
	// https://www.w3.org/TR/css-position-3/#abspos-auto-size
	ratio := ratio_of(l, box)
	outer_room := l.room
	defer l.room = outer_room
	l.room = {box, max(static_room(p, 0) if is_auto(insets[0][0]) && is_auto(insets[0][1]) else x1 - x0, 0), max(static_room(p, 1) if is_auto(insets[1][0]) && is_auto(insets[1][1]) else y1 - y0, 0)}
	b.tall, b.natural = -1, -1
	tall, by_height := height_from(l, box, .Height, area.h)
	if by_height {
		b.tall = height_limit(l, box, tall, area.h)
	} else if s.length[.Height].kind == .Auto && stretches[1] && ratio == 0 {
		b.tall = height_limit(l, box, height_own(l, box, max(y1 - y0 - upright(b.margin), 0), area.h), area.h)
	}
	by_height &&= ratio > 0 // the width follows from it
	if s.length[.Width].kind == .Auto && !brings && !by_height {
		if stretches[0] {
			size[0] = width_limit(l, box, ratio_limit(l, box, width_own(l, box, max(x1 - x0 - across(b.margin), 0), area.w), area.h), area.w)
		} else {
			room := x1 - x0
			if is_auto(insets[0][0]) && is_auto(insets[0][1]) { // from where it stands to the edge
				room = static_room(p, 0)
			}
			if ratio == 0 || is_auto(s.length[.Height]) && !stretches[1] {
				size[0] = shrink(l, box, max(room - across(b.margin), 0))
				edges_make(l, box, area.w)
				size[0] = width_limit(l, box, ratio_limit(l, box, size[0], area.h), area.w)
			}
		}
	}
	if s.length[.Height].kind == .Auto && stretches[1] && (ratio == 0 || size[0] < 0 && s.length[.Width].kind == .Auto) {
		size[1] = height_limit(l, box, height_own(l, box, max(y1 - y0 - upright(b.margin), 0), area.h), area.h)
	}
	lay_alone(l, box, area.w, size[0], size[1], area.h)
	around := l.boxes[holder].parent if holder != 0 && l.boxes[holder].kind == .Lines else holder
	b.flipped = flipped
	for i in 0 ..< 2 { // where it would have been is the same in the mirror
		b.flipped[i] &&= !is_auto(insets[i][0]) || !is_auto(insets[i][1])
	}
	turned := (around != 0 && from_right(style(l, around))) != b.flipped.x // https://www.w3.org/TR/CSS22/visudet.html#abs-non-replaced-width
	margins := [4]css.Len{s.length[.Margin_Left], s.length[.Margin_Right], s.length[.Margin_Top], s.length[.Margin_Bottom]}
	if in_part { // and no margin
		margins = {}
	}
	x := abs_place(insets[0], {x0, x1}, {static.x, static.x + static.w}, b.w, own[0], p.word[0], margins[0], margins[1], &b.margin[.Left], &b.margin[.Right], turned = turned, back = p.back)
	y := abs_place(insets[1], {y0, y1}, {static.y, static.y + static.h}, b.h, own[1], p.word[1], margins[2], margins[3], &b.margin[.Top], &b.margin[.Bottom], true, turned = b.flipped.y)
	if in_part {
		x = b.margin[.Left] + part_place(l, box, holder, &part, 0, {x0, x1}, b.w + across(b.margin), own[0])
		y = b.margin[.Top] + part_place(l, box, holder, &part, 1, {y0, y1}, b.h + upright(b.margin), own[1])
	}
	if stands := ([2]bool{is_auto(insets[0][0]) && is_auto(insets[0][1]), is_auto(insets[1][0]) && is_auto(insets[1][1])}); p.in_strip && stands != {} { // first comes its place in there, and then where that is
		own_y := y if stands.y else abs_place({{kind = .Auto}, {kind = .Auto}}, {}, {static.y, static.y + static.h}, b.h, own[1], p.word[1], {}, {}, &b.margin[.Top], &b.margin[.Bottom], true)
		to_x, to_y := place_out(l, b.parent, holder, p.item, x if stands.x else static.x, own_y)
		x = to_x if stands.x else x
		y = to_y if stands.y else y
	}
	if is_auto(insets[0][0]) && is_auto(insets[0][1]) {
		x0, x1 = min(x0, static.x), max(x1, static.x + static.w)
	}
	if is_auto(insets[1][0]) && is_auto(insets[1][1]) {
		y0, y1 = min(y0, static.y), max(y1, static.y + static.h)
	}
	SLACK :: 0.01 // for the rounding
	fits = x - b.margin[.Left] >= x0 - SLACK && x + b.w + b.margin[.Right] <= x1 + SLACK
	fits &&= y - b.margin[.Top] >= y0 - SLACK && y + b.h + b.margin[.Bottom] <= y1 + SLACK
	if b.flipped.x {
		x = 2 * area.x + area.w - x - b.w
		b.margin[.Left], b.margin[.Right] = b.margin[.Right], b.margin[.Left]
	}
	if b.flipped.y {
		y = 2 * area.y + area.h - y - b.h
		b.margin[.Top], b.margin[.Bottom] = b.margin[.Bottom], b.margin[.Top]
	}
	b.x, b.y = x - p.px, y - p.py
	return
}

// Where the border box begins in one direction, between `room` or in the place that it would have had, which can begin at the right.
// https://www.w3.org/TR/css-position-3/#abspos-margins https://www.w3.org/TR/css-position-3/#abspos-alignment
@(private)
abs_place :: proc "contextless" (inset: [2]css.Len, room, static: [2]f32, size: f32, own, word: css.Word, before, after: css.Len, margin, margin_after: ^f32, down := false, turned := false, back := false) -> f32 {
	left, right := !is_auto(inset[0]), !is_auto(inset[1])
	if !left && !right {
		spare := static[1] - static[0] - size - margin^ - margin_after^
		to := aligned(word, spare)
		at := spare / 2 if to == .Center else spare if to == .End else 0
		return static[0] + margin^ + (spare - at if back else at)
	}
	if !left {
		return room[1] - margin_after^ - size
	}
	if !right {
		return room[0] + margin^
	}
	spare := room[1] - room[0] - size - margin^ - margin_after^
	switch {
	case is_auto(before) && is_auto(after): margin^ = spare / 2 if spare > 0 || down else spare if turned else 0
	case is_auto(before): margin^ = spare
	case is_auto(after):
	case:
		#partial switch aligned(own, spare) {
		case .Center: return room[0] + margin^ + max(spare, 0) / 2
		case .End, .Flex_End, .Self_End, .Right: return room[0] + margin^ + max(spare, 0)
		case .Auto, .Normal, .Stretch: return room[0] + margin^ + (spare if turned else 0) // the inset at its end does not count
		}
	}
	return room[0] + margin^
}

// How a positioned box would stand in a container if it was its only item: at the start, the middle or the end,
// and whether it starts at the right.
// https://www.w3.org/TR/css-flexbox-1/#abspos-items https://www.w3.org/TR/css-grid-1/#abspos-items
@(private)
static_words :: proc "contextless" (l: ^Layout, parent, box: u32) -> (words: [2]css.Word, back: bool) {
	s := style(l, parent)
	cross := align_of(l, parent, box)
	main := justify_of(l, parent, box)
	is_flex := l.boxes[parent].kind == .Flex
	f := flex_new(l, parent) if is_flex else Flex{is_row = true}
	if is_flex {
		main = flow_word(l, parent, 0, s.word[.Justify_Content])
		#partial switch main {
		case .Space_Around, .Space_Evenly: main = .Center
		case .Space_Between, .Stretch, .Normal: main = .Flex_Start
		case .Left, .Right: main = flex_side(l, &f, main)
		}
		if f.upside {
			cross = .Flex_End if cross == .Flex_Start || cross == .Normal || cross == .Stretch else .Flex_Start if cross == .Flex_End else cross
		}
	}
	one :: proc "contextless" (word: css.Word, backwards: bool) -> css.Word {
		#partial switch word {
		case .Center, .Safe_Center, .Safe_End: return word
		case .Flow_End, .End, .Self_End, .Right: return .End
		case .Flex_End:   return .Start if backwards else .End
		case .Flex_Start: return .End if backwards else .Start
		}
		return .Start
	}
	for turns, i in lanes_back(l, parent) { // where the first item would be
		word := &main if i == 0 else &cross
		word^ = .End if turns && (word^ == .Normal || word^ == .Stretch) else word^
	}
	words = {one(main, f.backwards), one(cross, false)}
	if !f.is_row {
		words = {words[1], words[0]}
	}
	if f.below {
		words[1] = .End if words[1] == .Start else .Start if words[1] == .End || words[1] == .Safe_End else words[1]
	}
	back = f.back if is_flex else columns_back(l, parent)
	if is_turned(l, parent) { // Then it is where the first row would be: https://www.w3.org/TR/css-writing-modes-4/#block-flow
		back = s.word[.Writing_Mode] == .Vertical_Rl || s.word[.Writing_Mode] == .Sideways_Rl
	}
	return
}