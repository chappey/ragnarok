package edit

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"

/*
The text: bytes in a row, moved on every edit. That is one short copy even for the largest text, and
everything that reads it stays simple. Every edit goes through replace, which remembers it.
*/

TEXT_MOST :: 4 * 1024 * 1024 // our choice
UNDO_MOST :: 2 * TEXT_MOST + 4096 // our choice: the largest edit always fits
ROOM_LEAST :: 64 * 1024 // our choice: of a text, and of its undo log
HELD_MOST :: 72 * 1024 * 1024 // our choice: all texts and logs together, of the 128 MiB that a task has

g_held: int // bytes

// An edit: `removed` bytes at `at` gave way to `inserted` others. Both follow it in g.undo.
Edit :: struct {
	at, removed, inserted: int,
	group:                 int, // edits that are undone together
	before:                int, // where the edit before it starts, or -1
}

// Begins with an empty text.
text_open :: proc "contextless" () {
	text_grow(0)
	g.undo_last = -1
}

text_close :: proc "contextless" () {
	if g.text != nil {
		ipc.memory_free(g.text, g.room)
	}
	if g.undo != nil {
		ipc.memory_free(raw_data(g.undo), len(g.undo))
	}
	g_held -= g.room + len(g.undo)
	g.text, g.room, g.undo = nil, 0, nil
}

// How large something becomes that has to hold `bytes`: twice what it was, so that this is seldom. 0: that is too much.
@(private="file")
grown :: proc "contextless" (was, bytes, most: int) -> int {
	for size in ([2]int{min(max(was * 2, bytes, ROOM_LEAST), most), bytes}) {
		if size >= bytes && size <= most && g_held - was + size <= HELD_MOST {
			return size
		}
	}
	return 0
}

@(private="file")
text_grow :: proc "contextless" (bytes: int) -> bool {
	if g.text != nil && bytes <= g.room {
		return true
	}
	size := grown(g.room, bytes, TEXT_MOST)
	if size == 0 {
		return false
	}
	text := ipc.memory_new(size)
	if g.text != nil {
		intrinsics.mem_copy_non_overlapping(text, g.text, g.count)
		ipc.memory_free(g.text, g.room)
	}
	g_held += size - g.room
	g.text, g.room = text, size
	return true
}

@(private="file")
undo_grow :: proc "contextless" (bytes: int) -> bool {
	if bytes <= len(g.undo) {
		return true
	}
	size := grown(len(g.undo), bytes, UNDO_MOST)
	if size == 0 {
		return false
	}
	log := ipc.memory_new(size)[:size]
	copy(log, g.undo[:min(g.undo_end, len(g.undo))])
	if g.undo != nil {
		ipc.memory_free(raw_data(g.undo), len(g.undo))
	}
	g_held += size - len(g.undo)
	g.undo = log
	return true
}

// Puts `with` in place of the bytes from `from` to `to`. False if there is no room for it. `with`
// must not be a part of the text.
replace :: proc "contextless" (from, to: int, with: string) -> bool {
	if g.count - (to - from) + len(with) > TEXT_MOST {
		status_set("The text would be larger than 4 MiB")
		return false
	}
	if from == to && len(with) == 0 {
		return true
	}
	if !text_grow(g.count - (to - from) + len(with)) {
		status_set("There is no room: close another file first")
		return false
	}
	remember(from, to, with)
	apply(from, to, with)
	return true
}

@(private="file")
apply :: proc "contextless" (from, to: int, with: string) {
	line_number(from) // what is before this place stays as it is
	known_forget(from)
	intrinsics.mem_copy(&g.text[from + len(with)], &g.text[to], g.count - to)
	copy(g.text[from:][:len(with)], with)
	g.count += len(with) - (to - from)
	g.modified = true
	g.top = min(g.top, g.count) // the mouse may ask what is there before it is drawn again
}

@(private="file")
edit_at :: proc "contextless" (at: int) -> Edit {
	return intrinsics.unaligned_load((^Edit)(&g.undo[at]))
}

