package compare

import "lib:text/diff"
import "lib:text/utf8"

// What stands in each row, from two texts that were compared. Nothing here knows of a window.

TAB        :: 4 // as in edit
FOLD_LEAST :: 4 // our choice: fewer lines are not worth a row that stands for them

Kind :: enum u8 {
	Equal,
	Changed, // side by side: the old line, the new one, or both
	Removed, // unified: the old line. The new one is what stands opposite to it in the other view
	Added, // unified: the new line, and the same
	Copied, // both sides have this line of one of the texts now. NONE twice: both have nothing there
	Folded, // equal lines that are not shown, from these on
}

NONE :: i32(-1)

Row :: struct {
	lines: [2]i32, // of the old and the new text, from 0, or NONE
	hunk:  i32, // the one it is in, or else the last one before it; 0 if there is none
	count: i32, // of the lines, if Folded
	kind:  Kind,
}

// What the window shows. There have to be as many rows as both texts have lines.
rows_build :: proc "contextless" (m: ^Merge, rows: []Row, unified, folds: bool) -> (count: int) {
	for &h, hunk in m.hunks {
		number := i32(hunk)
		removed, added := int(h.counts[0]), int(h.counts[1])
		switch h.from {
		case .None:
			for n in 0 ..< (removed + added if unified else max(removed, added)) {
				kind, at := Kind.Changed, i32(n)
				if unified {
					kind, at = (.Removed if n < removed else .Added), i32(n if n < removed else n - removed)
				}
				lines := [2]i32{h.starts[0] + at if int(at) < removed else NONE, h.starts[1] + at if int(at) < added else NONE}
				rows[count] = {lines = lines, hunk = number, kind = kind}
				count += 1
			}
		case .Old, .New:
			side := 0 if h.from == .Old else 1
			for n in 0 ..< max(h.counts[side], 1) { // one even if there is no line, to be seen
				lines := [2]i32{NONE, NONE}
				if n < h.counts[side] {
					lines[side] = h.starts[side] + n
				}
				rows[count] = {lines = lines, hunk = number, kind = .Copied}
				count += 1
			}
		}

		starts, equal := equal_lines(m, hunk)
		before := diff.CONTEXT if hunk > 0 else 0 // that stay in sight beside the changes
		after := diff.CONTEXT if hunk + 1 < len(m.hunks) else 0
		folded := equal - before - after
		if folds == h.toggled || folded < FOLD_LEAST {
			before, folded = equal, 0
		}
		for n := 0; n < equal; {
			at := i32(n)
			row := Row{lines = starts + at, hunk = number, kind = .Equal}
			if n == before {
				row.kind, row.count = .Folded, i32(folded)
				n += folded
			} else {
				n += 1
			}
			rows[count] = row
			count += 1
		}
	}
	return
}

// Whether the equal lines behind a hunk are too few to be folded.
fold_is_small :: proc "contextless" (m: ^Merge, hunk: int) -> bool {
	_, count := equal_lines(m, hunk)
	return count - (diff.CONTEXT if hunk > 0 else 0) - (diff.CONTEXT if hunk + 1 < len(m.hunks) else 0) < FOLD_LEAST
}

is_changed :: proc "contextless" (row: Row) -> bool {
	return row.kind != .Equal && row.kind != .Folded
}

// The line that a row has of the old text (0) or the new one (1), or NONE.
row_line :: proc "contextless" (row: Row, side: int) -> i32 {
	return NONE if row.kind == (.Added if side == 0 else .Removed) else row.lines[side]
}

// The first row of a hunk, or `len(rows)`
hunk_find :: proc "contextless" (rows: []Row, hunk: int) -> int {
	low, high := 0, len(rows)
	for low < high {
		middle := (low + high) / 2
		if int(rows[middle].hunk) < hunk {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

// The row that shows what another one did before the rows were made anew.
row_find :: proc "contextless" (rows: []Row, wanted: Row) -> int {
	first := hunk_find(rows, int(wanted.hunk))
	side := 0 if row_line(wanted, 0) != NONE else 1
	for row, i in rows[first:] {
		if row.hunk != wanted.hunk {
			return max(first + i - 1, 0)
		}
		if is_changed(row) != is_changed(wanted) && is_changed(row) {
			continue
		}
		if row.kind == .Copied || wanted.kind == .Copied || row_line(row, side) + max(row.count - 1, 0) >= wanted.lines[side] {
			return first + i
		}
	}
	return max(len(rows) - 1, 0)
}
// -- Lines --

End :: enum u8 {
	Newline,
	Return, // and a newline
	Nothing, // the text ends there
}

end_text :: proc "contextless" (end: End) -> string {
	switch end {
	case .Newline: return "LF"
	case .Return:  return "CRLF"
	case .Nothing: return "no newline"
	}
	return ""
}

line_get :: proc "contextless" (t: ^diff.Text, number: i32) -> (line: []u8, end: End) {
	number := int(number)
	to := int(t.lines[number + 1].start) if number + 1 < t.count else len(t.bytes)
	return line_cut(t.bytes[t.lines[number].start:to])
}

// Takes the end off a line.
line_cut :: proc "contextless" (whole: []u8) -> (line: []u8, end: End) {
	count := len(whole)
	if count == 0 || whole[count - 1] != '\n' {
		return whole, .Nothing
	}
	if count > 1 && whole[count - 2] == '\r' {
		return whole[:count - 2], .Return
	}
	return whole[:count - 1], .Newline
}

// The next character of a line, the column behind it, and its bytes: 0 at the end.
character_next :: proc "contextless" (line: []u8, column: int) -> (c: rune, after, bytes: int) {
	if len(line) == 0 {
		return 0, column, 0
	}
	c, bytes = utf8.decode_rune(line)
	if bytes == 0 {
		return 0, column + 1, 1
	}
	return c, (column / TAB + 1) * TAB if c == '\t' else column + 1, bytes
}

Text_Error :: enum u8 {
	None,
	Binary,
	Not_Utf8,
}

Measure :: struct {
	lines:   int,
	columns: int, // of the longest one
	ends:    bit_set[End; u8], // that there are
}

// Whether something is a text that can be shown, and how large it is.
text_measure :: proc "contextless" (bytes: []u8) -> (m: Measure, error: Text_Error) {
	for b in bytes {
		if b == 0 {
			return {}, .Binary
		}
	}
	for start := 0; start < len(bytes); {
		end := start
		for end < len(bytes) && bytes[end] != '\n' {
			end += 1
		}
		end = min(end + 1, len(bytes))
		line, kind := line_cut(bytes[start:end])
		column := 0
		for at := 0; at < len(line); {
			if _, count := utf8.decode_rune(line[at:]); count == 0 {
				return {}, .Not_Utf8
			}
			_, after, count := character_next(line[at:], column)
			column, at = after, at + count
		}
		m.lines += 1
		m.columns = max(m.columns, column)
		m.ends += {kind}
		start = end
	}
	return
}

// Whether a place is in the middle of a character.
@(private)
is_inside :: proc "contextless" (line: []u8, at: int) -> bool {
	return at < len(line) && line[at] & 0xC0 == 0x80
}
