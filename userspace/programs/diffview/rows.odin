package diffview

import "lib:diff"
import "lib:fmt"

// What stands in each row, from two texts that were compared. Nothing here knows of a window.

TAB :: 4 // as in edit

Kind :: enum u8 {
	Equal,
	Changed, // side by side: the old line, the new one, or both
	Removed, // unified: the old line. The new one is what stands opposite to it in the other view
	Added, // unified: the new line, and the same
}

NONE :: i32(-1)

Row :: struct {
	lines: [2]i32, // of the old and the new text, from 0, or NONE
	hunk:  i32, // from 1: the one it is in, or else the last one before it; 0 if there is none
	kind:  Kind,
}

// Lines that differ up to the next equal one are a hunk. There have to be as many rows as both texts have lines.
rows_build :: proc "contextless" (old, new: ^diff.Text, rows: []Row, unified: bool) -> (count, hunks: int) {
	i, j := 0, 0
	for i < old.count || j < new.count {
		if i < old.count && j < new.count && !old.lines[i].changed && !new.lines[j].changed {
			rows[count] = {{i32(i), i32(j)}, i32(hunks), .Equal}
			count, i, j = count + 1, i + 1, j + 1
			continue
		}
		removed, added := 0, 0
		for i + removed < old.count && old.lines[i + removed].changed {
			removed += 1
		}
		for j + added < new.count && new.lines[j + added].changed {
			added += 1
		}
		if removed + added == 0 { // `compare` never leaves an equal line without the other
			break
		}
		hunks += 1
		for n in 0 ..< (removed + added if unified else max(removed, added)) {
			kind, at := Kind.Changed, n
			if unified {
				kind, at = (.Removed if n < removed else .Added), (n if n < removed else n - removed)
			}
			rows[count] = {{i32(i + at) if at < removed else NONE, i32(j + at) if at < added else NONE}, i32(hunks), kind}
			count += 1
		}
		i, j = i + removed, j + added
	}
	return
}

// The line that a row shows of the old text (0) or the new one (1), or NONE.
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

// The row of one view that shows what another row does in the other view.
row_find :: proc "contextless" (rows: []Row, wanted: Row) -> int {
	side := 0 if row_line(wanted, 0) != NONE else 1
	for row, i in rows {
		if row_line(row, side) >= wanted.lines[side] {
			return i
		}
	}
	return 0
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
	c, bytes = fmt.utf8_read(line)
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
			if _, count := fmt.utf8_read(line[at:]); count == 0 {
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

// What differs in two lines, once their common start and end are cut off: from `from` to `ends`, in whole characters.
// Not ok if they have nothing in common but blanks, since then all of both differs.
part_differs :: proc "contextless" (old, new: []u8) -> (from: int, ends: [2]int, ok: bool) {
	least := min(len(old), len(new))
	for from < least && old[from] == new[from] {
		from += 1
	}
	for from > 0 && (is_inside(old, from) || is_inside(new, from)) {
		from -= 1
	}
	same := 0
	for same < least - from && old[len(old) - same - 1] == new[len(new) - same - 1] {
		same += 1
	}
	for same > 0 && is_inside(old, len(old) - same) {
		same -= 1
	}
	for part in ([2][]u8{old[:from], old[len(old) - same:]}) {
		for b in part {
			ok |= b > ' '
		}
	}
	return from, {len(old) - same, len(new) - same}, ok
}

// Whether a place is in the middle of a character.
@(private)
is_inside :: proc "contextless" (line: []u8, at: int) -> bool {
	return at < len(line) && line[at] & 0xC0 == 0x80
}
