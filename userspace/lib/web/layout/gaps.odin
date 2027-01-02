package layout

import "lib:dsa"
import "lib:web/css"

/*
The lines in the gaps of a grid or a flex container. https://drafts.csswg.org/css-gaps-1/

Where the tracks are is kept when a grid is laid out, and the lines are made from that and from where its items are when it is
shown, as the cuts between columns can have moved those by then. "Along" a line is the axis that it runs on, and it stands in
a gap of the other one. Everything here is from the corner of the border box, and from the left even if the columns are not.

In a gap, a joint is where others meet it, and a block is where an item goes across it. What is between those is a stretch,
and rule-break and rule-visibility-items say which stretches become one line.

Of a flex container, only where its lines are is kept, in the order in which they are filled. Between two of them is a gap as
in a grid, where those between their items are the joints. One between items is as long as their line is wide.
*/

// Whether a grid has lines if it has neither lanes nor the tracks of a grid around it. All here is ready for that, and with it
// about a hundred more tests in css-gaps pass. It is off for one that is right only as long as nothing is drawn: there is no
// forced colors mode here, and a test of that has blue lines where it wants the black ones of that mode.
// https://www.w3.org/TR/css-color-adjust-1/#forced
@(private = "file")
PLAIN_LINES :: false

// What is kept of a grid or a flex container that has lines
Gaps :: struct {
	first:  u32, // of its tracks, in Layout.spots: columns, then rows
	room:   u32, // and how many can be there
	count:  [2]u32,
	low, high: [2]f32, // how far lines go along an axis
	gap:    f32, // Lanes: between two items of one
	begin:  f32, // and where they begin, as Entry.at
	lanes:  bool, // see lanes_is
	flex:   bool, // the spots are the lines of a flex container, one below the other
	stack:  int, // or beside each other if this is 0
	lane:   int,
	mirrored: bool, // the first column is at the right
	turned: [2]bool, // what comes first on an axis is at its other end
}

// A track, or one that is as good as not there if its size is less than 0
Spot :: struct {
	at, size: f32,
}

// An item in one of its lanes
@(private)
Entry :: struct {
	at:   f32, // where its slot begins, from where the lane begins
	item: u32,
	lane: u16,
	nth, count: u16, // the gaps in front of it, and in the lane
}

@(private = "file")
Bit_Kind :: enum u32 {
	Joint,
	Block,
	Low, // an item in front of the gap
	High, // and one behind it
}

// What is beside a gap in a track
@(private = "file")
Beside :: enum u32 {
	Low_Goes_On, // an item in front of the gap that is in the next track as well
	High_Goes_On, // and one behind it
	Low, // any item in front of the gap
	High, // and behind it
	Across, // it is the same one
}

// A part of a line
@(private = "file")
Bit :: struct {
	kind:     Bit_Kind,
	from, to: f32,
	inner:    [2]f32, // Block: without the gaps before and after it
	width:    f32, // Joint: of the widest line that crosses this one there
	crossed:  bool, // Joint: and whether a line can be seen there. If not, a line that ends there has nothing to meet
}

@(private = "file")
Work :: struct {
	l:       ^Layout,
	box:     u32,
	g:       ^Gaps,
	place:   ^Late,
	spots:   [2][]Spot,
	low, high: [2]f32, // as those of Gaps, but no more than what is in the slice that is shown: see columns.odin
	lists:   [2]css.Rule_Lists, // for the gaps between columns, and those between rows
	shows:   [2]bool,
	entries: []Entry, // of lanes
	bits:    []Bit,
	joined:  []bit_set[Beside; u32], // for each track along a line
	bit_count: int,
	last:    Out, // what line_show has made, but not shown yet
	has_last: bool,
}

@(private = "file")
spots_of :: proc "contextless" (l: ^Layout, g: ^Gaps, axis: int) -> []Spot {
	return l.spots[g.first + (g.count[0] if axis == 1 else 0):][:g.count[axis]]
}

// Finds room for all that g.count says, and a number for the box
@(private = "file")
spots_take :: proc "contextless" (l: ^Layout, b: ^Box, g: ^Gaps) -> bool {
	need := g.count[0] + g.count[1]
	if at := b.gaps; at != 0 && l.gaps[at].room >= need { // it was laid out before
		g.first, g.room = l.gaps[at].first, l.gaps[at].room
		return true
	}
	if b.gaps == 0 && l.gaps_count >= len(l.gaps) || l.spot_count + int(need) > len(l.spots) {
		l.cut, b.gaps = true, 0
		return false
	}
	if b.gaps == 0 {
		b.gaps = u32(l.gaps_count)
		l.gaps_count += 1
	}
	g.first, g.room = u32(l.spot_count), need
	l.spot_count += int(need)
	return true
}

