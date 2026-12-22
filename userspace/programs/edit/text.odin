package edit

import "base:intrinsics"
import "lib:proto"

/*
The text: bytes in a row, moved on every edit. That is one short copy even for the largest text, and
everything that reads it stays simple. Every edit goes through replace, which remembers it.
*/

TEXT_MOST :: 4 * 1024 * 1024 // our choice
UNDO_MOST :: 2 * TEXT_MOST // our choice: the largest edit always fits

g_text: [^]u8
g_count: int
g_modified: bool
g_line: struct { // a place whose line number is known; the next one asked for is usually near
	at, number: int,
}

// An edit: `removed` bytes at `at` gave way to `inserted` others. Both follow it in g_undo.
Edit :: struct {
	at, removed, inserted: int,
	group:                 int, // edits that are undone together
	before:                int, // where the edit before it starts, or -1
}

g_undo: [UNDO_MOST]u8
g_undo_end: int
g_undo_last: int // the edit that undo takes back, or -1
g_undo_next: int // the one that redo does again, if it is before the end
g_group: int

// Begins with an empty text.
text_open :: proc "contextless" () {
	g_text = proto.memory_new(TEXT_MOST)
	g_undo_last = -1
}

// Puts `with` in place of the bytes from `from` to `to`. False if there is no room for it. `with`
// must not be a part of the text.
replace :: proc "contextless" (from, to: int, with: string) -> bool {
	if g_count - (to - from) + len(with) > TEXT_MOST {
		status_set("The text would be larger than 4 MiB")
		return false
	}
	if from == to && len(with) == 0 {
		return true
	}
	remember(from, to, with)
	apply(from, to, with)
	return true
}

@(private="file")
apply :: proc "contextless" (from, to: int, with: string) {
	line_number(from) // what is before this place stays as it is
	known_forget(from)
	intrinsics.mem_copy(&g_text[from + len(with)], &g_text[to], g_count - to)
	copy(g_text[from:][:len(with)], with)
	g_count += len(with) - (to - from)
	g_modified = true
	g_top = min(g_top, g_count) // the mouse may ask what is there before it is drawn again
}

@(private="file")
edit_at :: proc "contextless" (at: int) -> Edit {
	return intrinsics.unaligned_load((^Edit)(&g_undo[at]))
}

@(private="file")
remember :: proc "contextless" (from, to: int, with: string) {
	g_undo_end = g_undo_next // what was undone cannot be done again now
	if g_undo_last >= 0 { // typing adds to one edit
		e := edit_at(g_undo_last)
		if e.group == g_group && from == to && from == e.at + e.inserted && g_undo_end + len(with) <= UNDO_MOST {
			e.inserted += len(with)
			intrinsics.unaligned_store((^Edit)(&g_undo[g_undo_last]), e)
			copy(g_undo[g_undo_end:], with)
			g_undo_end += len(with)
			g_undo_next = g_undo_end
			return
		}
	}
	size := size_of(Edit) + to - from + len(with)
	if g_undo_end + size > UNDO_MOST { // forget all, as the oldest are the most
		g_undo_end, g_undo_last = 0, -1
		if size > UNDO_MOST {
			g_undo_next = 0
			return
		}
	}
	intrinsics.unaligned_store((^Edit)(&g_undo[g_undo_end]), Edit{from, to - from, len(with), g_group, g_undo_last})
	copy(g_undo[g_undo_end + size_of(Edit):], g_text[from:to])
	copy(g_undo[g_undo_end + size_of(Edit) + to - from:], with)
	g_undo_last = g_undo_end
	g_undo_end += size
	g_undo_next = g_undo_end
}

// Take back a group of edits, or do it again. They return what is changed now; false: nothing was.
undo :: proc "contextless" () -> (from, to: int, ok: bool) {
	group := edit_at(g_undo_last).group if g_undo_last >= 0 else 0
	for g_undo_last >= 0 {
		e := edit_at(g_undo_last)
		if e.group != group {
			break
		}
		apply(e.at, e.at + e.inserted, string(g_undo[g_undo_last + size_of(Edit):][:e.removed]))
		from, to, ok = e.at, e.at + e.removed, true
		g_undo_next, g_undo_last = g_undo_last, e.before
	}
	return
}

