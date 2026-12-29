package layout

import "lib:web/css"

/*
Boxes with columns. https://www.w3.org/TR/css-multicol-1/ https://www.w3.org/TR/css-break-3/

What is in such a box is laid out as one strip, as wide as a column and as high as it likes. Then that is cut into slices, one for
each column. All places in the strip stay from the corner of the parent, as everywhere else; only `show` and `strip_out` know where
a slice is on the page.

What cannot be cut moves down to the next slice, and so does all behind it. That is done by going through the boxes once more,
and changes no more than Box.y, Box.h and Frag.y. How far they moved is kept beside them, so it can be done again: for columns of
another height until they are even, and once the box itself turns out to be in a column.

Left out: repeated heads of tables, a spanner that is cut itself, text that gets another width beside a float that moved, columns that
are made even for what is positioned in them, and a negative margin that goes back over the begin of a column.
*/

// A box with columns
Strip :: struct {
	box:     u32,
	outer:   u32, // the strip that the box is in, or 0
	first:   u32, // of its slices
	near:    u32, // the one that was found the last time
	count:   int, // columns beside each other
	w, gap, room: f32, // of a column, between two of them, and of all
	turned:  bool, // the first column is at the right
	fills:   bool, // each column is filled before the next one, else they are made even
	inside:  f32, // as high as the columns can get, or -1
	top:     f32, // where they begin in the outer strip
	reach:   f32, // how far down the positioned boxes in it go
	segment: int, // the rows of columns so far
	heights: [SEGMENTS_MOST]f32, // that are tried for these, or ENDLESS
	rows:    [SEGMENTS_MOST]Segment,
}

@(private)
SEGMENTS_MOST :: 12 // our choice: rows of columns in one box that are made even

// What became of a row of columns
@(private)
Segment :: struct {
	short:   f32, // how much higher it has to be at least for one of its cuts to be somewhere else
	broken:  bool, // one of them is where there should be none
	length:  f32,
	columns: int,
	ended:   bool, // what is in it does not go on in the next row
	spanned: bool, // as a spanner follows
}

// A part of a strip
Slice :: struct {
	from, to: f32, // in the strip
	high:     f32, // of the column. The slice is higher if something that cannot be cut goes out of it
	x, y:     f32, // where that is, from the corner of the content of the box
	used:     f32, // how much of it has something in it
	next:     u32,
	outer:    u32, // the slice of the outer strip that it is in
	spanner:  u32, // the only box in it, or 0
	column:   u16,
	segment:  u16,
}

// A slice while it is shown. What is in it has the coordinates of the page
View :: struct {
	outer:       u16,
	strip:       u32,
	dx, dy:      f32, // from where it would be without columns
	top, bottom: f32,
	under:       f32, // the bottom for what goes out of the column
	is_first:    bool, // of its strip: what is above it is seen as well
	spanner:     u32,
}

@(private)
ENDLESS :: f32(1e8)
@(private)
NEAR :: f32(0.01) // for the rounding

@(private)
Breaker :: struct {
	l:            ^Layout,
	strip:        u32,
	above, below: f32, // what boxes around repeat in each slice of their borders and paddings: box-decoration-break
	goes_out:     bool, // something in the box that is cut now goes out of its column
}

// Where floats end, in the strip, without the cuts and with them
@(private)
Float_Ends :: struct {
	old, new: f32,
}
@(private)
FLOATS_NONE :: Float_Ends{-ENDLESS, -ENDLESS}

// Makes a strip of a box if it is to have columns: from then on what is in it is `w` wide. 0 if it has none.
// https://www.w3.org/TR/css-multicol-1/#pseudo-algorithm
@(private)
strip_open :: proc "contextless" (l: ^Layout, box: u32, room, inside: f32) -> (number: u32, w: f32) {
	b, s := &l.boxes[box], style(l, box)
	if b.kind != .Block || b.has_legend || !css.has_columns(l.c, s) || s.word[.Display] == .Layout || turns_inside(l, box) {
		return 0, room
	}
	number = b.strip
	if number == 0 {
		if l.strip_count == len(l.strips) {
			l.cut = true
			return 0, room
		}
		number = u32(l.strip_count)
		l.strip_count += 1
		l.strips[number] = {}
		b.strip = number
	}
	t := &l.strips[number]
	slices_free(l, t)
	t^ = {box = box, room = room, inside = inside, turned = from_right(s)}
	t.count, t.gap = columns_of(l, s, room)
	t.w = max((room - f32(t.count - 1) * t.gap) / f32(t.count), 0)
	if most, ok := height_from(l, box, .Max_Height, -1); ok && inside < 0 {
		t.inside = max(most - upright(b.pad), 0)
	}
	t.fills = s.word[.Column_Fill] == .Auto
	return number, t.w
}

// Whether the lines of some child run the other way. Those are not laid out like that, so there is nothing that could be cut.
@(private)
turns_inside :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	upright_ := is_upright(style(l, box))
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Lines && is_upright(style(l, child)) != upright_ {
			return true
		}
	}
	return false
}

@(private)
columns_of :: proc "contextless" (l: ^Layout, s: ^css.Style, room: f32) -> (count: int, gap: f32) {
	r := css.rare_of(l.c, s)
	gap = s.size if s.length[.Column_Gap].kind == .Normal else max(length(s.length[.Column_Gap], room), 0)
	count = int(r.column_count)
	if r.column_width > 0 {
		fits := max(int(min((room + gap) / max(r.column_width + gap, 1) + NEAR, css.COLUMNS_MOST)), 1)
		count = fits if count == 0 else min(count, fits)
	}
	return max(count, 1), gap
}

// How wide a box with columns wants to be. https://www.w3.org/TR/css-sizing-3/#multicol-intrinsic
@(private)
columns_widths :: proc "contextless" (l: ^Layout, s: ^css.Style, least, most: f32) -> (lo, hi: f32) {
	r := css.rare_of(l.c, s)
	gap := s.size if s.length[.Column_Gap].kind == .Normal else length(s.length[.Column_Gap], 0)
	count := f32(max(r.column_count, 1))
	lo, hi = least, most
	if r.column_width > 0 {
		lo = min(least, r.column_width)
		hi = max(most, r.column_width)
	} else {
		lo = least * count + gap * (count - 1)
	}
	return lo, max(hi * count + gap * (count - 1), lo)
}

// -- Slices --

@(private)
slices_free :: proc "contextless" (l: ^Layout, t: ^Strip) {
	if t.first == 0 {
		return
	}
	last := t.first
	for l.slices[last].next != 0 {
		last = l.slices[last].next
	}
	l.slices[last].next = l.slice_free
	l.slice_free = t.first
	t.first, t.near = 0, 0
}

@(private)
slice_new :: proc "contextless" (l: ^Layout, slice: Slice) -> (number: u32) {
	if l.slice_free != 0 {
		number = l.slice_free
		l.slice_free = l.slices[number].next
	} else {
		if l.slice_count == len(l.slices) {
			l.cut = true
			return 0
		}
		number = u32(l.slice_count)
		l.slice_count += 1
	}
	l.slices[number] = slice
	return
}

// The first slice of a new row, that begins at `from` in the strip and at `y` in the box
@(private)
row_begin :: proc "contextless" (l: ^Layout, t: ^Strip, from, y: f32, outer: u32) -> u32 {
	room := ENDLESS
	if outer != 0 {
		room = l.slices[outer].from + l.slices[outer].high - t.top - y
	}
	if t.inside >= 0 {
		room = min(room, t.inside - y)
	}
	high := max(min(room, t.heights[min(t.segment, SEGMENTS_MOST - 1)]), 1) // https://www.w3.org/TR/css-break-3/#breaking-rules
	return slice_new(l, {from = from, to = from + high, high = high, x = t.room - t.w if t.turned else 0, y = y, outer = outer, segment = u16(t.segment)})
}

