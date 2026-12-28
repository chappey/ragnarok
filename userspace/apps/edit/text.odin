package edit

import "base:intrinsics"
import "lib:ipc"
import "lib:text/utf8"

/*
The text: bytes in a row. An edit is any number of changes at once, one for each cursor, and all of them are made in
one pass over the bytes, so that a thousand cursors cost what one does. It is put together with edit_begin, edit_add
and edit_put, from the start of the text to its end, and edit_end makes it, remembers it, and moves all selections.
*/

TEXT_MOST    :: 4 * 1024 * 1024 // our choice
UNDO_MOST    :: 2 * TEXT_MOST + 2 * 1024 * 1024 // our choice: the largest edit always fits
ROOM_LEAST   :: 64 * 1024 // our choice: of a text, and of its undo log
HELD_MOST    :: 72 * 1024 * 1024 // our choice: all texts and logs together, of the 128 MiB that a task has
CHANGES_MOST :: 32 * 1024 // our choice: of one edit. Any beyond are one with the last, and with what is between them

NO_ROOM :: "There is no room: close another file first"

g_held: int // bytes

// `removed` bytes at `at` give way to `inserted` others. `at` counts in the text as it was before the edit.
Change :: struct {
	at, removed, inserted: i32,
}

// The edit that is put together
g_edit: struct {
	changes:   [CHANGES_MOST]Change,
	shifts:    [CHANGES_MOST + 1]i32, // how far what is behind so many changes moves. Only once it is made
	count:     int,
	bytes:     [^]u8, // all that comes in, one behind the other
	room:      int,
	used:      int,
	last:      int, // the end of the last change, in the old text. No change can begin before it
	delta:     int, // how much longer the text is behind the last change
	trouble:   string,
	was:       Mode, // before it
	from_gaps: bool, // the selections were places to type at
	starts_stay: bool, // a selection that begins where something comes in has it too
	fresh:     Selections, // where they go, if the edit says so
}

edit_begin :: proc "contextless" () {
	e := &g_edit
	e.count, e.used, e.last, e.delta, e.trouble = 0, 0, 0, 0, ""
	e.was, e.from_gaps, e.starts_stay = g_mode, are_gaps(), false
	e.fresh.count, e.fresh.primary = 0, 0
}

// Begins a change: these bytes go. edit_put says what comes. What the last change has taken already stays with that one.
edit_open :: proc "contextless" (from, to: int) {
	e := &g_edit
	from, to := from, to
	from = max(from, e.last)
	to = max(to, from)
	if e.count == len(e.changes) {
		last := &e.changes[e.count - 1]
		gap := from - e.last
		last.removed += i32(to - e.last)
		e.delta -= to - e.last
		e.last = to
		edit_put(string(g.text[from - gap:from]))
		return
	}
	e.changes[e.count] = {at = i32(from), removed = i32(to - from)}
	e.count += 1
	e.delta -= to - from
	e.last = to
}

// Adds to what the last change puts in. It can be a part of the text.
edit_put :: proc "contextless" (with: string) {
	e := &g_edit
	if e.used + len(with) > 2 * TEXT_MOST {
		e.trouble = "The text would be larger than 4 MiB"
		return
	}
	if !edit_grow(e.used + len(with)) {
		e.trouble = NO_ROOM
		return
	}
	copy(e.bytes[e.used:][:len(with)], with)
	e.used += len(with)
	e.delta += len(with)
	e.changes[e.count - 1].inserted += i32(len(with))
}

edit_add :: proc "contextless" (from, to: int, with := "") {
	if from < to || with != "" {
		edit_open(from, to)
		edit_put(with)
	}
}

@(private="file")
edit_grow :: proc "contextless" (bytes: int) -> bool {
	e := &g_edit
	if bytes <= e.room {
		return true
	}
	room := min(max(e.room * 2, bytes, ROOM_LEAST), 2 * TEXT_MOST)
	new, error := ipc.memory_try(room)
	if error != .None {
		return false
	}
	if e.bytes != nil {
		intrinsics.mem_copy_non_overlapping(new, e.bytes, e.used)
		ipc.memory_free(e.bytes, e.room)
	}
	e.bytes, e.room = new, room
	return true
}

// Makes the edit. False, with the reason in the status row, if there is no room for it: then nothing has changed.
edit_end :: proc "contextless" () -> bool {
	e := &g_edit
	defer if e.room > 1024 * 1024 { // that was a large one
		ipc.memory_free(e.bytes, e.room)
		e.bytes, e.room = nil, 0
	}
	if e.trouble == "" && g.count + e.delta > TEXT_MOST {
		e.trouble = "The text would be larger than 4 MiB"
	}
	if e.trouble == "" && e.count > 0 && (!text_grow(g.count + e.delta) || !remember()) {
		e.trouble = NO_ROOM
	}
	if e.trouble != "" {
		status_set(e.trouble)
		g_mode = e.was
		return false
	}
	if e.count > 0 {
		apply(e.bytes)
	}
	s := selections()
	if e.fresh.count > 0 {
		selections_copy(s, &e.fresh)
	}
	selections_fix(s)
	if e.count > 0 {
		remember_after()
	}
	return true
}

// Puts `with` in place of the bytes from `from` to `to`, as an edit of its own.
replace :: proc "contextless" (from, to: int, with: string) -> bool {
	edit_begin()
	edit_add(from, to, with)
	return edit_end()
}

