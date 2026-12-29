package layout

import "lib:web/css"

/*
Grid containers. https://www.w3.org/TR/css-grid-1/#layout-algorithm
Tracks take what their items need, then grow to their limits, and those in fr share what is left. An item that spans
several gives each of those that can grow the same part.

A subgrid has the tracks of the grid around it, in one direction or in both: https://www.w3.org/TR/css-grid-2/#subgrids
That one is still being laid out, so its Plan is there to take them from. What is in the subgrid has a say in how large
they are, as if it was right in the outer grid, with the edges of the subgrid as further margins: see leaf_tracks. The
rows are only known once all of that has its height, so the subgrid is laid out twice: first for the heights alone.
*/

@(private)
Axis :: struct {
	tracks:   []css.Track,
	count:    int,
	explicit: int, // of those that the sheet names
	before:   int, // tracks in front of the first of these
	gap:      f32,
	room:     f32, // or -1
	sub:      bool, // the tracks are those of the grid around it
	placed:   bool, // where they are is known
}

@(private)
Plan :: struct {
	narrow: bool, // only to find the least width
	box:    u32,
	axis:   [2]Axis, // columns and rows
	taken:  [][4]u32, // for each row, a bit for each column
	kept:   int, // of Layout.columns
	outer:  ^Plan, // Subgrid: that of the grid around it, or nil if only the widths are asked for
	last:   ^Plan, // that was open before this one
}

@(private)
GRID_COLUMNS :: 128 // our choice, as many as there are bits in a row of Plan.taken
@(private)
TRACK_WORDS :: size_of(css.Track) / size_of(f32)
#assert(size_of(css.Track) % size_of(f32) == 0)

// `inner`: only to see where the items of a subgrid are.
@(private)
plan_open :: proc "contextless" (l: ^Layout, p: ^Plan, box: u32, room, room_h: f32, inner := false) -> bool {
	s, b := style(l, box), &l.boxes[box]
	p.box, p.kept, p.last = box, l.column_count, l.plan
	p.axis[0].sub, p.axis[1].sub = sub_is(l, box, 0), sub_is(l, box, 1)
	count := 0
	for item := item_next(l, b.first); item != 0; item = item_next(l, l.boxes[item].next) {
		count += 1
	}
	rows := min(count + 64, css.TRACKS_MOST) // our choice: so many more can be named or passed over
	if p.axis[1].sub {
		rows = max(rows, int(b.rows))
	}
	words := (GRID_COLUMNS + rows) * TRACK_WORDS + rows * 4
	if l.column_count + words > len(l.columns) {
		l.cut = true
		return false
	}
	memory := l.columns[l.column_count:][:words]
	for &word in memory {
		word = 0
	}
	l.column_count += words
	tracks := ([^]css.Track)(&memory[0])[:GRID_COLUMNS + rows]
	p.axis[0].tracks, p.axis[1].tracks = tracks[:GRID_COLUMNS], tracks[GRID_COLUMNS:]
	p.taken = ([^][4]u32)(&memory[(GRID_COLUMNS + rows) * TRACK_WORDS])[:rows]
	p.axis[0].room, p.axis[1].room = room, room_h
	if (p.axis[0].sub || p.axis[1].sub) && l.plan != nil && l.plan.box == b.parent {
		p.outer = l.plan
	}
	for &a, i in p.axis {
		gap := s.length[.Column_Gap if i == 0 else .Row_Gap]
		a.gap = length(gap, max(a.room, 0))
		if a.sub {
			_, span := item_tracks(b, i)
			a.tracks = a.tracks[:min(span, len(a.tracks))] // there are no others
			if gap.kind == .Normal && p.outer != nil {
				a.gap = p.outer.axis[i].gap
			}
		}
	}
	l.plan = p
	items_place(l, p)
	if inner || !p.axis[0].sub { // for how wide the columns are
		for item := item_next(l, b.first); item != 0; item = item_next(l, l.boxes[item].next) {
			if sub_is(l, item, 0) {
				edges_make(l, item, 0)
				q: Plan
				if plan_open(l, &q, item, -1, -1, true) {
					plan_close(l, &q)
				}
			}
		}
	}
	return true
}

@(private)
plan_close :: proc "contextless" (l: ^Layout, p: ^Plan) {
	l.column_count, l.plan = p.kept, p.last
}

// -- Subgrids: https://www.w3.org/TR/css-grid-2/#subgrids --

// Whether a box has the columns or the rows of the grid that it is an item of.
@(private)
sub_is :: proc "contextless" (l: ^Layout, box: u32, which: int) -> bool {
	b := &l.boxes[box]
	if b.kind != .Grid || b.out || l.boxes[b.parent].kind != .Grid || contains(l, b) != .None {
		return false
	}
	rare := css.rare_of(l.c, style(l, box))
	return css.is_subgrid(l.c, rare.columns if which == 0 else rare.rows)
}

// Of a subgrid that is in the grid of the plan. One that does not say has that of the grid around it.
// https://www.w3.org/TR/css-grid-2/#subgrid-grid-alignment
@(private)
gap_of :: proc "contextless" (l: ^Layout, p: ^Plan, box: u32, which: int) -> f32 {
	for at := box; at != p.box && at != 0; at = l.boxes[at].parent {
		if v := style(l, at).length[.Column_Gap if which == 0 else .Row_Gap]; v.kind != .Normal {
			return length(v, 0)
		}
	}
	return p.axis[which].gap
}

