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

Left out: text that gets another width beside a float that moved, and a
child whose lines run the other way, for which there are no columns at all.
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
	spanned: f32, // and what is in spanners that are cut, in the outer strip
	all:     f32, // how high what is in it is without cuts, with the last margin
	end:     f32, // how far down all goes that is not positioned
	extra:   f32, // how much further the former went than the latter, for columns that are made even
	least:   f32, // and how high those columns have to be for one of the former that cannot be cut
	tall:    f32, // how high a row of columns is at most, or 0
	below:   f32, // between two of those rows
	wraps:   bool, // what has no room in one of them goes on in the next one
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
	tall:    f32, // the highest thing in it that cannot be cut
	columns: int,
	ended:   bool, // what is in it does not go on in the next row
	spanned: bool, // as a spanner follows
}

// A part of a strip
Slice :: struct {
	from, to: f32, // in the strip
	high:     f32, // of the column. The slice is higher if something that cannot be cut goes out of it
	x, y:     f32, // where that is, from the corner of the content of the box
	row:      f32, // where its row of columns would begin if nothing was above it in there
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
	ends:         [CLONES_MOST]Clone_End, // those of them that say how high they are
	end_count:    int,
	goes_out:     bool, // something in the box that is cut now goes out of its column
	ended:        f32, // where all so far ends in the strip, without the margin below it
	is_led:       bool, // the next box begins with a spanner, so it stays where it is
	is_mute:      bool, // what is cut now is in a strip in this one, which says how high it is
	taken, free:  f32, // what is cut now cannot be between these two in the strip, as floats are there
	is_glued:     bool, // and there can be no cut before it, as only the padding of the box around is there
	is_held:      bool, // and there should be none before it, as something says so
}

@(private)
CLONES_MOST :: 8 // our choice: boxes in each other that repeat their edges and have a height

// Where a box ends that repeats its edges: what goes out of it has more room from there on
@(private)
Clone_End :: struct {
	above, below: f32,
	until:        f32, // in the strip
}

// Where floats end, in the strip, without the cuts and with them
@(private)
Float_Ends :: struct {
	old, new: [2]f32, // at the left and at the right
	top:      f32, // of the last one with the cuts: none that follows is above that
	kept:     f32, // where those end that are still beside what was before them
	pushed:   f32, // and where the first one begins that is not, as it had no room in its column
}
@(private)
FLOATS_NONE :: Float_Ends{{-ENDLESS, -ENDLESS}, {-ENDLESS, -ENDLESS}, -ENDLESS, -ENDLESS, ENDLESS}

// Where a float begins that would be at `y` in the strip and was at `old` without cuts: another one above it can have moved.
// https://www.w3.org/TR/CSS22/visuren.html#float-position
@(private)
float_start :: proc "contextless" (l: ^Layout, box: u32, floats: ^Float_Ends, old, y: f32) -> (start: f32) {
	start = max(y, floats.top + l.boxes[box].margin[.Top])
	for end, side in floats.old {
		start = max(start, floats.new[side]) if old >= end - NEAR else start
	}
	return
}

// Notes one that was to begin at `y` and begins at `start`, both in the strip. It ends at `old` and `new` with its margin.
@(private)
float_note :: proc "contextless" (l: ^Layout, box: u32, floats: ^Float_Ends, y, start, old, new: f32) {
	side := 1 if style(l, box).word[.Float] == .Right else 0
	floats.old[side] = max(floats.old[side], old)
	floats.new[side] = max(floats.new[side], new)
	floats.top = max(floats.top, start - l.boxes[box].margin[.Top])
	if start > y + NEAR {
		floats.pushed = min(floats.pushed, start)
	}
	if start < floats.pushed {
		floats.kept = max(floats.kept, new)
	}
}

// Where the floats end that a box is below, or -ENDLESS. `old`: where it was without cuts
@(private)
floats_above :: proc "contextless" (l: ^Layout, box: u32, floats: ^Float_Ends, old: f32) -> (end: f32) {
	end = -ENDLESS
	if l.boxes[box].kind == .Lines {
		return
	}
	clear, apart := style(l, box).word[.Clear], is_apart(l, box)
	for was, side in floats.old {
		if (apart || clear == .Both || clear == (.Left if side == 0 else .Right)) && old >= was - NEAR {
			end = max(end, floats.new[side])
		}
	}
	return
}

// How far down all floats go
@(private)
floats_end :: #force_inline proc "contextless" (floats: ^Float_Ends) -> f32 {
	return max(floats.new[0], floats.new[1])
}

// Makes a strip of a box if it is to have columns: from then on what is in it is `w` wide. 0 if it has none.
// https://www.w3.org/TR/css-multicol-1/#pseudo-algorithm
@(private)
strip_open :: proc "contextless" (l: ^Layout, box: u32, room, inside: f32) -> (number: u32, w: f32) {
	b, s := &l.boxes[box], style(l, box)
	if !is_multicol(l, box) {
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
		last := l.strips[number]
		l.strips[number] = {extra = last.extra, least = last.least} if l.knows_extra && last.box == box else {}
		b.strip = number
	}
	t := &l.strips[number]
	slices_free(l, t)
	t^ = {box = box, room = room, inside = inside, turned = from_right(s), extra = t.extra, least = t.least}
	t.tall = css.rare_of(l.c, s).column_height // https://drafts.csswg.org/css-multicol-2/#cwr
	t.wraps = t.tall > 0 && s.word[.Column_Wrap] != .Nowrap || s.word[.Column_Wrap] == .Wrap
	if t.wraps && t.tall == 0 { // a row is as high as the box then
		t.tall = max(inside, 0)
	}
	t.below = s.size if s.length[.Row_Gap].kind == .Normal else max(length(s.length[.Row_Gap], max(inside, 0)), 0)
	t.count, t.gap = columns_of(l, s, room)
	t.w = max((room - f32(t.count - 1) * t.gap) / f32(t.count), 0)
	if most, ok := height_from(l, box, .Max_Height, -1); ok && inside < 0 {
		t.inside = max(most - upright(b.pad), 0)
	}
	t.fills = s.word[.Column_Fill] == .Auto
	return number, t.w
}

// Whether a box is laid out with columns
@(private)
is_multicol :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return l.boxes[box].kind == .Block && css.has_columns(l.c, s) && s.word[.Display] != .Layout && !turns_inside(l, box)
}

// Whether a box spans all columns around it: only if nothing between them has a flow of its own or holds what is fixed.
// https://www.w3.org/TR/css-multicol-1/#column-span
@(private)
is_spanner :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind == .Lines || b.floats || b.out || b.line_wide || style(l, box).word[.Column_Span] != .All {
		return false
	}
	for at := b.parent; at != 0; at = l.boxes[at].parent {
		if is_multicol(l, at) {
			return true
		}
		if s := style(l, at); l.boxes[at].line_wide || is_own_flow(l, at) || s.word[.Column_Span] == .All || css.holds_fixed(l.c, s) {
			return false
		}
	}
	return false
}

// The element with the columns that an element spans, or 0 if it spans none. `steps`: what it has cost
// https://www.w3.org/TR/css-multicol-1/#column-span
columns_around :: proc "contextless" (l: ^Layout, id: Id) -> (around: Id, steps: int) {
	box: u32
	box, steps = box_of(l, id)
	if box == 0 || !l.boxes[box].spans {
		return
	}
	for at := l.boxes[box].parent; at != 0; at = l.boxes[at].parent {
		steps += 1
		if is_multicol(l, at) {
			return l.boxes[at].node, steps
		}
	}
	return
}

// Whether a box begins with a spanner, with nothing of it above that
@(private)
begins_spanned :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for at := box; at != 0 && l.boxes[at].kind == .Block; at = flow_next(l, l.boxes[at].first) {
		if l.boxes[at].spans {
			return true
		}
		if l.boxes[at].pad[.Top] > 0 || l.boxes[at].strip != 0 || is_own_flow(l, at) {
			break
		}
	}
	return false
}

// Notes how much further what is positioned goes than the rest, in columns that are made even. That is only known once all has its
// place, so the page is laid out once more if there is any.
@(private)
extras_find :: proc "contextless" (l: ^Layout) -> (any: bool) {
	for &t in l.strips[1:max(l.strip_count, 1)] {
		t.extra = max(t.reach - t.end, 0) if !t.fills && t.count > 1 && t.first != 0 else 0
		t.least = t.least if t.extra > 0 else 0
		any |= t.extra > NEAR
	}
	return
}

// The baselines of a box with columns are where those of its slices are.
@(private)
baseline_out :: proc "contextless" (l: ^Layout, box: u32) {
	if b := &l.boxes[box]; b.baseline >= 0 {
		_, b.baseline = strip_out(l, b.strip, 0, b.baseline)
		_, b.last_line = strip_out(l, b.strip, 0, b.last_line)
	}
}

