package layout

import "lib:web/css"
import "lib:web/html"

/*
Boxes that end before all that is in them is shown. https://drafts.csswg.org/css-overflow-4/#line-clamp

Such a box ends at a clamp point: between two lines, or between two boxes in its flow that stand below each other. That is the first
one behind so many lines, or the last one that leaves the box no higher than it can be. All in the flow behind it, and what floats
there, gets a place and is hidden, and the line right before it ends with the dots. What is positioned is only hidden with the
box that holds it.

As dots and margins change how high all is, a height is only known once the box was laid out up to a point. So the points are
counted first, and then tried from the last one that can do. Lines are only balanced once it is known which of them are shown, so that
they are not while the points are counted.
*/

@(private)
Clamp :: struct {
	root:   u32, // the box whose flow this is, or 0 if it shows all
	lines:  int, // that are still shown
	points: int, // clamp points up to the one where it ends
	passed: int, // so many are behind us
	near:   int, // which of those was the last one above `limit`
	limit:  f32,
	done:   bool, // what comes now is hidden
	counts: bool, // the points are only counted, so that no lines are balanced
	uneven: bool, // there are some that would be
	spare:  f32, // how much less high the last lines so far would be if the box ended behind them, see trim.odin
}

@(private = "file")
NO_LIMIT :: f32(1e9)

@(private = "file")
SLACK :: f32(0.01) // for the rounding

@(private)
is_clamped :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	#partial switch l.boxes[box].kind {
	case .Block, .Cell, .Caption: return style(l, box).clamps && !is_multicol(l, box) && !is_fieldset(l, box) // whose content is a box in it
	}
	return false
}

// Lays out what is in such a box, with the margins at its end. `inside` is its height if that is known, or -1.
@(private)
clamped_lay :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, inside, height_around: f32) {
	s := style(l, box)
	limit := NO_LIMIT
	if s.max_auto || s.max_lines == 0 { // https://drafts.csswg.org/css-overflow-4/#auto-clamp-point
		if limit = inside; inside < 0 {
			limit = height_limit(l, box, NO_LIMIT, height_around) - upright(l.boxes[box].pad)
		}
	}
	from, frags := f^, l.frag_count
	clamp_ := Clamp{root = box, lines = int(s.max_lines) if s.max_lines > 0 else max(int), points = max(int), limit = limit}
	l.clamp = clamp_
	l.clamp.counts = limit < NO_LIMIT
	children_lay(l, box, f, 0, f.width, inside, true)
	commit(l, f)
	near := l.clamp.near
	if l.clamp.uneven && f.y <= limit + SLACK { // all of it can be shown
		f^ = from
		l.frag_count, l.float_count = frags, from.floats
		l.clamp = clamp_
		children_lay(l, box, f, 0, f.width, inside, true)
		commit(l, f)
	}
	for points := near; f.y > limit + SLACK && points >= 0; points -= 1 {
		f^ = from
		l.frag_count, l.float_count = frags, from.floats
		l.clamp = clamp_
		l.clamp.points, l.clamp.done = points, points == 0
		children_lay(l, box, f, 0, f.width, inside, true)
		commit(l, f)
		if !may_repeat(l) {
			break
		}
	}
}

// Goes past a clamp point at `y` in the flow. True if the box ends there.
@(private)
clamp_point :: proc "contextless" (l: ^Layout, y: f32) -> bool {
	c := &l.clamp
	c.points -= 1
	c.passed += 1
	if y <= c.limit + SLACK {
		c.near = c.passed
	}
	c.done = c.lines <= 0 || c.points <= 0
	return c.done
}

// Whether there is a clamp point behind a Lines that is not in it
@(private = "file")
is_followed :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for at := box; at != 0 && at != l.clamp.root; at = l.boxes[at].parent {
		if flow_next(l, l.boxes[at].next) != 0 {
			return true
		}
	}
	return false
}

// Whether another line follows from a place in an item on. https://www.w3.org/TR/css-inline-3/#invisible-line-boxes
@(private)
has_line :: proc "contextless" (l: ^Layout, number: u32, at: int) -> bool {
	at := at
	for number := number; number != 0; number, at = l.items[number].next, 0 {
		item := &l.items[number]
		switch item.kind {
		case .Atom, .Break: return true
		case .Open, .Close:
			if edge, margin := item_edges(l, item, 0); edge > 0 || margin != 0 {
				return true
			}
		case .Text:
			wrap := wrap_of(&l.c.styles[item.style])
			if wrap.keeps && at < len(item.text) {
				return true
			}
			for c in transmute([]u8)item.text[min(at, len(item.text)):] {
				if !html.is_space(c) || wrap.lines && c == '\n' {
					return true
				}
			}
		case .Float, .Out, .Chance:
		}
	}
	return false
}

