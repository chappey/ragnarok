package edit

import "lib:dsa"
import "lib:ipc"
import "lib:ui/keys"

/*
What is selected: ranges of the text in order, none over another, and one of them the primary one, which the view
follows. A range is from one character to another, with both, and the cursor is on its head. In insert mode it is
from one place between characters to another, and what is typed goes in at the head.
*/

RANGES_MOST :: 4096 // our choice

Range :: struct {
	anchor, head: int,
	column:       int, // where moving up and down wants to be, or -1: where the head is
}

Selections :: struct {
	ranges:         [RANGES_MOST]Range,
	count, primary: int, // There is always one
}

// Those of the text that `g` is: in the view with the keys, or what was kept of a text that is not there.
selections :: proc "contextless" () -> ^Selections {
	return &v.selections if v.b == g else &g.kept
}

ranges :: proc "contextless" () -> []Range {
	s := selections()
	return s.ranges[:s.count]
}

primary :: proc "contextless" () -> ^Range {
	s := selections()
	return &s.ranges[s.primary]
}

are_gaps :: proc "contextless" () -> bool {
	return v.b == g && (g_mode == .Insert || g_classic)
}

selections_copy :: proc "contextless" (to, from: ^Selections) {
	copy(to.ranges[:from.count], from.ranges[:from.count])
	to.count, to.primary = from.count, from.primary
}

// Only this one
selection_set :: proc "contextless" (anchor, head: int) {
	s := selections()
	s.ranges[0] = {anchor, head, -1}
	s.count, s.primary = 1, 0
	selections_fix(s)
}

// The bytes of a range, up to but without `to`.
span :: proc "contextless" (r: Range) -> (from, to: int) {
	from, to = min(r.anchor, r.head), max(r.anchor, r.head)
	return from, to if are_gaps() else next(to)
}

// The same as span, for the primary one.
selected :: proc "contextless" () -> (from, to: int) {
	return span(primary()^)
}

// The range with these bytes, its head on the last of its characters, or on the first if it goes back.
range_of :: proc "contextless" (from, to: int, back := false) -> Range {
	last := to if are_gaps() else max(previous(to), from)
	return {last, from, -1} if back else {from, last, -1}
}

// What a range of insert mode is in normal mode.
range_closed :: proc "contextless" (r: Range) -> Range {
	switch {
	case r.head < r.anchor: return {previous(r.anchor), r.head, -1}
	case r.head > r.anchor: return {r.anchor, previous(r.head), -1}
	}
	return {r.head, r.head, -1}
}

// Puts the ranges in order, and makes one of those that meet.
selections_fix :: proc "contextless" (s: ^Selections) {
	if s.count == 0 {
		s.ranges[0], s.count = {0, 0, -1}, 1
	}
	s.primary = clamp(s.primary, 0, s.count - 1)
	gaps := &v.selections == s && are_gaps()
	sorted := true
	for &r, i in s.ranges[:s.count] {
		anchor, head := r.anchor, r.head
		r.anchor, r.head = whole(clamp(anchor, 0, g.count)), whole(clamp(head, 0, g.count))
		if r.head != head {
			r.column = -1
		}
		sorted &&= i == 0 || range_before(&s.ranges[i - 1], &r)
	}
	chosen := s.ranges[s.primary].head
	if !sorted {
		dsa.sort(s.ranges[:s.count], range_before)
	}
	count := 1
	s.primary = 0
	for r in s.ranges[:s.count] {
		last := &s.ranges[count - 1]
		from, to := min(r.anchor, r.head), max(r.anchor, r.head)
		last_from, last_to := min(last.anchor, last.head), max(last.anchor, last.head)
		joined := r.head == last.head || (from < last_to if gaps else from <= last_to)
		if joined { // also the first one, with itself
			if to > last_to || from < last_from {
				to, from = max(to, last_to), min(from, last_from)
				last^ = {to, from, -1} if last.head < last.anchor else {from, to, -1}
			}
		} else {
			s.ranges[count] = r
			count += 1
		}
		if r.head == chosen {
			s.primary = count - 1
		}
	}
	s.count = count
}

@(private="file")
range_before :: proc "contextless" (a, b: ^Range) -> bool {
	from, other := min(a.anchor, a.head), min(b.anchor, b.head)
	if from != other {
		return from < other
	}
	to, other_to := max(a.anchor, a.head), max(b.anchor, b.head)
	return to < other_to if to != other_to else a.head < b.head
}

// -- New selections, put together in g_edit.fresh --

fresh_begin :: proc "contextless" () {
	g_edit.fresh.count, g_edit.fresh.primary = 0, 0
}

// False if there is no room for more.
fresh_add :: proc "contextless" (r: Range, is_primary := false) -> bool {
	s := &g_edit.fresh
	if s.count == len(s.ranges) {
		status_set("Only the first 4096 are selected")
		return false
	}
	if is_primary {
		s.primary = s.count
	}
	s.ranges[s.count] = r
	s.count += 1
	return true
}