// Margin, border and padding at both ends
@(private)
edges_of :: #force_inline proc "contextless" (b: ^Box, which: int) -> (before, after: f32) {
	if which == 0 {
		return b.margin[.Left] + b.pad[.Left], b.margin[.Right] + b.pad[.Right]
	}
	return b.margin[.Top] + b.pad[.Top], b.margin[.Bottom] + b.pad[.Bottom]
}

// Goes over all that has a say in how large the tracks are: the items, and what is in those that are subgrids.
@(private)
leaf_next :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, item: u32) -> u32 {
	if sub_is(l, item, which) {
		if first := item_next(l, l.boxes[item].first); first != 0 {
			return first
		}
	}
	for at := item; at != p.box && at != 0; at = l.boxes[at].parent {
		if next := item_next(l, l.boxes[at].next); next != 0 {
			return next
		}
	}
	return 0
}

// The tracks of the plan that such a one is in, and what the subgrids around it add to its margins: their edges, or a half
// of what their gap is larger. https://www.w3.org/TR/css-grid-2/#subgrid-item-contribution
@(private)
leaf_tracks :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, item: u32) -> (from, count: int, before, after: f32) {
	from, count = item_tracks(&l.boxes[item], which)
	for box := l.boxes[item].parent; box != p.box && box != 0; box = l.boxes[box].parent {
		b := &l.boxes[box]
		at, span := item_tracks(b, which)
		half := (gap_of(l, p, box, which) - gap_of(l, p, b.parent, which)) / 2
		first, last := edges_of(b, which)
		before += first if from == 0 else half
		after += last if from + count >= span else half
		from += at
	}
	from = min(from, max(p.axis[which].count - 1, 0))
	return from, min(count, p.axis[which].count - from), before, after
}

// Takes the tracks from the grid around it, from the corner of what is in the box.
@(private)
axis_take :: proc "contextless" (l: ^Layout, p: ^Plan, which: int) {
	a, o := &p.axis[which], &p.outer.axis[which]
	b := &l.boxes[p.box]
	from, _ := item_tracks(b, which)
	before, after := edges_of(b, which)
	half := (a.gap - o.gap) / 2
	corner := o.tracks[from].at + before
	for &t, i in a.tracks[:a.count] {
		is := &o.tracks[from + i]
		t.at = is.at - corner + (before if i == 0 else half)
		end := is.at + is.base - corner - (after if i == a.count - 1 else half)
		// With edges wider than the last track, what is in the box ends in front of it.
		if i > 0 && i == a.count - 1 && end < is.at - corner {
			t.at = min(t.at, end)
		}
		t.base = max(end - t.at, 0)
	}
	a.placed = true
}

// -- Which cells an item is in: https://www.w3.org/TR/css-grid-1/#placement --

// All lines with a name, from the first that the sheet names on. The sides of an area have one too, and a subgrid has the
// names of the grid around it as well. https://www.w3.org/TR/css-grid-2/#subgrid-line-name-inheritance
@(private)
lines_named :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, name: string) -> (set: css.Line_Set) {
	START, END :: "-start", "-end"
	area, is_end := "", false
	if n := len(name) - len(START); n > 0 && name[n:] == START {
		area = name[:n]
	} else if n = len(name) - len(END); n > 0 && name[n:] == END {
		area, is_end = name[:n], true
	}
	low, high := 0, p.axis[which].explicit // the lines of `p` as lines of `q`
	for q := p; q != nil; q = q.outer {
		s, a := style(l, q.box), &q.axis[which]
		rare := css.rare_of(l.c, s)
		list := rare.columns if which == 0 else rare.rows
		own: css.Line_Set
		if a.sub {
			css.subgrid_read(l.c, list, a.explicit + 1, name, &own)
		} else {
			css.tracks_read(l.c, s, list, a.room, a.gap, nil, name, &own)
		}
		for line in max(low, 0) ..= min(high, a.explicit) {
			if css.line_has(&own, line) {
				css.line_add(&set, line - low)
			}
		}
		if area != "" {
			_, _, x0, y0, x1, y1, found, _ := css.areas_read(l.c, rare.areas, area)
			from, to := x0 if which == 0 else y0, x1 if which == 0 else y1
			if found && from < high && to > low {
				css.line_add(&set, clamp(to if is_end else from, low, high) - low)
			}
		}
		if !a.sub || q.outer == nil {
			break
		}
		at, _ := item_tracks(&l.boxes[q.box], which)
		at -= q.outer.axis[which].before
		low, high = low + at, high + at
	}
	return
}

// The `count`th line of a set, up or down from another one. Behind those that the sheet names, all have the name.
// https://www.w3.org/TR/css-grid-1/#grid-placement-int
@(private)
line_count :: proc "contextless" (set: ^css.Line_Set, explicit, from, step, count: int) -> int {
	at := from
	for left := count; left > 0; {
		at += step
		if css.line_has(set, at) || (at > explicit if step > 0 else at < 0) {
			left -= 1
		}
	}
	return at
}

// The line that a sheet asks for, from the first one on that it names, or false if it does not say.
// https://www.w3.org/TR/css-grid-1/#line-placement
@(private)
line_at :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, line: css.Line, last: bool) -> (at: int, ok: bool) {
	explicit := p.axis[which].explicit
	if line.spans {
		return
	}
	if line.name.count == 0 {
		return line.number - 1 if line.number > 0 else explicit + 1 + line.number, line.number != 0
	}
	name := css.text_of(l.c, line.name)
	small: [64]u8
	end := "-end" if last else "-start"
	if line.number == 0 && len(name) + len(end) <= len(small) {
		n := copy(small[:], name)
		n += copy(small[n:], end)
		set := lines_named(l, p, which, string(small[:n]))
		for side in 0 ..= explicit {
			if css.line_has(&set, side) {
				return side, true
			}
		}
	}
	set := lines_named(l, p, which, name)
	if line.number < 0 {
		return line_count(&set, explicit, explicit + 1, -1, -line.number), true
	}
	return line_count(&set, explicit, -1, 1, max(line.number, 1)), true
}