// The slice behind another one, which is made if there is none yet. 0: there is no room for it
@(private)
slice_next :: proc "contextless" (l: ^Layout, number, at: u32) -> (next: u32) {
	s, t := &l.slices[at], &l.strips[number]
	if s.next != 0 {
		return s.next
	}
	high := s.high
	if s.spanner == 0 && int(s.column) + 1 >= t.count && t.outer != 0 && s.outer != 0 && (t.inside < 0 || t.inside - s.y - high > NEAR) &&
	   s.y + t.top + high >= l.slices[s.outer].from + l.slices[s.outer].high - NEAR { // all of the column around is used, so it goes on in the next one
		if outer := slice_next(l, t.outer, s.outer); outer != 0 {
			t.segment += 1
			next = row_begin(l, t, s.to, l.slices[outer].from - t.top, outer)
		}
	}
	if next == 0 {
		step := t.w + t.gap
		next = slice_new(l, {from = s.to, to = s.to + high, high = high, x = s.x - step if t.turned else s.x + step, y = s.y, outer = s.outer, column = min(s.column, 65000) + 1, segment = s.segment})
	}
	l.slices[at].next = next
	return
}

@(private)
slice_at :: proc "contextless" (l: ^Layout, number: u32, y: f32) -> u32 {
	t := &l.strips[number]
	at := t.near if t.near != 0 else t.first
	if y < l.slices[at].from {
		at = t.first
	}
	for y >= l.slices[at].to - NEAR {
		next := slice_next(l, number, at)
		if next == 0 {
			break
		}
		at = next
	}
	t.near = at
	return at
}

@(private)
end_of :: #force_inline proc "contextless" (k: ^Breaker, slice: u32) -> f32 {
	s := &k.l.slices[slice]
	return max(min(s.to, s.from + s.high) - k.below, s.from + 1)
}

// Whether something from `y` on, where a slice begins, has no room in any
@(private)
is_over :: #force_inline proc "contextless" (k: ^Breaker, slice: u32, h: f32) -> bool {
	return h > end_of(k, slice) - k.l.slices[slice].from - k.above + NEAR
}

// Makes a slice longer for something that ends at `end` and cannot be cut: it goes out of its column, and all around it does
// so as well. Returns where the slice ends.
@(private)
slice_stretch :: proc "contextless" (k: ^Breaker, slice: u32, end: f32) -> f32 {
	s := &k.l.slices[slice]
	k.goes_out = true
	if s.next == 0 {
		s.to = max(s.to, end + k.below)
	}
	return max(s.to - k.below, end_of(k, slice))
}

// Where what goes on in the next slice begins there
@(private)
next_start :: proc "contextless" (k: ^Breaker, slice: u32) -> f32 {
	next := slice_next(k.l, k.strip, slice)
	return k.l.slices[next].from + k.above if next != 0 else k.l.slices[slice].to
}

// The slice that something at `y` is in. What would begin where nothing can be is in the next one.
@(private)
slice_for :: proc "contextless" (k: ^Breaker, y: ^f32) -> u32 {
	at := slice_at(k.l, k.strip, y^)
	if y^ >= end_of(k, at) - NEAR {
		y^ = next_start(k, at)
		at = slice_at(k.l, k.strip, y^)
	}
	return at
}

// Notes that something from y0 to y1 is in these slices.
@(private)
slices_use :: proc "contextless" (k: ^Breaker, y0, y1: f32) {
	l := k.l
	at := slice_at(l, k.strip, y0)
	for at != 0 {
		s := &l.slices[at]
		s.used = max(s.used, min(y1 - s.from, s.high))
		if y1 <= s.to + NEAR {
			break
		}
		at = slice_next(l, k.strip, at)
	}
}

// Notes by how much something does not fit in a slice.
@(private)
short_note :: proc "contextless" (k: ^Breaker, slice: u32, by: f32) {
	if by > NEAR {
		row := &k.l.strips[k.strip].rows[min(int(k.l.slices[slice].segment), SEGMENTS_MOST - 1)]
		row.short = min(row.short, by)
	}
}

// Notes a cut where there should be none, or something that does not fit in any slice, by `by`.
@(private)
break_note :: proc "contextless" (k: ^Breaker, slice: u32, by: f32) {
	short_note(k, slice, by)
	k.l.strips[k.strip].rows[min(int(k.l.slices[slice].segment), SEGMENTS_MOST - 1)].broken = true
}

// Where something ends that begins at `y` and can be cut everywhere. What is around something that goes out of its column does that too.
@(private)
loose_end :: proc "contextless" (k: ^Breaker, y, h: f32, goes_out: bool) -> f32 {
	y, h := y, h
	at := slice_at(k.l, k.strip, y)
	for h > end_of(k, at) - y + NEAR {
		end := end_of(k, at)
		if k.above + k.below == 0 {
			short_note(k, at, y + h - end)
			if goes_out {
				return y + h
			}
		}
		h -= max(end - y, 0)
		y = next_start(k, at)
		next := slice_at(k.l, k.strip, y)
		if next == at || k.l.slices[next].high <= k.above + k.below + NEAR { // no room for more than what is repeated
			break
		}
		at = next
	}
	return y + h
}
// -- What can be cut --

// Forgets where cuts have moved something to, as it was laid out again.
@(private)
strip_note :: proc "contextless" (l: ^Layout, top: u32) {
	for at := top; at != 0; {
		b := &l.boxes[at]
		b.pushed, b.grown, b.whole, b.goes_out = 0, 0, false, false
		first := b.first if at == top || b.strip == 0 else 0
		if b.kind == .Lines {
			for item := b.item; item != 0; item = l.items[item].next {
				if inner := l.items[item].box; inner != 0 {
					l.boxes[inner].pushed, l.boxes[inner].grown = 0, 0
					if l.items[item].kind == .Float && l.boxes[inner].strip == 0 {
						strip_note(l, inner)
					}
				}
			}
		}
		if first != 0 {
			at = first
			continue
		}
		for at != top && l.boxes[at].next == 0 {
			at = l.boxes[at].parent
		}
		if at == top {
			return
		}
		at = l.boxes[at].next
	}
}

// Whether nothing in a box is cut. https://www.w3.org/TR/css-break-3/#monolithic
@(private)
is_whole :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind == .Lines || b.kind == .Row || b.kind == .Group {
		return false
	}
	s := style(l, box)
	return b.kind == .Picture || b.kind == .Control || scrolls(s.word[.Overflow_Y]) || s.clamp > 0 || contains(l, b) == .Both
}

@(private)
avoids :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	word := style(l, box).word[.Break_Inside]
	return l.boxes[box].kind != .Lines && (word == .Avoid || word == .Avoid_Column)
}

@(private)
Between :: enum u8 {
	Auto,
	Avoid,
	Force,
}

@(private)
between_of :: proc "contextless" (word: css.Word) -> Between {
	#partial switch word {
	case .Always, .All, .Column: return .Force
	case .Avoid, .Avoid_Column: return .Avoid
	}
	return .Auto
}

@(private)
is_flowing :: #force_inline proc "contextless" (k: ^Box) -> bool {
	return !k.out && !k.floats && (k.kind != .Lines || k.solid)
}