// Whether the lines of some child run the other way. Those are not laid out like that, so there is nothing that could be cut.
@(private)
turns_inside :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	upright_ := css.is_upright(style(l, box))
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Lines && css.is_upright(style(l, child)) != upright_ {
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

// The row of columns that `y` is in, if the one from `row` on is above it or is that: where it begins, and where there is room in it.
// https://drafts.csswg.org/css-multicol-2/#cwr
@(private)
row_at :: proc "contextless" (t: ^Strip, row, y: f32) -> (to_row, to_y: f32) {
	step := t.tall + t.below
	if !t.wraps || t.tall == 0 || step <= 0 {
		return y, y
	}
	to_row, to_y = row, y
	if y <= row + NEAR {
		return
	}
	if rows := (y - row + NEAR) / step; rows < 1e6 {
		to_row += step * f32(int(rows))
	}
	if to_y > to_row + NEAR && to_y >= to_row + t.tall - NEAR {
		to_row += step
	}
	return to_row, max(to_y, to_row)
}

// Where the row behind that of a slice begins, and the column around that is in
@(private)
row_below :: proc "contextless" (l: ^Layout, t: ^Strip, at: u32) -> (y: f32, outer: u32) {
	s := &l.slices[at]
	y, outer = s.row + t.tall + t.below, s.outer
	if t.outer != 0 && outer != 0 && y + t.top + t.tall > l.slices[outer].from + l.slices[outer].high + NEAR { // it is not cut if it can be avoided
		if next := slice_next(l, t.outer, outer); next != 0 {
			return l.slices[next].from - t.top, next
		}
	}
	return
}

// The first slice of a new row, that begins at `from` in the strip and at `y` in the box. `row`: where that row itself begins
@(private)
row_begin :: proc "contextless" (l: ^Layout, t: ^Strip, from, y, row: f32, outer: u32) -> u32 {
	room := ENDLESS
	if outer != 0 {
		room = l.slices[outer].from + l.slices[outer].high - t.top - y
	}
	if t.inside >= 0 && !t.wraps {
		room = min(room, t.inside - y)
	}
	if t.tall > 0 {
		room = min(room, row + t.tall - y)
	}
	high := max(min(room, t.heights[min(t.segment, SEGMENTS_MOST - 1)]), 1) // https://www.w3.org/TR/css-break-3/#breaking-rules
	return slice_new(l, {from = from, to = from + high, high = high, x = t.room - t.w if t.turned else 0, y = y, row = row, outer = outer, segment = u16(t.segment)})
}

// The slice behind another one, which is made if there is none yet. 0: there is no room for it
@(private)
slice_next :: proc "contextless" (l: ^Layout, number, at: u32) -> (next: u32) {
	s, t := &l.slices[at], &l.strips[number]
	if s.next != 0 {
		return s.next
	}
	high := s.high
	is_over := s.spanner == 0 && int(s.column) + 1 >= t.count
	is_row_over := t.wraps && (s.y + high >= s.row + t.tall - NEAR if t.tall > 0 else high >= ENDLESS / 2)
	if is_over && !is_row_over && t.outer != 0 && s.outer != 0 && (t.inside < 0 || t.inside - s.y - high > NEAR) &&
	   s.y + t.top + high >= l.slices[s.outer].from + l.slices[s.outer].high - NEAR { // all of the column around is used, so it goes on in the next one
		if outer := slice_next(l, t.outer, s.outer); outer != 0 {
			t.segment += 1
			y := l.slices[outer].from - t.top
			next = row_begin(l, t, s.to, y, y - (s.y + high - s.row) if t.wraps && t.tall > 0 else y, outer)
		}
	}
	if next == 0 && is_over && is_row_over {
		y, outer := s.y + t.below, s.outer
		if t.tall > 0 {
			y, outer = row_below(l, t, at)
		} else { // only as there has to be a cut
			used := f32(0)
			for one := t.first; one != 0; one = l.slices[one].next {
				used = max(used, l.slices[one].used) if l.slices[one].segment == s.segment && l.slices[one].spanner == 0 else used
			}
			y += used
		}
		t.segment += 1
		next = row_begin(l, t, s.to, y, y, outer)
	}
	if next == 0 {
		column := min(s.column, 65000) + 1
		x := f32(f64(column) * (f64(t.room) + f64(t.gap)) / f64(t.count)) if t.w > 0 else f32(column) * t.gap // no sum, for the rounding
		next = slice_new(l, {from = s.to, to = s.to + high, high = high, x = t.room - t.w - x if t.turned else x, y = s.y, row = s.row, outer = s.outer, column = column, segment = s.segment})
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

// What is repeated at the upper edge of a slice
@(private)
above_of :: #force_inline proc "contextless" (k: ^Breaker, slice: u32) -> (above: f32) {
	above = k.above
	for &one in k.ends[:k.end_count] {
		above -= one.above if k.l.slices[slice].from >= one.until - NEAR else 0
	}
	return
}

// And at its lower one
@(private)
below_of :: #force_inline proc "contextless" (k: ^Breaker, slice: u32) -> (below: f32) {
	below = k.below
	s := &k.l.slices[slice]
	for &one in k.ends[:k.end_count] {
		below -= one.below if min(s.to, s.from + s.high) >= one.until - NEAR else 0
	}
	return
}

@(private)
end_of :: #force_inline proc "contextless" (k: ^Breaker, slice: u32) -> f32 {
	s := &k.l.slices[slice]
	return max(min(s.to, s.from + s.high) - below_of(k, slice), s.from + 1)
}

// Whether something from `y` on, where a slice begins, has no room in any
@(private)
is_over :: #force_inline proc "contextless" (k: ^Breaker, slice: u32, h: f32) -> bool {
	return h > end_of(k, slice) - k.l.slices[slice].from - above_of(k, slice) + NEAR
}

// Whether something has room in a later slice, but in none of these: the column around it that is used up has less of it here than
// the next one will have
@(private)
fits_later :: proc "contextless" (k: ^Breaker, slice: u32, h: f32) -> bool {
	t, s := &k.l.strips[k.strip], &k.l.slices[slice]
	if t.outer == 0 || s.outer == 0 || s.spanner != 0 || t.tall > 0 {
		return false
	}
	outer := &k.l.slices[s.outer]
	if s.y + t.top + s.high < outer.from + outer.high - NEAR { // it is as high as it is for another reason
		return false
	}
	room := outer.high
	if t.inside >= 0 {
		room = min(room, t.inside - s.y - s.high)
	}
	return room > s.high + NEAR && h <= room - k.above - k.below + NEAR
}

// Makes a slice longer for something that ends at `end` and cannot be cut: it goes out of its column, and all around it does
// so as well. Returns where the slice ends.
@(private)
slice_stretch :: proc "contextless" (k: ^Breaker, slice: u32, end: f32) -> f32 {
	s := &k.l.slices[slice]
	k.goes_out = true
	if s.next == 0 {
		s.to = max(s.to, end + below_of(k, slice))
	}
	return max(s.to - below_of(k, slice), end_of(k, slice))
}

// Where what goes on in the next slice begins there
@(private)
next_start :: proc "contextless" (k: ^Breaker, slice: u32) -> f32 {
	next := slice_next(k.l, k.strip, slice)
	y := k.l.slices[next].from + above_of(k, next) if next != 0 else k.l.slices[slice].to
	return y if y < k.taken - NEAR || y >= k.free else k.free
}

// The same for what has to begin there. A slice that can get as high as it likes ends with what is in it, which goes to `end`.
@(private)
forced_start :: proc "contextless" (k: ^Breaker, slice: u32, end: f32) -> f32 {
	if s := &k.l.slices[slice]; s.next == 0 && s.spanner == 0 && s.high >= ENDLESS / 2 {
		s.to = clamp(end + below_of(k, slice), s.from + 1, s.to)
	}
	return next_start(k, slice)
}

// The slice that something at `y` is in. What would begin where nothing can be is in the next one.
@(private)
slice_for :: proc "contextless" (k: ^Breaker, y: ^f32) -> u32 {
	at := slice_at(k.l, k.strip, y^)
	if s := &k.l.slices[at]; s.spanner != 0 { // a negative margin goes back over it
		y^ = s.to
		at = slice_at(k.l, k.strip, y^)
	}
	if y^ >= end_of(k, at) - NEAR {
		y^ = next_start(k, at)
		at = slice_at(k.l, k.strip, y^)
	}
	if above := above_of(k, at); above > 0 {
		y^ = max(y^, k.l.slices[at].from + above)
	}
	return at
}