// Makes them the selections, if there are any.
fresh_take :: proc "contextless" () -> bool {
	if g_edit.fresh.count == 0 {
		return false
	}
	selections_copy(selections(), &g_edit.fresh)
	selections_fix(selections())
	return true
}

is_primary :: proc "contextless" (index: int) -> bool {
	return selections().primary == index
}

// For loops over ranges, each of which may take long
Patience :: struct {
	end_us: u64,
	count:  int,
}

patience :: proc "contextless" (us := SEARCH_US) -> Patience {
	return {end_us = ipc.now_us() + us}
}

is_late :: proc "contextless" (p: ^Patience, every := 32) -> bool {
	p.count += 1
	if p.count % every == 0 && ipc.now_us() > p.end_us {
		status_set(TOO_LONG)
		return true
	}
	return false
}

TOO_LONG :: "That takes too long"

// -- Moving --

// Puts the cursor of a range there. It is that one character then, unless moving extends it.
range_move :: proc "contextless" (r: ^Range, to: int) {
	r.head = clamp(to, 0, g.count)
	r.column = -1
	if g_mode != .Select {
		r.anchor = r.head
	}
}

// From the one place to the other, or on from where the selection began.
range_reach :: proc "contextless" (r: ^Range, from, to: int) {
	if g_mode != .Select {
		r.anchor = min(from, g.count)
	}
	r.head, r.column = clamp(to, 0, g.count), -1
}

// Moves all cursors as a key says, if it is one of those.
cursors_move :: proc "contextless" (pressed: keys.Key, times: int) -> bool {
	p := patience()
	for &r in ranges() {
		if is_late(&p) {
			break
		}
		switch pressed {
		case 'h', keys.LEFT:
			at := r.head
			for _ in 0 ..< min(times, at) {
				at = previous(at)
			}
			range_move(&r, at)
		case 'l', keys.RIGHT:
			at := r.head
			for _ in 0 ..< min(times, g.count - at) {
				at = next(at)
			}
			range_move(&r, at)
		case 'j', keys.DOWN:  range_rows(&r, times)
		case 'k', keys.UP:    range_rows(&r, -times)
		case keys.HOME:       range_move(&r, line_start(r.head))
		case keys.END:        range_move(&r, line_end(r.head) if are_gaps() else line_last(r.head))
		case 'w', 'W', 'e', 'E':
			for _ in 0 ..< times {
				if was := r; !word_next(&r, pressed == 'e' || pressed == 'E', pressed < 'a') || r == was {
					break
				}
			}
		case 'b', 'B':
			for _ in 0 ..< times {
				if was := r; !word_previous(&r, pressed < 'a') || r == was {
					break
				}
			}
		case 'x':
			for _ in 0 ..< times {
				line_reach(&r)
			}
		case 'X':
			from, to := span(r)
			r = range_of(line_start(from), min(line_end(max(previous(to), from)) + 1, g.count))
		case ';': r.anchor = r.head
		case keys.ALT | ';': r.anchor, r.head, r.column = r.head, r.anchor, -1
		case keys.ALT | ':':
			if r.head < r.anchor {
				r.anchor, r.head, r.column = r.head, r.anchor, -1
			}
		case '_':
			from, to := span(r)
			for from < to && class(from) <= .Line {
				from = next(from)
			}
			for to > from && class(previous(to)) <= .Line {
				to = previous(to)
			}
			r = range_of(from, to, r.head < r.anchor)
		case: return false
		}
	}
	selections_fix(selections())
	return true
}

// Down, or up. The column stays, as far as the rows are long enough.
range_rows :: proc "contextless" (r: ^Range, rows: int) {
	start := row_start(r.head)
	if r.column < 0 {
		r.column = row_column(start, r.head)
	}
	column := r.column
	to := row_move(start, rows)
	if to == start && rows != 0 {
		return
	}
	range_move(r, row_find(to, column))
	r.column = column
}

// Whole lines; one more if it is whole lines already.
@(private="file")
line_reach :: proc "contextless" (r: ^Range) {
	from, to := span(r^)
	start := line_start(from)
	end := min(line_end(max(previous(to), from)) + 1, g.count)
	if from == start && to == end {
		end = min(line_end(end) + 1, g.count)
	}
	r^ = range_of(start, end)
}

Class :: enum u8 {
	Space,
	Line,
	Word,
	Sign,
}

class :: proc "contextless" (at: int, long := false) -> Class {
	c, _ := character(at)
	return class_of(c, long)
}

// A long word goes up to the next space.
class_of :: proc "contextless" (c: rune, long := false) -> Class {
	switch c {
	case '\n', 0:                                     return .Line
	case ' ', '\t', '\r':                             return .Space
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':  return .Word
	}
	return .Word if c >= 0x80 || long else .Sign
}