// Whether no other child of a box is above one, or below it. Those before `first` do not count.
@(private)
is_edge :: proc "contextless" (l: ^Layout, box, child, first: u32, above: bool) -> bool {
	b := &l.boxes[child]
	y, end := old_y(b), old_y(b) + old_h(b)
	from := old_y(&l.boxes[first]) if first != 0 else -ENDLESS
	for at := next_down(l, box, 0, true); at != 0; at = next_down(l, box, at, true) {
		o := &l.boxes[at]
		if at == child || o.x >= b.x + b.w - NEAR || o.x + o.w <= b.x + NEAR {
			continue
		}
		if above && old_y(o) >= from - NEAR && old_y(o) + old_h(o) <= y + NEAR && old_y(o) < y || !above && old_y(o) >= end - NEAR && old_y(o) > y {
			return false
		}
	}
	return true
}

// What a box says about a cut before it. What is first in it says that as well. https://www.w3.org/TR/css-break-3/#break-propagation
@(private)
before_of :: proc "contextless" (l: ^Layout, box: u32) -> (said: Between) {
	b := &l.boxes[box]
	if b.kind == .Lines {
		return
	}
	l.laid += 1
	said = between_of(style(l, box).word[.Break_Before])
	if is_whole(l, box) || b.strip != 0 {
		return
	}
	#partial switch b.kind {
	case .Row, .Flex, .Grid:
		for child := next_down(l, box, 0, true); child != 0; child = next_down(l, box, child, true) {
			if one := before_of(l, child); one > said && is_edge(l, box, child, 0, true) {
				said = one
			}
		}
	case .Table, .Group:
		if child := next_down(l, box, 0, true); child != 0 {
			said = max(said, before_of(l, child))
		}
	case:
		if child := flow_next(l, b.first); child != 0 {
			said = max(said, before_of(l, child))
		}
	}
	return
}

@(private)
after_of :: proc "contextless" (l: ^Layout, box: u32) -> (said: Between) {
	b := &l.boxes[box]
	if b.kind == .Lines {
		return
	}
	l.laid += 1
	said = between_of(style(l, box).word[.Break_After])
	if is_whole(l, box) || b.strip != 0 {
		return
	}
	#partial switch b.kind {
	case .Row, .Flex, .Grid:
		for child := next_down(l, box, 0, true); child != 0; child = next_down(l, box, child, true) {
			if one := after_of(l, child); one > said && is_edge(l, box, child, 0, false) {
				said = one
			}
		}
	case:
		last := u32(0)
		for child := flow_next(l, b.first); child != 0; child = flow_next(l, l.boxes[child].next) {
			last = child
		}
		if last != 0 {
			said = max(said, after_of(l, last))
		}
	}
	return
}

// How much of a box has to be with what is before it, if there is to be no cut between them. Some of it has to be there.
@(private)
lead_next :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	return max(lead_of(l, box), min(old_h(&l.boxes[box]), 1))
}
@(private)
old_y :: #force_inline proc "contextless" (b: ^Box) -> f32 {
	return b.y - b.pushed
}

@(private)
old_h :: #force_inline proc "contextless" (b: ^Box) -> f32 {
	return b.h - b.grown
}

// The line that begins with a frag: the frag behind it, and where it is without cuts
@(private)
line_of :: proc "contextless" (l: ^Layout, b: ^Box, at: u32) -> (end: u32, top, tall: f32) {
	frag := &l.frags[at]
	top, tall = frag.top, frag.tall
	end = at
	for end < b.frag_first + b.frag_count && l.frags[end].top == top {
		end += 1
	}
	return
}

// How much of a box, from its upper edge, has to be in one slice
@(private)
lead_of :: proc "contextless" (l: ^Layout, box: u32) -> (lead: f32) {
	b := &l.boxes[box]
	h := old_h(b)
	if is_whole(l, box) || avoids(l, box) {
		return h
	}
	l.laid += 1
	switch b.kind {
	case .Lines:
		at, stop := b.frag_first, b.frag_first + b.frag_count
		for _ in 0 ..< max(style(l, box).orphans, 1) {
			if at == stop {
				break
			}
			end, top, tall := line_of(l, b, at)
			lead = top + tall
			at = end
		}
		return
	case .Block, .Cell, .Caption:
		lead = b.pad[.Top]
		if child := flow_next(l, b.first); child != 0 && style(l, child).word[.Column_Span] != .All {
			lead = max(old_y(&l.boxes[child]) + lead_of(l, child), lead)
		} else if child == 0 && upright(b.pad) > 0 {
			lead = min(h, b.pad[.Top] + (b.pad[.Bottom] if h <= upright(b.pad) + NEAR else 0))
		}
	case .Table, .Group, .Row, .Flex, .Grid:
		lead = b.pad[.Top]
		upper := ENDLESS
		for child := b.first; child != 0; child = l.boxes[child].next {
			if k := &l.boxes[child]; !k.out && k.kind != .Column {
				upper = min(upper, old_y(k))
			}
		}
		for child := b.first; child != 0; child = l.boxes[child].next {
			if k := &l.boxes[child]; !k.out && k.kind != .Column && old_y(k) < upper + 1 {
				lead = max(lead, old_y(k) + lead_of(l, child))
			}
		}
	case .Picture, .Control, .Column: return h
	}
	if !is_auto(style(l, box).length[.Height]) {
		lead = min(lead, h)
	}
	return
}

// The margins that collapse with the upper one of a box
@(private)
margin_above :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	more, less: f32
	for at := box; at != 0 && l.boxes[at].kind != .Lines; {
		b := &l.boxes[at]
		more, less = max(more, b.margin[.Top]), min(less, b.margin[.Top])
		if b.pad[.Top] > 0 || is_apart(l, at) {
			break
		}
		at = flow_next(l, b.first)
	}
	return more + less
}

// -- Cutting --

// Moves a child to `y`, from the corner of its parent, or further down if it has to. Then it cuts what is in it. `top` is where
// the parent is in the strip, and `behind` what has to stay with the end of the child. Returns where what follows can begin.
@(private)
box_break :: proc "contextless" (k: ^Breaker, box: u32, top, y, behind: f32, floats: ^Float_Ends, spans, moves: bool) -> (end: f32) {
	l := k.l
	b := &l.boxes[box]
	old, h := old_y(b), old_h(b)
	l.laid += 1
	whole := is_whole(l, box)
	at := top + y
	slice := slice_for(k, &at)
	around_out := k.goes_out
	k.goes_out = false
	defer k.goes_out ||= around_out
	limit := end_of(k, slice)
	kept := whole || avoids(l, box) || b.kind != .Lines && b.first == 0 && at + h <= limit + NEAR // that is cut only if its end is in the way
	need := h if kept else lead_of(l, box)
	if kept && behind > 0 {
		if is_over(k, slice, h + behind) {
			break_note(k, slice, h + behind - limit + l.slices[slice].from + k.above)
		} else {
			need += behind
		}
	}
	if at + need > limit + NEAR {
		short_note(k, slice, at + need - limit)
		if moves && at > l.slices[slice].from + k.above + NEAR {
			at = next_start(k, slice)
			slice = slice_for(k, &at)
			limit = end_of(k, slice)
		}
		if at + need > limit + NEAR {
			break_note(k, slice, at + need - limit)
		}
	}
	b.y = at - top
	b.pushed = b.y - old
	b.whole = whole
	if whole {
		b.h, b.grown = h, 0
		end = at + h
		slices_use(k, at, min(end, limit))
		if end > limit + NEAR { // what follows is in the next column
			end = slice_stretch(k, slice, end)
		}
		return end - top
	}
	switch b.kind {
	case .Lines:
		new := lines_break(k, box, at, behind, floats)
		b.h = new
	case .Picture, .Control, .Column:
	case .Block, .Cell, .Caption, .Table, .Group, .Row, .Flex, .Grid:
		if b.strip != 0 {
			inner_break(k, box, at)
			break
		}
		apart := is_apart(l, box)
		own := FLOATS_NONE
		around := &own if apart || floats == nil else floats
		is_clone := style(l, box).word[.Box_Decoration_Break] == .Clone
		if is_clone {
			k.above += b.pad[.Top]
			k.below += b.pad[.Bottom]
		}
		tail := f32(0) // the lower edge is not alone in a column
		if is_auto(style(l, box).length[.Height]) {
			tail = behind + (b.pad[.Bottom] if !is_clone && b.below == 0 else 0)
		}
		was, new: f32
		if b.kind == .Block || b.kind == .Cell || b.kind == .Caption {
			was, new = flow_break(k, box, at, tail, around, spans && !apart, moves && is_auto(style(l, box).length[.Height]))
			if apart && own.old > at + was - b.pushed { // https://www.w3.org/TR/CSS22/visudet.html#root-height
				was, new = own.old - (at - b.pushed), max(own.new - at, new)
			}
		} else {
			was, new = rows_break(k, box, at, tail)
		}
		b.h = height_break(k, box, at, was, new, h)
		if is_clone {
			k.above -= b.pad[.Top]
			k.below -= b.pad[.Bottom]
		}
	}
	b.grown = b.h - h
	b.goes_out = k.goes_out
	slices_use(k, at, at + b.h)
	return b.y + b.h
}