// Notes that something from y0 to y1 is in these slices.
@(private)
slices_use :: proc "contextless" (k: ^Breaker, y0, y1: f32) {
	l := k.l
	at := slice_at(l, k.strip, y0) if !k.is_mute else 0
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

// Notes how high something is that cannot be cut. https://www.w3.org/TR/css-multicol-1/#cf
@(private)
tall_note :: proc "contextless" (k: ^Breaker, slice: u32, h: f32) {
	row := &k.l.strips[k.strip].rows[min(int(k.l.slices[slice].segment), SEGMENTS_MOST - 1)]
	row.tall = max(row.tall, h + k.above + k.below)
}

// Notes a cut where there should be none, or something that does not fit in any slice, by `by`.
@(private)
break_note :: proc "contextless" (k: ^Breaker, slice: u32, by: f32) {
	short_note(k, slice, by)
	k.l.strips[k.strip].rows[min(int(k.l.slices[slice].segment), SEGMENTS_MOST - 1)].broken = true
}

// Where something ends that begins at `y` and can be cut everywhere. What is around something that goes out of its column does that too.
// `repeated`: what each cut takes of the height.
@(private)
loose_end :: proc "contextless" (k: ^Breaker, y, h: f32, goes_out: bool, repeated := f32(0)) -> f32 {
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
		h = max(h - max(end - y, 0) - repeated, 0)
		y = next_start(k, at)
		next := slice_at(k.l, k.strip, y)
		if next == at || k.l.slices[next].high <= above_of(k, next) + below_of(k, next) + NEAR { // no room for more than what is repeated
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
		b.pushed, b.grown, b.whole, b.goes_out, b.repeats, b.raised = 0, 0, false, false, 0, 0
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
	return b.kind == .Picture || b.kind == .Control || b.axes.down && !turns_itself(b) || scrolls(s.word[.Overflow_Y]) || contains(l, b) == .Both
}

// Whether how high a box is follows from what is in it, so that it gets higher if that is cut. An item in a column of a flex container
// can be as high as its content although it has a height, and the other way round. https://www.w3.org/TR/css-flexbox-1/#min-size-auto
@(private)
follows :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s, parent := style(l, box), l.boxes[box].parent
	high := is_auto(s.length[.Height])
	if l.boxes[box].kind == .Lines || l.boxes[box].out {
		return high
	}
	#partial switch l.boxes[parent].kind {
	case .Grid: return high && !l.boxes[box].held
	case .Flex:
		if f := flex_new(l, parent); f.is_row {
			return high
		}
		if is_auto(style(l, parent).length[.Height]) {
			return high || is_of_content(s.length[.Flex_Basis].kind)
		}
		return high && s.length[.Min_Height].kind == .Auto && !scrolls(s.word[.Overflow_Y]) // else it could be less high than that
	}
	return high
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

// How much of a box has to be with what is before it, if there is to be no cut between them. Some of it has to be there, and all
// of it if nothing is in it and a slice has the room.
@(private)
lead_next :: proc "contextless" (k: ^Breaker, box: u32) -> f32 {
	l := k.l
	b := &l.boxes[box]
	h := old_h(b)
	if b.kind != .Lines && b.first == 0 {
		t := &l.strips[k.strip]
		if at := t.near if t.near != 0 else t.first; at == 0 || !is_over(k, at, h) {
			return max(lead_of(l, box), h)
		}
	}
	return max(lead_of(l, box), min(h, 1))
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

// Whether there is room above all items of a container that is not one of their margins: then there can be a cut.
// https://www.w3.org/TR/css-break-3/#possible-breaks
@(private)
is_moved_down :: proc "contextless" (l: ^Layout, box: u32, upper, from: f32) -> bool {
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; !k.out && k.kind != .Column && old_y(k) - max(k.margin[.Top], 0) <= from + NEAR {
			return false
		}
	}
	return true
}

// The float that a box begins with if the first thing below that is cleared and stands there for it, or 0.
// https://www.w3.org/TR/css-break-3/#possible-breaks
@(private)
cleared_float :: proc "contextless" (l: ^Layout, box: u32) -> u32 {
	first := l.boxes[box].first
	if first == 0 || !l.boxes[first].floats || l.boxes[first].out {
		return 0
	}
	child, f := flow_next(l, first), &l.boxes[first]
	if child == 0 || l.boxes[child].kind == .Lines || style(l, child).word[.Clear] == .None {
		return 0
	}
	return first if old_h(f) > NEAR && old_y(&l.boxes[child]) >= old_y(f) + old_h(f) - NEAR else 0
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
		trims := is_trimmed_cut(l, box, true)
		for _ in 0 ..< max(style(l, box).orphans, 1) {
			if at == stop {
				break
			}
			end, top, tall := line_of(l, b, at)
			lead = top + tall - (l.frags[at].spare[1] if trims else 0)
			at = end
		}
		return
	case .Block, .Cell, .Caption:
		lead = b.pad[.Top]
		if child, float := flow_next(l, b.first), cleared_float(l, box); float != 0 { // there can be a cut between the two
			lead = max(old_y(&l.boxes[float]) + lead_of(l, float), lead)
		} else if child != 0 && !l.boxes[child].spans {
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
		if (b.kind == .Flex || b.kind == .Grid) && upper < ENDLESS && upper - lead > NEAR && is_moved_down(l, box, upper, lead) {
			lead = min(lead + 1, h)
			break
		}
		for child := b.first; child != 0; child = l.boxes[child].next {
			if k := &l.boxes[child]; !k.out && k.kind != .Column && old_y(k) < upper + 1 {
				lead = max(lead, old_y(k) + lead_of(l, child))
			}
		}
	case .Picture, .Control, .Column: return h
	}
	if !follows(l, box) {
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
box_break :: proc "contextless" (k: ^Breaker, box: u32, top, y, behind: f32, floats: ^Float_Ends, moves: bool) -> (end: f32) {
	l := k.l
	b := &l.boxes[box]
	old, h := old_y(b), old_h(b)
	l.laid += 1
	whole := is_whole(l, box)
	at := top + y
	is_led := k.is_led
	is_glued, is_held := k.is_glued, k.is_held
	k.is_led, k.is_glued, k.is_held = false, false, false
	slice := slice_at(l, k.strip, at) if is_led else slice_for(k, &at)
	around_out := k.goes_out
	k.goes_out = false
	defer k.goes_out ||= around_out
	limit := end_of(k, slice)
	is_blank := is_blank_line(l, box)
	kept := whole || is_blank || avoids(l, box) || b.kind != .Lines && b.first == 0 && at + h <= limit + NEAR // that is cut only if its end is in the way
	need := h if kept else lead_of(l, box)
	if whole || is_blank || avoids(l, box) {
		tall_note(k, slice, h)
	}
	if kept && behind > 0 {
		if is_over(k, slice, h + behind) && !fits_later(k, slice, h + behind) {
			break_note(k, slice, h + behind - limit + l.slices[slice].from + above_of(k, slice))
		} else {
			need += behind
		}
	} else if behind > 0 && b.kind != .Lines && !follows(l, box) && !is_over(k, slice, h + behind) { // no cut in it can change where it ends
		need = max(need, h + behind)
	}
	if at + need > limit + NEAR && !is_led {
		short_note(k, slice, at + need - limit)
		if moves && at > l.slices[slice].from + above_of(k, slice) + NEAR {
			if is_glued { // https://www.w3.org/TR/css-break-3/#possible-breaks
				break_note(k, slice, at + need - limit)
			}
			at = next_start(k, slice)
			slice = slice_for(k, &at)
			limit = end_of(k, slice)
		}
		for tries := 0; moves && at + need > limit + NEAR && fits_later(k, slice, need) && tries < css.COLUMNS_MOST; tries += 1 {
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
		new := lines_break(k, box, at, behind, floats, is_held)
		b.h = new
	case .Picture, .Control, .Column:
	case .Block, .Cell, .Caption, .Table, .Group, .Row, .Flex, .Grid:
		is_clone := style(l, box).word[.Box_Decoration_Break] == .Clone
		if b.strip != 0 {
			inner_break(k, box, at)
			if is_clone && b.kind == .Block && b.first == 0 && !follows(l, box) {
				k.above += b.pad[.Top]
				k.below += b.pad[.Bottom]
				b.h = clone_end(k, box, at, h) - at
				k.above -= b.pad[.Top]
				k.below -= b.pad[.Bottom]
			}
			break
		}
		kind_around := l.boxes[b.parent].kind
		apart := kind_around == .Flex || kind_around == .Grid || is_apart(l, box)
		own := FLOATS_NONE
		around := &own if apart || floats == nil else floats
		ends := k.end_count
		if is_clone {
			k.above += b.pad[.Top]
			k.below += b.pad[.Bottom]
			if b.kind == .Block && !follows(l, box) && upright(b.pad) > 0 && ends < CLONES_MOST {
				until := clone_end(k, box, at, h)
				k.ends[ends] = {b.pad[.Top], b.pad[.Bottom], until}
				k.end_count += 1
			}
		}
		tail := f32(0) // the lower edge is not alone in a column
		if follows(l, box) {
			tail = behind + (b.pad[.Bottom] if !is_clone && b.outside[.Bottom] == 0 else 0)
		}
		was, new: f32
		if b.kind == .Block || b.kind == .Cell || b.kind == .Caption {
			k.is_glued, k.is_held = is_glued, is_held && b.pad[.Top] <= 0
			was, new = flow_break(k, box, at, tail, around, moves && follows(l, box))
			if last := max(own.old[0], own.old[1]); apart && last > at + was - b.pushed { // https://www.w3.org/TR/CSS22/visudet.html#root-height
				was, new = last - (at - b.pushed), max(floats_end(&own) - at, new)
			}
		} else {
			was, new = rows_break(k, box, at, tail)
		}
		b.h = height_break(k, box, at, was, new, h)
		k.end_count = ends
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

// Whether there is one line where nothing is to be seen. With <br> it can be more, or go below floats, and nothing says where each
// one is: those can be cut anywhere.
@(private)
is_blank_line :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind != .Lines || b.frag_count > 0 {
		return false
	}
	for item := b.item; item != 0; item = l.items[item].next {
		if l.items[item].kind == .Break {
			return false
		}
	}
	return true
}

// What each cut of a box takes of the height it has, if that is the one of its border box and it repeats its edges
@(private)
repeated_of :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	if s := style(l, box); s.word[.Box_Decoration_Break] == .Clone && s.word[.Box_Sizing] == .Border_Box {
		return upright(l.boxes[box].pad)
	}
	return 0
}

// Where a box ends that says how high it is and repeats its edges
@(private)
clone_end :: proc "contextless" (k: ^Breaker, box: u32, at, h: f32) -> f32 {
	pad := k.l.boxes[box].pad
	return loose_end(k, at + pad[.Top], max(h - upright(pad), 0), false, repeated_of(k.l, box)) + pad[.Bottom]
}

// A box that says how high it is does not use that up for what spans the columns in it. Returns where it goes on behind the last
// one of those between `y` and `end`, and how much of `h` is left there. https://www.w3.org/TR/css-multicol-1/#spanning-columns
@(private)
spanners_skip :: proc "contextless" (k: ^Breaker, y, h, end: f32) -> (from, rest: f32) {
	l := k.l
	from, rest = y, h
	for at := slice_at(l, k.strip, y); at != 0; at = l.slices[at].next {
		s := &l.slices[at]
		if s.from >= end - NEAR {
			break
		}
		if s.spanner != 0 && s.from >= from - NEAR {
			rest = max(rest - max(s.from - from, 0), 0)
			from = s.to
		}
	}
	return
}

// How high a box gets if what is in it ends at `new` instead of `was`
@(private)
height_break :: proc "contextless" (k: ^Breaker, box: u32, at, was, new, h: f32) -> (high: f32) {
	l := k.l
	b := &l.boxes[box]
	above, below := b.pad[.Top] + b.outside[.Top], b.pad[.Bottom] + b.outside[.Bottom]
	is_part := b.kind == .Row || b.kind == .Group || b.kind == .Table || b.kind == .Cell
	is_empty := was <= above + NEAR && new <= above + NEAR
	if !is_part && !follows(l, box) || is_empty && h > above + below {
		from, rest := spanners_skip(k, at + above, max(h - above - below, 0), at + new)
		high = loose_end(k, from, rest, k.goes_out, repeated_of(l, box)) - at + below
	} else {
		high = h + new - was
		if around := l.boxes[b.parent].kind; new > was && (b.kind == .Cell || around == .Grid || around == .Flex) { // what it was stretched by is used first
			high = min(high, max(h, new + below))
		}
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
flow_break :: proc "contextless" (k: ^Breaker, box: u32, top, behind: f32, floats: ^Float_Ends, moves: bool) -> (was, new: f32) {
	l := k.l
	b := &l.boxes[box]
	was, new = b.pad[.Top], b.pad[.Top]
	shift, begun := f32(0), new // where the last one begins
	last := u32(0)
	first_line := false
	is_glued, is_held := k.is_glued || b.pad[.Top] > 0, k.is_held
	k.is_glued, k.is_held = false, false
	for child := l.boxes[b.first].next if b.has_legend else b.first; child != 0; child = l.boxes[child].next {
		c := &l.boxes[child]
		old, h := old_y(c), old_h(c)
		y := old + shift
		c.raised = 0
		if c.out {
			c.y, c.pushed = y, shift
			continue
		}
		if c.floats {
			below := c.margin[.Bottom]
			start := float_start(l, child, floats, top - b.pushed + old, top + y)
			end := box_break(k, child, top, start - top, max(below, 0), nil, true)
			float_note(l, child, floats, start, top + c.y, top - b.pushed + old + h + below, top + end + below)
			continue
		}
		if !is_flowing(c) { // lines with nothing in them but what floats
			c.y, c.pushed = y, shift
			line_boxes_break(k, child, top + y, floats)
			continue
		}
		cleared := floats_above(l, child, floats, top - b.pushed + old) - top
		if c.spans {
			k.ended = max(k.ended, floats_end(floats)) // all that is before it in the page is above it
			y = max(y, cleared)
			y = spanner_put(k, child, last, top, y)
			was, begun = old + h, y
			new = y + c.h
			if c.baseline >= 0 {
				b.baseline = b.baseline if first_line else y + c.baseline
				b.last_line, first_line = y + c.last_line, true
			}
			shift, last = new - was, child
			continue
		}
		said := Between.Auto
		is_trimmed := false
		k.is_led = begins_spanned(l, child)
		here := slice_at(l, k.strip, top + (max(new - 2 * NEAR, begun) if last != 0 else new))
		if last != 0 {
			said = max(after_of(l, last), before_of(l, child))
		}
		limit := end_of(k, here)
		if said == .Force {
			y = forced_start(k, here, top + new) - top
			if margin := margin_above(l, child); margin >= 0 {
				y += margin
			} else {
				c.raised = margin
			}
			k.is_led = false
		} else if (last != 0 || moves) && !k.is_led && l.slices[here].spanner == 0 {
			if top + y > limit - NEAR && y > new && top + new <= limit + NEAR { // the margin is cut off
				short_note(k, here, top + y - limit)
				y = next_start(k, here) - top
				is_trimmed = true
			}
		}
		if from := l.slices[here].from; said != .Force && last != 0 && old < was - NEAR && here != l.strips[k.strip].first && l.slices[here].spanner == 0 && top + y < from - NEAR && top + new > from + NEAR {
			c.raised = top + y - from // a negative margin does not go back over the cut, but out of this column
			y = from - top
		}
		if h <= NEAR && abs(top + y - l.slices[here].to) <= NEAR && said != .Force && last != 0 && is_whole(l, child) {
			y -= 2 * NEAR // nothing can be too high for the end of a column
		}
		taken, free := k.taken, k.free
		if clear := style(l, child).word[.Clear]; clear == .None && cleared > -ENDLESS / 2 && floats.pushed < ENDLESS && said != .Force {
			// It is below floats only as it has no room beside them, and some are not here any more. So it begins above those, and
			// goes on below them. https://www.w3.org/TR/css-break-3/#parallel-flows
			margin := max(c.margin[.Top], l.boxes[last].margin[.Bottom] if last != 0 else 0, 0) if last != 0 || b.pad[.Top] > 0 else 0
			if up := max(new + margin, floats.kept - top); top + up < min(floats.pushed, limit) - NEAR {
				y, cleared = up, -ENDLESS
				k.taken, k.free = floats.pushed, floats_end(floats)
			}
		}
		y = max(y, cleared)
		if last != 0 && h <= NEAR && c.first == 0 && top + y > limit - NEAR && top + new <= limit + NEAR && is_trailing(l, child) { // only margins are there
			c.y = max(limit - 2 * NEAR - top, new - 2 * NEAR)
			c.pushed = c.y - old
			continue
		}
		// What the next one needs at least has to be with the end of this one, if there is to be no cut between them.
		stays := f32(0)
		next := flow_next(l, c.next)
		if next == 0 {
			stays = behind
		} else if said != .Avoid { // else there would only be another cut like that
			stays = chain_of(k, child, next)
		}
		k.is_glued = is_glued && last == 0 && old <= b.pad[.Top] + NEAR && said != .Force
		k.is_held = said == .Avoid || is_held && last == 0
		end := box_break(k, child, top, y, stays, floats, moves || last != 0)
		k.taken, k.free = taken, free
		if said == .Avoid && slice_at(l, k.strip, top + c.y) != here {
			break_note(k, here, top + old + shift + lead_next(k, child) - limit)
		}
		end += c.raised
		k.ended = max(k.ended, top + end)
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

// Whether a block and all behind it are empty, so that the margins around them collapse. https://www.w3.org/TR/css-break-3/#break-margins
@(private)
is_trailing :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for at := box; at != 0; at = flow_next(l, l.boxes[at].next) {
		if b := &l.boxes[at]; b.kind != .Block || b.first != 0 || old_h(b) > NEAR || is_apart(l, at) || b.spans || before_of(l, at) == .Force || style(l, at).word[.Clear] != .None {
			return false
		}
	}
	return true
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
			stays += lead_next(k, at)
			break
		}
		stays += old_h(b)
		last, at = at, following
	}
	return
}

// Goes on in the next column around a box with columns.
@(private)
outer_next :: proc "contextless" (l: ^Layout, t: ^Strip, outer: ^u32, y, row: ^f32) {
	if next := slice_next(l, t.outer, outer^); next != 0 {
		outer^ = next
		y^ = l.slices[next].from - t.top
		row^ = y^
	}
}

// Puts a box that spans all columns into a slice of its own. What is before it is over, and the columns begin again behind it.
// `before`: the box above it, or 0
// https://www.w3.org/TR/css-multicol-1/#spanning-columns
@(private)
spanner_put :: proc "contextless" (k: ^Breaker, box, before: u32, top, y: f32) -> f32 {
	l := k.l
	t, b := &l.strips[k.strip], &l.boxes[box]
	from := max(top + y, k.ended if b.margin[.Top] >= 0 else 0) // what goes out of a box above it is there as well
	margin := max(b.margin[.Bottom], 0)
	last := slice_at(l, k.strip, max(k.ended - 2 * NEAR, 0))
	row_end(l, t, last, k.ended, true)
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
	old := old_y(b)
	b.h, b.grown = old_h(b), 0
	at_y := row_y + high + max(from - k.ended, 0)
	row: f32
	row, at_y = row_at(t, l.slices[last].row, at_y)
	if t.wraps && t.tall > 0 && at_y > row + NEAR && at_y + b.h > row + t.tall + NEAR { // it is not cut, so it has a row for itself
		row += t.tall + t.below
		at_y = row
	}
	if t.wraps && t.tall > 0 && at_y <= row + NEAR && row > l.slices[last].row + NEAR && outer != 0 && t.outer != 0 && row + t.top + t.tall > l.slices[outer].from + l.slices[outer].high + NEAR {
		outer_next(l, t, &outer, &at_y, &row)
	}
	is_cut := false
	if outer != 0 && t.outer != 0 { // it stands in the strip around as anything else there
		if said := max(before_of(l, box), after_of(l, before) if before != 0 else .Auto); said == .Force && at_y + t.top > l.slices[outer].from + NEAR {
			outer_next(l, t, &outer, &at_y, &row)
		}
		around := Breaker{l = l, strip = t.outer, is_mute = true}
		b.pushed = b.y - old
		box_break(&around, box, t.top + at_y - old, old, 0, nil, true)
		at := t.top + at_y - old + b.y
		if at > t.top + at_y + NEAR {
			at_y = at - t.top
			row = at_y
		}
		outer = slice_at(l, t.outer, at)
		goes := max(at + b.h, around.ended)
		is_cut = !b.whole && goes > l.slices[outer].from + l.slices[outer].high + NEAR
		if is_cut {
			t.spanned = max(t.spanned, goes)
		}
	}
	b.pushed = from - top - old
	b.y = from - top
	b.whole = !is_cut
	made := slice_new(l, {from = from, to = from + b.h + margin, high = b.h + margin, y = at_y, row = row, used = b.h + margin, outer = outer, spanner = box, segment = u16(t.segment)})
	if made == 0 {
		return from - top
	}
	l.slices[last].next = made
	t.segment += 1
	k.ended = from + b.h + margin
	next_row, next_y := row_at(t, row, at_y + b.h + margin) // the rows stay where they would be without it
	if outer != 0 && t.outer != 0 {
		outer = slice_at(l, t.outer, max(t.top + at_y + b.h - 2 * NEAR, 0))
		if s := &l.slices[outer]; after_of(l, box) == .Force || t.top + next_y >= s.from + s.high - NEAR {
			outer_next(l, t, &outer, &next_y, &next_row)
		}
	}
	next := row_begin(l, t, k.ended, next_y, next_row, outer)
	if next == 0 {
		return from - top
	}
	l.slices[made].next = next
	t.near = next
	return from - top
}

// Lines, and what stands in them. Returns how high they are. `is_held`: there should be no cut before them, which counts for more than
// how many of them stay together.
@(private)
lines_break :: proc "contextless" (k: ^Breaker, box: u32, top, behind: f32, floats: ^Float_Ends, is_held: bool) -> f32 {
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
	trims := [2]bool{is_trimmed_cut(l, box, false), is_trimmed_cut(l, box, true)}
	for at := b.frag_first; at < stop; {
		end, old, tall := line_of(l, b, at)
		y := top + old + shift
		slice := slice_for(k, &y)
		is_cut := here != 0 && slice != here && line > begun // just between two lines
		if is_cut {
			slice = here
		}
		limit := end_of(k, slice)
		spare := l.frags[at].spare
		slice_from := l.slices[slice].from + above_of(k, slice)
		is_first := line == begun && (line > 0 || slice != l.strips[k.strip].first && y <= slice_from + NEAR) // in its slice
		over := spare[0] if trims[0] && is_first else 0
		need := tall - over - (spare[1] if trims[1] else 0)
		if line == count - 1 && !is_over(k, slice, tall + behind) {
			need += behind
		}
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
				if to <= begun && (first_y <= slice_from + NEAR || begun > 0 || is_held) { // that would not help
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
				spare = l.frags[at].spare
				over = spare[0] if trims[0] else 0
			}
		}
		here = slice
		tall -= over
		shift = y - over - top - old
		for &frag in l.frags[at:end] {
			frag.y += shift - frag.pushed
			frag.pushed, frag.over = shift, over
			if frag.box != 0 {
				inner := &l.boxes[frag.box]
				inner.y += shift - inner.pushed
				inner.pushed, inner.whole = shift, true
			}
		}
		slices_use(k, y, min(y + tall, limit))
		tall_note(k, slice, tall)
		if y + tall > limit + NEAR { // what follows is in the next column
			if y + tall - (spare[1] if trims[1] else 0) > limit + NEAR {
				break_note(k, slice, y + tall - limit)
			}
			shift += slice_stretch(k, slice, y + tall) - y - tall
		}
		bottom = old + over + tall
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
	own := FLOATS_NONE
	floats := floats if floats != nil else &own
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
		start := float_start(l, item.box, floats, top - b.pushed + old, top + old + shift)
		end := box_break(k, item.box, top, start - top, 0, nil, true)
		float_note(l, item.box, floats, start, top + c.y, top - b.pushed + old + h + c.margin[.Bottom], top + end + c.margin[.Bottom])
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

// Whether a box has lanes that go down, each with its own items below each other. The lines of a flex container are that as well if
// its items stand in columns: what one of them is cut for does not move the others. https://www.w3.org/TR/css-flexbox-1/#pagination
@(private)
lanes_stand :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	if l.boxes[box].kind == .Flex {
		return l.boxes[box].stands
	}
	lanes, lane := lanes_is(l, box)
	return lanes && lane == 0
}

// The item below another one in its line of a flex container, or 0
@(private)
line_next :: proc "contextless" (l: ^Layout, box, item: u32) -> u32 {
	k := &l.boxes[item]
	next := item_next(l, k.next)
	if next != 0 && l.boxes[next].column == k.column && old_y(&l.boxes[next]) >= old_y(k) {
		return next
	}
	if f := flex_new(l, box); f.is_row || f.backwards == f.axes.back.y {
		return 0
	}
	before := u32(0) // they go up
	for at := item_next(l, l.boxes[box].first); at != 0 && at != item; at = item_next(l, l.boxes[at].next) {
		before = at
	}
	return before if before != 0 && l.boxes[before].column == k.column else 0
}

// How much of what is below an item in such lanes has to be with its end, as there is to be no cut between them. `is_last`: nothing
// is below it in one of its lanes. https://drafts.csswg.org/css-grid-3/#pagination
@(private)
lanes_stay :: proc "contextless" (br: ^Breaker, box, item: u32, sorted: bool) -> (stays: f32, is_last: bool) {
	lanes_of :: proc "contextless" (k: ^Box) -> u128 {
		from, count := item_tracks(k, 0)
		return (1 << uint(count) - 1) << uint(from)
	}
	l := br.l
	k := &l.boxes[item]
	end, after := old_y(k) + old_h(k), after_of(l, item)
	if l.boxes[box].kind == .Flex {
		next := line_next(l, box, item)
		if next != 0 && max(after, before_of(l, next)) == .Avoid {
			stays = max(old_y(&l.boxes[next]) - end, 0) + lead_next(br, next)
		}
		return stays, next == 0
	}
	left := lanes_of(k)
	for next := next_down(l, box, item, sorted); next != 0 && left != 0; next = next_down(l, box, next, sorted) {
		n := &l.boxes[next]
		if left & lanes_of(n) == 0 {
			continue
		}
		left &~= lanes_of(n)
		if max(after, before_of(l, next)) == .Avoid {
			stays = max(stays, max(old_y(n) - end, 0) + lead_next(br, next))
		}
	}
	return stays, left != 0
}

// The boxes beside each other from `first` on: the one behind them, where they end, and how much of them is in one slice
@(private)
row_of :: proc "contextless" (k: ^Breaker, box, first: u32, sorted: bool) -> (next: u32, edge, bottom, lead, piece: f32, before, after: Between) {
	l := k.l
	from := old_y(&l.boxes[first])
	edge = from
	bottom = from + old_h(&l.boxes[first])
	line_end := -ENDLESS // the same with negative margins, which can put the next row over this one
	lanes := lanes_stand(l, box) // all of them are one row then: each is cut by itself
	for next = first; next != 0; next = next_down(l, box, next, sorted) {
		b := &l.boxes[next]
		y := old_y(b)
		if next != first && !lanes && (y >= bottom - NEAR || y - min(b.margin[.Top], 0) >= line_end - NEAR && b.x < l.boxes[first].x + l.boxes[first].w - NEAR && b.x + b.w > l.boxes[first].x + NEAR) {
			break
		}
		bottom = max(bottom, y + old_h(b))
		line_end = max(line_end, y + old_h(b) + min(b.margin[.Bottom], 0))
		if !lanes || y <= from + NEAR {
			lead = max(lead, y - from + lead_of(l, next))
			piece = max(piece, y - from + lead_next(k, next)) // the same if there is to be no cut before it
		}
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

// The margins above and below the gap between two items, which are not cut off with it in a flex container. Without a gap, all between
// them is margins. https://www.w3.org/TR/css-flexbox-1/#pagination
@(private)
gap_edges :: proc "contextless" (l: ^Layout, box, upper, lower: u32) -> (before, after: f32) {
	if l.boxes[box].kind != .Flex {
		return
	}
	u, d := &l.boxes[upper], &l.boxes[lower]
	before, after = max(u.margin[.Bottom], 0), max(d.margin[.Top], 0)
	if old_y(d) - old_y(u) - old_h(u) - before - after <= NEAR {
		before = ENDLESS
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
	was_all, new_all := was, new // with the margins below the items of a container
	has_margins := b.kind == .Flex || b.kind == .Grid
	sorted := true
	before := -ENDLESS
	for child := next_down(l, box, 0, true); child != 0 && sorted; child = next_down(l, box, child, true) {
		sorted = old_y(&l.boxes[child]) >= before
		before = old_y(&l.boxes[child])
	}
	sorted ||= !may_repeat(l)
	ended: [16]Ended // our choice: the last ones of a row
	lanes := lanes_stand(l, box)
	has_lines := lanes && b.kind == .Flex // then each of them has its own place in there
	count := 0
	row, row_end := u32(0), u32(0) // the first one in it, and the one behind it
	row_shift, row_stays, row_bottom, row_from := f32(0), f32(0), f32(0), f32(0)
	is_forced := false
	head := head_of(l, box, sorted) // it stands in each column again
	lift, is_lifted := l.boxes[head].repeats, false
	foot := foot_of(l, box, sorted)
	rise, is_raised := l.boxes[foot].repeats, false // the same for the foot
	row_after := Between.Auto
	is_first := true
	for child := next_down(l, box, 0, sorted); child != 0; {
		c := &l.boxes[child]
		old, h := old_y(c), old_h(c)
		if is_raised && (child == foot || c.kind == .Caption) {
			is_raised = false
			k.below -= rise
		}
		if is_lifted && c.kind == .Caption {
			is_lifted, head = false, 0
			k.above -= lift
		}
		if c.kind == .Caption && style(l, child).word[.Caption_Side] == .Bottom { // all of the table itself is above it
			if grid_end := old_h(b) - b.outside[.Bottom]; grid_end - b.pad[.Bottom] > was + NEAR {
				new = loose_end(k, top + new, grid_end - was, false) - top
				was = grid_end
				was_all, new_all = max(was_all, was), max(new_all, new)
			}
		}
		if foot != 0 && !is_raised && child != foot && c.kind != .Caption && l.boxes[foot].repeats > 0 {
			if rise * 4 <= l.slices[slice_at(l, k.strip, top + new - (0 if is_first else 2 * NEAR))].high + NEAR {
				is_raised = true
				k.below += rise
			} else {
				l.boxes[foot].repeats = 0
			}
		}
		if is_first || child == row_end { // a new row
			if !is_first {
				row_stretch(l, box, row, row_end, was_all, new_all, sorted)
				if head != 0 && row == head && !is_lifted {
					is_lifted = true
					if lift * 4 <= l.slices[slice_at(l, k.strip, top + new - 2 * NEAR)].high + NEAR {
						k.above += lift
					} else {
						lift, l.boxes[head].repeats = 0, 0
					}
				}
			}
			next, edge, bottom, need, piece, row_before, after := row_of(k, box, child, sorted)
			lead := need
			said := max(row_after, row_before) if !is_first else Between.Auto
			y := old + new_all - was_all
			here := slice_at(l, k.strip, top + max(new - 2 * NEAR, row_from))
			limit := end_of(k, here)
			is_forced = said == .Force
			row_stays = behind
			if next != 0 {
				row_stays = 0
				if said != .Avoid {
					if _, _, _, _, next_piece, next_before, _ := row_of(k, box, next, sorted); max(after, next_before) == .Avoid || child == head {
						row_stays = max(old_y(&l.boxes[next]) - bottom, 0) + next_piece
						need = max(need, bottom - old + row_stays)
						if is_over(k, here, need) && !fits_later(k, here, need) {
							if c.kind == .Group || c.kind == .Table { // only its end has to be with the next one
								need = lead
							} else {
								row_stays = 0
								break_note(k, here, need - limit + l.slices[here].from)
								need = 0
							}
						}
					}
				}
			}
			if said == .Force {
				y = forced_start(k, here, top + new) - top + max(old - edge, 0)
			} else {
				if !is_first && top + y > limit - NEAR && y > new + NEAR && top + new <= limit + NEAR { // so is the gap
					upper_edge, lower_edge := gap_edges(l, box, row, child)
					if top + y - lower_edge > limit - NEAR && top + new + upper_edge <= limit + NEAR {
						short_note(k, here, top + y - limit)
						y = next_start(k, here) - top + lower_edge
					}
				}
				at := top + y
				slice := slice_for(k, &at)
				if limit = end_of(k, slice); at + need > limit + NEAR && at > l.slices[slice].from + above_of(k, slice) + NEAR {
					short_note(k, slice, at + need - limit)
					at = next_start(k, slice)
					slice = slice_for(k, &at)
				}
				for tries := 0; is_over(k, slice, need) && fits_later(k, slice, need) && tries < css.COLUMNS_MOST; tries += 1 {
					at = next_start(k, slice)
					slice = slice_for(k, &at)
				}
				y = at - top
				if said == .Avoid && slice_at(l, k.strip, at) != here {
					break_note(k, here, top + old + new_all - was_all + max(need, piece) - end_of(k, here))
				}
			}
			row, row_end, row_shift, row_bottom, row_after = child, next, y - old, bottom, after
			row_from = y
			is_first, count = false, 0
		}
		y := old + row_shift
		c.raised = 0
		if is_forced && c.margin[.Top] < 0 && y == row_from { // what is above the begin of the column can be seen all the same
			c.raised = c.margin[.Top]
		}
		upper, lowest := -1, -ENDLESS // the one above it, and where the last one ended without the cuts
		for one, i in ended[:min(count, len(ended))] {
			if has_lines {
				if one.box != 0 && l.boxes[one.box].column == c.column {
					upper, lowest = i, one.old
				}
				continue
			}
			if one.old <= old + NEAR && one.x0 < c.x + c.w - NEAR && one.x1 > c.x + NEAR {
				if upper < 0 || (one.old > ended[upper].old if !lanes else one.old + one.shift > ended[upper].old + ended[upper].shift) {
					upper = i
				}
				lowest = max(lowest, one.old)
			}
		}
		if upper >= 0 {
			one := &ended[upper]
			end := one.old + one.shift
			y = end + old - (lowest if lanes else one.old)
			here := slice_at(l, k.strip, top + max(end - 2 * NEAR, l.boxes[one.box].y, 0))
			limit := end_of(k, here)
			if max(after_of(l, one.box), before_of(l, child)) == .Force {
				y = forced_start(k, here, top + end) - top + max(c.margin[.Top], 0)
				c.raised = min(c.margin[.Top], 0)
			} else if lanes && h <= NEAR && abs(top + y - limit) <= NEAR {
				y -= 2 * NEAR // nothing can be too high for the end of a column
			} else if top + y > limit - NEAR && y > end + NEAR && top + end <= limit + NEAR {
				upper_edge, lower_edge := gap_edges(l, box, one.box, child)
				if top + y - lower_edge > limit - NEAR && top + end + upper_edge <= limit + NEAR {
					y = next_start(k, here) - top + lower_edge
				}
			}
		}
		stays := f32(0)
		is_last := true
		if lanes && (upper < 0 || max(after_of(l, ended[upper].box), before_of(l, child)) != .Avoid) {
			stays, is_last = lanes_stay(k, box, child, sorted)
		}
		if row_stays > 0 && is_last {
			stays = max(stays, row_stays + max(row_bottom - old - h, 0))
		}
		end := box_break(k, child, top, y, stays, nil, true) + c.raised
		at := count % len(ended)
		if has_lines {
			at, count = int(c.column) % len(ended), len(ended)
		} else if lanes && upper >= 0 && ended[upper].x0 >= c.x - NEAR && ended[upper].x1 <= c.x + c.w + NEAR { // nothing else is right below that one
			at = upper
		} else {
			count += 1
		}
		ended[at] = {child, c.x, c.x + c.w, old + h, end - old - h}
		was, new = max(was, old + h), max(new, end)
		margin := max(c.margin[.Bottom], 0) if has_margins else 0
		was_all, new_all = max(was_all, old + h + margin), max(new_all, end + margin)
		child = next_down(l, box, child, sorted)
	}
	if row != 0 {
		row_stretch(l, box, row, 0, was_all, new_all, sorted)
	}
	if is_lifted {
		k.above -= lift
	}
	if is_raised {
		k.below -= rise
	}
	if new_all > new { // the last margin ends with the column
		slice := slice_at(l, k.strip, top + max(new - 2 * NEAR, 0))
		was, new = was_all, max(min(new_all, end_of(k, slice) - top), new)
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		if c := &l.boxes[child]; c.baseline >= 0 && b.baseline >= 0 && !c.out {
			b.baseline = c.y + c.baseline
			break
		}
	}
	return
}

// The head of a table, if it has one that can stand in each column again, or 0. Our choice: only one that is not cut itself.
// https://www.w3.org/TR/css-tables-3/#repeated-headers
@(private)
head_of :: proc "contextless" (l: ^Layout, box: u32, sorted: bool) -> u32 {
	if l.boxes[box].kind != .Table {
		return 0
	}
	first := next_down(l, box, 0, sorted)
	for first != 0 && l.boxes[first].kind == .Caption {
		first = next_down(l, box, first, sorted)
	}
	next := next_down(l, box, first, sorted) if first != 0 else 0
	if next == 0 || l.boxes[next].kind == .Caption || l.boxes[first].kind != .Group || style(l, first).word[.Display] != .Table_Header_Group || !avoids(l, first) {
		return 0
	}
	l.boxes[first].repeats = max(old_y(&l.boxes[next]) - old_y(&l.boxes[first]), 0)
	return first
}

// The same for its foot, which stands at the end of each column that the table goes on behind.
@(private)
foot_of :: proc "contextless" (l: ^Layout, box: u32, sorted: bool) -> u32 {
	if l.boxes[box].kind != .Table {
		return 0
	}
	before, last := u32(0), u32(0)
	for at := next_down(l, box, 0, sorted); at != 0; at = next_down(l, box, at, sorted) {
		if l.boxes[at].kind != .Caption {
			before, last = last, at
		}
	}
	if before == 0 || l.boxes[last].kind != .Group || style(l, last).word[.Display] != .Table_Footer_Group || !avoids(l, last) {
		return 0
	}
	l.boxes[last].repeats = max(old_y(&l.boxes[last]) + old_h(&l.boxes[last]) - old_y(&l.boxes[before]) - old_h(&l.boxes[before]), 0)
	return last
}

// Those that were as high as their row are that again.
@(private)
row_stretch :: proc "contextless" (l: ^Layout, box, first, end: u32, was, new: f32, sorted: bool) {
	if l.boxes[box].kind == .Flex && lanes_stand(l, box) { // they are as high as they want to be
		return
	}
	for at := first; at != 0 && at != end; at = next_down(l, box, at, sorted) {
		c := &l.boxes[at]
		if c.kind == .Lines || c.whole || c.kind != .Cell && c.kind != .Row && c.kind != .Group && !is_auto(style(l, at).length[.Height]) {
			continue
		}
		margin := max(c.margin[.Bottom], 0) if l.boxes[box].kind == .Flex || l.boxes[box].kind == .Grid else 0
		if old := old_y(c) + old_h(c) + margin; old >= was - NEAR && c.y + c.h + margin < new {
			h := old_h(c)
			c.h = new - margin - c.y
			c.grown = c.h - h
		}
	}
}

// -- Strips --

@(private)
row_end :: proc "contextless" (l: ^Layout, t: ^Strip, last: u32, y: f32, spanned: bool) {
	s := &l.slices[last]
	if s.spanner != 0 { // the row before it has ended already
		return
	}
	row := &t.rows[min(int(s.segment), SEGMENTS_MOST - 1)]
	row.ended, row.spanned = true, row.spanned || spanned // that can be as high as nothing
	from := s.from
	for at := t.first; at != 0; at = l.slices[at].next {
		if l.slices[at].segment == s.segment && l.slices[at].spanner == 0 {
			from = l.slices[at].from
			break
		}
	}
	row.length = max(y - from, 0)
	row.columns = int(s.column) + 1
}

// Cuts the content of a box with columns, for the heights that are tried now. Returns how high all of it is.
@(private)
strip_run :: proc "contextless" (l: ^Layout, number, outer: u32) -> (high: f32) {
	t := &l.strips[number]
	slices_free(l, t)
	t.segment, t.spanned = 0, 0
	for &row in t.rows {
		row = {short = ENDLESS}
	}
	t.first = row_begin(l, t, 0, 0, 0, outer)
	if t.first == 0 {
		return
	}
	k := Breaker{l = l, strip = number}
	b := &l.boxes[t.box]
	floats := FLOATS_NONE
	was, new := flow_break(&k, t.box, -b.pad[.Top], 0, &floats, true)
	end := max(new - b.pad[.Top], floats_end(&floats), 0)
	margin := max(t.all - was + b.pad[.Top], 0) if end == new - b.pad[.Top] else 0
	margin_end := end + margin
	for at := t.first; at != 0; at = l.slices[at].next { // what goes out of a box that has a height counts as well
		if s := &l.slices[at]; s.used > 0 {
			end = max(end, s.from + s.used)
		}
	}
	t.end = end
	if t.extra > 0 {
		loose_end(&k, end, t.extra, false)
	}
	last := slice_at(l, number, max(end + t.extra - 2 * NEAR, 0))
	row_end(l, t, last, end + t.extra, false)
	for at := t.first; at != 0; at = l.slices[at].next {
		if s := &l.slices[at]; s.used > 0 {
			high = max(high, s.y + s.used)
		}
		if at == last {
			break
		}
	}
	if s := &l.slices[last]; t.extra > 0 && s.spanner == 0 { // columns are as high as they have to be for what is positioned
		high = max(high, s.y + (s.high if s.column > 0 && s.high < ENDLESS / 2 else min(end + t.extra - s.from, s.high)))
	}
	if s := &l.slices[last]; s.spanner == 0 && s.column == 0 {
		high = max(high, s.y + min(end - s.from, s.high))
	}
	if s := &l.slices[slice_at(l, number, max(end - 2 * NEAR, 0))]; margin > 0 { // what of it has no room there is cut off
		high = max(high, s.y + min(margin_end - s.from, s.high))
	}
	if s := &l.slices[last]; t.wraps && t.tall > 0 { // the last row is as high as the others
		high = max(s.row + t.tall, s.y + s.high if s.spanner != 0 else 0)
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
	around := &l.strips[t.outer]
	kept := around.rows // what spanners note there counts only for the last try
	high = strip_run(l, number, outer)
	room := t.inside if t.inside >= 0 else ENDLESS
	if outer != 0 {
		room = min(room, l.slices[outer].high)
	}
	for tries := 0; ; tries += 1 {
		if tries == BALANCES_MOST || tries > 1 && !may_repeat(l) { // then all of a row is in one column, instead of in too many
			for &row, i in t.rows[:min(t.segment + 1, SEGMENTS_MOST)] {
				if row.ended && (!t.fills || row.spanned) && row.columns > t.count {
					t.heights[i] = max(row.length, t.heights[i])
				}
			}
			around.rows = kept
			return strip_run(l, number, outer)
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
				tried^ = max(row.length / f32(t.count), row.tall, 1)
				if !row.spanned {
					tried^ = max(tried^, t.least)
				}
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
		around.rows = kept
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
	if follows(l, box) {
		b.h = height_limit(l, box, high, -1)
	} else {
		b.h = h
	}
	baseline_out(l, box)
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
out_break :: proc "contextless" (l: ^Layout, box, holder, item: u32) {
	number := l.boxes[holder].strip if item != 0 else 0 // an inline element in the columns holds it
	if number == 0 && holder != 0 {
		number = strip_of(l, holder)
	}
	if number == 0 || l.strips[number].first == 0 {
		return
	}
	if l.boxes[box].strip == 0 {
		strip_note(l, box)
	} else {
		l.boxes[box].pushed, l.boxes[box].grown = 0, 0
	}
	for at := l.boxes[box].parent; at != 0; at = l.boxes[at].parent {
		if at != holder || l.boxes[at].strip != 0 && item == 0 { // what a box with columns holds itself does not stand in them
			l.boxes[at].leaks = true
		}
		if at == holder {
			break
		}
	}
	_, y := page_place(l, l.boxes[box].parent)
	if item == 0 {
		_, moved := moved_between(l, box, holder)
		y += moved
	}
	_, from := page_place(l, l.strips[number].box)
	k := Breaker{l = l, strip = number}
	b := &l.boxes[box]
	kept := l.strips[number].rows
	top := y - from - l.boxes[l.strips[number].box].pad[.Top]
	end := top + box_break(&k, box, top, b.y, 0, nil, false)
	l.strips[number].rows = kept
	for at := holder; at != l.strips[number].box; at = l.boxes[at].parent {
		if is_cut_below(l, at) {
			return
		}
	}
	t := &l.strips[number]
	t.reach = max(t.reach, end)
	if s := &l.slices[slice_at(l, number, top + b.y)]; b.whole && s.spanner == 0 && int(s.column) >= t.count {
		t.least = max(t.least, s.high + end - s.from)
	}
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

// Where a point in a strip is, both from the corner of the box with the columns. `is_below`: where a column ends, it is still there.
@(private)
strip_out :: proc "contextless" (l: ^Layout, number: u32, x, y: f32, is_below := false) -> (to_x, to_y: f32) {
	t := &l.strips[number]
	if t.first == 0 {
		return x, y
	}
	above := l.boxes[t.box].pad[.Top]
	at := slice_at(l, number, max(y - above, 0))
	if s := &l.slices[at]; at != t.first && (s.used <= 0 || is_below) && y - above <= s.from + NEAR { // the end of all is still in the last column
		at = slice_at(l, number, max(y - above - 2 * NEAR, 0))
	}
	s := &l.slices[at]
	return x + s.x, y - s.from + s.y
}

// The place on the page of something in a box that is held by `holder`, instead of that in the strips between them
@(private)
place_out :: proc "contextless" (l: ^Layout, box, holder, item: u32, x, y: f32, is_below := false) -> (to_x, to_y: f32) {
	to_x, to_y = x, y
	for at := box; at != 0; at = l.boxes[at].parent {
		if l.boxes[at].strip != 0 && box_within(l, at, holder) && (at != holder || item == 0) {
			px, py := page_place(l, at)
			to_x, to_y = strip_out(l, l.boxes[at].strip, to_x - px, to_y - py, is_below)
			to_x += px
			to_y += py
		}
		if at == holder {
			break
		}
	}
	return
}

// Where a rectangle in a strip is, both from the corner of the box with the columns: see rect_place. Also where its line is.
@(private)
rect_out :: proc "contextless" (l: ^Layout, number: u32, r: Rect, whole: bool, line: f32, piece: ^u32) -> (to: Rect, to_line: f32) {
	t := &l.strips[number]
	above := l.boxes[t.box].pad[.Top]
	if whole {
		if piece != nil {
			piece^ = 0
		}
		s := &l.slices[slice_at(l, number, max(line - above, 0))]
		return {r.x + s.x, r.y - s.from + s.y, r.w, r.h}, s.y + above
	}
	y0, y1 := r.y - above, r.y - above + r.h
	x_min, y_min, x_max, y_max := ENDLESS, ENDLESS, -ENDLESS, -ENDLESS
	at := piece^ if piece != nil && piece^ != 0 else slice_at(l, number, max(y0, 0))
	for at != 0 {
		s := &l.slices[at]
		is_last := y1 <= s.to + NEAR
		is_part := s.spanner == 0 || is_last && x_min == ENDLESS // what spans the columns stands between two parts
		if is_part {
			from, end := max(y0, s.from) if at != t.first else y0, min(y1, s.to)
			x_min, y_min = min(x_min, r.x + s.x), min(y_min, from - s.from + s.y + above)
			x_max, y_max = max(x_max, r.x + s.x + r.w), max(y_max, max(end, from) - s.from + s.y + above)
			to_line = s.y + above
		}
		at = slice_next(l, number, at) if !is_last else 0
		if piece != nil && is_part {
			for at != 0 && l.slices[at].spanner != 0 {
				at = slice_next(l, number, at) if y1 > l.slices[at].to + NEAR else 0
			}
			piece^ = at
			break
		}
	}
	return {x_min, y_min, x_max - x_min, y_max - y_min}, to_line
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
	r := Rect{-1e6, from, 1.1e7, to - from}
	made := frame_add(l, {kind = .Cut, outer = outer, rect = r, cut = r})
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
			holder, item := holder_of(l, at)
			counts = holder != 0 && (holder != box || item != 0) && box_within(l, holder, box)
		}
		is_cut := is_cut_below(l, at)
		first := b.first if counts && !b.whole && b.strip == 0 && !is_cut && !b.spans else 0
		if counts && b.strip != 0 && !b.whole && !is_cut && l.strips[b.strip].first != 0 { // columns that go on in others around it
			inner := &l.strips[b.strip]
			inside := strip_extent(l, at)
			s := &l.slices[slice_at(l, b.strip, max(inside - 2 * NEAR, 0))]
			end = max(end, inner.top + s.y + min(inside - s.from, s.high), inner.spanned)
		}
		if counts {
			end = max(end, y + (min(b.h, 1) if b.whole || b.kind == .Lines else b.h))
			if b.kind == .Lines {
				for &frag in l.frags[b.frag_first:][:b.frag_count] {
					end = max(end, y + frag.top + frag.over + frag.pushed + min(frag.tall, 1))
				}
				for item := b.item; item != 0; item = l.items[item].next {
					inner := l.items[item].box
					if inner == 0 || l.items[item].kind == .Atom {
						continue
					}
					if l.items[item].kind == .Out {
						if holder, around := holder_of(l, inner); holder == 0 || holder == box && around == 0 || !box_within(l, holder, box) {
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
	if b.leaks && around != 0 && !around_whole && !in_view(&l.views[around], above + l.slices[t.first].y) { // its first column is in another one
		held_show(l, sh, place)
	}
	for at := t.first; at != 0; {
		s := l.slices[at]
		if (s.from >= extent - NEAR && at != t.first) || s.column > css.COLUMNS_MOST {
			break
		}
		is_cut := s.spanner != 0 && !l.boxes[s.spanner].whole && around != 0 && !around_whole
		if around == 0 || around_whole || is_cut || in_view(&l.views[around], above + s.y) {
			if before != 0 && s.spanner == 0 && s.column > 0 && l.slices[before].segment == s.segment {
				rule_show(l, box, int(s.column) - 1, max(t.count - 1, int(s.column)), left + min(s.x, l.slices[before].x) + t.w + t.gap / 2, above + s.y, rule_height(l, box, &s), frame)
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
				if is_cut { // by the columns around
					l.view, l.whole, l.spanner = around, false, s.spanner
				}
				box_show(l, sh, s.spanner, place.x + x - from_x + dx, place.y + y - from_y + dy, place.frame, false)
				l.spanner = 0
			} else {
				for child := l.boxes[b.first].next if b.has_legend else b.first; child != 0; child = l.boxes[child].next {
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

// The line between two columns goes on to the end of the box, if nothing is below them.
@(private)
rule_height :: proc "contextless" (l: ^Layout, box: u32, s: ^Slice) -> f32 {
	b := &l.boxes[box]
	t := &l.strips[b.strip]
	h := max(min(s.to - s.from, s.high), 0)
	if t.wraps || t.rows[min(int(s.segment), SEGMENTS_MOST - 1)].spanned {
		return h
	}
	end := b.h - upright(b.pad)
	if s.outer != 0 {
		end = min(end, l.slices[s.outer].from + l.slices[s.outer].high - t.top)
	}
	return max(h, end - s.y)
}

// Where the rows of a table begin and end
@(private)
rows_reach :: proc "contextless" (l: ^Layout, table: u32) -> (from, to: f32) {
	from, to = ENDLESS, 0
	for child := l.boxes[table].first; child != 0; child = l.boxes[child].next {
		if b := &l.boxes[child]; b.kind == .Group || b.kind == .Row {
			from, to = min(from, b.y), max(to, b.y + b.h)
		}
	}
	return
}

// Shows the head of a table again at the top of a column where the table goes on. The rest of it is below that then.
@(private)
head_show :: proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late) {
	b := &l.boxes[place.box]
	head := b.first
	for head != 0 && (l.boxes[head].repeats <= 0 || style(l, head).word[.Display] != .Table_Header_Group) {
		head = l.boxes[head].next
	}
	if head == 0 {
		return
	}
	h, v := &l.boxes[head], l.views[l.view]
	_, rows_end := rows_reach(l, place.box)
	if v.is_first || v.top < place.y + h.y + h.h - NEAR || v.top >= place.y + rows_end - NEAR {
		return
	}
	above, _ := clones_around(l, head)
	around := l.again
	l.whole, l.again = true, head
	box_show(l, sh, head, place.x, v.top + above - h.y, place.frame, false)
	l.whole, l.again = false, around
	v.top += above + h.repeats
	if made := view_add(l, v); made != 0 {
		l.view = made
	}
}

// Shows the foot of a table also at the bottom of a column where the table goes on behind it.
@(private)
foot_show :: proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late) {
	foot := l.boxes[place.box].first
	for foot != 0 && (l.boxes[foot].repeats <= 0 || style(l, foot).word[.Display] != .Table_Footer_Group) {
		foot = l.boxes[foot].next
	}
	if foot == 0 {
		return
	}
	begins, _ := rows_reach(l, place.box)
	f, v := &l.boxes[foot], l.views[l.view]
	if place.y + f.y < v.bottom - NEAR || place.y + begins >= v.bottom - NEAR {
		return
	}
	_, below := clones_around(l, foot)
	around := l.again
	l.whole, l.again = true, foot
	box_show(l, sh, foot, place.x, v.bottom - below - f.h - f.y, place.frame, false)
	l.whole, l.again = false, around
	v.bottom -= below + f.repeats
	v.under = v.bottom
	if made := view_add(l, v); made != 0 {
		l.view = made
	}
}

// https://www.w3.org/TR/css-multicol-1/#column-gaps-and-rules
@(private)
rule_show :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, gap, gaps: int, middle, y, h: f32, frame: u16) {
	s := style(l, box)
	lists: css.Rule_Lists
	if s.word[.Visibility] != .Visible || !css.rules_open(l.c, s, 0, &lists) {
		return
	}
	rule := css.rule_at(&lists, gap, gaps)
	if css.rule_is_seen(&rule) {
		out_add(l, {kind = .Rule, frame = frame, style = l.boxes[box].style, line = rule.style, ink = rule.color, x = middle - rule.width / 2, y = y, w = rule.width, h = h})
	}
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