@(private="file")
remember :: proc "contextless" (from, to: int, with: string) {
	g.undo_end = g.undo_next // what was undone cannot be done again now
	if g.undo_last >= 0 { // typing adds to one edit
		e := edit_at(g.undo_last)
		if e.group == g.group && from == to && from == e.at + e.inserted && undo_grow(g.undo_end + len(with)) {
			e.inserted += len(with)
			intrinsics.unaligned_store((^Edit)(&g.undo[g.undo_last]), e)
			copy(g.undo[g.undo_end:], with)
			g.undo_end += len(with)
			g.undo_next = g.undo_end
			return
		}
	}
	size := size_of(Edit) + to - from + len(with)
	if !undo_grow(g.undo_end + size) { // forget all, as the oldest are the most
		g.undo_end, g.undo_last = 0, -1
		if !undo_grow(size) {
			g.undo_next = 0
			return
		}
	}
	intrinsics.unaligned_store((^Edit)(&g.undo[g.undo_end]), Edit{from, to - from, len(with), g.group, g.undo_last})
	copy(g.undo[g.undo_end + size_of(Edit):], g.text[from:to])
	copy(g.undo[g.undo_end + size_of(Edit) + to - from:], with)
	g.undo_last = g.undo_end
	g.undo_end += size
	g.undo_next = g.undo_end
}

// Take back a group of edits, or do it again. They return what is changed now; false: nothing was.
undo :: proc "contextless" () -> (from, to: int, ok: bool) {
	group := edit_at(g.undo_last).group if g.undo_last >= 0 else 0
	for g.undo_last >= 0 {
		e := edit_at(g.undo_last)
		if e.group != group {
			break
		}
		apply(e.at, e.at + e.inserted, string(g.undo[g.undo_last + size_of(Edit):][:e.removed]))
		from, to, ok = e.at, e.at + e.removed, true
		g.undo_next, g.undo_last = g.undo_last, e.before
	}
	return
}

redo :: proc "contextless" () -> (from, to: int, ok: bool) {
	group := edit_at(g.undo_next).group if g.undo_next < g.undo_end else 0
	for g.undo_next < g.undo_end {
		e := edit_at(g.undo_next)
		if e.group != group {
			break
		}
		apply(e.at, e.at + e.removed, string(g.undo[g.undo_next + size_of(Edit) + e.removed:][:e.inserted]))
		from, to, ok = e.at, e.at + e.inserted, true
		g.undo_last = g.undo_next
		g.undo_next += size_of(Edit) + e.removed + e.inserted
	}
	return
}

// -- Places. All are the first byte of a character, or the end of the text --

// The character at a place, and its bytes. A byte that is no UTF-8 is a character by itself.
// https://www.rfc-editor.org/rfc/rfc3629.html#section-3
character :: proc "contextless" (at: int) -> (c: rune, bytes: int) {
	if at >= g.count {
		return 0, 0
	}
	if c, bytes = fmt.utf8_read(g.text[at:g.count]); bytes == 0 {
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
	for at > 0 && g.text[at - 1] != '\n' {
		at -= 1
	}
	return at
}

// Of its line feed, or of the text.
line_end :: proc "contextless" (at: int) -> int {
	at := at
	for at < g.count && g.text[at] != '\n' {
		at += 1
	}
	return at
}

// Counts from 0.
line_number :: proc "contextless" (at: int) -> int {
	for g.line.at < at {
		g.line.number += 1 if g.text[g.line.at] == '\n' else 0
		g.line.at += 1
	}
	for g.line.at > at {
		g.line.at -= 1
		g.line.number -= 1 if g.text[g.line.at] == '\n' else 0
	}
	return g.line.number
}

// The start of the line that is `lines` further down, or up, as far as there are any.
line_move :: proc "contextless" (at, lines: int) -> int {
	at := at
	at = line_start(at)
	for _ in 0 ..< lines {
		end := line_end(at)
		if end == g.count {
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