// How high a box gets if what is in it ends at `new` instead of `was`
@(private)
height_break :: proc "contextless" (k: ^Breaker, box: u32, at, was, new, h: f32) -> (high: f32) {
	l := k.l
	b, s := &l.boxes[box], style(l, box)
	above, below := b.pad[.Top] + b.above, b.pad[.Bottom] + b.below
	is_part := b.kind == .Row || b.kind == .Group || b.kind == .Table || b.kind == .Cell
	is_empty := was <= above + NEAR && new <= above + NEAR
	if !is_part && !is_auto(s.length[.Height]) || is_empty && h > above + below {
		high = loose_end(k, at + above, max(h - above - below, 0), k.goes_out) - at + below
	} else {
		high = h + new - was
		if rest := h - below - was; !is_part && rest > NEAR { // the margin of the last one in it is cut off
			slice := slice_at(l, k.strip, max(at + new - 2 * NEAR, at))
			if limit := end_of(k, slice); at + new <= limit + NEAR && at + new + rest > limit + NEAR && is_margin_last(l, box, h - below) {
				high = limit - at + below
			}
		}
		if least, ok := height_from(l, box, .Min_Height, -1); ok && least > 0 && h <= least + NEAR {
			high = max(h, new + below)
		}
		high = height_limit(l, box, high, -1)
	}
	if below > 0 && !is_part { // the lower edge is in one piece
		edge := at + high - below
		slice := slice_at(l, k.strip, max(edge - NEAR, at))
		if to := l.slices[slice].to; at + high > to + NEAR && edge > l.slices[slice].from + NEAR {
			short_note(k, slice, at + high - to)
			high += max(to - edge, 0)
		}
	}
	return max(high, 0)
}

// Whether the margin of something in a box is all that is there above `y`
@(private)
is_margin_last :: proc "contextless" (l: ^Layout, box: u32, y: f32) -> bool {
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if b := &l.boxes[child]; is_flowing(b) && b.margin[.Bottom] > 0 && old_y(b) + old_h(b) + b.margin[.Bottom] >= y - NEAR {
			return true
		}
	}
	return false
}

// Blocks one below the other. Returns where they end in their parent, without the cuts and with them. `moves`: the first one can go
// to the next slice, as the box could not.
@(private)
flow_break :: proc "contextless" (k: ^Breaker, box: u32, top, behind: f32, floats: ^Float_Ends, spans, moves: bool) -> (was, new: f32) {
	l := k.l
	b := &l.boxes[box]
	was, new = b.pad[.Top], b.pad[.Top]
	shift, begun := f32(0), new // where the last one begins
	last := u32(0)
	first_line := false
	for child := b.first; child != 0; child = l.boxes[child].next {
		c := &l.boxes[child]
		old, h := old_y(c), old_h(c)
		y := old + shift
		if c.out {
			c.y, c.pushed = y, shift
			continue
		}
		if c.floats {
			if top - b.pushed + old >= floats.old - NEAR { // one above it can have moved
				y = max(y, floats.new - top)
			}
			below := c.margin[.Bottom]
			end := box_break(k, child, top, y, max(below, 0), nil, false, true)
			floats.old = max(floats.old, top - b.pushed + old + h + below)
			floats.new = max(floats.new, top + end + below)
			continue
		}
		if !is_flowing(c) { // lines with nothing in them but what floats
			c.y, c.pushed = y, shift
			line_boxes_break(k, child, top + y, floats)
			continue
		}
		s := style(l, child)
		is_cleared := c.kind != .Lines && top - b.pushed + old >= floats.old - NEAR && (s.word[.Clear] != .None || is_apart(l, child))
		if spans && c.kind != .Lines && s.word[.Column_Span] == .All {
			y = spanner_put(k, child, top, max(y, floats.new - top) if is_cleared else y, new)
			was, begun = old + h, y
			new = y + c.h
			shift, last = new - was, child
			continue
		}
		said := Between.Auto
		is_trimmed := false
		here := slice_at(l, k.strip, top + (max(new - 2 * NEAR, begun) if last != 0 else new))
		if last != 0 {
			said = max(after_of(l, last), before_of(l, child))
		}
		limit := end_of(k, here)
		if said == .Force {
			y = next_start(k, here) + margin_above(l, child) - top
		} else if last != 0 || moves {
			if top + y > limit - NEAR && y > new && top + new <= limit + NEAR { // the margin is cut off
				short_note(k, here, top + y - limit)
				y = next_start(k, here) - top
				is_trimmed = true
			}
		}
		if h <= NEAR && l.slices[here].next != 0 && abs(top + y - l.slices[here].to) <= NEAR && said != .Force && last != 0 && is_whole(l, child) {
			y -= 2 * NEAR // nothing can be too high for the end of a column
		}
		if is_cleared {
			y = max(y, floats.new - top)
		}
		// What the next one needs at least has to be with the end of this one, if there is to be no cut between them.
		stays := f32(0)
		next := flow_next(l, c.next)
		if next == 0 {
			stays = behind
		} else if said != .Avoid { // else there would only be another cut like that
			stays = chain_of(k, child, next)
		}
		end := box_break(k, child, top, y, stays, floats, spans, moves || last != 0)
		if said == .Avoid && slice_at(l, k.strip, top + c.y) != here {
			break_note(k, here, 0)
		}
		if !first_line && c.baseline >= 0 {
			b.baseline, first_line = c.y + c.baseline, true
		}
		if c.baseline >= 0 {
			b.last_line = c.y + c.last_line
		}
		was, new, begun = old + h, end, c.y
		if is_trimmed && c.h <= NEAR { // it is still where the margin was
			begun -= 2 * NEAR
		}
		shift, last = new - was, child
	}
	return
}