// Keeps where the lines of a flex container are. Returns a spot for each of them, for the caller to fill, or nothing if no
// rules can be seen in it.
@(private)
flex_keep :: proc "contextless" (l: ^Layout, f: ^Flex, lines: int) -> []Spot {
	b := &l.boxes[f.box]
	s := style(l, f.box)
	if s.rare == 0 || lines == 0 {
		return nil
	}
	if r := css.rare_of(l.c, s); !css.rule_shows(r, 0) && !css.rule_shows(r, 1) {
		return nil
	}
	g := Gaps{flex = true, stack = 1 if f.is_row else 0, mirrored = f.back}
	g.count[g.stack] = u32(lines)
	g.turned[1 - g.stack] = f.backwards != (f.back if f.is_row else f.below)
	g.turned[g.stack] = f.upside != (f.below if f.is_row else f.back)
	if !spots_take(l, b, &g) {
		return nil
	}
	g.low = {b.pad[.Left], b.pad[.Top]}
	g.high = g.low + ([2]f32{f.main, f.cross} if f.is_row else [2]f32{f.cross, f.main})
	l.gaps[b.gaps] = g
	return spots_of(l, &g, g.stack)
}

/*
Keeps where the tracks of a grid are, once its items have their places. For lanes, Box.flexed of each is where its slot begins,
from the begin of the lanes; it becomes how far that is from the border of the item. All of them end at `end`, and begin at
`start` in the box. `whole`: along that axis, lines are as long as the box is inside.
*/
@(private)
gaps_keep :: proc "contextless" (l: ^Layout, p: ^Plan, start, end: f32, whole: [2]bool) {
	b := &l.boxes[p.box]
	r := css.rare_of(l.c, style(l, p.box))
	if !(p.lanes || p.axis[0].sub || p.axis[1].sub || PLAIN_LINES) || !css.rule_shows(r, 0) && !css.rule_shows(r, 1) {
		return
	}
	g := Gaps{lanes = p.lanes, lane = p.lane, mirrored = columns_back(l, p.box)}
	for &a, i in p.axis {
		g.count[i] = u32(a.count) if !p.lanes || i == p.lane else 0
		g.turned[i] = p.back[i] != (i == 0 && g.mirrored)
	}
	if !spots_take(l, b, &g) {
		return
	}
	room := [2]f32{max(b.w - across(b.pad), 0), max(b.h - upright(b.pad), 0)}
	edge := [2]f32{b.pad[.Left], b.pad[.Top]}
	for i in 0 ..< 2 {
		a := &p.axis[i]
		mirrored := i == 0 && g.mirrored
		low, high := f32(1e9), f32(-1e9)
		if p.lanes && i != p.lane {
			low, high = start, start + end
		}
		for _, at in spots_of(l, &g, i) {
			t := &a.tracks[at]
			to := int(g.count[i]) - 1 - at if mirrored else at
			spots_of(l, &g, i)[to] = {edge[i] + (room[i] - t.at - t.base if mirrored else t.at), -1 if t.gone else t.base}
			if !t.gone {
				low, high = min(low, t.at), max(high, t.at + t.base)
			}
		}
		if whole[i] || low > high {
			low, high = min(low, 0), max(high, room[i])
		}
		if mirrored {
			low, high = room[i] - high, room[i] - low
		}
		g.low[i], g.high[i] = edge[i] + low, edge[i] + high
	}
	if p.lanes {
		stack := 1 - p.lane
		g.gap = p.axis[stack].gap
		mirrored := stack == 0 && g.mirrored
		for item := item_next(l, b.first); item != 0; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			at := start + (end - k.flexed if p.back[stack] else k.flexed)
			k.flexed = edge[stack] + (room[stack] - at if mirrored else at) - (k.x if stack == 0 else k.y)
		}
		at := start + (end if p.back[stack] else 0)
		at = edge[stack] + (room[stack] - at if mirrored else at)
		g.begin = -at if g.turned[stack] else at
	}
	l.gaps[b.gaps] = g
}

/*
All items in each of their lanes, in the order of these and then of where they begin. `g` is nil as long as Box.flexed is from
the begin of the lanes. Returns what there was room for.
*/
@(private)
lanes_list :: proc "contextless" (l: ^Layout, box: u32, lane: int, g: ^Gaps, into: []Entry) -> []Entry {
	count := 0
	number := 0
	for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		at := k.flexed
		if g != nil {
			at += k.x if lane == 1 else k.y + (k.grown if g.turned[1] else 0)
			at = -at if g.turned[1 - lane] else at
		}
		from, span := item_tracks(k, lane)
		if g != nil && lane == 0 && g.mirrored {
			from = int(g.count[0]) - from - span
		}
		for i in from ..< from + span {
			if count == len(into) {
				l.cut = true
				return into[:count]
			}
			into[count] = {at, item, u16(i), u16(min(number, 65535)), 0}
			count += 1
		}
		number += 1
	}
	entries := into[:count]
	dsa.sort(entries, proc "contextless" (a, b: ^Entry) -> bool {
		return a.lane < b.lane || a.lane == b.lane && (a.at < b.at || a.at == b.at && a.nth < b.nth)
	})
	for first := 0; first < count; {
		last := first
		for last < count && entries[last].lane == entries[first].lane {
			last += 1
		}
		before := 1 if g != nil && entries[first].at > g.begin + NEAR else 0 // there is a gap as well if nothing is over the first one
		for &e, i in entries[first:last] {
			e.nth, e.count = u16(before + i), u16(before + last - first - 1)
		}
		first = last
	}
	return entries
}

