package edit

import "lib:ipc"
import "lib:text/diff"

/*
What has changed since the text was read or saved, line by line, for the marks beside the numbers. A copy of the file
is kept for that, unless it is large. Comparing is bounded, and for more than a small text it waits for a pause.
*/

SAVED_MOST :: 1024 * 1024 // our choice: bytes of a file that is compared
LINES_MOST :: 40 * 1024 // our choice: and its lines
HUNKS_MOST :: 1024 // our choice: places that differ. There are no marks behind the last one
AT_ONCE    :: 128 * 1024 // our choice: a text of so many bytes is compared for each picture
PAUSE_US   :: 150_000 // our choice: a larger one only once nothing has changed for so long
STEPS_MOST :: 1 << 19 // our choice: some milliseconds

// Lines that are different now
Hunk :: struct {
	line, lines: i32, // of the text. No lines: some are gone in front of that one
	gone:        i32, // of the file
}

Marks_Known :: struct {
	revision: int, // of the text that this is for
	seen:     int, // the one that waits
	due_us:   u64,
	count:    int,
	hunks:    [HUNKS_MOST]Hunk,
}

Mark :: enum u8 {
	None,
	Added,
	Changed,
	Gone, // something was in front of this line
}

g_marks_due_us: u64 // when a text that waits is compared, or 0
@(private="file")
g_lines: [2][LINES_MOST]diff.Line
@(private="file")
g_work: [2 * (2 * LINES_MOST + 3)]i32

// The text is what is in the file now.
saved_keep :: proc "contextless" () {
	g.saved_count = -1
	g.marks.count, g.marks.revision = 0, g.revision
	if g.count <= SAVED_MOST && memory_grow(&g.saved_text, &g.saved_room, max(g.count, 1), 0, SAVED_MOST) {
		g.saved_count = copy(g.saved_text[:g.saved_room], g.text[:g.count])
	}
}

marks_update :: proc "contextless" () {
	m := &g.marks
	if m.revision == g.revision || g.saved_count < 0 {
		return
	}
	if !g.modified {
		m.revision, m.count = g.revision, 0
		return
	}
	if g.count + g.saved_count > AT_ONCE {
		now := ipc.now_us()
		if m.seen != g.revision {
			m.seen, m.due_us = g.revision, now + PAUSE_US
		}
		if now < m.due_us {
			g_marks_due_us = m.due_us if g_marks_due_us == 0 else min(g_marks_due_us, m.due_us)
			return
		}
	}
	m.revision, m.count = g.revision, 0
	if g.count > 2 * SAVED_MOST {
		return
	}
	a, a_ok := diff.text_split(g.saved_text[:g.saved_count], g_lines[0][:])
	b, b_ok := diff.text_split(g.text[:g.count], g_lines[1][:])
	if !a_ok || !b_ok {
		return
	}
	diff.compare(&a, &b, g_work[:diff.work_count(&a, &b)], STEPS_MOST)
	for i, j := 0, 0; i < a.count || j < b.count; {
		gone, new := 0, 0
		for i < a.count && a.lines[i].changed {
			i += 1
			gone += 1
		}
		for j < b.count && b.lines[j].changed {
			j += 1
			new += 1
		}
		if gone > 0 || new > 0 {
			if m.count == len(m.hunks) {
				return
			}
			m.hunks[m.count] = {i32(j - new), i32(new), i32(gone)}
			m.count += 1
			continue
		}
		i += 1
		j += 1
	}
}

// The last hunk that begins at a line or above it, or -1
@(private="file")
hunk_find :: proc "contextless" (line: int) -> int {
	m := &g.marks
	low, high := 0, m.count
	for low < high {
		middle := (low + high) / 2
		if int(m.hunks[middle].line) <= line {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low - 1
}

mark_at :: proc "contextless" (line: int) -> Mark {
	at := hunk_find(line)
	if at < 0 {
		return .None
	}
	h := g.marks.hunks[at]
	into := line - int(h.line)
	switch {
	case h.lines == 0: return .Gone if into == 0 else .None
	case into >= int(h.lines): return .None
	}
	return .Changed if into < int(h.gone) else .Added
}

@(private="file")
hunk_span :: proc "contextless" (h: Hunk) -> (from, to: int) {
	from = line_move(0, int(h.line))
	to = from
	for _ in 0 ..< max(h.lines, 1) {
		to = min(line_end(to) + 1, g.count)
	}
	return
}

hunk_beside :: proc "contextless" (at: int, forward: bool) -> (from, to: int, ok: bool) {
	marks_update()
	line := line_number(at)
	i := hunk_find(line)
	if forward {
		i += 1
	} else if i >= 0 && int(g.marks.hunks[i].line) == line {
		i -= 1
	}
	if i < 0 || i >= g.marks.count {
		return
	}
	from, to = hunk_span(g.marks.hunks[i])
	return from, to, true
}

hunk_around :: proc "contextless" (at: int) -> (from, to: int, ok: bool) {
	marks_update()
	line := line_number(at)
	if mark_at(line) == .None {
		return
	}
	from, to = hunk_span(g.marks.hunks[hunk_find(line)])
	return from, to, true
}