// How much behind a box has to stay with its end, up to where there can be a cut. 0 if all of that is too much for a slice.
@(private)
chain_of :: proc "contextless" (k: ^Breaker, box, next: u32) -> (stays: f32) {
	l := k.l
	last, at := box, next
	for at != 0 && max(after_of(l, last), before_of(l, at)) == .Avoid {
		b := &l.boxes[at]
		stays += max(old_y(b) - old_y(&l.boxes[last]) - old_h(&l.boxes[last]), 0)

		following := flow_next(l, b.next)
		if following == 0 || max(after_of(l, at), before_of(l, following)) != .Avoid {
			stays += lead_next(l, at)
			break
		}
		stays += old_h(b)
		last, at = at, following
	}
	return
}

// Puts a box that spans all columns into a slice of its own. What is before it is over, and the columns begin again behind it.
// https://www.w3.org/TR/css-multicol-1/#spanning-columns
@(private)
spanner_put :: proc "contextless" (k: ^Breaker, box: u32, top, y, before: f32) -> f32 {
	l := k.l
	t, b := &l.strips[k.strip], &l.boxes[box]
	from := top + y
	last := slice_at(l, k.strip, top + max(before - 2 * NEAR, -top))
	row_end(l, t, last, from, true)
	high := f32(0)
	row_y := l.slices[last].y
	outer := l.slices[last].outer
	for at := t.first; at != 0; at = l.slices[at].next {
		if s := &l.slices[at]; s.segment == l.slices[last].segment && s.spanner == l.slices[last].spanner {
			high = max(high, s.used)
		}
		if at == last {
			break
		}
	}
	if rest := l.slices[last].next; rest != 0 { // a parallel flow can have been there already
		end := rest
		for l.slices[end].next != 0 {
			end = l.slices[end].next
		}
		l.slices[end].next, l.slice_free = l.slice_free, rest
	}
	l.slices[last].to = max(from, l.slices[last].from)
	from = l.slices[last].to
	b.h, b.grown = old_h(b), 0
	b.pushed = from - top - old_y(b)
	b.y = from - top
	b.whole = true
	at_y := row_y + high + max(y - before, 0)
	if outer != 0 && t.outer != 0 && at_y + t.top + b.h > l.slices[outer].from + l.slices[outer].high + NEAR && at_y + t.top > l.slices[outer].from + NEAR {
		if next := slice_next(l, t.outer, outer); next != 0 {
			outer = next
			at_y = l.slices[outer].from - t.top
		}
	}
	made := slice_new(l, {from = from, to = from + b.h, high = b.h, y = at_y, used = b.h, outer = outer, spanner = box, segment = u16(t.segment)})
	if made == 0 {
		return from - top
	}
	l.slices[last].next = made
	t.segment += 1
	next := row_begin(l, t, from + b.h, at_y + b.h, outer)
	if next == 0 {
		return from - top
	}
	l.slices[made].next = next
	t.near = next
	return from - top
}

// Lines, and what stands in them. Returns how high they are.
@(private)
lines_break :: proc "contextless" (k: ^Breaker, box: u32, top, behind: f32, floats: ^Float_Ends) -> f32 {
	l := k.l
	b, s := &l.boxes[box], style(l, box)
	stop := b.frag_first + b.frag_count
	count := 0
	for at := b.frag_first; at < stop; count += 1 {
		at, _, _ = line_of(l, b, at)
	}
	orphans, widows := max(int(s.orphans), 1), max(int(s.widows), 1)
	shift, bottom := f32(0), old_h(b)
	line, begun := 0, 0 // the line, and the first one in this slice
	start := b.frag_first // its frag
	pushed := l.frags[start].pushed if b.frag_count > 0 else 0
	tries := 0
	here := u32(0) // the slice of the line before
	for at := b.frag_first; at < stop; {
		end, old, tall := line_of(l, b, at)
		y := top + old + shift
		slice := slice_for(k, &y)
		is_cut := here != 0 && slice != here && line > begun // just between two lines
		if is_cut {
			slice = here
		}
		limit := end_of(k, slice)
		need := tall
		if line == count - 1 && !is_over(k, slice, tall + behind) {
			need += behind
		}
		slice_from := l.slices[slice].from + k.above
		if y + need > limit + NEAR || is_cut {
			short_note(k, slice, y + need - limit)
			if y > slice_from + NEAR && tries < 2 * count + 4 {
				tries += 1
				to := line // the one that begins the next slice
				if left := count - to; left < widows {
					to = max(count - widows, 0)
				}
				if to - begun < orphans {
					to = begun
				}
				_, first_old, _ := line_of(l, b, start)
				first_y := top + first_old + l.frags[start].pushed if line > begun else y
				if to <= begun && (first_y <= slice_from + NEAR || begun > 0) { // that would not help
					to = line
				}
				if count - to < widows || to > 0 && to - begun < orphans {
					break_note(k, slice, 0)
				}
				if to < line { // back to that one
					at, line = b.frag_first, 0
					for line < to {
						at, _, _ = line_of(l, b, at)
						line += 1
					}
					end, old, tall = line_of(l, b, at)
				}
				y = next_start(k, slice)
				slice = slice_for(k, &y)
				limit = end_of(k, slice)
				begun, start = line, at
			}
		}
		here = slice
		shift = y - top - old
		for &frag in l.frags[at:end] {
			frag.y += shift - frag.pushed
			frag.pushed = shift
			if frag.box != 0 {
				inner := &l.boxes[frag.box]
				inner.y += shift - inner.pushed
				inner.pushed, inner.whole = shift, true
			}
		}
		slices_use(k, y, min(y + tall, limit))
		if y + tall > limit + NEAR { // what follows is in the next column
			break_note(k, slice, y + tall - limit)
			shift += slice_stretch(k, slice, y + tall) - y - tall
		}
		bottom = old + tall
		at = end
		line += 1
	}
	if b.frag_count > 0 && b.baseline >= 0 {
		b.baseline += l.frags[b.frag_first].pushed - pushed
		b.last_line = max(b.last_line, b.baseline)
	}
	line_boxes_break(k, box, top, floats)
	return max(old_h(b), bottom) + shift
}

// What floats or is positioned in lines moves as the line does that it is beside.
@(private)
line_boxes_break :: proc "contextless" (k: ^Breaker, box: u32, top: f32, floats: ^Float_Ends) {
	l := k.l
	b := &l.boxes[box]
	stop := b.frag_first + b.frag_count
	for number := b.item; number != 0; number = l.items[number].next {
		item := &l.items[number]
		if item.kind != .Float && item.kind != .Out {
			continue
		}
		c := &l.boxes[item.box]
		old, h := old_y(c), old_h(c)
		shift := f32(0)
		for at := b.frag_first; at < stop && b.solid; {
			end, from, _ := line_of(l, b, at)
			if from > old + NEAR {
				break
			}
			shift = l.frags[at].pushed
			at = end
		}
		if item.kind == .Out {
			c.y, c.pushed = old + shift, shift
			continue
		}
		end := box_break(k, item.box, top, old + shift, 0, nil, false, true)
		if floats != nil {
			floats.old = max(floats.old, top - b.pushed + old + h + c.margin[.Bottom])
			floats.new = max(floats.new, top + end + c.margin[.Bottom])
		}
	}
}