// Finds where the slot of each item in lanes ends: Box.floor. That is where the next one in any of its lanes begins, without the
// gap between them, or `end`. https://drafts.csswg.org/css-grid-3/#alignment
@(private)
slots_find :: proc "contextless" (l: ^Layout, p: ^Plan, end: f32) {
	entries := lanes_list(l, p.box, p.lane, nil, entries_free(l))
	for &e in entries {
		l.boxes[e.item].floor = max(end, l.boxes[e.item].flexed)
	}
	for &e, i in entries[:max(len(entries) - 1, 0)] {
		if next := &entries[i + 1]; next.lane == e.lane {
			k := &l.boxes[e.item]
			k.floor = max(min(k.floor, next.at - p.axis[1 - p.lane].gap), k.flexed)
		}
	}
}

// What nobody uses of the memory for tracks
@(private = "file")
entries_free :: proc "contextless" (l: ^Layout) -> []Entry {
	#assert(size_of(Entry) % size_of(f32) == 0)
	rest := l.columns[l.column_count:]
	return ([^]Entry)(raw_data(rest))[:len(rest) * size_of(f32) / size_of(Entry)]
}

// Shows all lines of a grid or a flex container, before the items in it.
@(private)
gaps_show :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, place: ^Late) {
	s := style(l, box)
	g := &l.gaps[l.boxes[box].gaps]
	if s.word[.Visibility] != .Visible {
		return
	}
	w := Work{l = l, box = box, g = g, place = place}
	for i in 0 ..< 2 {
		w.shows[i] = css.rules_open(l.c, s, axis_name(l, box, i), &w.lists[i])
	}
	used := l.column_count
	defer l.column_count = used
	w.spots, w.low, w.high = {spots_of(l, g, 0), spots_of(l, g, 1)}, g.low, g.high
	if l.view != 0 && !l.whole {
		if l.column_count + 2 * len(w.spots[1]) > len(l.columns) {
			l.cut = true
			return
		}
		moved := ([^]Spot)(raw_data(l.columns[l.column_count:]))[:len(w.spots[1])]
		l.column_count += 2 * len(moved)
		if g.flex {
			lines_move(l, box, w.spots[1], moved)
		} else {
			spots_move(l, box, w.spots[1], moved)
		}
		v := &l.views[l.view]
		w.spots[1] = moved
		high := g.high[1] + l.boxes[box].grown
		for spot in moved[:0 if g.flex else len(moved)] { // the cuts can have taken gaps, and the box can have a height of its own
			high = spot.at + spot.size if spot.size >= 0 && !g.lanes else high
		}
		w.high[1] = min(high, v.bottom - place.y)
		w.low[1] = g.low[1] if v.is_first else max(g.low[1], v.top - place.y)
	}
	if g.lanes {
		w.entries = lanes_list(l, box, g.lane, g, entries_free(l))
		l.column_count += len(w.entries) * size_of(Entry) / size_of(f32)
	}
	joined := max(int(g.count[0]), int(g.count[1]))
	if l.column_count + joined > len(l.columns) {
		l.cut = true
		return
	}
	w.joined = ([^]bit_set[Beside; u32])(raw_data(l.columns[l.column_count:]))[:joined]
	l.column_count += joined
	rest := l.columns[l.column_count:]
	#assert(size_of(Bit) % size_of(f32) == 0)
	w.bits = ([^]Bit)(raw_data(rest))[:len(rest) * size_of(f32) / size_of(Bit)]
	names := [2]int{0, 1} if s.word[.Rule_Overlap] == .Row_Over_Column else [2]int{1, 0} // what comes later is on top
	for name in names {
		axis := axis_name(l, box, name)
		if !w.shows[axis] {
			continue
		}
		if g.flex && axis == g.stack {
			between_lines_show(&w)
		} else if g.flex {
			between_items_show(&w)
		} else if g.lanes && axis != g.lane {
			stack_show(&w)
		} else {
			tracks_show(&w, axis)
		}
	}
	last_show(&w)
}

// Where the rows of a grid are after the cuts between columns have moved the items
@(private = "file")
spots_move :: proc "contextless" (l: ^Layout, box: u32, spots, moved: []Spot) {
	copy(moved, spots)
	#assert(size_of(Spot) == 2 * size_of(f32))
	for &spot in moved {
		spot.at = -1e9 // nothing begins there
	}
	for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		row, rows := item_tracks(k, 1)
		if row + rows > len(moved) {
			continue
		}
		moved[row].at = max(moved[row].at, k.pushed)
		if rows == 1 && moved[row].size >= 0 {
			moved[row].size = max(moved[row].size, spots[row].size + k.grown)
		}
	}
	by := f32(0)
	for &spot, i in moved {
		by = spot.at if spot.at > -1e9 else by
		spot.at = spots[i].at + by
	}
}