// Ends a line, with dots if the box around ends right behind it. True if that is before the end of the Lines, which is at `top` in the
// flow: `number` and `at` are where the next line would begin.
@(private)
line_close :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, fits: ^Mark, number: u32, at: int, above: u32, forced: bool, top: f32) -> bool {
	c := &l.clamp
	if c.root == 0 {
		line_end(l, box, line, forced, above)
		if line.trims_end && !has_line(l, number, at) {
			line_trim(l, box, line)
		}
		return false
	}
	has_more := has_line(l, number, at)
	rest, above := number, above
	left_out := false
	if (c.lines == 1 || c.points == 1) && (has_more || is_followed(l, box)) {
		if text := dots_text(l, style(l, box)); text != "" {
			left_out = dots_add(l, box, line, fits, text, above)
			rest = fits.item if left_out else rest
			above = 0
		}
	}
	line_end(l, box, line, forced, above)
	c.lines -= 1
	spare := line.spare[1] if line.trims_cut else 0
	ends := has_more && clamp_point(l, top + line.y - spare)
	if c.spare = 0; ends && line.trims_cut || !has_more && (line.trims_end || line.trims_cut && (c.lines <= 0 || c.points <= 1)) {
		line_trim(l, box, line)
	} else if !has_more {
		c.spare = spare
	}
	if ends && line.rest == PLACE_END {
		line.rest = {number, at}
	}
	if ends || left_out {
		rest_hide(l, box, rest, line.y)
	}
	return ends
}

// What is positioned there still has a place, which is where the next line would be.
@(private = "file")
rest_hide :: proc "contextless" (l: ^Layout, box, from: u32, y: f32) {
	b := &l.boxes[box]
	b.stopped = true
	for number := from; number != 0; number = l.items[number].next {
		inner := l.items[number].box
		#partial switch l.items[number].kind {
		case .Atom, .Float: l.boxes[inner].hidden = true
		case .Out:
			l.boxes[inner].x, l.boxes[inner].y = b.w if b.from_right else 0, y
			wait(l, inner)
		}
	}
}

// -- The dots: https://drafts.csswg.org/css-overflow-4/#block-ellipsis --

// What always ends a line: https://www.w3.org/TR/css-text-3/#line-break-details
@(private = "file")
is_break :: proc "contextless" (c: rune) -> bool {
	return c >= '\n' && c <= '\r' || c == 0x85 || c == 0x2028 || c == 0x2029
}

@(private = "file")
dots_text :: proc "contextless" (l: ^Layout, s: ^css.Style) -> string {
	root := style(l, l.clamp.root)
	switch root.dots {
	case .None:
	case .Three: return DOTS
	case .Text:
		text := css.text_of(l.c, css.rare_of(l.c, root).block_ellipsis)
		breaks := false
		for at := 0; at < len(text); {
			breaks |= is_break(char_next(text, &at))
		}
		if !breaks || l.text_used + len(text) > len(l.texts) {
			return text
		}
		start := l.text_used
		was_break := false
		for at := 0; at < len(text); { // breaks next to each other are one space
			from := at
			breaks = is_break(char_next(text, &at))
			if !breaks {
				l.text_used += copy(l.texts[l.text_used:], text[from:at])
			} else if !was_break {
				l.texts[l.text_used] = ' '
				l.text_used += 1
			}
			was_break = breaks
		}
		return string(l.texts[start:l.text_used])
	}
	return ""
}

@(private)
dots_wide :: proc "contextless" (l: ^Layout, s: ^css.Style) -> f32 {
	text := dots_text(l, s)
	return l.measure(l.user_ptr, s, text) if text != "" else 0
}

// Whether the dots fit behind what is in the line so far
@(private)
has_room :: proc "contextless" (line: ^Line, dots: f32) -> bool {
	return dots > 0 && line.filled && line.x - line.spaces + dots <= line.right - line.left - line.inset + SLACK
}

// Puts the dots at the end of a line, right in the block around it. What is in their way goes: from the last place on where the line
// can be broken, or else letter by letter. True if it was the former.
@(private = "file")
dots_add :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, fits: ^Mark, text: string, above: u32) -> (left_out: bool) {
	own := style(l, box)
	above := above
	wide := l.measure(l.user_ptr, own, text)
	room := line.right - line.left - line.inset
	if line.x - line.spaces + wide > room + SLACK {
		if fits.item != 0 {
			mark_return(l, line, fits)
			above, left_out = fits.above, true
			line.rest = {fits.item, fits.at}
		} else {
			above = letters_leave(l, line, room - wide, above)
			line.rest = line.from
		}
	}
	if line.spaces > 0 {
		blanks_leave(l, line, l.frag_count, line.gap, true)
		for &frag in l.frags[line.first:l.frag_count] {
			blank_leave(&frag, line.gap, line.spaces)
		}
		line.x -= line.spaces
	}
	line.blanks = {}
	for at := above; at != 0; at = l.items[at].above { // these end before the dots
		if number := int(l.items[at].frag); number != 0 && number >= line.first && number < l.frag_count {
			l.frags[number].w = max(line.x - l.frags[number].x, 0)
			l.frags[number].ends -= {.Right}
		}
	}
	node := l.boxes[l.boxes[box].parent].node
	has_some := false
	for frag in l.frags[line.first:l.frag_count] {
		has_some |= frag.kind != .Back || frag.w > 0
		node = frag.node if frag.kind == .Text && frag.node != 0 else node
	}
	if !has_some { // the line is as high as one of the block
		l.frag_count = line.first
		line.x, line.reach, line.apart_count = line.indent, REACH_NONE, 0
	}
	ascent, descent := letters_reach(l, line, own)
	frag_add(l, {
		kind = .Text, node = node, style = l.boxes[box].style, x = line.x, y = ascent, w = wide, h = ascent + descent, ascent = ascent, text = text,
		level = 1 if l.boxes[box].from_right else 0, gap = 255,
	})
	line.x += wide
	line.filled = true
	return
}