// The next of the children of a box by where they begin, behind `last`. In a table or a flex container they need not have the order of
// the page.
@(private)
next_down :: proc "contextless" (l: ^Layout, box, last: u32, sorted: bool) -> (next: u32) {
	is_in :: #force_inline proc "contextless" (k: ^Box) -> bool {
		return !k.out && k.kind != .Column
	}
	if sorted {
		next = l.boxes[last].next if last != 0 else l.boxes[box].first
		for next != 0 && !is_in(&l.boxes[next]) {
			next = l.boxes[next].next
		}
		return
	}
	is_behind := last == 0 // in the order of the page
	from := old_y(&l.boxes[last]) if last != 0 else -ENDLESS
	best := ENDLESS
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if child == last {
			is_behind = true
			continue
		}
		k := &l.boxes[child]
		if y := old_y(k); is_in(k) && y < best && (y > from || y == from && is_behind) {
			best, next = y, child
		}
	}
	return
}

// One of the boxes in a row, where others can be below it
@(private)
Ended :: struct {
	box:    u32,
	x0, x1: f32,
	old:    f32, // its end without the cuts
	shift:  f32,
}

// The boxes beside each other from `first` on: the one behind them, where they end, and how much of them is in one slice
@(private)
row_of :: proc "contextless" (l: ^Layout, box, first: u32, sorted: bool) -> (next: u32, edge, bottom, lead: f32, before, after: Between) {
	from := old_y(&l.boxes[first])
	edge = from
	bottom = from + old_h(&l.boxes[first])
	for next = first; next != 0; next = next_down(l, box, next, sorted) {
		b := &l.boxes[next]
		y := old_y(b)
		if next != first && y >= bottom - NEAR {
			break
		}
		bottom = max(bottom, y + old_h(b))
		lead = max(lead, y - from + lead_of(l, next))
		if one := before_of(l, next); one > before && is_edge(l, box, next, first, true) {
			before = one
		}
		edge = min(edge, y - max(b.margin[.Top], 0))
	}
	for at := first; at != next; at = next_down(l, box, at, sorted) {
		if one := after_of(l, at); one > after {
			is_last := true
			for other := at; other != next && is_last && l.boxes[at].kind != .Cell; other = next_down(l, box, other, sorted) {
				o, b := &l.boxes[other], &l.boxes[at]
				is_last = other == at || old_y(o) < old_y(b) + old_h(b) - NEAR || o.x >= b.x + b.w - NEAR || o.x + o.w <= b.x + NEAR
			}
			if is_last {
				after = one
			}
		}
	}
	return
}

// Boxes in rows: those of a table, a flex container or a grid. What is beside each other is cut by itself.
// https://www.w3.org/TR/css-break-3/#parallel-flows
@(private)
rows_break :: proc "contextless" (k: ^Breaker, box: u32, top, behind: f32) -> (was, new: f32) {
	l := k.l
	b := &l.boxes[box]
	was, new = b.pad[.Top], b.pad[.Top]
	if b.kind == .Row || b.kind == .Group {
		was, new = 0, 0
	}
	sorted := true
	before := -ENDLESS
	for child := next_down(l, box, 0, true); child != 0 && sorted; child = next_down(l, box, child, true) {
		sorted = old_y(&l.boxes[child]) >= before
		before = old_y(&l.boxes[child])
	}
	sorted ||= !may_repeat(l)
	ended: [16]Ended // our choice: the last ones of a row
	count := 0
	row, row_end := u32(0), u32(0) // the first one in it, and the one behind it
	row_shift, row_stays, row_bottom := f32(0), f32(0), f32(0)
	row_after := Between.Auto
	is_first := true
	for child := next_down(l, box, 0, sorted); child != 0; {
		c := &l.boxes[child]
		old, h := old_y(c), old_h(c)
		if is_first || child == row_end { // a new row
			if !is_first {
				row_stretch(l, box, row, row_end, was, new, sorted)
			}
			next, edge, bottom, need, row_before, after := row_of(l, box, child, sorted)
			said := max(row_after, row_before) if !is_first else Between.Auto
			y := old + new - was
			here := slice_at(l, k.strip, top + max(new - 2 * NEAR, 0))
			limit := end_of(k, here)
			row_stays = behind
			if next != 0 {
				row_stays = 0
				if said != .Avoid {
					if _, _, _, next_lead, next_before, _ := row_of(l, box, next, sorted); max(after, next_before) == .Avoid {
						row_stays = max(old_y(&l.boxes[next]) - bottom, 0) + max(next_lead, 1)
						need = max(need, bottom - old + row_stays)
						if is_over(k, here, need) {
							row_stays = 0
							break_note(k, here, need - limit + l.slices[here].from)
							need = 0
						}
					}
				}
			}
			if said == .Force {
				y = next_start(k, here) - top + max(old - edge, 0)
			} else {
				if !is_first && top + y > limit - NEAR && y > new + NEAR && top + new <= limit + NEAR { // so is the gap
					short_note(k, here, top + y - limit)
					y = next_start(k, here) - top
				}
				at := top + y
				slice := slice_for(k, &at)
				if limit = end_of(k, slice); at + need > limit + NEAR && at > l.slices[slice].from + k.above + NEAR {
					short_note(k, slice, at + need - limit)
					at = next_start(k, slice)
				}
				y = at - top
				if said == .Avoid && slice_at(l, k.strip, at) != here {
					break_note(k, here, 0)
				}
			}
			row, row_end, row_shift, row_bottom, row_after = child, next, y - old, bottom, after
			is_first, count = false, 0
		}
		y := old + row_shift
		upper := -1 // the one above it
		for one, i in ended[:min(count, len(ended))] {
			if one.old <= old + NEAR && one.x0 < c.x + c.w - NEAR && one.x1 > c.x + NEAR && (upper < 0 || one.old > ended[upper].old) {
				upper = i
			}
		}
		if upper >= 0 {
			one := &ended[upper]
			y = old + one.shift
			end := one.old + one.shift
			here := slice_at(l, k.strip, top + max(end - 2 * NEAR, 0))
			limit := end_of(k, here)
			if max(after_of(l, one.box), before_of(l, child)) == .Force {
				y = next_start(k, here) - top + max(c.margin[.Top], 0)
			} else if top + y > limit - NEAR && y > end + NEAR && top + end <= limit + NEAR {
				y = next_start(k, here) - top
			}
		}
		stays := f32(0)
		if row_stays > 0 {
			stays = row_stays + max(row_bottom - old - h, 0)
		}
		end := box_break(k, child, top, y, stays, nil, false, true)
		ended[count % len(ended)] = {child, c.x, c.x + c.w, old + h, end - old - h}
		count += 1
		was, new = max(was, old + h), max(new, end)
		child = next_down(l, box, child, sorted)
	}
	if row != 0 {
		row_stretch(l, box, row, 0, was, new, sorted)
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		if c := &l.boxes[child]; c.baseline >= 0 && b.baseline >= 0 && !c.out {
			b.baseline = c.y + c.baseline
			break
		}
	}
	return
}
// Those that were as high as their row are that again.
@(private)
row_stretch :: proc "contextless" (l: ^Layout, box, first, end: u32, was, new: f32, sorted: bool) {
	for at := first; at != 0 && at != end; at = next_down(l, box, at, sorted) {
		c := &l.boxes[at]
		if c.kind == .Lines || c.whole || c.kind != .Cell && c.kind != .Row && c.kind != .Group && !is_auto(style(l, at).length[.Height]) {
			continue
		}
		if old := old_y(c) + old_h(c); old >= was - NEAR && c.y + c.h < new {
			h := old_h(c)
			c.h = new - c.y
			c.grown = c.h - h
		}
	}
}

// -- Strips --