// The same for the lines of a flex container that are below each other
@(private = "file")
lines_move :: proc "contextless" (l: ^Layout, box: u32, spots, moved: []Spot) {
	copy(moved, spots)
	item := item_next(l, l.boxes[box].first)
	for &spot, i in moved {
		first, end := f32(1e9), f32(-1e9)
		for ; item != 0 && int(l.boxes[item].column) == i; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			first, end = min(first, k.pushed), max(end, k.pushed + k.grown)
		}
		if first <= end {
			spot = {spot.at + first, max(spot.size + end - first, 0)}
		}
	}
}

// Whether a gap between two that are above each other is there: not if one of them is in another slice, or if the cut
// between them has taken all of it.
// https://www.w3.org/TR/css-break-3/#break-margins
@(private = "file")
is_whole :: proc "contextless" (w: ^Work, from, to: f32) -> bool {
	if w.l.view == 0 || w.l.whole {
		return true
	}
	v := &w.l.views[w.l.view]
	top := v.top - w.place.y
	return (v.is_first || from > top + NEAR || from >= top - NEAR && to > from + NEAR) && to < v.bottom - w.place.y - NEAR
}

// The width that a line takes, or 0 if it cannot be seen
@(private = "file")
width_at :: proc "contextless" (w: ^Work, axis, index, count: int) -> f32 {
	if !w.shows[axis] || index < 0 || index >= count {
		return 0
	}
	rule := css.rule_at(&w.lists[axis], index, count)
	return rule.width if css.rule_is_seen(&rule) else 0
}

// The next track that is there, up or down, or -1
@(private = "file")
spot_next :: proc "contextless" (spots: []Spot, from, step: int) -> int {
	for at := from + step; at >= 0 && at < len(spots); at += step {
		if spots[at].size >= 0 {
			return at
		}
	}
	return -1
}

// Which gap of an axis is the one behind a track, from where they are counted, and how many there are
@(private = "file")
gap_index :: proc "contextless" (w: ^Work, axis, track: int) -> (index, count: int) {
	for spot, i in w.spots[axis] {
		count += 1 if spot.size >= 0 else 0
		index += 1 if spot.size >= 0 && i < track else 0
	}
	count -= 1
	return count - 1 - index if w.g.turned[axis] else index, count
}

// The lines between the items of each lane
@(private = "file")
stack_show :: proc "contextless" (w: ^Work) {
	g := w.g
	stack := 1 - g.lane
	spots := w.spots[g.lane]
	for &e in w.entries {
		if e.nth == 0 || int(e.lane) >= len(spots) {
			continue
		}
		rule := css.rule_at(&w.lists[stack], int(e.nth) - 1, int(e.count))
		if !css.rule_is_seen(&rule) {
			continue
		}
		lane := int(e.lane)
		spot := spots[lane]
		ends: [2]Bit
		has: [2]bool
		if before := spot_next(spots, lane, -1); before >= 0 {
			from := spots[before].at + spots[before].size
			ends[0], has[0] = {crossed = true, from = from, to = spot.at, width = width_at(w, g.lane, gap_index(w, g.lane, before))}, true
		}
		if after := spot_next(spots, lane, 1); after >= 0 {
			ends[1], has[1] = {crossed = true, from = spot.at + spot.size, to = spots[after].at, width = width_at(w, g.lane, gap_index(w, g.lane, lane))}, true
		}
		at := -e.at if g.turned[stack] else e.at
		at -= 0 if g.turned[stack] else g.gap
		if stack == 1 && !is_whole(w, at, at + g.gap) {
			continue
		}
		from, to := max(spot.at, w.low[g.lane]), min(spot.at + spot.size, w.high[g.lane]) // it ends where the slice does
		has[0] &&= from == spot.at && (g.lane == 0 || is_whole(w, ends[0].from, ends[0].to))
		has[1] &&= to == spot.at + spot.size && (g.lane == 0 || is_whole(w, ends[1].from, ends[1].to))
		if to > from + NEAR {
			line_show(w, stack, &rule, at + g.gap / 2, from, to, &ends[0] if has[0] else nil, &ends[1] if has[1] else nil)
		}
	}
}

// From where to where the gap between two items or two lines of a flex container goes that are behind each other. Margins can
// move them over each other, so that where they are does not say which one is first.
@(private = "file")
gap_between :: proc "contextless" (w: ^Work, axis: int, one, next: [2]f32) -> (from, to: f32) {
	if w.g.turned[axis] {
		return next[1], one[0]
	}
	return one[1], next[0]
}

// Where an item is on an axis, with its margins
@(private = "file")
item_reach :: proc "contextless" (k: ^Box, axis: int) -> [2]f32 {
	if axis == 0 {
		return {k.x - k.margin[.Left], k.x + k.w + k.margin[.Right]}
	}
	return {k.y - k.margin[.Top], k.y + k.h + k.margin[.Bottom]}
}