// The other end of what spans up or down from a line
@(private)
line_across :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, line: css.Line, from, step: int) -> int {
	count := clamp(line.number, 1, GRID_COLUMNS)
	if line.name.count == 0 {
		return from + step * count
	}
	set := lines_named(l, p, which, css.text_of(l.c, line.name))
	return line_count(&set, p.axis[which].explicit, from, step, count)
}

// The first track of an item, and how many it takes. https://www.w3.org/TR/css-grid-1/#grid-placement-errors
@(private)
lines_resolve :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, which: int) -> (at, count: int, fixed: bool) {
	count = 1
	if l.boxes[item].kind == .Lines { // its style is that of the container
		return
	}
	rare := css.rare_of(l.c, style(l, item))
	first, _ := css.line_read(l.c, rare.lines[which * 2])
	last, _ := css.line_read(l.c, rare.lines[which * 2 + 1])
	if !first.spans && !last.spans && sub_is(l, item, which) { // https://www.w3.org/TR/css-grid-2/#subgrid-listing
		names, _ := css.subgrid_read(l.c, rare.columns if which == 0 else rare.rows)
		last = {spans = true, number = names - 1} if last == {} else last
		first = {spans = true, number = names - 1} if first == {} else first
	}
	from, is_from := line_at(l, p, which, first, false)
	to, is_to := line_at(l, p, which, last, true)
	fixed = is_from || is_to
	switch {
	case is_from && is_to: at, count = min(from, to), max(abs(to - from), 1)
	case is_from: at, count = from, line_across(l, p, which, last, from, 1) - from
	case is_to:
		at = line_across(l, p, which, first, to, -1)
		count = to - at
	case: // the name of a line says nothing without another one
		one := first if first.spans else last
		count = clamp(one.number, 1, GRID_COLUMNS) if one.name.count == 0 else 1
	}
	if a := &p.axis[which]; a.sub { // https://www.w3.org/TR/css-grid-2/#subgrid-listing
		low, high := clamp(at, 0, a.explicit), clamp(at + count, 0, a.explicit)
		if low == high {
			low = min(low, a.explicit - 1)
			high = low + 1
		}
		at, count = low, high - low
	}
	return
}

@(private)
cells_free :: proc "contextless" (p: ^Plan, column, row, columns, rows: int) -> bool {
	for y in row ..< min(row + rows, len(p.taken)) {
		for x in column ..< min(column + columns, GRID_COLUMNS) {
			if p.taken[y][x / 32] >> u32(x % 32) & 1 != 0 {
				return false
			}
		}
	}
	return true
}