@(private)
row_end :: proc "contextless" (l: ^Layout, t: ^Strip, last: u32, y: f32, spanned: bool) {
	s := &l.slices[last]
	row := &t.rows[min(int(s.segment), SEGMENTS_MOST - 1)]
	row.ended, row.spanned = true, spanned
	from := s.from
	for at := t.first; at != 0; at = l.slices[at].next {
		if l.slices[at].segment == s.segment && l.slices[at].spanner == 0 {
			from = l.slices[at].from
			break
		}
	}
	row.length = max(y - from, 0)
	row.columns = int(s.column) + 1 if s.spanner == 0 else 0
}

// Cuts the content of a box with columns, for the heights that are tried now. Returns how high all of it is.
@(private)
strip_run :: proc "contextless" (l: ^Layout, number, outer: u32) -> (high: f32) {
	t := &l.strips[number]
	slices_free(l, t)
	t.segment = 0
	for &row in t.rows {
		row = {short = ENDLESS}
	}
	t.first = row_begin(l, t, 0, 0, outer)
	if t.first == 0 {
		return
	}
	k := Breaker{l = l, strip = number}
	b := &l.boxes[t.box]
	floats := FLOATS_NONE
	_, new := flow_break(&k, t.box, -b.pad[.Top], 0, &floats, true, true)
	end := max(new - b.pad[.Top], floats.new, 0)
	last := slice_at(l, number, max(end - 2 * NEAR, 0))
	row_end(l, t, last, end, false)
	for at := t.first; at != 0; at = l.slices[at].next {
		if s := &l.slices[at]; s.used > 0 {
			high = max(high, s.y + s.used)
		}
		if at == last {
			break
		}
	}
	if s := &l.slices[last]; s.spanner == 0 && s.column == 0 {
		high = max(high, s.y + min(end - s.from, s.high))
	}
	return
}

@(private)
BALANCES_MOST :: 40 // our choice: heights that are tried for one box

// Cuts the content of a box with columns, which begins at `top` in the slice `outer` around it if that is not 0.
// Returns how high the columns are. https://www.w3.org/TR/css-multicol-1/#filling-columns
@(private)
strip_break :: proc "contextless" (l: ^Layout, number, outer: u32, top: f32) -> (high: f32) {
	t := &l.strips[number]
	t.top = top
	for &one in t.heights {
		one = ENDLESS
	}
	high = strip_run(l, number, outer)
	room := t.inside if t.inside >= 0 else ENDLESS
	if outer != 0 {
		room = min(room, l.slices[outer].high)
	}
	for tries := 0; tries < BALANCES_MOST; tries += 1 {
		if tries > 1 && !may_repeat(l) {
			break
		}
		changed := false
		for &row, i in t.rows[:min(t.segment + 1, SEGMENTS_MOST)] {
			if !row.ended || t.fills && !row.spanned || row.length <= 0 {
				continue
			}
			tried := &t.heights[i]
			if tried^ == ENDLESS {
				if t.count == 1 && row.columns <= 1 {
					continue
				}
				tried^ = max(row.length / f32(t.count), 1)
			} else if (row.columns > t.count || row.broken) && row.short < ENDLESS && tried^ < room {
				tried^ += max(row.short, 0.05)
			} else {
				continue
			}
			for &one in t.heights[i + 1:] {
				one = ENDLESS
			}
			changed = true
			break
		}
		if !changed {
			break
		}
		high = strip_run(l, number, outer)
	}
	return
}

// Cuts a box with columns that is in a column itself, from `at` in the strip on.
@(private)
inner_break :: proc "contextless" (k: ^Breaker, box: u32, at: f32) {
	l := k.l
	b := &l.boxes[box]
	h := old_h(b)
	t := &l.strips[b.strip]
	t.outer = k.strip
	top := at + b.pad[.Top]
	outer := slice_at(l, k.strip, top)
	high := strip_break(l, b.strip, outer, top) + upright(b.pad)
	if is_auto(style(l, box).length[.Height]) {
		b.h = height_limit(l, box, high, -1)
	} else {
		b.h = h
	}
}

// The strip that a box is in, or 0
@(private)
strip_of :: proc "contextless" (l: ^Layout, box: u32) -> u32 {
	for at := l.boxes[box].parent; at != 0; at = l.boxes[at].parent {
		if l.boxes[at].strip != 0 {
			return l.boxes[at].strip
		}
	}
	return 0
}

// Cuts a positioned box, which has its place, if what holds it is in a column.
// https://www.w3.org/TR/css-position-3/#abspos-breaking
@(private)
out_break :: proc "contextless" (l: ^Layout, box, holder: u32) {
	number := strip_of(l, holder) if holder != 0 else 0
	if number == 0 || l.strips[number].first == 0 {
		return
	}
	if l.boxes[box].strip == 0 {
		strip_note(l, box)
	} else {
		l.boxes[box].pushed, l.boxes[box].grown = 0, 0
	}
	for at := l.boxes[box].parent; at != 0 && at != holder; at = l.boxes[at].parent {
		l.boxes[at].leaks = true
	}
	_, y := page_place(l, l.boxes[box].parent)
	_, from := page_place(l, l.strips[number].box)
	k := Breaker{l = l, strip = number}
	b := &l.boxes[box]
	kept := l.strips[number].rows
	top := y - from - l.boxes[l.strips[number].box].pad[.Top]
	end := top + box_break(&k, box, top, b.y, 0, nil, false, false)
	l.strips[number].rows = kept
	for at := holder; at != l.strips[number].box; at = l.boxes[at].parent {
		if is_cut_below(l, at) {
			return
		}
	}
	l.strips[number].reach = max(l.strips[number].reach, end)
}

// Whether a box is another one or in it, by the boxes that hold them
@(private)
box_within :: proc "contextless" (l: ^Layout, box, outer: u32) -> bool {
	if outer == 0 {
		return true
	}
	for at := box; at != 0; at = l.boxes[at].parent {
		if at == outer {
			return true
		}
	}
	return false
}

// Where a point in a strip is, both from the corner of the box with the columns
@(private)
strip_out :: proc "contextless" (l: ^Layout, number: u32, x, y: f32) -> (to_x, to_y: f32) {
	t := &l.strips[number]
	if t.first == 0 {
		return x, y
	}
	above := l.boxes[t.box].pad[.Top]
	at := slice_at(l, number, max(y - above, 0))
	if s := &l.slices[at]; at != t.first && s.used <= 0 && y - above <= s.from + NEAR { // the end of all is still in the last column
		at = slice_at(l, number, max(y - above - 2 * NEAR, 0))
	}
	s := &l.slices[at]
	return x + s.x, y - s.from + s.y
}

// The place on the page of something in a box that is held by `holder`, instead of that in the strips between them
@(private)
place_out :: proc "contextless" (l: ^Layout, box, holder: u32, x, y: f32) -> (to_x, to_y: f32) {
	to_x, to_y = x, y
	for at := box; at != 0; at = l.boxes[at].parent {
		if l.boxes[at].strip != 0 && box_within(l, at, holder) {
			px, py := page_place(l, at)
			to_x, to_y = strip_out(l, l.boxes[at].strip, to_x - px, to_y - py)
			to_x += px
			to_y += py
		}
		if at == holder {
			break
		}
	}
	return
}