@(private = "file")
spot_reach :: proc "contextless" (spot: Spot) -> [2]f32 {
	return {spot.at, spot.at + spot.size}
}

// How many gaps are between the items of a flex container, in all of its lines
@(private = "file")
item_gaps :: proc "contextless" (w: ^Work) -> (count: int) {
	l := w.l
	last := -1
	for item := item_next(l, l.boxes[w.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		count += 1 if int(l.boxes[item].column) == last else 0
		last = int(l.boxes[item].column)
	}
	return
}

// The gaps between the lines of a flex container. Those between the items of the two beside one are its joints.
@(private = "file")
between_lines_show :: proc "contextless" (w: ^Work) {
	l := w.l
	stack := w.g.stack
	along := 1 - stack
	spots := w.spots[stack]
	count := item_gaps(w)
	first, first_gap := item_next(l, l.boxes[w.box].first), 0 // of the line before the gap
	for i in 0 ..< len(spots) - 1 {
		w.bit_count = 0
		item, gap := first, first_gap
		for line in i ..= i + 1 {
			kind := Bit_Kind.Low if (line == i) != w.g.turned[stack] else .High
			if line == i + 1 {
				first, first_gap = item, gap
			}
			before := u32(0)
			for ; item != 0 && int(l.boxes[item].column) == line; item = item_next(l, l.boxes[item].next) {
				reach := item_reach(&l.boxes[item], along)
				bit_add(w, along, {kind = kind, from = reach[0], to = reach[1]})
				if before != 0 {
					from, to := gap_between(w, along, item_reach(&l.boxes[before], along), reach)
					bit_add(w, along, {kind = .Joint, crossed = true, from = from, to = to, width = width_at(w, along, gap, count)})
					gap += 1
				}
				before = item
			}
		}
		rule := css.rule_at(&w.lists[stack], i, len(spots) - 1)
		from, to := gap_between(w, stack, spot_reach(spots[i]), spot_reach(spots[i + 1]))
		if css.rule_is_seen(&rule) && (stack == 0 || is_whole(w, from, to)) {
			bits_join(w)
			gap_show(w, stack, &rule, (from + to) / 2)
		}
	}
}

// The gaps between the items in each line of a flex container. They are counted through all lines, in the order of the items.
// Each goes from one side of its line to the other, and there it meets the gap between that line and the next one.
@(private = "file")
between_items_show :: proc "contextless" (w: ^Work) {
	l := w.l
	stack := w.g.stack
	axis := 1 - stack
	spots := w.spots[stack]
	count := item_gaps(w)
	gap := 0
	before := u32(0)
	for item := item_next(l, l.boxes[w.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		defer before = item
		line := int(l.boxes[item].column)
		if before == 0 || int(l.boxes[before].column) != line || line >= len(spots) {
			continue
		}
		rule := css.rule_at(&w.lists[axis], gap, count)
		gap += 1
		from, to := gap_between(w, axis, item_reach(&l.boxes[before], axis), item_reach(&l.boxes[item], axis))
		if !css.rule_is_seen(&rule) || axis == 1 && !is_whole(w, from, to) {
			continue
		}
		reach := spot_reach(spots[line])
		ends: [2]Bit
		has: [2]bool
		for other in ([2]int{line - 1, line + 1}) {
			if other < 0 || other >= len(spots) {
				continue
			}
			bit := Bit{kind = .Joint, crossed = true, width = width_at(w, stack, min(line, other), len(spots) - 1)}
			bit.from, bit.to = gap_between(w, stack, spot_reach(spots[min(line, other)]), spot_reach(spots[max(line, other)]))
			side := 0 if (other < line) != w.g.turned[stack] else 1
			ends[side], has[side] = bit, stack == 0 || is_whole(w, bit.from, bit.to)
		}
		if stack == 1 && l.view != 0 && !l.whole { // it goes on in the next slice
			v := &l.views[l.view]
			low, high := reach[0] if v.is_first else max(reach[0], v.top - w.place.y), min(reach[1], v.bottom - w.place.y)
			if high <= low + NEAR {
				continue
			}
			has[0] &&= low == reach[0]
			has[1] &&= high == reach[1]
			reach = {low, high}
		}
		line_show(w, axis, &rule, (from + to) / 2, reach[0], reach[1], &ends[0] if has[0] else nil, &ends[1] if has[1] else nil)
	}
}

@(private = "file")
tracks_show :: proc "contextless" (w: ^Work, axis: int) {
	spots := w.spots[axis]
	for before := spot_next(spots, -1, 1); before >= 0; {
		after := spot_next(spots, before, 1)
		if after < 0 {
			break
		}
		rule := css.rule_at(&w.lists[axis], gap_index(w, axis, before))
		if css.rule_is_seen(&rule) && (axis == 0 || is_whole(w, spots[before].at + spots[before].size, spots[after].at)) {
			bits_find(w, axis, before, after)
			gap_show(w, axis, &rule, (spots[before].at + spots[before].size + spots[after].at) / 2)
		}
		before = after
	}
}

@(private = "file")
bit_add :: proc "contextless" (w: ^Work, along: int, bit: Bit) {
	if w.bit_count == len(w.bits) {
		w.l.cut = true
		return
	}
	if bit.kind == .Joint && along == 1 && !is_whole(w, bit.from, bit.to) {
		return
	}
	w.bits[w.bit_count] = bit
	w.bit_count += 1
}

// Finds all that is in a gap and beside it, in order and without any overlap in each kind.
@(private = "file")
bits_find :: proc "contextless" (w: ^Work, axis, before, after: int) {
	l, g := w.l, w.g
	along := 1 - axis
	w.bit_count = 0
	if g.lanes {
		for &e in w.entries {
			if int(e.lane) != before && int(e.lane) != after {
				continue
			}
			k := &l.boxes[e.item]
			if e.nth > 0 {
				at := -e.at if g.turned[along] else e.at
				from := at if g.turned[along] else at - g.gap
				bit_add(w, along, {kind = .Joint, crossed = true, from = from, to = from + g.gap, width = width_at(w, along, int(e.nth) - 1, int(e.count))})
			}
			reach := [2]f32{k.x - k.margin[.Left], k.x + k.w + k.margin[.Right]} if along == 0 else {k.y - k.margin[.Top], k.y + k.h + k.margin[.Bottom]}
			from, span := item_tracks(k, axis)
			from = int(g.count[0]) - from - span if axis == 0 && g.mirrored else from
			if from <= before && from + span > after {
				bit_add(w, along, {kind = .Block, from = reach[0] - g.gap, to = reach[1] + g.gap, inner = reach})
			} else if is_over(k, axis, w.spots[axis][e.lane]) {
				bit_add(w, along, {kind = .Low if int(e.lane) == before else .High, from = reach[0], to = reach[1]})
			}
		}
	} else {
		spots := w.spots[along]
		joined := w.joined[:len(spots)]
		for &j in joined {
			j = {}
		}
		for item := item_next(l, l.boxes[w.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			from, span := item_tracks(k, axis)
			from = int(g.count[0]) - from - span if axis == 0 && g.mirrored else from
			if from > after || from + span <= before {
				continue
			}
			first, count := item_tracks(k, along)
			first = int(g.count[0]) - first - count if along == 0 && g.mirrored else first
			last := first + count - 1
			if first < 0 || last >= len(spots) {
				continue
			}
			reach := [2]f32{spots[first].at, spots[last].at + max(spots[last].size, 0)}
			if from <= before && from + span > after {
				bit := Bit{kind = .Block, from = reach[0], to = reach[1], inner = reach}
				// what is left of a gap that a cut has taken is not before the item, but behind what was above it
				if i := spot_next(spots, first, -1); i >= 0 && (along == 0 || is_whole(w, spots[i].at + spots[i].size, bit.from)) {
					bit.from = spots[i].at + spots[i].size
				}
				if i := spot_next(spots, last, 1); i >= 0 {
					bit.to = spots[i].at
				}
				bit_add(w, along, bit)
				for &j in joined[first:last + 1] {
					j += {.Low, .High, .Across}
				}
				continue
			}
			bit_add(w, along, {kind = .Low if from <= before else .High, from = reach[0], to = reach[1]})
			for &j, i in joined[first:last + 1] {
				j += {.Low if from <= before else .High}
				if i < last - first {
					j += {.Low_Goes_On if from <= before else .High_Goes_On}
				}
			}
		}
		for i := spot_next(spots, -1, 1); i >= 0; {
			next := spot_next(spots, i, 1)
			if next >= 0 && !(joined[i] >= {.Low_Goes_On, .High_Goes_On}) { // else no other gap comes here
				width := width_at(w, along, gap_index(w, along, i))
				bit_add(w, along, {kind = .Joint, from = spots[i].at + spots[i].size, to = spots[next].at, width = width, crossed = is_crossed(w, axis, joined[i], joined[next], width > 0)})
			}
			i = next
		}
	}
	bits_join(w)
}

// Sorts what was found, and makes one of those of a kind that overlap.
@(private = "file")
bits_join :: proc "contextless" (w: ^Work) {
	bits := w.bits[:w.bit_count]
	dsa.sort(bits, proc "contextless" (a, b: ^Bit) -> bool {
		return a.kind < b.kind || a.kind == b.kind && a.from < b.from
	})
	count := 0
	for bit in bits {
		if count > 0 {
			if last := &bits[count - 1]; last.kind == bit.kind && bit.from <= last.to + NEAR {
				last.to = max(last.to, bit.to)
				last.inner = {min(last.inner[0], bit.inner[0]), max(last.inner[1], bit.inner[1])}
				last.width = max(last.width, bit.width)
				last.crossed ||= bit.crossed
				continue
			}
		}
		bits[count] = bit
		count += 1
	}
	w.bit_count = count
}

// Whether two lines meet where another gap comes to this one: its own ones in the tracks before and after the other, or one
// of these and that in the other gap, on any side, if that has any. https://drafts.csswg.org/css-gaps-1/#inset
@(private = "file")
is_crossed :: proc "contextless" (w: ^Work, axis: int, before, after: bit_set[Beside; u32], has_other: bool) -> bool {
	is_shown :: proc "contextless" (sees: css.Word, one, two: bool) -> bool {
		#partial switch sees {
		case .Around:  return one || two
		case .Between: return one && two
		}
		return true
	}
	s := style(w.l, w.box)
	own := s.word[.Column_Rule_Seen if axis_name(w.l, w.box, axis) == 0 else .Row_Rule_Seen]
	if .Across not_in (before + after) && is_shown(own, .Low in before, .High in before) && is_shown(own, .Low in after, .High in after) {
		return true
	}
	if !has_other {
		return false
	}
	is_column := axis_name(w.l, w.box, 1 - axis) == 0
	sees := s.word[.Column_Rule_Seen if is_column else .Row_Rule_Seen]
	if s.word[.Column_Rule_Break if is_column else .Row_Rule_Break] == .None && sees != .Around && sees != .Between {
		return true
	}
	return .Low_Goes_On not_in before && is_shown(sees, .Low in before, .Low in after) ||
	       .High_Goes_On not_in before && is_shown(sees, .High in before, .High in after)
}

// Whether an item reaches into a track that it has a right to
@(private = "file")
is_over :: proc "contextless" (k: ^Box, axis: int, spot: Spot) -> bool {
	at, size := k.x if axis == 0 else k.y, k.w if axis == 0 else k.h
	return at < spot.at + spot.size - NEAR && at + size > spot.at + NEAR
}

@(private = "file")
bits_of :: proc "contextless" (w: ^Work, kind: Bit_Kind) -> []Bit {
	from := 0
	for from < w.bit_count && w.bits[from].kind < kind {
		from += 1
	}
	to := from
	for to < w.bit_count && w.bits[to].kind == kind {
		to += 1
	}
	return w.bits[from:to]
}

// The line that is being put together
@(private = "file")
Run :: struct {
	open:     bool,
	from, to: f32,
	middle:   f32,
	axis:     int,
	joints:   []Bit,
}

// Shows the lines in one gap. https://drafts.csswg.org/css-gaps-1/#break https://drafts.csswg.org/css-gaps-1/#visibility
@(private = "file")
gap_show :: proc "contextless" (w: ^Work, axis: int, rule: ^css.Outline, middle: f32) {
	s := style(w.l, w.box)
	name := axis_name(w.l, w.box, axis)
	breaks := s.word[.Column_Rule_Break if name == 0 else .Row_Rule_Break]
	sees := s.word[.Column_Rule_Seen if name == 0 else .Row_Rule_Seen]
	joints, blocks, lows, highs := bits_of(w, .Joint), bits_of(w, .Block), bits_of(w, .Low), bits_of(w, .High)
	run := Run{middle = middle, axis = axis, joints = joints}
	low, high := w.low[1 - axis], w.high[1 - axis]
	if breaks == .None && sees != .Around && sees != .Between { // one line, and what is across it is above it
		line_show(w, axis, rule, middle, low, high, nil, nil, true)
		return
	}
	passes := breaks != .Intersection && breaks != .None && sees != .Around && sees != .Between // what is at an end of the gap as well
	at := low
	joint, block := 0, 0
	is_blocked := false // since the last stretch
	inner: [2]f32 // of what did that
	had: bool // there was a stretch
	was: f32 // and it ended there
	was_seen := false
	for {
		next: ^Bit
		is_joint := joint < len(joints) && (block == len(blocks) || joints[joint].from <= blocks[block].from)
		if is_joint {
			next = &joints[joint]
		} else if block < len(blocks) {
			next = &blocks[block]
		}
		end := min(next.from, high) if next != nil else high
		if end > at + NEAR { // a stretch
			from, to := low if passes && !had && !is_blocked else at, end
			is_seen := true
			#partial switch sees {
			case .Around:
				is_seen = bit_over(&lows, at, end) || bit_over(&highs, at, end)
			case .Between:
				is_seen = bit_over(&lows, at, end) && bit_over(&highs, at, end)
				if is_seen && w.g.lanes { // else an item has all of its tracks
					a, b := bits_hull(lows, at, end), bits_hull(highs, at, end)
					from, to = max(a[0], b[0]), min(a[1], b[1])
					is_seen = to > from + NEAR
				}
			}
			joins := run.open && is_seen && abs(run.to - was) <= NEAR && abs(from - at) <= NEAR
			#partial switch breaks {
			case .Intersection: joins = false
			case: joins &&= !is_blocked
			}
			if joins {
				run.to = to
			} else {
				hidden := breaks == .None && sees == .Around // then a line goes on up to what is hidden
				if run.open && hidden && (is_blocked || w.g.lanes) {
					run.to = inner[0] if is_blocked else at
				}
				run_end(w, &run, rule, breaks == .None)
				if is_seen {
					run.open, run.from, run.to = true, from, to
					if hidden {
						run.from = inner[1] if is_blocked else was if had && !was_seen && w.g.lanes else from
					}
				}
			}
			was, had, was_seen, is_blocked = end, true, is_seen, false
		}
		if next == nil || next.from >= high {
			break
		}
		if is_joint {
			joint += 1
		} else {
			inner[0] = next.inner[0] if !is_blocked else inner[0]
			inner[1] = next.inner[1]
			is_blocked = true
			block += 1
		}
		at = max(at, next.to)
	}
	if breaks == .None && sees == .Around {
		run.to = inner[0] if is_blocked else run.to
	} else if passes && !is_blocked {
		run.to = high
	}
	run_end(w, &run, rule, breaks == .None)
}