// Selects as Helix does: from the cursor, or from the next character if a word ends there, to just
// before the next word, or to the end of this one.
@(private="file")
word_next :: proc "contextless" (r: ^Range, to_end, long: bool) -> bool {
	from := r.head
	ends :: proc "contextless" (at: int, to_end, long: bool) -> bool {
		a, b := class(at, long), class(next(at), long)
		return a != b && (a != .Space && a != .Line if to_end else b != .Space)
	}
	if from >= g.count {
		return false
	}
	if ends(from, to_end, long) {
		from = next(from)
	}
	for from < g.count && class(from) == .Line {
		from = next(from)
	}
	at := from
	for at < g.count && !ends(at, to_end, long) {
		at = next(at)
	}
	range_reach(r, from, at)
	return true
}

@(private="file")
word_previous :: proc "contextless" (r: ^Range, long: bool) -> bool {
	from := r.head
	if from == 0 {
		return false
	}
	if is_word_start(from, long) {
		from = previous(from)
	}
	for from > 0 && class(from) == .Line {
		from = previous(from)
	}
	range_reach(r, from, word_start(from, long))
	return true
}

@(private="file")
is_word_start :: proc "contextless" (at: int, long: bool) -> bool {
	a, b := class(previous(at), long), class(at, long)
	return at == 0 || (a != b && b != .Space && b != .Line)
}

// The start of the word that a place is in or behind.
word_start :: proc "contextless" (at: int, long: bool) -> int {
	at := at
	for !is_word_start(at, long) {
		at = previous(at)
	}
	return at
}

// The last character of a line, before its line feed.
line_last :: proc "contextless" (at: int) -> int {
	start, end := line_start(at), line_end(at)
	return previous(end) if end > start else end
}

// The first character of a line that is no space.
text_start :: proc "contextless" (at: int) -> int {
	at := at
	at = line_start(at)
	for class(at) == .Space {
		at += 1
	}
	return at
}

// All cursors to a place of their own line, as `where_to` finds it.
cursors_to :: proc "contextless" (where_to: proc "contextless" (at: int) -> int) {
	p := patience()
	for &r in ranges() {
		if is_late(&p) {
			break
		}
		range_move(&r, where_to(r.head))
	}
	selections_fix(selections())
}

// The primary cursor to a place, and no others.
cursor_go :: proc "contextless" (to: int) {
	r := primary()^
	range_move(&r, to)
	selection_set(r.anchor, r.head)
}

// -- Many of them --

// Copies each range to the next lines that are long enough, or to the ones before.
ranges_repeat :: proc "contextless" (up: bool, times: int) {
	fresh_begin()
	p := patience()
	copies: for r, i in ranges() {
		fresh_add(r, is_primary(i)) or_break
		anchor, head := column_of(r.anchor), column_of(r.head)
		first, last := min(r.anchor, r.head), max(r.anchor, r.head)
		height := line_number(last) - line_number(first)
		line := line_start(first)
		for left := times; left > 0; {
			if is_late(&p, 1) {
				break copies
			}
			to := line_move(line, -(height + 1) if up else height + 1)
			if to == line || (!up && line_number(to) - line_number(line) < height + 1) {
				break
			}
			if up && line_number(line) - line_number(to) < height + 1 {
				break
			}
			line = to
			end := line_move(line, height)
			a := column_find(line if r.anchor == first else end, anchor)
			h := column_find(line if r.head == first else end, head)
			// Their line has to be so long
			if column_of(a) != anchor || column_of(h) != head || is_beyond(a, r.anchor) || is_beyond(h, r.head) {
				continue
			}
			fresh_add({a, h, -1}, is_primary(i)) or_break copies
			left -= 1
		}
	}
	fresh_take()
}

// Whether a place is at the end of its line, and the one it is made after is not
@(private="file")
is_beyond :: proc "contextless" (at, like: int) -> bool {
	return class(at) == .Line && class(like) != .Line
}

range_primary_only :: proc "contextless" () {
	r := primary()^
	s := selections()
	s.ranges[0], s.count, s.primary = r, 1, 0
}

range_primary_remove :: proc "contextless" () {
	s := selections()
	if s.count == 1 {
		status_set("There is only one selection")
		return
	}
	copy(s.ranges[s.primary:], s.ranges[s.primary + 1:s.count])
	s.count -= 1
	s.primary = min(s.primary, s.count - 1)
}

primary_rotate :: proc "contextless" (by: int) {
	s := selections()
	s.primary = ((s.primary + by) % s.count + s.count) % s.count
}

// Makes each line that is selected a range of its own.
ranges_split_lines :: proc "contextless" () {
	fresh_begin()
	split: for r in ranges() {
		from, to := span(r)
		for from < to {
			end := min(line_end(from), to)
			if end > from {
				fresh_add(range_of(from, end, r.head < r.anchor)) or_break split
			} else if to - from <= 1 && from == min(r.anchor, r.head) {
				fresh_add(r) or_break split // nothing but a line feed
			}
			from = end + 1
		}
		if from == to && r.anchor == r.head && to == g.count && g_edit.fresh.count == 0 {
			fresh_add(r) or_break split
		}
	}
	fresh_take()
}