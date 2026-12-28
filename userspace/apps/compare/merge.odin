package compare

import "lib:text/diff"

/*
The changes, and which of them were copied to the other side. The texts themselves stay as they were read: what a side
has now is put together from its own lines and those that it took. So a change is copied and taken back in one step
each, however large it is. Nothing here knows of a window or a file.
*/

UNDO_MOST :: 1 << 16 // our choice: more than anybody types

From :: enum u8 {
	None, // each side has its own lines
	Old, // both have those of the old text
	New,
}

// A change, and the equal lines behind it. The first one is only there for the equal lines before the first change.
Hunk :: struct {
	starts:  [2]i32, // lines, in each text
	counts:  [2]i32,
	from:    From,
	took:    [2]bool, // whether the side had the other one's lines when it was last saved
	toggled: bool, // the equal lines behind it are folded if others are not, or the other way round
}

Merge :: struct {
	texts:   [2]^diff.Text,
	hunks:   []Hunk, // with the one that is no change
	changed: [2]int, // how many are not as they were saved, on each side
	copied:  int, // from either side to the other
	undo:    [UNDO_MOST]i32, // the number of a hunk, and below that a bit for From.New
	done:    int, // steps that were made
	count:   int, // and with those that were taken back, for redo
}

// How many there are, with the one that is no change. Without room for them it only counts.
hunks_make :: proc "contextless" (old, new: ^diff.Text, hunks: []Hunk) -> (count: int) {
	i, j := 0, 0
	for {
		first := [2]i32{i32(i), i32(j)}
		for count > 0 && i < old.count && old.lines[i].changed {
			i += 1
		}
		for count > 0 && j < new.count && new.lines[j].changed {
			j += 1
		}
		if hunks != nil {
			hunks[count] = {starts = first, counts = {i32(i), i32(j)} - first}
		}
		count += 1
		for i < old.count && j < new.count && !old.lines[i].changed && !new.lines[j].changed {
			i, j = i + 1, j + 1
		}
		if i == old.count && j == new.count {
			return
		}
	}
}

merge_begin :: proc "contextless" (m: ^Merge, old, new: ^diff.Text, hunks: []Hunk) {
	m.texts, m.hunks = {old, new}, hunks
	m.changed, m.copied, m.done, m.count = {}, 0, 0, 0
}

// The equal lines behind a hunk: where they start in each text, and how many there are.
equal_lines :: proc "contextless" (m: ^Merge, hunk: int) -> (starts: [2]i32, count: int) {
	h := &m.hunks[hunk]
	starts = h.starts + h.counts
	end := m.hunks[hunk + 1].starts[0] if hunk + 1 < len(m.hunks) else i32(m.texts[0].count)
	return starts, int(end - starts[0])
}

// Whether that side has the lines of the other one there.
@(private)
takes :: proc "contextless" (from: From, side: int) -> bool {
	return from == (.New if side == 0 else .Old)
}

@(private="file")
hunk_set :: proc "contextless" (m: ^Merge, hunk: int, from: From) {
	h := &m.hunks[hunk]
	m.copied += (1 if from != .None else 0) - (1 if h.from != .None else 0)
	for side in 0 ..< 2 {
		was, is := takes(h.from, side) != h.took[side], takes(from, side) != h.took[side]
		m.changed[side] += (1 if is else 0) - (1 if was else 0)
	}
	h.from = from
}

// Gives both sides the lines of one. False if both have the same there already, or there is no such change.
hunk_copy :: proc "contextless" (m: ^Merge, hunk: int, from: From) -> bool {
	if hunk < 1 || hunk >= len(m.hunks) || from == .None || m.hunks[hunk].from != .None {
		return false
	}
	if m.done == UNDO_MOST { // the oldest ones cannot be taken back any more
		copy(m.undo[:], m.undo[UNDO_MOST / 2:])
		m.done -= UNDO_MOST / 2
	}
	m.undo[m.done] = i32(hunk) << 1 | (1 if from == .New else 0)
	m.done += 1
	m.count = m.done
	hunk_set(m, hunk, from)
	return true
}

// Takes the last step back, or makes it again. Returns which hunk that was about.
merge_undo :: proc "contextless" (m: ^Merge) -> (hunk: int, ok: bool) {
	if m.done == 0 {
		return
	}
	m.done -= 1
	hunk = int(m.undo[m.done] >> 1)
	hunk_set(m, hunk, .None)
	return hunk, true
}

merge_redo :: proc "contextless" (m: ^Merge) -> (hunk: int, ok: bool) {
	if m.done == m.count {
		return
	}
	step := m.undo[m.done]
	m.done += 1
	hunk = int(step >> 1)
	hunk_set(m, hunk, .New if step & 1 != 0 else .Old)
	return hunk, true
}

merge_saved :: proc "contextless" (m: ^Merge, side: int) {
	for &h in m.hunks {
		h.took[side] = takes(h.from, side)
	}
	m.changed[side] = 0
}

// The text that a side has, a piece at a time.
Pieces :: struct {
	merge: ^Merge,
	side:  int,
	saved: bool, // as it was last saved, and not as it is now
	at:    int, // twice the number of the hunk, and one more for the equal lines behind it
}

// The next one, which may be empty. False once there is none.
piece_next :: proc "contextless" (p: ^Pieces) -> (bytes: []u8, ok: bool) {
	m := p.merge
	hunk := p.at / 2
	if hunk >= len(m.hunks) {
		return
	}
	h := &m.hunks[hunk]
	side := p.side
	first, count := h.starts[side], int(h.counts[side])
	if p.at % 2 == 1 {
		starts: [2]i32
		starts, count = equal_lines(m, hunk)
		first = starts[side]
	} else if h.took[side] if p.saved else takes(h.from, side) {
		side = 1 - side
		first, count = h.starts[side], int(h.counts[side])
	}
	p.at += 1
	t := m.texts[side]
	return t.bytes[line_start(t, int(first)):line_start(t, int(first) + count)], true
}

@(private)
line_start :: proc "contextless" (t: ^diff.Text, line: int) -> int {
	return int(t.lines[line].start) if line < t.count else len(t.bytes)
}

// Fills a buffer with what comes next. `rest` is what is left of the last piece. Empty at the end.
pieces_read :: proc "contextless" (p: ^Pieces, rest: ^[]u8, into: []u8) -> (count: int) {
	for count < len(into) {
		if len(rest^) == 0 {
			rest^ = piece_next(p) or_break
			continue
		}
		n := copy(into[count:], rest^)
		rest^ = rest[n:]
		count += n
	}
	return
}