// Whether one of them is in a part of the line. Passes over those that are in front of it.
@(private = "file")
bit_over :: proc "contextless" (bits: ^[]Bit, from, to: f32) -> bool {
	for len(bits) > 0 && bits[0].to <= from + NEAR {
		bits^ = bits[1:]
	}
	return len(bits) > 0 && bits[0].from < to - NEAR
}

@(private = "file")
bits_hull :: proc "contextless" (bits: []Bit, from, to: f32) -> (hull: [2]f32) {
	hull = {max(bits[0].from, from), min(bits[0].to, to)}
	for bit in bits[1:] {
		if bit.from >= to - NEAR {
			break
		}
		hull[1] = min(bit.to, to)
	}
	return
}

@(private = "file")
run_end :: proc "contextless" (w: ^Work, run: ^Run, rule: ^css.Outline, all: bool) {
	if !run.open {
		return
	}
	run.open = false
	line_show(w, run.axis, rule, run.middle, run.from, run.to, joint_at(run.joints, run.from, true), joint_at(run.joints, run.to, false), all)
}

// The joint that ends or begins there, or nil
@(private = "file")
joint_at :: proc "contextless" (joints: []Bit, at: f32, ends: bool) -> ^Bit {
	from, to := 0, len(joints)
	for from < to {
		middle := (from + to) / 2
		if (joints[middle].to if ends else joints[middle].from) < at - NEAR {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from < len(joints) && abs((joints[from].to if ends else joints[from].from) - at) <= NEAR {
		return &joints[from]
	}
	return nil
}

// Shows one line, from one joint to the other, or to the end of the gap where that is nil. `caps`: these do not count as joints.
// https://drafts.csswg.org/css-gaps-1/#inset
@(private = "file")
line_show :: proc "contextless" (w: ^Work, axis: int, rule: ^css.Outline, middle, from, to: f32, first, last: ^Bit, caps := false) {
	l := w.l
	insets := &css.rare_of(l.c, style(l, w.box)).rule_insets[axis_name(l, w.box, axis)]
	ends := [2]f32{from, to}
	for joint, i in ([2]^Bit{first, last}) {
		side := 1 - i if axis == 1 && w.g.mirrored else i // the start of a line between rows is where the columns begin
		is_joint := joint != nil && joint.crossed && !caps
		size := joint.to - joint.from if joint != nil else 0
		inset := insets[side + (2 if is_joint else 0)]
		by := length(inset, size) if inset.kind != .Auto else -(size + joint.width) / 2 if is_joint else 0
		ends[i] += by if i == 0 else -by
	}
	if ends[1] <= ends[0] {
		return
	}
	size := ends[1] - ends[0]
	out := Out{kind = .Rule, frame = w.place.frame, style = l.boxes[w.box].style, line = rule.style, ink = rule.color, turned = axis == 1}
	if axis == 0 {
		out.x, out.y, out.w, out.h = w.place.x + middle - rule.width / 2, w.place.y + ends[0], rule.width, size
	} else {
		out.x, out.y, out.w, out.h = w.place.x + ends[0], w.place.y + middle - rule.width / 2, size, rule.width
	}
	if at := &w.last; w.has_last && at.turned == out.turned && at.line == out.line && at.ink == out.ink { // parts that overlap are one
		if axis == 0 && at.x == out.x && at.w == out.w && out.y >= at.y && out.y < at.y + at.h - NEAR {
			at.h = max(at.h, out.y + out.h - at.y)
			return
		}
		if axis == 1 && at.y == out.y && at.h == out.h && out.x >= at.x && out.x < at.x + at.w - NEAR {
			at.w = max(at.w, out.x + out.w - at.x)
			return
		}
	}
	last_show(w)
	w.last, w.has_last = out, true
}

@(private = "file")
last_show :: proc "contextless" (w: ^Work) {
	if w.has_last {
		out_add(w.l, w.last, w.last.w) // nobody has to scroll to it
	}
	w.has_last = false
}
