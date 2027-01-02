package layout

import "lib:math"
import "lib:web/css"

/*
Grid containers. https://www.w3.org/TR/css-grid-1/#layout-algorithm
Tracks take what their items need, then grow to their limits, and those in fr share what is left. An item that spans
several gives each of those that can grow the same part.

A subgrid has the tracks of the grid around it, in one direction or in both: https://www.w3.org/TR/css-grid-2/#subgrids
That one is still being laid out, so its Plan is there to take them from. What is in the subgrid has a say in how large
they are, as if it was right in the outer grid, with the edges of the subgrid as further margins: see leaf_tracks. The
rows are only known once all of that has its height, so the subgrid is laid out twice: first for the heights alone. Then
its width is found again too, as what is in it can be as wide as its rows are high: see item_widths.

All of this counts from where the lines begin. With columns from right to left, the items are turned over at the very end,
and a subgrid that goes the other way than the grid around it has its tracks the other way round: see columns_back.

Grid lanes have tracks in one direction only, and put each item into those that end first in the other one.
https://drafts.csswg.org/css-grid-3/#grid-lanes-layout-algorithm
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
	times:    int, // see lanes_repeat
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
	lanes:  bool, // see lane_choose
	lane:   int, // the axis with the tracks
	back:   [2]bool, // see lanes_back
	cursor, cursor_before: int, // tracks up to the end of the last item, and of the one before it
	slack:  f32, // two lanes that end this close to each other are as good
	holes:  []Hole, // what items have passed over in the lanes, if later ones can go there
	hole_count: int,
}

// A part of a lane that nothing is in, with the gap behind it
@(private)
Hole :: struct {
	from, to: f32,
	lane:     u32,
}

@(private)
HOLES_MOST :: 128 // our choice: of one grid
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
	p.lanes, p.lane = lanes_is(l, box)
	p.back = lanes_back(l, box)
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
		gap := axis_gap(l, box, i)
		a.gap = length(gap, max(a.room, 0))
		if a.sub {
			_, span := item_tracks(b, i)
			a.tracks = a.tracks[:min(span, len(a.tracks))] // there are no others
			if gap.kind == .Normal && p.outer != nil {
				a.gap = p.outer.axis[i].gap
			}
		}
	}
	if v := s.length[.Fit_Tolerance]; p.lanes { // https://drafts.csswg.org/css-grid-3/#fit-tolerance
		p.slack = s.size if v.kind == .Normal else 1e9 if v.kind == .None else length(v, max(p.axis[1 - p.lane].room, 0))
	}
	if p.lanes && s.word[.Lanes_Pack] == .Dense {
		#assert(size_of(Hole) % size_of(f32) == 0)
		words = HOLES_MOST * size_of(Hole) / size_of(f32)
		if l.column_count + words > len(l.columns) {
			l.cut = true
			l.column_count = p.kept
			return false
		}
		p.holes = ([^]Hole)(raw_data(l.columns[l.column_count:]))[:HOLES_MOST]
		l.column_count += words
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

// Whether the columns of a subgrid are the rows of the grid around it, as one of them has vertical writing. That is all
// that counts of it: a grid that is vertical as a whole is laid out like any other, as its text is, but for those of is_aside_grid.
// https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
@(private)
is_turned :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind != .Grid || l.boxes[b.parent].kind != .Grid {
		return (b.kind == .Grid || b.kind == .Flex) && b.turned
	}
	s := style(l, box)
	rare := css.rare_of(l.c, s)
	if !css.is_subgrid(l.c, rare.columns) && !css.is_subgrid(l.c, rare.rows) {
		return false
	}
	crosses := (s.word[.Writing_Mode] == .Horizontal_Tb) != (style(l, b.parent).word[.Writing_Mode] == .Horizontal_Tb)
	return crosses != is_turned(l, b.parent)
}

// Whether the columns of a vertical grid are its rows here. Our choice, as is_aside for blocks: only if the grid and all in it have a
// size of their own. It is asked once, for Box.turned.
@(private = "file")
is_aside_grid :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b, s := &l.boxes[box], style(l, box)
	if !is_upright(s) || !is_sized(l, box) || l.boxes[b.parent].kind == .Grid || is_upright(style(l, b.parent)) || contains(l, b) != .None {
		return false
	}
	if lanes, _ := lanes_is(l, box); lanes || b.first == 0 {
		return false
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.kind == .Lines && !k.solid {
			continue
		}
		if k.out || k.kind == .Lines || !is_sized(l, child) {
			return false
		}
		if rare := css.rare_of(l.c, style(l, child)); k.kind == .Grid && (css.is_subgrid(l.c, rare.columns) || css.is_subgrid(l.c, rare.rows)) {
			return false
		}
	}
	return true
}

// Which of the properties are for an axis: those of the columns (0) or of the rows (1)
@(private)
axis_name :: proc "contextless" (l: ^Layout, box: u32, which: int) -> int {
	return 1 - which if is_turned(l, box) else which
}

// The list of tracks for an axis
@(private)
axis_list :: proc "contextless" (l: ^Layout, box: u32, which: int) -> css.Span {
	rare := css.rare_of(l.c, style(l, box))
	return rare.columns if axis_name(l, box, which) == 0 else rare.rows
}

@(private)
axis_gap :: proc "contextless" (l: ^Layout, box: u32, which: int) -> css.Len {
	return style(l, box).length[.Column_Gap if axis_name(l, box, which) == 0 else .Row_Gap]
}

// -- Subgrids: https://www.w3.org/TR/css-grid-2/#subgrids --

// Whether a box has the columns or the rows of the grid that it is an item of.
@(private)
sub_is :: proc "contextless" (l: ^Layout, box: u32, which: int) -> bool {
	b := &l.boxes[box]
	if b.kind != .Grid || b.out || l.boxes[b.parent].kind != .Grid || contains(l, b) != .None {
		return false
	}
	for at in ([2]u32{box, b.parent}) {
		if lanes, lane := lanes_is(l, at); lanes && lane != which { // there are no tracks to share
			return false
		}
	}
	return css.is_subgrid(l.c, axis_list(l, box, which))
}

// Of a subgrid that is in the grid of the plan. One that does not say has that of the grid around it.
// https://www.w3.org/TR/css-grid-2/#subgrid-grid-alignment
@(private)
gap_of :: proc "contextless" (l: ^Layout, p: ^Plan, box: u32, which: int) -> f32 {
	for at := box; at != p.box && at != 0; at = l.boxes[at].parent {
		if v := axis_gap(l, at, which); v.kind != .Normal {
			return length(v, 0)
		}
	}
	return p.axis[which].gap
}

// Whether the first column of a grid is at its right. https://www.w3.org/TR/css-grid-1/#grid-concepts
@(private)
columns_back :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	if l.boxes[box].kind == .Grid && l.boxes[box].turned {
		return begins_behind(style(l, box), true)
	}
	return from_right(style(l, box)) && !is_turned(l, box)
}

// Whether the first row is at its bottom, as columns are where text runs up. See is_aside_grid.
@(private)
rows_back :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	return l.boxes[box].turned && begins_behind(style(l, box), false)
}

// Whether a subgrid counts its tracks the other way than the grid around it.
@(private)
sub_back :: proc "contextless" (l: ^Layout, box: u32, which: int) -> bool {
	return which == 0 && columns_back(l, box) != columns_back(l, l.boxes[box].parent)
}

// Margin, border and padding at both ends, `back` if the first one is at the right
@(private)
edges_of :: #force_inline proc "contextless" (b: ^Box, which: int, back: bool) -> (before, after: f32) {
	if which == 0 {
		if back {
			return b.margin[.Right] + b.pad[.Right], b.margin[.Left] + b.pad[.Left]
		}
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
// of what their gap is larger. https://www.w3.org/TR/css-grid-2/#subgrid-item-contribution With lanes, its place or that of a
// subgrid around it is only known once the tracks have their size: then it has a say in all where it could be, `shift` tracks
// from the first one, and as if it was at both ends. https://drafts.csswg.org/css-grid-3/#track-sizing
@(private)
leaf_tracks :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, item: u32, shift := 0) -> (from, count: int, before, after: f32) {
	k := &l.boxes[item]
	from, count = item_tracks(k, which)
	all := tracks_around(l, p, which, item)
	begins, ends, loose := k.loose || from == 0, k.loose || from + count >= all, k.loose
	from = 0 if loose else from
	for box := k.parent; box != p.box && box != 0; box = l.boxes[box].parent {
		b := &l.boxes[box]
		if sub_back(l, box, which) {
			from = max(all - from - count, 0) if !loose else from
			begins, ends, before, after = ends, begins, after, before
		}
		at, span := item_tracks(b, which)
		half := (gap_of(l, p, box, which) - gap_of(l, p, b.parent, which)) / 2
		first, last := edges_of(b, which, columns_back(l, b.parent))
		before += half if !begins else max(first, half) if loose else first
		after += half if !ends else max(last, half) if loose else last
		all = tracks_around(l, p, which, box)
		if b.loose {
			from, loose = 0, true
		} else {
			from += at
			begins &&= at == 0
			ends &&= at + span >= all
		}
	}
	from = min(from + shift, max(p.axis[which].count - 1, 0))
	return from, min(count, p.axis[which].count - from), before, after
}

// How many tracks the grid has that an item is right in.
@(private)
tracks_around :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, item: u32) -> int {
	if parent := l.boxes[item].parent; parent != p.box {
		_, count := item_tracks(&l.boxes[parent], which)
		return count
	}
	return p.axis[which].count
}

// How many places there are for such a one: more than one with lanes.
@(private)
leaf_places :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, item: u32) -> int {
	ways := 1
	_, count := item_tracks(&l.boxes[item], which)
	for box := item; box != p.box && box != 0; box = l.boxes[box].parent {
		if l.boxes[box].loose {
			ways = max(tracks_around(l, p, which, box) - count + 1, 1)
		}
	}
	return ways
}
// Takes the tracks from the grid around it, from the corner of what is in the box.
@(private)
axis_take :: proc "contextless" (l: ^Layout, p: ^Plan, which: int) {
	a, o := &p.axis[which], &p.outer.axis[which]
	b := &l.boxes[p.box]
	from, _ := item_tracks(b, which)
	before, after := edges_of(b, which, columns_back(l, b.parent))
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
	if tracks := a.tracks[:a.count]; a.count > 0 && sub_back(l, p.box, which) {
		end := tracks[a.count - 1].at + tracks[a.count - 1].base
		for i, j := 0, a.count - 1; i < j; i, j = i + 1, j - 1 {
			tracks[i].at, tracks[j].at = tracks[j].at, tracks[i].at
			tracks[i].base, tracks[j].base = tracks[j].base, tracks[i].base
		}
		for &t in tracks {
			t.at = end - t.at - t.base
		}
	}
	a.placed = true
}

// -- Lanes: https://drafts.csswg.org/css-grid-3/#grid-lanes-layout-algorithm --

// Whether a box has lanes, and in which direction its tracks are beside each other: if the sheet does not say, rows only if
// no columns are asked for. https://drafts.csswg.org/css-grid-3/#grid-lanes-direction
@(private)
lanes_is :: proc "contextless" (l: ^Layout, box: u32) -> (lanes: bool, lane: int) {
	s := style(l, box)
	if l.boxes[box].kind != .Grid || s.word[.Display] != .Grid_Lanes && s.word[.Display] != .Inline_Grid_Lanes {
		return
	}
	#partial switch s.word[.Lanes_Direction] {
	case .Normal:
		rare := css.rare_of(l.c, s)
		lane = 1 if rare.columns.count == 0 && rare.rows.count > 0 else 0
	case .Row, .Row_Fill_Reverse, .Row_Both_Reverse, .Row_Track_Reverse: lane = 1
	}
	return true, axis_name(l, box, lane)
}

// The axes of a container that are backwards: with track-reverse, the last lanes are taken first, and with fill-reverse
// they begin at the bottom or at the right. https://drafts.csswg.org/css-grid-3/#grid-lanes-direction
@(private)
lanes_back :: proc "contextless" (l: ^Layout, box: u32) -> (back: [2]bool) {
	if lanes, lane := lanes_is(l, box); lanes {
		#partial switch style(l, box).word[.Lanes_Direction] {
		case .Row_Fill_Reverse, .Column_Fill_Reverse:   back[1 - lane] = true
		case .Row_Track_Reverse, .Column_Track_Reverse: back[lane] = true
		case .Row_Both_Reverse, .Column_Both_Reverse:   back = true
		}
	}
	return
}

// Where an item goes in its slot, in lanes that can be backwards: from where they begin. `by` is the same from the left or the top.
@(private)
slot_place :: #force_inline proc "contextless" (by, spare: f32, back: bool) -> f32 {
	return spare - by if back else by
}

// flow-start is where the first item goes: https://drafts.csswg.org/css-grid-3/#alignment. In a flex container that is flex-start.
@(private)
flow_word :: proc "contextless" (l: ^Layout, box: u32, which: int, word: css.Word) -> css.Word {
	if word != .Flow_Start && word != .Flow_End {
		return word
	}
	if l.boxes[box].kind == .Flex {
		return .Flex_Start if word == .Flow_Start else .Flex_End
	}
	return .End if (word == .Flow_End) != lanes_back(l, box)[which] else .Start
}

// Works out how often repeat(auto-fill) is repeated if its tracks are as large as what is in them: as if each item was in
// all of the places that it can have in the repeated ones. https://drafts.csswg.org/css-grid-3/#repeat-auto-fit
@(private)
lanes_repeat :: proc "contextless" (l: ^Layout, p: ^Plan, list: css.Span) {
	a := &p.axis[p.lane]
	a.explicit = min(css.tracks_read(l.c, style(l, p.box), list, a.room, a.gap, a.tracks, times = 1), len(a.tracks)) // what follows writes over these
	is_open :: proc "contextless" (t: ^css.Track) -> bool {
		return t.least.kind != .Length && t.most.kind != .Length
	}
	first, n, open := 0, 0, 0
	used := f32(0) // by the others
	for &t, i in a.tracks[:a.explicit] {
		size := t.most if t.most.kind == .Length else t.least
		t.base = max(length(size.len, a.room), 0) if size.kind == .Length else 0
		if t.fills {
			first = i if n == 0 else first
			n += 1
			open += 1 if is_open(&t) else 0
		} else {
			used += t.base
		}
	}
	if open == 0 {
		return
	}
	again := a.tracks[first:][:n]
	for span := 1; span > 0; { // from the items that span least to those that span most
		further := 0
		for item := item_next(l, l.boxes[p.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
			_, count, _ := lines_resolve(l, p, item, p.lane)
			if count > span {
				further = min(further, count) if further > 0 else count
			}
			if count != span {
				continue
			}
			least, most := lane_needs(l, p, item)
			for from in 0 ..< n {
				have, grows := a.gap * f32(count - 1), 0
				small := true
				for i in 0 ..< count {
					t := &again[(from + i) % n]
					have += t.base
					grows += 1 if is_open(t) else 0
					small &&= !is_open(t) || t.most.kind == .Min_Content
				}
				more := (least if small else most) - have
				if more <= 0 || grows == 0 {
					continue
				}
				for i in 0 ..< min(count, n) {
					if t := &again[(from + i) % n]; is_open(t) {
						t.base += more / f32(grows)
						t.base = min(t.base, max(length(t.most.len, a.room), 0)) if t.most.kind == .Fit_Content else t.base
					}
				}
			}
		}
		span = further
	}
	each := a.gap * f32(n)
	for t in again {
		each += t.base
	}
	left := a.room - used - a.gap * f32(a.explicit - n - 1)
	a.times = clamp(int(left / max(each, 1) + 0.001), 1, css.TRACKS_MOST)
}

// How large an item wants its tracks to be, before anything is laid out
@(private)
lane_needs :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32) -> (least, most: f32) {
	k := &l.boxes[item]
	if p.lane == 0 {
		least, most, _ = item_widths(l, item)
		return least + across(k.margin), most + across(k.margin)
	}
	room := max(p.axis[0].room, 0)
	edges_make(l, item, room)
	if k.kind == .Lines {
		if may_repeat(l) {
			flex_text(l, item, shrink(l, item, room))
			l.laid += 1
		}
	} else if h, ok := height_from(l, item, .Height, -1); ok {
		return h + upright(k.margin), h + upright(k.margin)
	} else if may_repeat(l) {
		w, sized := width_from(l, item, .Width, room)
		lay_alone(l, item, room, width_limit(l, item, w if sized else shrink(l, item, room - across(k.margin)), room))
	}
	return k.h + upright(k.margin), k.h + upright(k.margin)
}

// How many tracks there are, and which items have a place.
@(private)
lanes_place :: proc "contextless" (l: ^Layout, p: ^Plan) {
	a, other := &p.axis[p.lane], &p.axis[1 - p.lane]
	other.tracks = other.tracks[:1]
	other.tracks[0] = {}
	other.count, other.explicit, other.before = 1, 0, 0
	for &t in a.tracks {
		t.gone = t.fits
	}
	first := item_next(l, l.boxes[p.box].first)
	wanted := 0 // tracks, by those without a place: as if these stood one behind the other
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		at, _, fixed := lines_resolve(l, p, item, p.lane)
		_, count := item_tracks(k, p.lane)
		at = clamp(at + a.before, 0, len(a.tracks) - count) if fixed else 0
		k.loose = !fixed
		if p.lane == 0 {
			k.column, k.row, k.rows = u16(at), 0, 1
		} else {
			k.row, k.column, k.columns = u16(at), 0, 1
		}
		a.count = max(a.count, at + count)
		if fixed {
			for &t in a.tracks[at:][:count] {
				t.gone = false
			}
		} else {
			wanted += count
		}
	}
	for i in 0 ..< a.count {
		if t := &a.tracks[a.count - 1 - i if p.back[p.lane] else i]; i < wanted {
			t.gone = false
		}
	}
}

// Track.limit is from here on where a lane ends, with the gap behind it.
@(private)
lanes_begin :: proc "contextless" (p: ^Plan) {
	p.cursor, p.hole_count = 0, 0
	for &t in p.axis[p.lane].tracks {
		t.limit = 0
	}
}

// Finds the lanes for an item: from the last one on, the first of those that end nearly as early as any. Returns where
// it begins in them. https://drafts.csswg.org/css-grid-3/#grid-lanes-layout-algorithm
@(private)
lane_choose :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32) -> f32 {
	k := &l.boxes[item]
	a := &p.axis[p.lane]
	from, count := item_tracks(k, p.lane)
	end_of :: proc "contextless" (tracks: []css.Track) -> (end: f32) {
		for t in tracks {
			end = max(end, 1e9 if t.gone else t.limit)
		}
		return
	}
	if k.loose {
		best := f32(1e9)
		for at in 0 ..= a.count - count {
			best = min(best, end_of(a.tracks[at:][:count]))
		}
		from = -1
		for i in 0 ..= a.count - count { // tracks to pass over
			at := a.count - count - i if p.back[p.lane] else i
			if end_of(a.tracks[at:][:count]) <= best + p.slack && (from < 0 || i >= p.cursor) {
				from = at
				if i >= p.cursor {
					break
				}
			}
		}
		from = max(from, 0)
		if p.lane == 0 {
			k.column = u16(from)
		} else {
			k.row = u16(from)
		}
	}
	p.cursor_before = p.cursor
	if k.loose {
		p.cursor = a.count - from if p.back[p.lane] else from + count
	}
	return end_of(a.tracks[from:][:count])
}

// Puts an item that is `size` long with its margins into its lanes, from `start` on, or further up if there is a hole for it
// between others and the sheet asks for that. Returns where it begins.
@(private)
lane_fill :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, start, size: f32) -> f32 {
	needs := max(size + p.axis[1 - p.lane].gap, 0) // a lane never gets shorter
	if at, ok := hole_take(l, p, item, start, needs); ok {
		return at
	}
	from, count := item_tracks(&l.boxes[item], p.lane)
	for &t, i in p.axis[p.lane].tracks[from:][:count] {
		hole_add(p, u32(from + i), t.limit, start)
		t.limit = start + needs
	}
	return start
}

@(private)
hole_add :: proc "contextless" (p: ^Plan, lane: u32, from, to: f32) {
	if to > from + NEAR && p.hole_count < len(p.holes) {
		p.holes[p.hole_count] = {from, to, lane}
		p.hole_count += 1
	}
}

// Finds the highest place with holes in it, in lanes that are as large together as those that the item is in, and puts it there.
// It can be behind the last item of some of them. Where the next one goes has nothing to do with that.
// https://drafts.csswg.org/css-grid-3/#dense-placement
@(private)
hole_take :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, start, needs: f32) -> (at: f32, ok: bool) {
	if p.hole_count == 0 {
		return
	}
	k := &l.boxes[item]
	a := &p.axis[p.lane]
	now, count := item_tracks(k, p.lane)
	have := tracks_sum(a, a.tracks[now:][:count])
	first, last := now, now // where it can go
	if k.loose {
		first, last = 0, a.count - count
	}
	best_of := -1
	best := start
	highest :: proc "contextless" (p: ^Plan, tracks: []css.Track, lane: int, needs: f32) -> (at: f32, ok: bool) {
		at = 1e9
		try :: proc "contextless" (p: ^Plan, tracks: []css.Track, lane: int, needs, start: f32) -> bool {
			in_hole := false
			for t, i in tracks {
				if t.limit <= start + NEAR {
					continue
				}
				found := false
				for h in p.holes[:p.hole_count] {
					found ||= int(h.lane) == lane + i && h.from <= start + NEAR && h.to >= start + needs - NEAR
				}
				if !found {
					return false
				}
				in_hole = true
			}
			return in_hole
		}
		for h in p.holes[:p.hole_count] { // a place begins where one of them does, or behind the last item of a lane
			if int(h.lane) >= lane && int(h.lane) < lane + len(tracks) && h.from < at && try(p, tracks, lane, needs, h.from) {
				at, ok = h.from, true
			}
		}
		for t in tracks {
			if t.limit < at && try(p, tracks, lane, needs, t.limit) {
				at, ok = t.limit, true
			}
		}
		return
	}
	for i in 0 ..= last - first {
		lane := last - i if p.back[p.lane] else first + i
		if abs(tracks_sum(a, a.tracks[lane:][:count]) - have) > NEAR {
			continue
		}
		ahead := lane > now if p.back[p.lane] else lane < now // then one as high as where it is now is taken as well
		reach := best - p.slack if best_of >= 0 else best + (NEAR if ahead else -NEAR)
		if place, fits := highest(p, a.tracks[lane:][:count], lane, needs); fits && place < reach {
			best, best_of = place, lane
		}
	}
	if best_of < 0 {
		return
	}
	for i := 0; i < p.hole_count && needs > NEAR; i += 1 { // else nothing of them is taken
		h := &p.holes[i]
		if int(h.lane) < best_of || int(h.lane) >= best_of + count || h.from > best + NEAR || h.to < best + needs - NEAR {
			continue
		}
		hole_add(p, h.lane, best + needs, h.to)
		h.to = best
		if h.to <= h.from + NEAR {
			p.hole_count -= 1
			h^ = p.holes[p.hole_count]
			i -= 1
		}
	}
	for &t, i in a.tracks[best_of:][:count] {
		if t.limit <= best + NEAR {
			hole_add(p, u32(best_of + i), t.limit, best)
			t.limit = best + needs
		}
	}
	if p.lane == 0 {
		k.column = u16(best_of)
	} else {
		k.row = u16(best_of)
	}
	p.cursor = p.cursor_before
	return best, true
}

// Where all of the lanes begin if there is more room than they are long. https://www.w3.org/TR/css-align-3/#distribution-block
@(private)
lanes_start :: proc "contextless" (word: css.Word, spare: f32, back: bool) -> f32 {
	word := word
	#partial switch word {
	case .Flex_End: word = .End
	case .Normal, .Stretch, .Space_Between: word = .End if back else .Start
	}
	at, _ := justify(word, spare, 1, false)
	return at
}

// How long the longest one is
@(private)
lanes_end :: proc "contextless" (p: ^Plan) -> (end: f32) {
	for t in p.axis[p.lane].tracks[:p.axis[p.lane].count] {
		end = max(end, t.limit - p.axis[1 - p.lane].gap)
	}
	return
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
	low, high := 0, p.axis[which].explicit // the lines of `p` as lines of `q`, `back` if the last one is the first there
	back := false
	for q := p; q != nil; q = q.outer {
		s, a := style(l, q.box), &q.axis[which]
		rare := css.rare_of(l.c, s)
		list, name_of := axis_list(l, q.box, which), axis_name(l, q.box, which)
		own: css.Line_Set
		if a.sub {
			css.subgrid_read(l.c, list, a.explicit + 1, name, &own)
		} else {
			css.tracks_read(l.c, s, list, a.room, a.gap, nil, name, &own, a.times)
		}
		for line in max(low, 0) ..= min(high, a.explicit) {
			if css.line_has(&own, line) {
				css.line_add(&set, high - line if back else line - low)
			}
		}
		if area != "" {
			_, _, x0, y0, x1, y1, found, _ := css.areas_read(l.c, rare.areas, area)
			from, to := x0 if name_of == 0 else y0, x1 if name_of == 0 else y1
			if found && from < high && to > low {
				line := clamp(to if is_end else from, low, high)
				css.line_add(&set, high - line if back else line - low)
			}
		}
		if !a.sub || q.outer == nil {
			break
		}
		at, _ := item_tracks(&l.boxes[q.box], which)
		at -= q.outer.axis[which].before
		if sub_back(l, q.box, which) {
			low, high, back = at + a.explicit - high, at + a.explicit - low, !back
		} else {
			low, high = low + at, high + at
		}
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
	lines := axis_name(l, p.box, which) * 2 // those of the grid that the item is in
	first, _ := css.line_read(l.c, rare.lines[lines])
	last, _ := css.line_read(l.c, rare.lines[lines + 1])
	if !first.spans && !last.spans && sub_is(l, item, which) { // https://www.w3.org/TR/css-grid-2/#subgrid-listing
		names, _ := css.subgrid_read(l.c, axis_list(l, item, which))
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
	lists := [2]css.Span{axis_list(l, p.box, 0), axis_list(l, p.box, 1)}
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
		if p.lanes && p.lane == i && a.room >= 0 {
			lanes_repeat(l, p, lists[i])
		}
		named[i] = css.tracks_read(l.c, s, lists[i], a.room, a.gap, a.tracks, times = a.times)
		a.explicit = min(max(named[i], area_columns if axis_name(l, p.box, i) == 0 else area_rows), len(a.tracks))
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
		count := css.tracks_read(l.c, s, rare.auto_columns if axis_name(l, p.box, i) == 0 else rare.auto_rows, a.room, a.gap, more[:])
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
	if p.lanes {
		lanes_place(l, p)
		return
	}
	flow := s.word[.Grid_Flow]
	major := axis_name(l, p.box, 0 if flow == .Column || flow == .Column_Dense else 1) // the direction that grows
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

// Whether none of the rows that an item is in gets higher for what is in it. `is_known`: the height of the grid is.
@(private)
rows_held :: proc "contextless" (rows: ^Axis, k: ^Box, is_known: bool) -> bool {
	from, count := item_tracks(k, 1)
	for &t in rows.tracks[min(from, rows.count):min(from + count, rows.count)] {
		if t.least.kind != .Length || t.least.len.kind != .Length || !is_known && t.most.kind != .Length {
			return false
		}
	}
	return true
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

// How high the rows of an item are, if they are known and those of the grid around it, or -1.
@(private)
rows_high :: proc "contextless" (l: ^Layout, item: u32) -> f32 {
	k, p := &l.boxes[item], l.plan
	if p == nil || p.box != k.parent || !p.axis[1].placed || !p.axis[1].sub && !sub_is(l, item, 1) {
		return -1
	}
	_, high := area_of(&p.axis[1], k, 1)
	return high
}

// Finds how wide an item wants to be: again if it has rows of this grid, and those are known by now. What is in it can be
// as wide as they are high. https://drafts.csswg.org/css-grid-3/#subgrids
@(private)
item_widths :: proc "contextless" (l: ^Layout, item: u32) -> (least, most: f32, by_height: bool) {
	k := &l.boxes[item]
	high := rows_high(l, item)
	if sub_is(l, item, 1) {
		if k.sized && abs(k.within - high) > 0.01 && may_repeat(l) {
			k.sized = false
			l.laid += 1
		}
		k.within = high if !k.sized else k.within
	}
	if !k.sized {
		edges_make(l, item, 0)
	}
	widths_find(l, item)
	ratio := ratio_of(l, item)
	if s := style(l, item); high >= 0 && ratio > 0 && s.length[.Width].kind == .Auto && !sub_is(l, item, 1) {
		h, ok := height_from(l, item, .Height, high)
		if align := align_of(l, k.parent, item); !ok && s.length[.Height].kind == .Auto && (align == .Normal || align == .Stretch) {
			h, ok = max(high - upright(k.margin), 0), true // https://www.w3.org/TR/css-sizing-4/#aspect-ratio
		}
		if ok {
			w := width_limit(l, item, width_by(l, item, ratio, height_limit(l, item, h, high)), -1)
			return w, w, true
		}
	}
	return k.least, k.most, false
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
		before, after := edges_of(k, which, false)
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
	least, most, by_height := item_widths(l, item)
	extra := across(k.margin) + more
	n := Needs{least + extra, least + extra, most + extra, least + extra}
	// https://www.w3.org/TR/css-grid-1/#min-size-auto
	if s := style(l, item); k.kind != .Lines && s.length[.Min_Width].kind == .Auto && is_open(s.length[.Width]) {
		n.bare = across(k.pad) + extra
		n.auto = n.bare if scrolls(s.word[.Overflow_X]) else n.auto
	} else if by_height { // https://www.w3.org/TR/css-grid-1/#minimum-contribution
		n.auto = width_limit(l, item, across(k.pad), -1) + extra
		n.bare = n.auto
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
			for shift in 0 ..< leaf_places(l, p, which, item) {
				from, count, before, after := leaf_tracks(l, p, which, item, shift)
				if count > 1 && sub_is(l, item, which) { // its edges alone: https://www.w3.org/TR/css-grid-2/#subgrid-edge-placeholders
					if span == 1 {
						first, last := edges_of(&l.boxes[item], which, columns_back(l, p.box))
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
		fr_share(tracks, fr, room < 0)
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

// Gives the tracks in fr what they get. Our choice: where one of them ends is counted in 64ths of a pixel, so that a third of the
// room is not by chance right between two pixels. The last one has what is left, and all of them are as large as without that.
// `asks`: there is no room yet, and they say how much they need. Then each is rounded up, for what is in it to fit later.
@(private = "file")
fr_share :: proc "contextless" (tracks: []css.Track, fr: f32, asks: bool) {
	PARTS :: 64
	CLOSE :: 0.05 // what is whole already can be a bit off
	last := -1
	for t, i in tracks {
		last = i if t.most.kind == .Fr && !t.gone && fr * t.most.fr > t.base else last
	}
	end, given := f32(0), f32(0)
	for &t, i in tracks[:last + 1] {
		size := fr * t.most.fr
		if t.most.kind != .Fr || t.gone || size <= t.base {
			continue
		}
		if asks {
			t.base = math.ceil(size * PARTS - CLOSE) / PARTS
			continue
		}
		end += size
		size = (end if i == last else math.floor(end * PARTS + CLOSE) / PARTS) - given
		given += size
		t.base = max(t.base, size)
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
			for shift in 0 ..< leaf_places(l, p, which, item) {
				from, count, before, after := leaf_tracks(l, p, which, item, shift)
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
	if rows := &p.axis[1]; rows.sub && p.outer != nil && p.outer.axis[1].placed {
		axis_take(l, &p, 1)
	} else if !rows.sub && p.lanes && p.lane == 1 { // what is in a subgrid can be as wide as its rows are high
		asks := false
		for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
			asks ||= sub_is(l, item, 1)
		}
		if asks && may_repeat(l) {
			for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
				_, wide, _ := item_widths(l, item)
				if l.boxes[item].kind == .Lines {
					flex_text(l, item, wide)
				} else {
					lay_alone(l, item, 0, wide)
				}
				l.boxes[item].base = 0
			}
			axis_size(l, &p, 1, -1, false)
			tracks_place(rows, -1, .Start)
			rows.placed = true
		}
	}
	if p.lanes && p.lane == 1 { // the items stand beside each other
		for i in 0 ..< 2 {
			lanes_begin(&p)
			for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
				at := lane_choose(l, &p, item)
				small, large, _ := item_widths(l, item)
				lane_fill(l, &p, item, at, (small if i == 0 else large) + across(l.boxes[item].margin))
			}
			least, most = lanes_end(&p) if i == 0 else least, lanes_end(&p)
		}
		return least, max(most, least)
	}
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

// How high the rows of a grid are if its items do not count. https://www.w3.org/TR/css-contain-2/#containment-size
@(private)
rows_bare :: proc "contextless" (l: ^Layout, box: u32, room, inside: f32) -> (high: f32) {
	b := &l.boxes[box]
	if size, known := inner_size(l, b, 1); known {
		return size
	}
	first := b.first
	b.first = 0
	p: Plan
	if plan_open(l, &p, box, room, inside) {
		if !p.lanes || p.lane != 0 {
			axis_size(l, &p, 1, -1, false)
			high = tracks_sum(&p.axis[1], p.axis[1].tracks[:p.axis[1].count])
		}
		plan_close(l, &p)
	}
	b.first = first
	return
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
	b.turned = is_aside_grid(l, box)
	p: Plan
	plan_open(l, &p, box, room, inside) or_return
	defer plan_close(l, &p)
	columns, rows := &p.axis[0], &p.axis[1]
	waiting := u32(l.waiting_count)
	contents := [2]css.Word{s.word[.Justify_Content], s.word[.Align_Content]}
	if axis_name(l, box, 0) == 1 {
		contents = {contents[1], contents[0]}
	}
	back := columns_back(l, box)
	contents = {flow_word(l, box, 0, side_word(contents[0], back)), flow_word(l, box, 1, contents[1])}
	fills :: proc "contextless" (word: css.Word) -> bool {
		return word == .Normal || word == .Stretch
	}
	under, beside := p.lanes && p.lane == 0, p.lanes && p.lane == 1 // how the items of a lane stand
	takes := rows.sub && p.outer != nil
	if takes && p.outer.axis[1].placed { // the columns can depend on them
		axis_take(l, &p, 1)
	}
	if beside {
		columns.tracks[0].base, columns.placed = room, true
	} else if columns.sub && p.outer != nil && p.outer.axis[0].placed {
		axis_take(l, &p, 0)
	} else {
		axis_size(l, &p, 0, room, fills(contents[0]))
		tracks_place(columns, room, contents[0])
		columns.placed = true
	}
	first := item_next(l, b.first)
	if under {
		lanes_begin(&p)
	}
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		if !under {
			grid_item_lay(l, &p, item, -1)
			continue
		}
		at := lane_choose(l, &p, item)
		grid_item_lay(l, &p, item, inside) // a part of its height is one of the whole container
		k := &l.boxes[item]
		k.flexed = lane_fill(l, &p, item, at, k.h + upright(k.margin))
		k.base = 0
	}
	if under { // one track for all of it
		rows.tracks[0].base, rows.placed = lanes_end(&p), true
	}
	if !takes && !under { // else the grid around it has done that
		baselines_share(l, &p)
	}
	if !(takes && rows.placed) && !under {
		axis_size(l, &p, 1, -1, false)
	}
	filled := tracks_sum(rows, rows.tracks[:rows.count])
	contained := contains(l, b) == .Both
	natural := filled if !contained else rows_bare(l, box, room, inside)
	if gives && natural > inside { // before it is shared out
		inside = natural
		known = natural + upright(b.pad)
	}
	high := inside
	if takes {
		high = max(high, 0)
	} else if inside < 0 { // Then the parts are of what follows without them: https://www.w3.org/TR/css-grid-1/#algo-overview
		high = max(height_limit(l, box, natural + upright(b.pad), height_around) - upright(b.pad), 0)
		rows.gap = length(axis_gap(l, box, 1), high)
	}
	bottom := high
	if under {
		bottom = max(high, natural)
		rows.tracks[0].at = lanes_start(contents[1], high - filled, p.back[1])
		slots_find(l, &p, max(high, natural) if fills(contents[1]) else filled)
	} else if !takes {
		axis_size(l, &p, 1, high, fills(contents[1]))
		bottom = tracks_place(rows, high, contents[1])
		bottom = max(bottom, high) if is_known else high
		rows.placed = true
	} else if !rows.placed { // only the heights of the items count, and those stay as they are
		bottom = tracks_place(rows, -1, .Start)
	}
	if beside {
		lanes_begin(&p)
	}
	b.baseline, b.last_line = -1, -1
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		start := k.flexed
		if beside {
			start = lane_fill(l, &p, item, lane_choose(l, &p, item), k.w + across(k.margin))
			k.flexed = start
		}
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
		} else if rows.placed && !under && is_box && (ks.length[.Height].part != 0 || ks.length[.Max_Height].part != 0) && may_repeat(l) {
			grid_item_lay(l, &p, item, area_h)
		}
		// https://www.w3.org/TR/css-grid-1/#alignment
		spare := (area_h if !under else k.floor - start) - k.h - upright(k.margin)
		top, down := is_box && ks.length[.Margin_Top].kind == .Auto, is_box && ks.length[.Margin_Bottom].kind == .Auto
		y := f32(0)
		k.held = false
		stays := sub_y || !rows.placed // a subgrid fills its area: https://www.w3.org/TR/css-grid-2/#subgrid-box-alignment
		if (top || down) && !stays {
			y = slot_place(max(spare, 0) / (2 if top && down else 1) if top else 0, spare, under && p.back[1])
		} else if !stays {
			align := align_of(l, box, item)
			if align == .Normal && under {
				align = .Flow_Start
			} else if align == .Normal && ratio_of(l, item) > 0 { // https://www.w3.org/TR/css-grid-1/#grid-item-sizing
				align = .Start
			}
			flows := align == .Flow_Start || align == .Stretch
			#partial switch aligned(align, spare) {
			case .Baseline: y = k.base
			case .Center: y = spare / 2
			case .End, .Flex_End, .Self_End: y = spare
			case .Normal, .Stretch:
				if is_box && k.kind != .Picture && k.kind != .Control && ks.length[.Height].kind == .Auto && (abs(spare) > 0.01 || vague) {
					tall := height_limit(l, item, k.h + spare, area_h if !under else inside)
					if ks.length[.Width].kind == .Auto && !under && justify_of(l, box, item) != .Stretch && may_repeat(l) { // it is known, so the width follows
						if w, ok := width_ratio(l, item, tall, area_h, area_w); ok {
							k.w = width_limit(l, item, w, area_w)
							edges_make(l, item, area_w)
							vague = true
						}
					}
					flex_stretch(l, item, area_w, tall, vague)
				}
				k.held = !under && rows_held(rows, k, is_known)
				if align == .Stretch && k.kind == .Picture && ks.length[.Height].kind == .Auto {
					k.h = height_limit(l, item, k.h + spare, area_h)
					if ratio := picture_ratio(l, item); ratio > 0 && ks.length[.Width].kind == .Auto && justify_of(l, box, item) != .Stretch {
						k.w = width_limit(l, item, max(k.h - upright(k.pad), 0) * ratio + across(k.pad), area_w)
					}
				}
			}
			if under && !flows {
				y = slot_place(y, spare, p.back[1])
			}
		}
		spare = area_w - k.w - across(k.margin)
		left, right := is_box && ks.length[.Margin_Left].kind == .Auto, is_box && ks.length[.Margin_Right].kind == .Auto
		if back {
			left, right = right, left
		}
		x := start if beside else 0
		if beside { // see below
		} else if (left || right) && !sub_x {
			x = max(spare, 0) / (2 if left && right else 1) if left else 0
		} else if !sub_x {
			#partial switch aligned(justify_of(l, box, item), spare) {
			case .Center: x = spare / 2
			case .End, .Flex_End, .Self_End, .Right: x = spare
			}
		}
		y += start if under else 0
		if under && p.back[1] {
			y = area_h - y - k.h - upright(k.margin)
		}
		k.x = b.pad[.Left] + area_x + k.margin[.Left] + x
		k.y = b.pad[.Top] + area_y + k.margin[.Top] + y
		baseline_take(b, k)
	}
	stack_at, stack_end := rows.tracks[0].at if under else 0, filled
	if beside {
		stack_end = lanes_end(&p)
		stack_at = lanes_start(contents[0], room - stack_end, p.back[0])
		slots_find(l, &p, max(room, stack_end) if fills(contents[0]) else stack_end)
		for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			beside_align(l, box, item, room, p.back[0])
			if p.back[0] { // k.x has the padding and a margin in it
				k.x = 2 * b.pad[.Left] + stack_end + k.margin[.Left] - k.margin[.Right] - k.x - k.w
			}
			k.x += stack_at
		}
	}
	for item := first; item != 0 && back; item = item_next(l, l.boxes[item].next) { // from here on x is from the left
		turn_over(&l.boxes[item], b.pad[.Left], room)
	}
	if rows_back(l, box) {
		for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
			turn_under(&l.boxes[item], b.pad[.Top], inside)
		}
	}
	b.h = known if is_known else height_own(l, box, bottom + upright(b.pad), height_around)
	if gives {
		b.h = max(b.h, (tracks_sum(rows, rows.tracks[:rows.count]) if !contained else natural) + upright(b.pad))
	}
	l.content_h = natural + upright(b.pad)
	b.natural = l.content_h
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	baseline_own(l, b, first)
	for child := b.first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.out {
			k.x, k.y = b.pad[.Left], b.pad[.Top]
			wait(l, child)
		}
	}
	if s.rare != 0 {
		gaps_keep(l, &p, stack_at, stack_end, {p.lanes && fills(contents[0]), p.lanes && fills(contents[1])})
	}
	if css.holds_fixed(l.c, s) || s.word[.Position] != .Static {
		if b.frag_count == 0 { // the first time, as nothing waits twice
			b.frag_first, b.frag_count = waiting, u32(l.waiting_count) - waiting
		}
		areas_give(l, &p)
	}
	return true
}

// Moves an item to its place in its slot, in lanes whose items stand beside each other. https://drafts.csswg.org/css-grid-3/#alignment
@(private)
beside_align :: proc "contextless" (l: ^Layout, box, item: u32, room: f32, back: bool) {
	k, s := &l.boxes[item], style(l, item)
	spare := k.floor - k.flexed - k.w - across(k.margin)
	is_box := k.kind != .Lines
	left, right := is_box && s.length[.Margin_Left].kind == .Auto, is_box && s.length[.Margin_Right].kind == .Auto
	if columns_back(l, box) {
		left, right = right, left
	}
	if left || right {
		k.x += slot_place(max(spare, 0) / (2 if left && right else 1) if left else 0, spare, back)
		return
	}
	#partial switch aligned(justify_of(l, box, item), spare) {
	case .Center: k.x += spare / 2
	case .End, .Flex_End, .Self_End, .Right: k.x += slot_place(spare, spare, back)
	case .Start, .Flex_Start, .Self_Start, .Left, .Baseline: k.x += slot_place(0, spare, back)
	case .Stretch:
		if is_box && k.kind != .Picture && k.kind != .Control && s.length[.Width].kind == .Auto && abs(spare) > NEAR && may_repeat(l) {
			x, y, h, margins := k.x, k.y, k.h, k.margin
			lay_alone(l, item, room, width_limit(l, item, k.w + spare, room), h)
			k.x, k.y, k.margin = x, y, margins
		}
	}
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
		left, right := s.length[.Border_Left_Width].px, s.length[.Border_Right_Width].px
		back := columns_back(l, p.box)
		x0, x1 := area_named(l, p, box, 0, b.pad[.Right if back else .Left], right if back else left, b.w - (left if back else right))
		if back {
			x0, x1 = b.w - x1, b.w - x0
		}
		y0, y1 := area_named(l, p, box, 1, b.pad[.Top], s.length[.Border_Top_Width].px, b.h - s.length[.Border_Bottom_Width].px)
		// From the corner of the padding box, as Rect in waiting_lay
		k.flexed, k.base = x0 - left, y0 - s.length[.Border_Top_Width].px
		k.w, k.h, k.fixed = max(x1 - x0, 0), max(y1 - y0, 0), true
	}
}

// From one line to another, where a line that is not there is the edge of the padding.
@(private)
area_named :: proc "contextless" (l: ^Layout, p: ^Plan, box: u32, which: int, start, low, high: f32) -> (from, to: f32) {
	a := &p.axis[which]
	if p.lanes && which != p.lane { // there are no lines
		return low, high
	}
	rare := css.rare_of(l.c, style(l, box))
	lines: [2]css.Line
	at: [2]int
	for &line, i in lines {
		line, _ = css.line_read(l.c, rare.lines[axis_name(l, p.box, which) * 2 + i])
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

// What is said of the left and the right, as the start and the end
@(private)
side_word :: proc "contextless" (word: css.Word, back: bool) -> css.Word {
	if back && (word == .Left || word == .Right) {
		return .End if word == .Left else .Start
	}
	return word
}

@(private)
justify_of :: proc "contextless" (l: ^Layout, box, item: u32) -> css.Word {
	word, back := item_word(l, box, item, axis_name(l, box, 0)), l.boxes[box].kind == .Grid && columns_back(l, box)
	return flow_word(l, box, 0, side_word(self_word(l, box, item, 0, word), back))
}

// What is said of where the item of a grid itself begins, as the start and the end of the grid.
// https://www.w3.org/TR/css-align-3/#valdef-self-position-self-start
@(private)
self_word :: proc "contextless" (l: ^Layout, box, item: u32, which: int, word: css.Word) -> css.Word {
	if l.boxes[box].kind != .Grid || word != .Self_Start && word != .Self_End {
		return word
	}
	back := columns_back(l, box) if which == 0 else rows_back(l, box)
	return .Start if (begins_behind(style(l, item), which == 0) == back) == (word == .Self_Start) else .End
}

// How an item stands: in the direction of the lines (0) or across it (1)
@(private)
item_word :: proc "contextless" (l: ^Layout, box, item: u32, name: int) -> css.Word {
	k := &l.boxes[item]
	if k.kind != .Lines {
		if own := l.c.styles[k.style].word[.Justify_Self if name == 0 else .Align_Self]; own != .Auto {
			return own
		}
	}
	return style(l, box).word[.Justify_Items if name == 0 else .Align_Items]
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
	beside := p.lanes && p.lane == 1 // then it is as wide as it wants to be
	if k.kind == .Lines {
		word := justify_of(l, p.box, item)
		w := room
		if beside || word != .Normal && word != .Stretch {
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
		word := justify_of(l, p.box, item)
		fills := !beside && (word == .Normal || word == .Stretch) && ks.length[.Margin_Left].kind != .Auto && ks.length[.Margin_Right].kind != .Auto
		if !ok && !(fills && word == .Stretch) { // only if nobody asked for that does the ratio come first: https://www.w3.org/TR/css-grid-1/#grid-item-sizing
			w, ok = width_ratio(l, item, -1, high, room)
		}
		if !ok {
			if fills {
				w = width_own(l, item, room - across(k.margin), room)
			} else if ks.length[.Width].calc == .Text {
				w = shrink(l, item, room - across(k.margin))
				edges_make(l, item, room)
			} else {
				least, most, _ := item_widths(l, item)
				w = min(max(least, room - across(k.margin)), most)
				edges_make(l, item, room)
			}
		}
		w = width_limit(l, item, w, room)
		edges_make(l, item, room)
	} else if ks := style(l, item); k.kind == .Picture && !beside && justify_of(l, p.box, item) == .Stretch && ks.length[.Width].kind == .Auto &&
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