// https://www.w3.org/TR/css-grid-1/#auto-placement-algo
@(private)
items_place :: proc "contextless" (l: ^Layout, p: ^Plan) {
	s := style(l, p.box)
	rare := css.rare_of(l.c, s)
	lists := [2]css.Span{rare.columns, rare.rows}
	area_columns, area_rows, _, _, _, _, _, _ := css.areas_read(l.c, rare.areas)
	named: [2]int
	for &a, i in p.axis {
		if a.sub {
			for &t in a.tracks { // until axis_take
				t.least.kind, t.most.kind = .Auto, .Auto
			}
			a.explicit = len(a.tracks)
			a.count = a.explicit
			continue
		}
		named[i] = css.tracks_read(l.c, s, lists[i], a.room, a.gap, a.tracks)
		a.explicit = min(max(named[i], area_columns if i == 0 else area_rows), len(a.tracks))
		a.count = a.explicit
	}
	first := l.boxes[p.box].first
	for item := item_next(l, first); item != 0; item = item_next(l, l.boxes[item].next) {
		for &a, i in p.axis {
			at, count, fixed := lines_resolve(l, p, item, i)
			if fixed && at < 0 {
				a.before = max(a.before, min(-at, 32)) // our choice
			}
			if i == 0 {
				l.boxes[item].columns = u16(min(count, len(a.tracks)))
			} else {
				l.boxes[item].rows = u16(min(count, len(a.tracks)))
			}
		}
	}
	// The tracks that the sheet does not name repeat the others. https://www.w3.org/TR/css-grid-1/#auto-tracks
	for &a, i in p.axis {
		if a.sub {
			continue
		}
		if a.before > 0 {
			for at := len(a.tracks) - 1; at >= a.before; at -= 1 {
				a.tracks[at] = a.tracks[at - a.before]
			}
		}
		more: [8]css.Track
		count := css.tracks_read(l.c, s, rare.auto_columns if i == 0 else rare.auto_rows, a.room, a.gap, more[:])
		if count == 0 {
			more[0].least.kind, more[0].most.kind = .Auto, .Auto
			count = 1
		}
		for &t, at in a.tracks {
			if at < a.before {
				t = more[(count - (a.before - at) % count) % count]
			} else if at >= a.before + named[i] {
				t = more[(at - a.before - named[i]) % count]
			}
		}
		a.count = min(a.count + a.before, len(a.tracks))
	}
	flow := s.word[.Grid_Flow]
	major := 0 if flow == .Column || flow == .Column_Dense else 1 // the direction that grows
	dense := flow == .Dense || flow == .Column_Dense
	set :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, column, row: int) {
		k := &l.boxes[item]
		x := clamp(column, 0, max(len(p.axis[0].tracks) - int(k.columns), 0))
		y := clamp(row, 0, max(len(p.axis[1].tracks) - int(k.rows), 0))
		k.column, k.row = u16(x), u16(y)
		p.axis[0].count = max(p.axis[0].count, x + int(k.columns))
		p.axis[1].count = max(p.axis[1].count, y + int(k.rows))
		for line in y ..< y + int(k.rows) {
			for at in x ..< x + int(k.columns) {
				p.taken[line][at / 32] |= 1 << u32(at % 32)
			}
		}
	}
	// First those with a cell of their own, then those with a row, then all others
	tries := 0
	for round in 0 ..< 3 {
		cursor: [2]int // of the major and the minor direction
		for item := item_next(l, first); item != 0; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			at: [2]int
			fixed: [2]bool
			for &a, i in p.axis {
				at[i], _, fixed[i] = lines_resolve(l, p, item, i)
				at[i] = max(at[i] + a.before, 0)
			}
			minor := 1 - major
			kind := 0 if fixed[0] && fixed[1] else 1 if fixed[major] else 2
			if round == 0 { // how wide the grid is has to be known for the rest
				span := int(k.columns) if minor == 0 else int(k.rows)
				p.axis[minor].count = max(p.axis[minor].count, (at[minor] if fixed[minor] else 0) + span)
			}
			if kind != round {
				continue
			}
			if kind == 0 {
				set(l, p, item, at[0], at[1])
				continue
			}
			spans := [2]int{int(k.columns), int(k.rows)}
			across_ := min(p.axis[minor].count, len(p.axis[minor].tracks))
			spot: [2]int
			if kind == 1 {
				spot[major] = at[major]
			} else {
				if dense {
					cursor = {}
				}
				spot[major], spot[minor] = cursor[0], cursor[1]
				if fixed[minor] {
					if at[minor] < cursor[1] {
						spot[major] += 1
					}
					spot[minor] = at[minor]
				}
			}
			for ; tries < 400_000; tries += 1 { // our choice
				if spot[minor] + spans[minor] > across_ && spot[minor] > 0 && !fixed[minor] {
					if kind == 1 {
						break
					}
					spot[major] += 1
					spot[minor] = 0
				}
				if spot[major] >= len(p.axis[major].tracks) || cells_free(p, spot[0], spot[1], spans[0], spans[1]) {
					break
				}
				spot[major if fixed[minor] else minor] += 1
			}
			set(l, p, item, spot[0], spot[1])
			if kind == 2 {
				cursor = {spot[major], spot[minor] + (0 if fixed[minor] else spans[minor])}
			}
		}
	}
	// Tracks of auto-fit with nothing in them go. https://www.w3.org/TR/css-grid-1/#auto-repeat
	for &a, i in p.axis {
		a.count = min(a.count, len(a.tracks))
		for &t in a.tracks[:a.count] {
			t.gone = t.fits
		}
		for item := item_next(l, first); item != 0; item = item_next(l, l.boxes[item].next) {
			from, count := item_tracks(&l.boxes[item], i)
			for &t in a.tracks[from:][:count] {
				t.gone = false
			}
		}
	}
}

@(private)
item_tracks :: #force_inline proc "contextless" (k: ^Box, which: int) -> (from, count: int) {
	return int(k.column if which == 0 else k.row), int(k.columns if which == 0 else k.rows)
}

// -- How large the tracks are: https://www.w3.org/TR/css-grid-1/#algo-track-sizing --

@(private)
gaps_of :: proc "contextless" (a: ^Axis, tracks: []css.Track) -> f32 {
	count := 0
	for t in tracks {
		count += 0 if t.gone else 1
	}
	return a.gap * f32(max(count - 1, 0))
}

@(private)
tracks_sum :: proc "contextless" (a: ^Axis, tracks: []css.Track) -> (sum: f32) {
	for t in tracks {
		sum += t.base
	}
	return sum + gaps_of(a, tracks)
}

@(private)
Needs :: struct {
	auto, least, most: f32,
	bare: f32, // if the item can be smaller than what is in it
}

// What an item wants of its tracks, with `more` around it. The heights are those that it has when its width is known.
@(private)
item_needs :: proc "contextless" (l: ^Layout, item: u32, which: int, more: f32) -> Needs {
	// What depends on the size of the tracks is as good as not given. https://www.w3.org/TR/css-grid-1/#minimum-contribution
	is_open :: proc "contextless" (v: css.Len) -> bool {
		return v.kind == .Auto || v.kind == .Length && v.part != 0
	}
	k := &l.boxes[item]
	if sub_is(l, item, which) { // as if it was empty, as what is in it speaks for itself
		before, after := edges_of(k, which)
		h := before + after + more
		return {h, h, h, h}
	}
	if which == 1 {
		h := k.h + upright(k.margin) + k.base + more
		n := Needs{h, h, h, h}
		if s := style(l, item); k.kind != .Lines && s.length[.Min_Height].kind == .Auto && is_open(s.length[.Height]) {
			n.bare = upright(k.pad) + upright(k.margin) + more
			n.auto = n.bare if scrolls(s.word[.Overflow_Y]) else h
		}
		return n
	}
	widths_find(l, item)
	extra := across(k.margin) + more
	n := Needs{k.least + extra, k.least + extra, k.most + extra, k.least + extra}
	// https://www.w3.org/TR/css-grid-1/#min-size-auto
	if s := style(l, item); k.kind != .Lines && s.length[.Min_Width].kind == .Auto && is_open(s.length[.Width]) {
		n.bare = across(k.pad) + extra
		n.auto = n.bare if scrolls(s.word[.Overflow_X]) else n.auto
	}
	return n
}