redo :: proc "contextless" () -> (from, to: int, ok: bool) {
	group := edit_at(g_undo_next).group if g_undo_next < g_undo_end else 0
	for g_undo_next < g_undo_end {
		e := edit_at(g_undo_next)
		if e.group != group {
			break
		}
		apply(e.at, e.at + e.removed, string(g_undo[g_undo_next + size_of(Edit) + e.removed:][:e.inserted]))
		from, to, ok = e.at, e.at + e.inserted, true
		g_undo_last = g_undo_next
		g_undo_next += size_of(Edit) + e.removed + e.inserted
	}
	return
}

// -- Places. All are the first byte of a character, or the end of the text --

// The character at a place, and its bytes. A byte that is no UTF-8 is a character by itself.
// https://www.rfc-editor.org/rfc/rfc3629.html#section-3
character :: proc "contextless" (at: int) -> (c: rune, bytes: int) {
	if at >= g_count {
		return 0, 0
	}
	first := g_text[at]
	if first < 0x80 {
		return rune(first), 1
	}
	switch {
	case first & 0xE0 == 0xC0: bytes = 2
	case first & 0xF0 == 0xE0: bytes = 3
	case first & 0xF8 == 0xF0: bytes = 4
	case:                      return 0xFFFD, 1
	}
	if at + bytes > g_count {
		return 0xFFFD, 1
	}
	c = rune(first & (0x7F >> u8(bytes)))
	for byte in g_text[at + 1:][:bytes - 1] {
		if byte & 0xC0 != 0x80 {
			return 0xFFFD, 1
		}
		c = c << 6 | rune(byte & 0x3F)
	}
	@(static, rodata) least := [5]rune{0, 0, 0x80, 0x800, 0x10000}
	if c < least[bytes] || c > 0x10FFFF || (c >= 0xD800 && c < 0xE000) {
		return 0xFFFD, 1
	}
	return
}

next :: proc "contextless" (at: int) -> int {
	_, bytes := character(at)
	return at + bytes
}

previous :: proc "contextless" (at: int) -> int {
	for back in 2 ..= min(4, at) {
		if _, bytes := character(at - back); bytes == back {
			return at - back
		}
	}
	return max(at - 1, 0)
}

// The start of the character that a byte is in: an edit can make one of the bytes around it.
whole :: proc "contextless" (at: int) -> int {
	for back in 1 ..= min(3, at) {
		if _, bytes := character(at - back); bytes > back {
			return at - back
		}
	}
	return at
}

line_start :: proc "contextless" (at: int) -> int {
	at := at
	for at > 0 && g_text[at - 1] != '\n' {
		at -= 1
	}
	return at
}

// Of its line feed, or of the text.
line_end :: proc "contextless" (at: int) -> int {
	at := at
	for at < g_count && g_text[at] != '\n' {
		at += 1
	}
	return at
}

// Counts from 0.
line_number :: proc "contextless" (at: int) -> int {
	for g_line.at < at {
		g_line.number += 1 if g_text[g_line.at] == '\n' else 0
		g_line.at += 1
	}
	for g_line.at > at {
		g_line.at -= 1
		g_line.number -= 1 if g_text[g_line.at] == '\n' else 0
	}
	return g_line.number
}

// The start of the line that is `lines` further down, or up, as far as there are any.
line_move :: proc "contextless" (at, lines: int) -> int {
	at := at
	at = line_start(at)
	for _ in 0 ..< lines {
		end := line_end(at)
		if end == g_count {
			break
		}
		at = end + 1
	}
	for _ in 0 ..< -lines {
		if at == 0 {
			break
		}
		at = line_start(at - 1)
	}
	return at
}

TAB :: 4

column_after :: proc "contextless" (column: int, c: rune) -> int {
	return (column / TAB + 1) * TAB if c == '\t' else column + 1
}

column_of :: proc "contextless" (at: int) -> (column: int) {
	for i := line_start(at); i < at; {
		c, bytes := character(i)
		column = column_after(column, c)
		i += bytes
	}
	return
}

// The place in the line that starts at `start` which covers a column, or its end.
column_find :: proc "contextless" (start, column: int) -> int {
	at, have := start, 0
	for {
		c, bytes := character(at)
		have = column_after(have, c)
		if bytes == 0 || c == '\n' || have > column {
			return at
		}
		at += bytes
	}
}