/*
Makes the changes that are in g_edit, with `bytes` for what comes in. What stays between them moves by as much as the
changes before it say. What moves to the left goes first, from left to right, and then the rest, from right to left:
so nothing is written over that has yet to move, as the order of the parts is the same before and after.
*/
apply :: proc "contextless" (bytes: [^]u8) {
	e := &g_edit
	line_number(int(e.changes[0].at)) // what is before this place stays as it is
	known_forget(int(e.changes[0].at))
	part :: proc "contextless" (i: int) -> (from, to, by: int) { // what stays behind change i
		c := g_edit.changes[i]
		from = int(c.at + c.removed)
		to = int(g_edit.changes[i + 1].at) if i + 1 < g_edit.count else g.count
		return from, to, int(g_edit.shifts[i + 1])
	}
	for c, i in e.changes[:e.count] {
		e.shifts[i + 1] = e.shifts[i] + c.inserted - c.removed
		if from, to, by := part(i); by < 0 {
			intrinsics.mem_copy(&g.text[from + by], &g.text[from], to - from)
		}
	}
	for i := e.count - 1; i >= 0; i -= 1 {
		if from, to, by := part(i); by > 0 {
			intrinsics.mem_copy(&g.text[from + by], &g.text[from], to - from)
		}
	}
	at := 0
	for c, i in e.changes[:e.count] {
		copy(g.text[int(c.at + e.shifts[i]):][:int(c.inserted)], bytes[at:][:int(c.inserted)])
		at += int(c.inserted)
	}
	g.count += int(e.shifts[e.count])
	g.revision += 1
	g.last_change = int(e.changes[0].at)
	views_shift()
}

// Where a place of the text before the edit is now. One that is gone is at what came instead, as far from the nearer end.
place_after :: proc "contextless" (at: int, stays := false) -> int {
	e := &g_edit
	low, high := 0, e.count // those that begin at the place or before it
	for low < high {
		middle := (low + high) / 2
		c := e.changes[middle]
		if int(c.at) < at || int(c.at) == at && !stays {
			low = middle + 1
		} else {
			high = middle
		}
	}
	if low == 0 {
		return at
	}
	c := e.changes[low - 1]
	into := at - int(c.at)
	if into >= int(c.removed) {
		return at + int(e.shifts[low])
	}
	start := int(c.at + e.shifts[low - 1])
	if into * 2 <= int(c.removed) {
		return start + min(into, int(c.inserted))
	}
	return start + int(c.inserted) - min(int(c.removed) - into, int(c.inserted))
}

// Begins with an empty text.
text_open :: proc "contextless" () {
	text_grow(1)
	undo_forget()
}

text_close :: proc "contextless" () {
	for m in ([?]struct{at: ^[^]u8, room: ^int}{{&g.text, &g.room}, {&g.undo, &g.undo_room}, {&g.saved_text, &g.saved_room}}) {
		if m.at^ != nil {
			ipc.memory_free(m.at^, m.room^)
		}
		g_held -= m.room^
		m.at^, m.room^ = nil, 0
	}
}

// Makes memory large enough for `bytes`: twice what it was, so that this is seldom. The first `keep` bytes stay.
memory_grow :: proc "contextless" (at: ^[^]u8, room: ^int, bytes, keep, most: int) -> bool {
	if at^ != nil && bytes <= room^ {
		return true
	}
	for size in ([2]int{min(max(room^ * 2, bytes, ROOM_LEAST), most), bytes}) {
		if size < bytes || size > most || size == 0 || g_held - room^ + size > HELD_MOST {
			continue
		}
		new, error := ipc.memory_try(size)
		if error != .None { // the smaller one may still fit
			continue
		}
		if at^ != nil {
			intrinsics.mem_copy_non_overlapping(new, at^, keep)
			ipc.memory_free(at^, room^)
		}
		g_held += size - room^
		at^, room^ = new, size
		return true
	}
	return false
}

@(private="file")
text_grow :: proc "contextless" (bytes: int) -> bool {
	return memory_grow(&g.text, &g.room, max(bytes, 1), g.count, TEXT_MOST)
}
// -- Places. All are the first byte of a character, or the end of the text --

// The character at a place, and its bytes. A byte that is no UTF-8 is a character by itself.
// https://www.rfc-editor.org/rfc/rfc3629.html#section-3
character :: proc "contextless" (at: int) -> (c: rune, bytes: int) {
	if at >= g.count {
		return 0, 0
	}
	if c, bytes = utf8.decode_rune(g.text[at:g.count]); bytes == 0 {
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

g_tab_width := 4 // columns. Our choice, until `:set tabwidth`

column_after :: proc "contextless" (column: int, c: rune) -> int {
	return (column / g_tab_width + 1) * g_tab_width if c == '\t' else column + 1
}

// How far a place is into its line. Asking for one place after the other goes on from the last.
column_of :: proc "contextless" (at: int) -> int {
	NEAR :: 64 * 1024 // our choice: further than that, the start of the line is looked for
	k := &g.column_known
	i, column := k.at, k.column
	if k.revision != g.revision || k.width != g_tab_width || at < i || at - i > NEAR {
		i, column = line_start(at), 0
	}
	for i < at {
		c, bytes := character(i)
		column = 0 if c == '\n' else column_after(column, c)
		i += max(bytes, 1)
	}
	if i == at {
		k^ = {g.revision, g_tab_width, at, column}
	}
	return column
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