// `room` is -1 if there is as much as the tracks want. What is left goes to those that are auto if `fills`.
@(private)
axis_size :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, room: f32, fills: bool) {
	a := &p.axis[which]
	tracks := a.tracks[:a.count]
	is_fixed :: proc "contextless" (size: css.Track_Size, room: f32) -> bool {
		return size.kind == .Length && (size.len.part == 0 || room >= 0)
	}
	of := f32(-1) if p.narrow else room // with no width yet, what is a part of it is auto. https://www.w3.org/TR/css-grid-1/#track-sizing
	fit :: proc "contextless" (t: ^css.Track, needs: Needs, room, of: f32) { // https://www.w3.org/TR/css-grid-1/#algo-single-span-items
		if !is_fixed(t.least, of) {
			want := needs.least if t.least.kind == .Min_Content else needs.most if t.least.kind == .Max_Content else needs.auto
			if t.least.kind == .Auto && is_fixed(t.most, of) {
				want = max(min(want, t.limit), needs.bare)
			}
			t.base = max(t.base, want)
		}
		if t.most.kind != .Fr && !is_fixed(t.most, of) {
			want := needs.least if t.most.kind == .Min_Content else needs.most
			if t.most.kind == .Fit_Content {
				want = min(want, max(length(t.most.len, max(room, 0)), t.base))
			}
			t.limit = max(t.limit, want)
		}
	}
	any_fr := false
	for &t in tracks {
		t.base, t.limit = 0, -1 // no limit
		if t.gone {
			t.limit = 0
			continue
		}
		if is_fixed(t.least, of) {
			t.base = max(length(t.least.len, max(room, 0)), 0)
		}
		if is_fixed(t.most, of) {
			t.limit = max(length(t.most.len, max(room, 0)), t.base)
		}
		any_fr |= t.most.kind == .Fr
	}
	// From the items that span least to those that span most. https://www.w3.org/TR/css-grid-1/#algo-content
	first := item_next(l, l.boxes[p.box].first)
	for span := 1; span > 0; {
		further := 0
		for item := first; item != 0; item = leaf_next(l, p, which, item) {
			from, count, before, after := leaf_tracks(l, p, which, item)
			if count > 1 && sub_is(l, item, which) { // its edges alone: https://www.w3.org/TR/css-grid-2/#subgrid-edge-placeholders
				if span == 1 {
					first, last := edges_of(&l.boxes[item], which)
					first, last = first + before, last + after
					fit(&tracks[from], {first, first, first, first}, room, of)
					fit(&tracks[from + count - 1], {last, last, last, last}, room, of)
				}
				continue
			}
			if count > span {
				further = min(further, count) if further > 0 else count
			}
			if count != span {
				continue
			}
			needs := item_needs(l, item, which, before + after)
			mine := tracks[from:][:count]
			if count == 1 {
				fit(&mine[0], needs, room, of)
				continue
			}
			has_fr := false
			for t in mine {
				has_fr |= t.most.kind == .Fr
			}
			grows, limits := 0, 0
			weight := f32(0)
			have := tracks_sum(a, mine)
			want := needs.bare if has_fr && !p.narrow else needs.auto // https://www.w3.org/TR/css-grid-1/#min-size-auto
			for t in mine {
				if !is_fixed(t.least, of) && !t.gone && (!has_fr || t.most.kind == .Fr) {
					grows += 1
					weight += t.most.fr
					want = max(want, needs.most) if t.least.kind == .Max_Content else want
				}
				if !is_fixed(t.most, of) && t.most.kind != .Fr && !t.gone {
					limits += 1
				}
			}
			// https://www.w3.org/TR/css-grid-1/#extra-space
			if more := want - have; more > 0 && grows > 0 {
				for &t in mine {
					if !is_fixed(t.least, of) && !t.gone && (!has_fr || t.most.kind == .Fr) {
						t.base += more * (t.most.fr / weight if has_fr && weight > 0 else 1 / f32(grows))
					}
				}
			}
			have_limit := gaps_of(a, mine)
			for t in mine {
				have_limit += max(t.limit, t.base)
			}
			if more := needs.most - have_limit; more > 0 && limits > 0 && !has_fr {
				for &t in mine {
					if !is_fixed(t.most, of) && !t.gone {
						t.limit = max(t.limit, t.base) + more / f32(limits)
					}
				}
			}
		}
		span = further
	}
	for &t in tracks {
		t.limit = max(t.limit, t.base)
	}
	// https://www.w3.org/TR/css-grid-1/#algo-grow-tracks
	if room < 0 {
		for &t in tracks {
			if t.most.kind != .Fr {
				t.base = t.limit
			}
		}
	} else {
		for _ in 0 ..< 32 { // our choice: rounds
			free := room - tracks_sum(a, tracks)
			growing := 0
			for t in tracks {
				growing += 1 if t.most.kind != .Fr && t.base < t.limit else 0
			}
			if free < 0.01 || growing == 0 {
				break
			}
			for &t in tracks {
				if t.most.kind != .Fr && t.base < t.limit {
					t.base = min(t.base + free / f32(growing), t.limit)
				}
			}
		}
	}
	if any_fr {
		fr := fr_find(l, p, which, tracks, room)
		for &t in tracks {
			if t.most.kind == .Fr && !t.gone {
				t.base = max(t.base, fr * t.most.fr)
			}
		}
	}
	// https://www.w3.org/TR/css-grid-1/#algo-stretch
	if fills && room >= 0 {
		autos := 0
		for t in tracks {
			autos += 1 if t.most.kind == .Auto && !t.gone else 0
		}
		if free := room - tracks_sum(a, tracks); free > 0 && autos > 0 {
			for &t in tracks {
				t.base += free / f32(autos) if t.most.kind == .Auto && !t.gone else 0
			}
		}
	}
}

