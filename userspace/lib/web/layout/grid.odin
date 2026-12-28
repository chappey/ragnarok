package layout

import "lib:web/css"

/*
Grid containers. https://www.w3.org/TR/css-grid-1/#layout-algorithm
Tracks take what their items need, then grow to their limits, and those in fr share what is left. An item that spans
several gives each of those that can grow the same part. Left out: subgrids, and items that share a baseline.
*/

@(private)
Axis :: struct {
	tracks:   []css.Track,
	count:    int,
	explicit: int, // of those that the sheet names
	before:   int, // tracks in front of the first of these
	gap:      f32,
}

@(private)
Plan :: struct {
	narrow: bool, // only to find the least width
	box:    u32,
	axis:   [2]Axis, // columns and rows
	taken:  [][4]u32, // for each row, a bit for each column
	kept:   int, // of Layout.columns
}

@(private)
GRID_COLUMNS :: 128 // our choice, as many as there are bits in a row of Plan.taken
@(private)
TRACK_WORDS :: size_of(css.Track) / size_of(f32)
#assert(size_of(css.Track) % size_of(f32) == 0)

@(private)
plan_open :: proc "contextless" (l: ^Layout, box: u32, room, room_h: f32) -> (p: Plan, ok: bool) {
	s := style(l, box)
	p.box, p.kept = box, l.column_count
	count := 0
	for item := item_next(l, l.boxes[box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		count += 1
	}
	rows := min(count + 64, css.TRACKS_MOST) // our choice: so many more can be named or passed over
	words := (GRID_COLUMNS + rows) * TRACK_WORDS + rows * 4
	if l.column_count + words > len(l.columns) {
		l.cut = true
		return
	}
	memory := l.columns[l.column_count:][:words]
	for &word in memory {
		word = 0
	}
	l.column_count += words
	tracks := ([^]css.Track)(&memory[0])[:GRID_COLUMNS + rows]
	p.axis[0].tracks, p.axis[1].tracks = tracks[:GRID_COLUMNS], tracks[GRID_COLUMNS:]
	p.taken = ([^][4]u32)(&memory[(GRID_COLUMNS + rows) * TRACK_WORDS])[:rows]
	p.axis[0].gap = length(s.length[.Column_Gap], max(room, 0))
	p.axis[1].gap = length(s.length[.Row_Gap], max(room_h, 0))
	items_place(l, &p, room, room_h)
	return p, true
}

@(private)
plan_close :: proc "contextless" (l: ^Layout, p: ^Plan) {
	l.column_count = p.kept
}

// -- Which cells an item is in: https://www.w3.org/TR/css-grid-1/#placement --

// The line of a name, from 0 on: the side of an area, or one that the list of tracks names. One that is not there is
// behind all others. https://www.w3.org/TR/css-grid-1/#line-placement
@(private)
line_named :: proc "contextless" (l: ^Layout, p: ^Plan, which: int, line: css.Line, last: bool, room: f32) -> int {
	s := style(l, p.box)
	rare := css.rare_of(l.c, s)
	name := css.text_of(l.c, line.name)
	a := &p.axis[which]
	list := rare.columns if which == 0 else rare.rows
	if line.number == 0 {
		if _, _, x0, y0, x1, y1, found, _ := css.areas_read(l.c, rare.areas, name); found {
			return (x1 if last else x0) if which == 0 else y1 if last else y0
		}
		small: [64]u8
		end := "-end" if last else "-start"
		if len(name) + len(end) <= len(small) {
			n := copy(small[:], name)
			n += copy(small[n:], end)
			if _, at := css.tracks_read(l.c, s, list, room, a.gap, nil, string(small[:n])); at >= 0 {
				return at
			}
		}
	}
	if _, at := css.tracks_read(l.c, s, list, room, a.gap, nil, name, line.number); at >= 0 {
		return at
	}
	return a.explicit
}

// The first track of an item, and how many it takes. https://www.w3.org/TR/css-grid-1/#grid-placement-errors
@(private)
lines_resolve :: proc "contextless" (l: ^Layout, p: ^Plan, item: u32, which: int, room: f32) -> (at, count: int, fixed: bool) {
	count = 1
	if l.boxes[item].kind == .Lines { // its style is that of the container
		return
	}
	rare := css.rare_of(l.c, style(l, item))
	lines: [2]css.Line
	numbers: [2]int
	is_line: [2]bool
	for i in 0 ..< 2 {
		lines[i], _ = css.line_read(l.c, rare.lines[which * 2 + i])
		line := lines[i]
		if line.spans {
			count = clamp(line.number, 1, GRID_COLUMNS)
			continue
		}
		is_line[i] = true
		switch {
		case line.name.count > 0: numbers[i] = line_named(l, p, which, line, i == 1, room)
		case line.number > 0: numbers[i] = line.number - 1
		case line.number < 0: numbers[i] = p.axis[which].explicit + 1 + line.number
		case: is_line[i] = false
		}
	}
	switch {
	case is_line[0] && is_line[1]:
		at, count = min(numbers[0], numbers[1]), max(abs(numbers[1] - numbers[0]), 1)
	case is_line[0]: at = numbers[0]
	case is_line[1]: at = numbers[1] - count
	case: return 0, count, false
	}
	return at, count, true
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
items_place :: proc "contextless" (l: ^Layout, p: ^Plan, room, room_h: f32) {
	s := style(l, p.box)
	rare := css.rare_of(l.c, s)
	rooms := [2]f32{room, room_h}
	lists := [2]css.Span{rare.columns, rare.rows}
	area_columns, area_rows, _, _, _, _, _, _ := css.areas_read(l.c, rare.areas)
	named: [2]int
	for &a, i in p.axis {
		named[i], _ = css.tracks_read(l.c, s, lists[i], rooms[i], a.gap, a.tracks)
		a.explicit = min(max(named[i], area_columns if i == 0 else area_rows), len(a.tracks))
		a.count = a.explicit
	}
	first := l.boxes[p.box].first
	for item := item_next(l, first); item != 0; item = item_next(l, l.boxes[item].next) {
		for &a, i in p.axis {
			at, count, fixed := lines_resolve(l, p, item, i, rooms[i])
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
		if a.before > 0 {
			for at := len(a.tracks) - 1; at >= a.before; at -= 1 {
				a.tracks[at] = a.tracks[at - a.before]
			}
		}
		more: [8]css.Track
		count, _ := css.tracks_read(l.c, s, rare.auto_columns if i == 0 else rare.auto_rows, rooms[i], a.gap, more[:])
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
				at[i], _, fixed[i] = lines_resolve(l, p, item, i, rooms[i])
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

// What an item wants of its tracks. The heights are those that it has when its width is known.
@(private)
item_needs :: proc "contextless" (l: ^Layout, item: u32, which: int) -> Needs {
	k := &l.boxes[item]
	if which == 1 {
		h := k.h + upright(k.margin) + k.base
		n := Needs{h, h, h, h}
		if s := style(l, item); k.kind != .Lines && s.length[.Min_Height].kind == .Auto && s.length[.Height].kind == .Auto {
			n.bare = upright(k.pad) + upright(k.margin)
			n.auto = n.bare if scrolls(s.word[.Overflow_Y]) else h
		}
		return n
	}
	widths_find(l, item)
	extra := across(k.margin)
	n := Needs{k.least + extra, k.least + extra, k.most + extra, k.least + extra}
	// https://www.w3.org/TR/css-grid-1/#min-size-auto
	if s := style(l, item); k.kind != .Lines && s.length[.Min_Width].kind == .Auto && s.length[.Width].kind == .Auto {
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
	any_fr := false
	for &t in tracks {
		t.base, t.limit = 0, -1 // no limit
		if t.gone {
			t.limit = 0
			continue
		}
		if is_fixed(t.least, room) {
			t.base = max(length(t.least.len, max(room, 0)), 0)
		}
		if is_fixed(t.most, room) {
			t.limit = max(length(t.most.len, max(room, 0)), t.base)
		}
		any_fr |= t.most.kind == .Fr
	}
	// From the items that span least to those that span most. https://www.w3.org/TR/css-grid-1/#algo-content
	first := item_next(l, l.boxes[p.box].first)
	for span := 1; span > 0; {
		further := 0
		for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
			from, count := item_tracks(&l.boxes[item], which)
			if count > span {
				further = min(further, count) if further > 0 else count
			}
			if count != span {
				continue
			}
			needs := item_needs(l, item, which)
			mine := tracks[from:][:count]
			if count == 1 {
				t := &mine[0]
				if !is_fixed(t.least, room) {
					want := needs.least if t.least.kind == .Min_Content else needs.most if t.least.kind == .Max_Content else needs.auto
					if t.least.kind == .Auto && is_fixed(t.most, room) {
						want = max(min(want, t.limit), needs.bare)
					}
					t.base = max(t.base, want)
				}
				if t.most.kind != .Fr && !is_fixed(t.most, room) {
					want := needs.least if t.most.kind == .Min_Content else needs.most
					if t.most.kind == .Fit_Content {
						want = min(want, max(length(t.most.len, max(room, 0)), t.base))
					}
					t.limit = max(t.limit, want)
				}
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
				if !is_fixed(t.least, room) && !t.gone && (!has_fr || t.most.kind == .Fr) {
					grows += 1
					weight += t.most.fr
					want = max(want, needs.most) if t.least.kind == .Max_Content else want
				}
				if !is_fixed(t.most, room) && t.most.kind != .Fr && !t.gone {
					limits += 1
				}
			}
			// https://www.w3.org/TR/css-grid-1/#extra-space
			if more := want - have; more > 0 && grows > 0 {
				for &t in mine {
					if !is_fixed(t.least, room) && !t.gone && (!has_fr || t.most.kind == .Fr) {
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
					if !is_fixed(t.most, room) && !t.gone {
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
		for item := item_next(l, l.boxes[p.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
			from, count := item_tracks(&l.boxes[item], which)
			sum, others := f32(0), gaps_of(a, tracks[from:][:count])
			for t in tracks[from:][:count] {
				if t.most.kind == .Fr {
					sum += t.most.fr
				} else {
					others += t.base
				}
			}
			if sum > 0 {
				fr = max(fr, (item_needs(l, item, which).most - others) / max(sum, 1))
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
	p, ok := plan_open(l, box, -1, -1)
	if !ok {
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
	p := plan_open(l, box, room, inside) or_return
	defer plan_close(l, &p)
	columns, rows := &p.axis[0], &p.axis[1]
	waiting := u32(l.waiting_count)
	fills :: proc "contextless" (word: css.Word) -> bool {
		return word == .Normal || word == .Stretch
	}
	axis_size(l, &p, 0, room, fills(s.word[.Justify_Content]))
	tracks_place(columns, room, s.word[.Justify_Content])
	first := item_next(l, b.first)
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		grid_item_lay(l, &p, item, -1)
	}
	baselines_share(l, &p)
	axis_size(l, &p, 1, -1, false)
	natural := tracks_sum(rows, rows.tracks[:rows.count])
	high := inside
	if inside < 0 { // Then the parts are of what follows without them: https://www.w3.org/TR/css-grid-1/#algo-overview
		high = max(height_limit(l, box, natural + upright(b.pad), height_around) - upright(b.pad), 0)
		rows.gap = length(s.length[.Row_Gap], high)
	}
	axis_size(l, &p, 1, high, fills(s.word[.Align_Content]))
	bottom := tracks_place(rows, high, s.word[.Align_Content])
	bottom = max(bottom, high) if is_known else high
	b.baseline, b.last_line = -1, -1
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		k := &l.boxes[item]
		area_x, area_w := area_of(columns, k, 0)
		area_y, area_h := area_of(rows, k, 1)
		ks := style(l, item)
		is_box := k.kind != .Lines
		vague := is_box && k.vague
		if is_box && (ks.length[.Height].part != 0 || ks.length[.Max_Height].part != 0) && may_repeat(l) {
			grid_item_lay(l, &p, item, area_h)
		}
		// https://www.w3.org/TR/css-grid-1/#alignment
		spare := area_h - k.h - upright(k.margin)
		top, down := is_box && ks.length[.Margin_Top].kind == .Auto, is_box && ks.length[.Margin_Bottom].kind == .Auto
		y := f32(0)
		if top || down {
			y = max(spare, 0) / (2 if top && down else 1) if top else 0
		} else {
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
		if left || right {
			x = max(spare, 0) / (2 if left && right else 1) if left else 0
		} else {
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
	at: [2]int
	spans: [2]int
	for i in 0 ..< 2 {
		line, _ := css.line_read(l.c, rare.lines[which * 2 + i])
		at[i] = -1
		switch {
		case line.spans: spans[i] = max(line.number, 1)
		case line.name.count > 0: at[i] = a.before + line_named(l, p, which, line, i == 1, 0)
		case line.number > 0: at[i] = a.before + line.number - 1
		case line.number < 0: at[i] = a.before + a.explicit + 1 + line.number
		}
	}
	if at[0] >= 0 && spans[1] > 0 {
		at[1] = at[0] + spans[1]
	} else if at[1] >= 0 && spans[0] > 0 {
		at[0] = at[1] - spans[0]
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
		for item := item_next(l, l.boxes[p.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
			k := &l.boxes[item]
			k.base = 0
			if align_of(l, p.box, item) != .Baseline || k.kind != .Lines && style(l, item).length[.Height].part != 0 {
				continue // the height of the row would depend on itself: https://www.w3.org/TR/css-align-3/#baseline-align-self
			}
			row, _ := item_tracks(k, 1)
			line := k.margin[.Top] + (k.baseline if k.baseline >= 0 else k.h)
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
	w := f32(-1)
	if k.kind != .Picture && k.kind != .Control {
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
	lay_alone(l, item, room, w, height_around = high)
	k.vague = l.vague != vague
}
