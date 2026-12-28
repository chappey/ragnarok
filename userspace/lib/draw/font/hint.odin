package font

/*
Fits glyphs to the rows of pixels: what lies on a line that all letters share, and each level stroke,
is moved to whole rows, and the rest follows. Only up and down, so widths and places stay as they are.
All in 1/256 pixel, down from the baseline, at one size.
*/

FLATS_MOST :: 64 // our choice: of one glyph; the rest is left as it is
ONE        :: i32(256)

// A level piece of an outline: it goes right (more than 0) above the inside, and left below it.
@(private)
Flat :: struct {
	y, run: i32,
}

// A line of the font: the edge of flat letters there, that of round ones, which reach over it, and the
// rows for both.
@(private)
Zone :: struct {
	flat, round:       i32,
	flat_to, round_to: i32,
}

Hints :: struct {
	zones:    [4]Zone, // the baseline, the tops of small and of capital letters, and what hangs below
	stroke:   i32, // how thick a level stroke is
	near:     i32, // as far from a zone counts as on it
	flat_run: i32, // shorter ones are no strokes
}

@(private)
Knot :: struct {
	from, to: i32,
}

@(private)
Knots :: struct {
	list:  [FLATS_MOST]Knot, // both rise
	count: int,
}

@(private)
row_nearest :: proc "contextless" (y: i32) -> i32 {
	return (y + ONE / 2) >> 8 << 8
}

@(private)
flat_add :: proc "contextless" (s: ^Scratch, y, run: i32) {
	for &flat in s.flats[:s.flat_count] {
		if flat.y == y && (flat.run > 0) == (run > 0) {
			flat.run += run
			return
		}
	}
	if run != 0 && s.flat_count < FLATS_MOST {
		s.flats[s.flat_count] = {y, run}
		s.flat_count += 1
	}
}

// Leaves out the short ones and sorts the others from the top down.
@(private)
flats_settle :: proc "contextless" (s: ^Scratch, run_least: i32) -> []Flat {
	count := 0
	for flat in s.flats[:s.flat_count] {
		if abs(flat.run) < run_least {
			continue
		}
		at := count
		for ; at > 0 && s.flats[at - 1].y > flat.y; at -= 1 {
			s.flats[at] = s.flats[at - 1]
		}
		s.flats[at] = flat
		count += 1
	}
	return s.flats[:count]
}

// Measures the letters that show best where the lines of a font are.
hints_make :: proc "contextless" (f: ^Font, size: i32, scratch: ^Scratch) -> (h: Hints) {
	edge :: proc "contextless" (f: ^Font, size: i32, s: ^Scratch, letter: rune, bottom: bool) -> i32 {
		if !outline_start(f, glyph_find(f, letter), size, s) || s.count == 0 {
			return 0
		}
		low, high := edges_bounds(s)
		return high.y if bottom else low.y
	}
	lines := [4]struct {
		flat, round: rune,
		bottom:      bool,
	}{{'x', 'o', true}, {'x', 'o', false}, {'H', 'O', false}, {'p', 'g', true}}
	for line, i in lines {
		flat, round := edge(f, size, scratch, line.flat, line.bottom), edge(f, size, scratch, line.round, line.bottom)
		to := row_nearest(flat)
		h.zones[i] = {flat, round, to, to + row_nearest(round - flat)}
	}
	h.near = size * ONE / 80
	h.flat_run = size * ONE / 16
	if outline_start(f, glyph_find(f, 'z'), size, scratch) {
		if flats := flats_settle(scratch, h.flat_run); len(flats) >= 2 {
			h.stroke = flats[1].y - flats[0].y
		}
	}
	return
}

@(private)
zone_find :: proc "contextless" (h: ^Hints, y: i32) -> (to: i32, ok: bool) {
	for z in h.zones {
		if y >= min(z.flat, z.round) - h.near && y <= max(z.flat, z.round) + h.near {
			return z.flat_to if abs(y - z.flat) <= abs(y - z.round) else z.round_to, true
		}
	}
	return
}

// Adds one where it belongs, unless it would turn something upside down.
@(private)
knot_add :: proc "contextless" (k: ^Knots, from, to: i32) {
	at := k.count
	for at > 0 && k.list[at - 1].from >= from {
		at -= 1
	}
	if k.count == len(k.list) || (at > 0 && k.list[at - 1].to > to) || (at < k.count && (k.list[at].to < to || k.list[at].from == from)) {
		return
	}
	copy(k.list[at + 1:], k.list[at:k.count])
	k.list[at] = {from, to}
	k.count += 1
}

// Where a height goes: between two knots in proportion, and beyond the last as far as that one.
@(private)
knots_move :: proc "contextless" (k: ^Knots, y: i32) -> i32 {
	at := 0
	for at < k.count && k.list[at].from <= y {
		at += 1
	}
	if k.count == 0 {
		return y
	}
	if at == 0 || at == k.count {
		knot := k.list[max(at - 1, 0)]
		return y + knot.to - knot.from
	}
	a, b := k.list[at - 1], k.list[at]
	return a.to + i32(i64(y - a.from) * i64(b.to - a.to) / i64(b.from - a.from))
}

// Moves the edges of the outline that is in the scratch.
@(private)
hint :: proc "contextless" (s: ^Scratch, h: ^Hints) {
	k: Knots
	flats := flats_settle(s, h.flat_run)
	// First what is on a zone, then the strokes between, which go where those take them.
	for on_zone in ([2]bool{true, false}) {
		for i := 0; i < len(flats); i += 1 {
			top := flats[i].y
			top_to, top_on := zone_find(h, top)
			if flats[i].run < 0 || i + 1 == len(flats) || flats[i + 1].run > 0 || flats[i + 1].y - top > 2 * h.stroke {
				if on_zone && top_on {
					knot_add(&k, top, top_to)
				}
				continue
			}
			i += 1
			bottom := flats[i].y
			bottom_to, bottom_on := zone_find(h, bottom)
			if (top_on || bottom_on) != on_zone {
				continue
			}
			thick := bottom - top
			if abs(thick - h.stroke) <= h.stroke / 4 {
				thick = h.stroke // all alike
			}
			thick = max(row_nearest(thick), ONE)
			if !on_zone {
				top_to = row_nearest(knots_move(&k, top + (bottom - top) / 2) - thick / 2)
			} else if !top_on {
				top_to = bottom_to - thick
			}
			knot_add(&k, top, top_to)
			knot_add(&k, bottom, top_to + thick)
		}
	}
	for &e in s.edges[:s.count] {
		e.y0, e.y1 = knots_move(&k, e.y0), knots_move(&k, e.y1)
	}
}