// How large 1fr is. https://www.w3.org/TR/css-grid-1/#algo-find-fr-size
@(private)
fr_find :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, tracks: []css.Track, room: f32) -> (fr: f32) {
	a := &p.axis[which]
	if room < 0 { // https://www.w3.org/TR/css-grid-1/#algo-flex-tracks
		for t in tracks {
			if t.most.kind == .Fr {
				fr = max(fr, t.base / max(t.most.fr, 1))
			}
		}
		for item := item_next(l, l.boxes[p.box].first); item != 0; item = leaf_next(l, p, which, item) {
			from, count, before, after := leaf_tracks(l, p, which, item)
			sum, others := f32(0), gaps_of(a, tracks[from:][:count])
			for t in tracks[from:][:count] {
				if t.most.kind == .Fr {
					sum += t.most.fr
				} else {
					others += t.base
				}
			}
			if sum > 0 {
				fr = max(fr, (item_needs(l, item, which, before + after).most - others) / max(sum, 1))
			}
		}
		return
	}
	for &t in tracks {
		t.done = t.most.kind != .Fr || t.gone
	}
	for _ in 0 ..= len(tracks) {
		left, sum := room - gaps_of(a, tracks), f32(0)
		for t in tracks {
			if t.done {
				left -= t.base
			} else {
				sum += t.most.fr
			}
		}
		fr = max(left, 0) / max(sum, 1)
		again := false
		for &t in tracks {
			if !t.done && t.base > fr * t.most.fr + 0.01 { // it keeps what its items need
				t.done, again = true, true
			}
		}
		if !again {
			break
		}
	}
	return
}

@(private)
grid_widths :: proc "contextless" (l: ^Layout, box: u32) -> (least, most: f32) {
	p: Plan
	if !plan_open(l, &p, box, -1, -1) {
		return
	}
	defer plan_close(l, &p)
	a := &p.axis[0]
	p.narrow = true
	axis_size(l, &p, 0, 0, false) // with no room at all, each has what it cannot do without
	p.narrow = false
	least = tracks_sum(a, a.tracks[:a.count])
	axis_size(l, &p, 0, -1, false)
	return least, max(tracks_sum(a, a.tracks[:a.count]), least)
}

// Gives each track its place. https://www.w3.org/TR/css-grid-1/#grid-align
@(private)
tracks_place :: proc "contextless" (a: ^Axis, room: f32, word: css.Word) -> (end: f32) {
	tracks := a.tracks[:a.count]
	count := 0
	for t in tracks {
		count += 0 if t.gone else 1
	}
	at, between := f32(0), f32(0)
	if room >= 0 {
		spare := room - tracks_sum(a, tracks)
		to := aligned(.End if word == .Flex_End else word, spare)
		at, between = justify(to, spare, count, false)
		at = max(at, 0) if to != .Center && to != .End && to != .Right else at
	}
	for &t in tracks {
		t.at = at
		end = at + t.base
		if !t.gone {
			at = end + a.gap + between
		}
	}
	return
}

@(private)
area_of :: proc "contextless" (a: ^Axis, k: ^Box, which: int) -> (at, size: f32) {
	from, count := item_tracks(k, which)
	last := &a.tracks[from + count - 1]
	return a.tracks[from].at, last.at + last.base - a.tracks[from].at
}