// Around all parts of a rectangle in a strip, both from the corner of the box with the columns
@(private)
rect_out :: proc "contextless" (l: ^Layout, number: u32, r: Rect) -> Rect {
	t := &l.strips[number]
	if t.first == 0 {
		return r
	}
	above := l.boxes[t.box].pad[.Top]
	y0, y1 := r.y - above, r.y - above + r.h
	x_min, y_min, x_max, y_max := ENDLESS, ENDLESS, -ENDLESS, -ENDLESS
	at := slice_at(l, number, max(y0, 0))
	for at != 0 {
		s := &l.slices[at]
		from, to := max(y0, s.from) if at != t.first else y0, min(y1, s.to)
		x_min, y_min = min(x_min, r.x + s.x), min(y_min, from - s.from + s.y + above)
		x_max, y_max = max(x_max, r.x + s.x + r.w), max(y_max, max(to, from) - s.from + s.y + above)
		if y1 <= s.to + NEAR {
			break
		}
		at = slice_next(l, number, at)
	}
	return {x_min, y_min, x_max - x_min, y_max - y_min}
}

// -- Showing --

@(private)
in_view :: #force_inline proc "contextless" (v: ^View, y: f32) -> bool {
	return (v.is_first || y >= v.top - NEAR) && y < v.bottom - NEAR
}

// Whether something of a box can be seen in a slice
@(private)
is_viewed :: proc "contextless" (v: ^View, y, h: f32) -> bool {
	if h <= NEAR {
		return in_view(v, y)
	}
	return (v.is_first || y + h > v.top + NEAR) && y < v.bottom - NEAR
}

// A frame for what goes on in another slice
@(private)
cut_frame :: proc "contextless" (l: ^Layout, v: ^View, outer: u16, y, h: f32, goes_out: bool) -> u16 {
	bottom := v.under if goes_out else v.bottom
	over, under := !v.is_first && y < v.top - NEAR, y + h > bottom + NEAR
	if !over && !under {
		return outer
	}
	from, to := v.top if over else -1e6, bottom if under else 1e7
	if last := &l.frames[l.cut_last]; l.cut_last != 0 && last.outer == outer && last.y == from && last.h == to - from {
		return l.cut_last
	}
	made := frame_add(l, {kind = .Cut, outer = outer, rect = {-1e6, from, 1.1e7, to - from}})
	if made != outer {
		l.cut_last = made
	}
	return made
}

@(private)
view_add :: proc "contextless" (l: ^Layout, v: View) -> u16 {
	if l.view_count >= min(len(l.views), 65535) {
		l.cut = true
		return 0
	}
	l.views[l.view_count] = v
	l.view_count += 1
	return u16(l.view_count - 1)
}

// Whether what goes out of a box below is not seen
@(private)
is_cut_below :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	kind := l.boxes[box].kind
	return kind != .Lines && kind != .Row && kind != .Group && style(l, box).word[.Overflow_Y] != .Visible
}
// How far down what is in a strip begins, with what is positioned in it or goes out of its box
@(private)
strip_extent :: proc "contextless" (l: ^Layout, box: u32) -> (end: f32) {
	y := -l.boxes[box].pad[.Top]
	end = l.strips[l.boxes[box].strip].reach
	for at := l.boxes[box].first; at != 0; {
		b := &l.boxes[at]
		y += b.y
		counts := true
		if b.out {
			holder, _ := holder_of(l, at)
			counts = holder != 0 && holder != box && box_within(l, holder, box)
		}
		is_cut := is_cut_below(l, at)
		first := b.first if counts && !b.whole && b.strip == 0 && !is_cut else 0
		if counts && b.strip != 0 && !b.whole && !is_cut && l.strips[b.strip].first != 0 { // columns that go on in others around it
			inner := &l.strips[b.strip]
			inside := strip_extent(l, at)
			s := &l.slices[slice_at(l, b.strip, max(inside - 2 * NEAR, 0))]
			end = max(end, inner.top + s.y + min(inside - s.from, s.high))
		}
		if counts {
			end = max(end, y + (min(b.h, 1) if b.whole || b.kind == .Lines else b.h))
			if b.kind == .Lines {
				for &frag in l.frags[b.frag_first:][:b.frag_count] {
					end = max(end, y + frag.top + frag.pushed + min(frag.tall, 1))
				}
				for item := b.item; item != 0; item = l.items[item].next {
					inner := l.items[item].box
					if inner == 0 || l.items[item].kind == .Atom {
						continue
					}
					if l.items[item].kind == .Out {
						if holder, _ := holder_of(l, inner); holder == 0 || holder == box || !box_within(l, holder, box) {
							continue
						}
					}
					end = max(end, y + l.boxes[inner].y + (l.boxes[inner].h if !l.boxes[inner].whole else 1))
				}
			}
		}
		if first != 0 {
			at = first
			continue
		}
		for at != 0 {
			y -= l.boxes[at].y
			if l.boxes[at].next != 0 {
				at = l.boxes[at].next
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

// Shows what is in a box with columns, one after the other. `place` is where the box is.
@(private)
columns_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, box: u32, place: ^Late, frame: u16) {
	b := &l.boxes[box]
	number := b.strip
	t := &l.strips[number]
	around, around_whole := l.view, l.whole
	extent := strip_extent(l, box)
	left, above := place.x + b.pad[.Left], place.y + b.pad[.Top]
	before := u32(0)
	for at := t.first; at != 0; {
		s := l.slices[at]
		if (s.from >= extent - NEAR && at != t.first) || s.column > css.COLUMNS_MOST {
			break
		}
		if around == 0 || around_whole || in_view(&l.views[around], above + s.y) {
			if before != 0 && s.spanner == 0 && s.column > 0 && l.slices[before].segment == s.segment {
				rule_show(l, box, left + min(s.x, l.slices[before].x) + t.w + t.gap / 2, above + s.y, max(min(s.to - s.from, s.high), 0), frame)
			}
			dx, dy := s.x, s.y - s.from
			l.view = view_add(l, {
				outer = around, strip = number, dx = dx, dy = dy, top = above + s.y, bottom = above + s.y + min(s.to - s.from, s.high), under = above + s.y + s.to - s.from,
				is_first = at == t.first, spanner = s.spanner,
			})
			if l.view == 0 {
				break
			}
			l.whole = false
			if s.spanner != 0 {
				x, y := page_place(l, l.boxes[s.spanner].parent)
				from_x, from_y := page_place(l, box)
				l.whole = true
				box_show(l, sh, s.spanner, place.x + x - from_x + dx, place.y + y - from_y + dy, place.frame, false)
			} else {
				for child := b.first; child != 0; child = l.boxes[child].next {
					box_show(l, sh, child, place.x + dx, place.y + dy, place.frame, false)
				}
			}
		}
		before = at
		if s.next == 0 && s.to >= extent - NEAR {
			break
		}
		at = slice_next(l, number, at)
	}
	l.view, l.whole = around, around_whole
}

// https://www.w3.org/TR/css-multicol-1/#column-gaps-and-rules
@(private)
rule_show :: proc "contextless" (l: ^Layout, box: u32, middle, y, h: f32, frame: u16) {
	s := style(l, box)
	rule := &css.rare_of(l.c, s).rule
	if rule.width <= 0 || rule.style == .None || rule.style == .Hidden || rule.style == .None_Such || s.word[.Visibility] != .Visible {
		return
	}
	out_add(l, {kind = .Rule, frame = frame, style = l.boxes[box].style, x = middle - rule.width / 2, y = y, w = rule.width, h = h})
}

// What the boxes around it that repeat their edges in each slice take of that, above and below
@(private)
clones_around :: proc "contextless" (l: ^Layout, box: u32) -> (above, below: f32) {
	for at := l.boxes[box].parent; at != 0 && l.boxes[at].strip == 0; at = l.boxes[at].parent {
		if b := &l.boxes[at]; b.kind != .Lines && style(l, at).word[.Box_Decoration_Break] == .Clone {
			above += b.pad[.Top]
			below += b.pad[.Bottom]
		}
	}
	return
}
