#+vet !unused-procedures
package lib_formulas

import "lib:checksum"

/*
One formula can read all cells of a sheet hundreds of times, and nobody can wait for that. So whoever has the cells may stop
a formula within a range, and evaluates it again later: what each of its ranges came to, and how far it was in the last one,
is kept in a list. The same formula meets its ranges in the same order as long as nothing that it reads changes, so it comes
back to where it was with only the text to be read again.

It also keeps how far totals of ranges were, for all formulas of a sheet. A running total, such as SUM(A$1:A7) below
SUM(A$1:A6), goes on from there. As it adds the same numbers in the same order, the result is the same to the last bit.
*/

STEPS_MOST    :: FORMULA_MOST / 4 // "A:A," is the shortest range
SMALL_RANGE   :: 16 // cells. Our choice, as the next ones: so few are never stopped
PREFIXES_MOST :: 16 // tables with a running total each, side by side
MADE_MOST     :: 128 * 1024 // bytes of texts that CONCAT makes of ranges, in one formula

@(private)
Range_Step :: struct {
	is_begun, is_done: bool,
	walk:              Walk,
	totals:            Totals, // of all before it in the same function, too
	found, blanks:     int,
	at:                Cell, // where it was found
	text_first, text_count: int, // in `made`
	// Of a median, which goes through its ranges again and again
	low, high:         u64,
	part, below:       int,
	upper:             f64,
	has_upper:         bool,
}

// The totals of a range that begins there
@(private)
Prefix :: struct {
	is_there: bool,
	area:     Area,
	totals:   Totals,
	used:     u32, // the last time
}

Progress :: struct {
	steps:      [STEPS_MOST]Range_Step,
	count:      int, // that were begun
	at:         int, // in this evaluation
	made:       [MADE_MOST]u8,
	made_count: int,
	prefixes:   [PREFIXES_MOST]Prefix,
	clock:      u32,
}

// For another formula, or the same one after something that it reads has changed
progress_clear :: proc "contextless" (g: ^Progress) {
	g.count, g.at, g.made_count = 0, 0, 0
}

// After any cell has changed
prefixes_clear :: proc "contextless" (g: ^Progress) {
	for &prefix in g.prefixes {
		prefix.is_there, prefix.used = false, 0
	}
}

// The longest beginning of a range that is known, or the one that was not used for the longest time
@(private="file")
prefix_find :: proc "contextless" (g: ^Progress, r: Area) -> (best: ^Prefix, ok: bool) {
	oldest := &g.prefixes[0]
	for &prefix in g.prefixes {
		p := &prefix.area
		if prefix.is_there && p.tab == r.tab && p.first == r.first && p.last.column == r.last.column && p.last.row <= r.last.row {
			best = &prefix if best == nil || p.last.row > best.area.last.row else best
		}
		oldest = &prefix if prefix.used < oldest.used else oldest
	}
	return best if best != nil else oldest, best != nil
}

// Where to keep how far a range is, or nil if it is read to its end at once.
@(private)
step_take :: proc "contextless" (p: ^Parser, r: Range, always := false) -> ^Range_Step {
	g := p.cells.progress
	columns, rows := range_size(r)
	if g == nil || g.at == STEPS_MOST || !always && columns * rows <= SMALL_RANGE {
		return nil
	}
	step := &g.steps[g.at]
	g.at += 1
	if g.at > g.count {
		g.count = g.at
		step^ = {}
	}
	return step
}

// The next cell of a range, where it may stop if there is a step. `p.cells.stopped` tells that from the end.
@(private)
step_next :: proc "contextless" (p: ^Parser, r: Area, walk: ^Walk, step: ^Range_Step) -> (value: Value, at: Cell, ok: bool) {
	p.cells.can_stop = step != nil
	value, at, ok = p.cells->next(r, walk)
	p.cells.can_stop = false
	return
}

// Adds a range to totals. False if it was stopped.
@(private)
range_add :: proc "contextless" (p: ^Parser, t: ^Totals, r: Area, is_first: bool) -> bool {
	step := step_take(p, r)
	if step == nil {
		walk: Walk
		for cell in step_next(p, r, &walk, nil) {
			total_add(t, cell, in_range = true)
		}
		return true
	}
	if !step.is_done {
		if !step.is_begun {
			step.is_begun, step.totals = true, t^
			if is_first {
				if prefix, ok := prefix_find(p.cells.progress, r); ok {
					step.totals = prefix.totals
					step.walk = {{r.first.column, prefix.area.last.row + 1}, true}
				}
			}
		}
		for cell in step_next(p, r, &step.walk, step) {
			total_add(&step.totals, cell, in_range = true)
		}
		if p.cells.stopped {
			return false
		}
		step.is_done = true
		if is_first {
			g := p.cells.progress
			g.clock += 1
			prefix, _ := prefix_find(g, r)
			prefix^ = {true, r, step.totals, g.clock}
		}
	}
	t^ = step.totals
	return true
}

// -- Looking up --

// Whether a search for that finds this cell
lookup_equal :: proc "contextless" (wanted, cell: Value) -> bool {
	return condition_test({.Equal, wanted}, cell)
}

// A number that is the same for all cells that one search can find, but for numbers: these can be found by one more or
// less, too, as numbers that differ in the last digits are equal. False for what nothing finds.
lookup_key :: proc "contextless" (v: Value) -> (key: u64, is_number, ok: bool) {
	switch v.kind {
	case .Number, .Blank:
		return transmute(u64)(v.number + 0) >> 8 | 1 << 62, true, true // no -0. 256 neighbors are far more than 1e-15
	case .Boolean: return 1 if v.number != 0 else 2, false, true
	case .Text:
		key = checksum.FNV64
		for i in 0 ..< len(v.text) {
			key = (key ~ u64(folded(v.text, i))) * checksum.FNV64_PRIME
		}
		return key >> 2 | 1 << 61, false, true
	case .Range, .Error:
	}
	return
}