@(private)
grid_lay :: proc "contextless" (l: ^Layout, box: u32, h, height_around: f32) -> bool {
	b := &l.boxes[box]
	s := style(l, box)
	known, is_known := height_from(l, box, .Height, height_around)
	if h >= 0 {
		known, is_known = h, true
	}
	gives := false
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, b.w), true
		gives = height_gives(l, box)
	}
	room := b.w - across(b.pad)
	inside := max(known - upright(b.pad), 0) if is_known else f32(-1)
	p: Plan
	plan_open(l, &p, box, room, inside) or_return
	defer plan_close(l, &p)
	columns, rows := &p.axis[0], &p.axis[1]
	waiting := u32(l.waiting_count)
	fills :: proc "contextless" (word: css.Word) -> bool {
		return word == .Normal || word == .Stretch
	}
	if columns.sub && p.outer != nil && p.outer.axis[0].placed {
		axis_take(l, &p, 0)
	} else {
		axis_size(l, &p, 0, room, fills(s.word[.Justify_Content]))
		tracks_place(columns, room, s.word[.Justify_Content])
		columns.placed = true
	}
	first := item_next(l, b.first)
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		grid_item_lay(l, &p, item, -1)
	}
	takes := rows.sub && p.outer != nil
	if !takes { // else the grid around it has done that
		baselines_share(l, &p)
	}
	if takes && p.outer.axis[1].placed {
		axis_take(l, &p, 1)
	} else {
		axis_size(l, &p, 1, -1, false)
	}
	natural := tracks_sum(rows, rows.tracks[:rows.count])
	high := inside
	if takes {
		high = max(high, 0)
	} else if inside < 0 { // Then the parts are of what follows without them: https://www.w3.org/TR/css-grid-1/#algo-overview
		high = max(height_limit(l, box, natural + upright(b.pad), height_around) - upright(b.pad), 0)
		rows.gap = length(s.length[.Row_Gap], high)
	}
	bottom := high
	if !takes {
		axis_size(l, &p, 1, high, fills(s.word[.Align_Content]))
		bottom = tracks_place(rows, high, s.word[.Align_Content])
		bottom = max(bottom, high) if is_known else high
		rows.placed = true
	} else if !rows.placed { // only the heights of the items count, and those stay as they are
		bottom = tracks_place(rows, -1, .Start)
	}
	b.baseline, b.last_line = -1, -1
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		area_x, area_w := area_of(columns, k, 0)
		area_y, area_h := area_of(rows, k, 1)
		ks := style(l, item)
		is_box := k.kind != .Lines
		vague := is_box && k.vague
		sub_x, sub_y := sub_is(l, item, 0), sub_is(l, item, 1)
		if sub_y {
			if rows.placed && may_repeat(l) {
				grid_item_lay(l, &p, item, area_h)
			}
			k.h = max(area_h - upright(k.margin), 0) if rows.placed else k.h
		} else if rows.placed && is_box && (ks.length[.Height].part != 0 || ks.length[.Max_Height].part != 0) && may_repeat(l) {
			grid_item_lay(l, &p, item, area_h)
		}
		// https://www.w3.org/TR/css-grid-1/#alignment
		spare := area_h - k.h - upright(k.margin)
		top, down := is_box && ks.length[.Margin_Top].kind == .Auto, is_box && ks.length[.Margin_Bottom].kind == .Auto
		y := f32(0)
		stays := sub_y || !rows.placed // a subgrid fills its area: https://www.w3.org/TR/css-grid-2/#subgrid-box-alignment
		if (top || down) && !stays {
			y = max(spare, 0) / (2 if top && down else 1) if top else 0
		} else if !stays {
			align := align_of(l, box, item)
			if align == .Normal && ratio_of(l, item) > 0 { // https://www.w3.org/TR/css-grid-1/#grid-item-sizing
				align = .Start
			}
			#partial switch aligned(align, spare) {
			case .Baseline: y = k.base
			case .Center: y = spare / 2
			case .End, .Flex_End, .Self_End: y = spare
			case .Normal, .Stretch:
				if is_box && k.kind != .Picture && k.kind != .Control && ks.length[.Height].kind == .Auto && (abs(spare) > 0.01 || vague) {
					flex_stretch(l, item, area_w, height_limit(l, item, k.h + spare, area_h), vague)
				}
				if align == .Stretch && k.kind == .Picture && ks.length[.Height].kind == .Auto {
					k.h = height_limit(l, item, k.h + spare, area_h)
					if ratio := picture_ratio(l, item); ratio > 0 && ks.length[.Width].kind == .Auto && justify_of(l, box, item) != .Stretch {
						k.w = width_limit(l, item, max(k.h - upright(k.pad), 0) * ratio + across(k.pad), area_w)
					}
				}
			}
		}
		spare = area_w - k.w - across(k.margin)
		left, right := is_box && ks.length[.Margin_Left].kind == .Auto, is_box && ks.length[.Margin_Right].kind == .Auto
		x := f32(0)
		if (left || right) && !sub_x {
			x = max(spare, 0) / (2 if left && right else 1) if left else 0
		} else if !sub_x {
			#partial switch aligned(justify_of(l, box, item), spare) {
			case .Center: x = spare / 2
			case .End, .Flex_End, .Self_End, .Right: x = spare
			}
		}
		k.x = b.pad[.Left] + area_x + k.margin[.Left] + x
		k.y = b.pad[.Top] + area_y + k.margin[.Top] + y
		baseline_take(b, k)
	}
	if contains(l, b) == .Both {
		bottom, gives = 0, false
	}
	b.h = known if is_known else bottom + upright(b.pad)
	if gives {
		b.h = max(b.h, tracks_sum(rows, rows.tracks[:rows.count]) + upright(b.pad))
	}
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	l.content_h = (0 if contains(l, b) == .Both else natural) + upright(b.pad)
	baseline_own(l, b, first)
	for child := b.first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.out {
			k.x, k.y = b.pad[.Left], b.pad[.Top]
			wait(l, child)
		}
	}
	if css.moves(l.c, s) || s.word[.Position] != .Static {
		if b.frag_count == 0 { // the first time, as nothing waits twice
			b.frag_first, b.frag_count = waiting, u32(l.waiting_count) - waiting
		}
		areas_give(l, &p)
	}
	return true
}

// Tells the positioned boxes that have this grid as their holder what area of it is theirs.
// https://www.w3.org/TR/css-grid-1/#abspos-items
@(private)
areas_give :: proc "contextless" (l: ^Layout, p: ^Plan) {
	b, s := &l.boxes[p.box], style(l, p.box)
	for box in l.waiting[b.frag_first:][:b.frag_count] {
		if css.rare_of(l.c, style(l, box)).lines == {} {
			continue
		}
		if holder, item := holder_of(l, box); holder != p.box || item != 0 {
			continue
		}
		k := &l.boxes[box]
		x0, x1 := area_named(l, p, box, 0, b.pad[.Left], s.length[.Border_Left_Width].px, b.w - s.length[.Border_Right_Width].px)
		y0, y1 := area_named(l, p, box, 1, b.pad[.Top], s.length[.Border_Top_Width].px, b.h - s.length[.Border_Bottom_Width].px)
		// From the corner of the padding box, as Rect in waiting_lay
		k.flexed, k.base = x0 - s.length[.Border_Left_Width].px, y0 - s.length[.Border_Top_Width].px
		k.w, k.h, k.fixed = max(x1 - x0, 0), max(y1 - y0, 0), true
	}
}