// Leaves out all in a line that goes beyond `limit`, and says which inline element is open there.
@(private = "file")
letters_leave :: proc "contextless" (l: ^Layout, line: ^Line, limit: f32, above: u32) -> (open: u32) {
	end := line.indent
	search: for ; l.frag_count > line.first; l.frag_count -= 1 {
		frag := &l.frags[l.frag_count - 1]
		#partial switch frag.kind {
		case .Text:
			if frag.x >= limit {
				continue
			}
			s := &l.c.styles[frag.style]
			if frag.x + frag.w > limit + SLACK {
				frag.text, frag.w = text_until(l, s, frag.text, limit - frag.x, false)
				if !wrap_of(s).keeps && len(frag.text) > 0 && frag.text[len(frag.text) - 1] == ' ' {
					frag.text = frag.text[:len(frag.text) - 1]
					frag.w = l.measure(l.user_ptr, s, frag.text)
				}
			}
			if frag.text != "" {
				end, open = frag.x + frag.w, frag.above
				break search
			}
		case .Picture:
			if frag.x + frag.w <= limit + SLACK {
				end, open = frag.x + frag.w, l.boxes[frag.box].item
				break search
			}
			l.boxes[frag.box].hidden = true
		case .Back:
			if frag.w > 0 && frag.x + frag.w <= limit + SLACK {
				end, open = frag.x + frag.w, l.items[frag.above].above
				break search
			}
		}
	}
	for &frag in l.frags[line.first:l.frag_count] {
		if frag.kind == .Back && frag.w >= 0 && frag.x + frag.w > end {
			frag.w = max(end - frag.x, 0)
			frag.ends -= {.Right}
		}
	}
	line.x, line.blanks = end, {}
	return
}

// -- Showing what is left --

// Of a hidden box: only what is positioned in it by a box around it.
@(private)
hidden_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, box, top: u32, x, y: f32, frame: u16) {
	b := &l.boxes[box]
	if b.out && box != top {
		if holder, _ := holder_of(l, box); holder == 0 || !box_within(l, holder, top) {
			box_show(l, sh, box, x, y, frame, false)
			return
		}
	}
	for number := b.item if b.kind == .Lines else 0; number != 0; number = l.items[number].next {
		if inner := l.items[number].box; inner != 0 {
			hidden_show(l, sh, inner, top, x + b.x, y + b.y, frame)
		}
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		hidden_show(l, sh, child, top, x + b.x, y + b.y, frame)
	}
}

// Whether an inline element begins behind the last line that is shown, so that what it holds is hidden as well
@(private)
is_left_out :: proc "contextless" (l: ^Layout, holder, item: u32) -> bool {
	stops := false
	for child := l.boxes[holder].first; child != 0; child = l.boxes[child].next {
		stops |= l.boxes[child].kind == .Lines && (l.boxes[child].hidden || l.boxes[child].stopped)
	}
	if !stops {
		return false
	}
	_, is_there := inline_area(l, holder, item)
	return !is_there
}

// Floats are cut off where the content of such a box ends: `y` is where the box that a float is in begins on the page.
// https://drafts.csswg.org/css-overflow-4/#continue
@(private)
float_frame :: proc "contextless" (l: ^Layout, float: u32, y: f32, outer: u16) -> u16 {
	y := y
	root := l.boxes[float].parent
	for root != 0 && (l.boxes[root].kind == .Lines || !is_own_flow(l, root)) {
		y -= l.boxes[root].y
		root = l.boxes[root].parent
	}
	if root == 0 || !is_clamped(l, root) {
		return outer
	}
	b := &l.boxes[root]
	bottom := y + b.h - b.pad[.Bottom]
	at := l.boxes[float].parent
	above := f32(0)
	for ; at != root; at = l.boxes[at].parent {
		above += l.boxes[at].y
	}
	if y + above + l.boxes[float].y + l.boxes[float].h <= bottom + SLACK {
		return outer
	}
	FAR :: 1e6
	r := Rect{-FAR, -FAR, 11 * FAR, FAR + bottom}
	return frame_add(l, {kind = .Cut, outer = outer, node = b.node, style = b.style, rect = r, cut = r})
}