// From one line to another, where a line that is not there is the edge of the padding.
@(private)
area_named :: proc "contextless" (l: ^Layout, p: ^Plan, box: u32, which: int, start, low, high: f32) -> (from, to: f32) {
	a := &p.axis[which]
	rare := css.rare_of(l.c, style(l, box))
	lines: [2]css.Line
	at: [2]int
	for &line, i in lines {
		line, _ = css.line_read(l.c, rare.lines[which * 2 + i])
		number, ok := line_at(l, p, which, line, i == 1)
		at[i] = a.before + number if ok else -1
	}
	if at[0] >= 0 && lines[1].spans {
		at[1] = a.before + line_across(l, p, which, lines[1], at[0] - a.before, 1)
	} else if at[1] >= 0 && lines[0].spans {
		at[0] = a.before + line_across(l, p, which, lines[0], at[1] - a.before, -1)
	} else if at[0] >= 0 && at[0] == at[1] {
		at[1] = -1
	} else if at[0] >= 0 && at[1] >= 0 && at[0] > at[1] {
		at[0], at[1] = at[1], at[0]
	}
	from, to = low, high
	if at[0] >= 0 && at[0] <= a.count {
		from = start + (a.tracks[at[0]].at if at[0] < a.count else a.tracks[at[0] - 1].at + a.tracks[at[0] - 1].base if at[0] > 0 else 0)
	}
	if at[1] >= 0 && at[1] <= a.count {
		to = start + (a.tracks[at[1] - 1].at + a.tracks[at[1] - 1].base if at[1] > 0 else a.tracks[0].at)
	}
	return
}

// Without text in it, a container stands on the bottom of its first item. https://www.w3.org/TR/css-grid-1/#grid-baselines
// https://www.w3.org/TR/css-flexbox-1/#flex-baselines
@(private)
baseline_own :: proc "contextless" (l: ^Layout, b: ^Box, first: u32) {
	if b.baseline < 0 && first != 0 {
		b.baseline = l.boxes[first].y + l.boxes[first].h
		b.last_line = b.baseline
	}
}

@(private)
justify_of :: proc "contextless" (l: ^Layout, box, item: u32) -> css.Word {
	k := &l.boxes[item]
	if k.kind != .Lines {
		if own := l.c.styles[k.style].word[.Justify_Self]; own != .Auto {
			return own
		}
	}
	return style(l, box).word[.Justify_Items]
}

// How far down the items of a row go, so that their first lines stand on one: Box.base.
// https://www.w3.org/TR/css-grid-1/#algo-baseline-shims
@(private)
baselines_share :: proc "contextless" (l: ^Layout, p: ^Plan) {
	rows := p.axis[1].tracks[:p.axis[1].count]
	for &t in rows {
		t.base = 0 // the lowest one, until axis_size begins
	}
	for placing in 0 ..< 2 {
		for item := item_next(l, l.boxes[p.box].first); item != 0; item = leaf_next(l, p, 1, item) {
			k := &l.boxes[item]
			k.base = 0
			if align_of(l, k.parent, item) != .Baseline || sub_is(l, item, 1) || k.kind != .Lines && style(l, item).length[.Height].part != 0 {
				continue // the height of the row would depend on itself: https://www.w3.org/TR/css-align-3/#baseline-align-self
			}
			row, _, before, _ := leaf_tracks(l, p, 1, item)
			line := before + k.margin[.Top] + (k.baseline if k.baseline >= 0 else k.h)
			if placing == 0 {
				rows[row].base = max(rows[row].base, line)
			} else {
				k.base = rows[row].base - line
			}
		}
	}
}

// https://www.w3.org/TR/css-grid-1/#grid-item-sizing
@(private)
grid_item_lay :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, high: f32) {
	k := &l.boxes[item]
	_, room := area_of(&p.axis[0], k, 0)
	if k.kind == .Lines {
		word := justify_of(l, p.box, item)
		w := room
		if word != .Normal && word != .Stretch {
			w = shrink(l, item, room)
		}
		flex_text(l, item, w)
		return
	}
	edges_make(l, item, room)
	w, h := f32(-1), f32(-1)
	if high >= 0 && sub_is(l, item, 1) {
		h = max(high - upright(k.margin), 0)
	}
	if sub_is(l, item, 0) { // whatever width it asks for
		w = max(room - across(k.margin), 0)
	} else if k.kind != .Picture && k.kind != .Control {
		ks := style(l, item)
		ok: bool
		w, ok = width_from(l, item, .Width, room)
		if !ok {
			w, ok = width_ratio(l, item, -1, high, room)
		}
		if !ok {
			word := justify_of(l, p.box, item)
			if (word == .Normal || word == .Stretch) && ks.length[.Margin_Left].kind != .Auto && ks.length[.Margin_Right].kind != .Auto {
				w = room - across(k.margin)
			} else {
				w = shrink(l, item, room - across(k.margin))
				edges_make(l, item, room)
			}
		}
		w = width_limit(l, item, w, room)
		edges_make(l, item, room)
	} else if ks := style(l, item); k.kind == .Picture && justify_of(l, p.box, item) == .Stretch && ks.length[.Width].kind == .Auto &&
	   ks.length[.Margin_Left].kind != .Auto && ks.length[.Margin_Right].kind != .Auto {
		w = width_limit(l, item, room - across(k.margin), room)
		lay_alone(l, item, room, w, height_around = high)
		k.w = w
		if ratio := picture_ratio(l, item); ratio > 0 && ks.length[.Height].kind == .Auto {
			k.h = height_limit(l, item, max(w - across(k.pad), 0) / ratio + upright(k.pad), high)
		}
		return
	}
	vague := l.vague
	lay_alone(l, item, room, w, h, height_around = high)
	k.vague = l.vague != vague
}
