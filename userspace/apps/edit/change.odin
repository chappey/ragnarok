package edit

import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:text/utf8"
import "lib:ui/keys"

// What is done with all that is selected. Each of these is one edit, however many selections there are.

g_yanked: struct {
	bytes: []u8, // grows with what is yanked
	ends:  [RANGES_MOST]int, // of what each selection had
	count: int, // of those
}

// What is put into the text: one value for each selection. If there are fewer, the last one is for the rest.
Values :: struct {
	text: string,
	ends: []int, // nothing: it is all one
}

Paste :: enum u8 {
	After, // what is selected
	Before,
	Replace,
}

@(private="file")
text_of :: proc "contextless" (from, to: int) -> string {
	return string(g.text[from:to])
}

// The index of the last byte that begins a character, or 0
@(private="file")
last_character :: proc "contextless" (text: string) -> int {
	at := len(text)
	for back in 1 ..= min(4, at) {
		if _, bytes := utf8.decode_rune(transmute([]u8)text[at - back:]); bytes == back {
			return at - back
		}
	}
	return max(at - 1, 0)
}

// The new range for what an edit has put at `at`, in the coordinates of the new text
@(private="file")
range_new :: proc "contextless" (at: int, text: string, back := false) -> Range {
	last := at + (len(text) if are_gaps() else last_character(text))
	return {last, at, -1} if back else {at, last, -1}
}

// What the edit has put in with its changes from byte `from` on
@(private="file")
put_since :: proc "contextless" (from: int) -> string {
	return string(g_edit.bytes[from:g_edit.used]) if g_edit.bytes != nil else ""
}

// -- Taking and putting --

// False if there is no memory for it, and then nothing may be deleted.
yank :: proc "contextless" () -> bool {
	y := &g_yanked
	need := 0
	for r in ranges() {
		from, to := span(r)
		need += to - from
	}
	if need > len(y.bytes) {
		STEP :: 64 << 10 // our choice
		size := (need + STEP - 1) / STEP * STEP
		memory, error := ipc.memory_try(size)
		if error != .None {
			status_set("Not enough memory: what was yanked before is still there")
			return false
		}
		if len(y.bytes) > 0 {
			ipc.memory_free(raw_data(y.bytes), len(y.bytes))
		}
		y.bytes = memory[:size]
	}
	y.count = 0
	at := 0
	for r in ranges() {
		from, to := span(r)
		at += copy(y.bytes[at:], g.text[from:to])
		y.ends[y.count] = at
		y.count += 1
	}
	@(static) text: [48]u8
	status_set("Yanked" if y.count == 1 else fmt.bprintf(text[:], "Yanked %i selections", y.count))
	return true
}

yanked :: proc "contextless" () -> Values {
	y := &g_yanked
	return {string(y.bytes[:y.ends[y.count - 1]]), y.ends[:y.count]} if y.count > 0 else {}
}

@(private="file")
value :: proc "contextless" (all: Values, index: int) -> string {
	if len(all.ends) == 0 {
		return all.text
	}
	i := min(index, len(all.ends) - 1)
	return all.text[all.ends[i - 1] if i > 0 else 0:all.ends[i]]
}

// Puts what is selected on the clipboard that all programs share, each on a line of its own if there are several.
clipboard_put :: proc "contextless" () {
	@(static) bytes: [ipc.CLIP_BYTES_MOST]u8
	count, all := 0, 0
	for r, i in ranges() {
		from, to := span(r)
		if i > 0 && (count == 0 || bytes[count - 1] != '\n') {
			count += copy(bytes[count:], "\n")
			all += 1
		}
		count += copy(bytes[count:], g.text[from:to])
		all += to - from
	}
	if all == 0 {
		return
	}
	ipc.clip_copy(bytes[:count])
	status_set("Copied" if all == count else "Copied the first 64 KiB")
	if !g_classic {
		mode_set(.Normal)
	}
}

// Puts text beside each selection, or in its place, and selects it. Whole lines go between lines.
paste :: proc "contextless" (all: Values, how: Paste, times: int) {
	if len(all.text) == 0 {
		status_set("There is nothing to put here")
		return
	}
	lines := false
	for _, i in ranges() {
		text := value(all, i)
		lines ||= len(text) > 0 && text[len(text) - 1] == '\n'
	}
	lines &&= how != .Replace
	g.group += 1
	edit_begin()
	g_mode = .Normal
	last_at := -1
	outer: for r, i in ranges() {
		text := value(all, i)
		from, to := span(r)
		at := from if how == .Before else to
		if lines {
			at = line_start(from) if how == .Before else min(line_end(max(previous(to), from)) + 1, g.count)
		}
		edit_open(from if how == .Replace else at, to if how == .Replace else at)
		if lines && at == g.count && at > 0 && at != last_at && g.text[at - 1] != '\n' {
			edit_put("\n")
		}
		last_at = at
		start, first := g_edit.last + g_edit.delta, g_edit.used
		for _ in 0 ..< times {
			edit_put(text)
			if g_edit.trouble != "" {
				break outer
			}
		}
		fresh_add(range_new(start, put_since(first), r.head < r.anchor && how == .Replace), is_primary(i))
	}
	edit_end()
}

selections_delete :: proc "contextless" (yanks: bool) {
	if yanks && !yank() {
		return
	}
	g.group += 1
	edit_begin()
	g_mode = .Normal
	for r, i in ranges() {
		from, to := span(r)
		fresh_add(gap(from + g_edit.delta), is_primary(i))
		edit_add(from, to)
	}
	edit_end()
}

// Takes what is selected away, and types in its place. Whole lines stay a line, with its indentation.
selections_change :: proc "contextless" (yanks: bool) {
	if yanks && !yank() {
		return
	}
	g.group += 1
	edit_begin()
	for r, i in ranges() {
		from, to := span(r)
		if from == line_start(from) && to > from && g.text[to - 1] == '\n' {
			to -= 1
			from = min(text_start(from), to)
		}
		fresh_add(gap(from + g_edit.delta), is_primary(i))
		edit_add(from, to)
	}
	g_mode, g_typed = .Insert, false
	edit_end()
}

// Every character that is selected becomes this one, but not the ends of lines.
characters_replace :: proc "contextless" (pressed: keys.Key) {
	if pressed != '\n' && pressed != '\t' && (pressed < ' ' || pressed > '~') {
		return
	}
	new := [1]u8{u8(pressed)}
	g.group += 1
	edit_begin()
	g_mode = .Normal
	for r, i in ranges() {
		from, to := span(r)
		start, first := from + g_edit.delta, g_edit.used
		if from < to {
			edit_open(from, to)
		}
		for at := from; at < to; {
			c, bytes := character(at)
			edit_put(string(new[:]) if c != '\n' else "\n")
			at += bytes
		}
		fresh_add(range_new(start, put_since(first), r.head < r.anchor), is_primary(i))
	}
	edit_end()
}

Case :: enum u8 {
	Lower,
	Upper,
	Switch,
}

// Letters of ASCII and Latin-1, since both forms of those have the same number of bytes.
case_change :: proc "contextless" (to_case: Case) {
	g.group += 1
	edit_begin()
	for r in ranges() {
		from, to := span(r)
		if from == to {
			continue
		}
		edit_open(from, to)
		for at := from; at < to; {
			c, bytes := character(at)
			is_lower := c >= 'a' && c <= 'z' || c >= 0xE0 && c <= 0xFE && c != 0xF7
			is_upper := c >= 'A' && c <= 'Z' || c >= 0xC0 && c <= 0xDE && c != 0xD7
			if bytes <= 2 && (is_lower && to_case != .Lower || is_upper && to_case != .Upper) {
				new, count := utf8.encode_rune(c - 32 if is_lower else c + 32)
				edit_put(string(new[:count]))
			} else {
				edit_put(text_of(at, at + bytes))
			}
			at += bytes
		}
	}
	edit_end()
	g_mode = .Normal
}

// -- Lines --

// Goes through the lines that any selection has a part in, each once.
Lines :: struct {
	index: int, // of the range
	at:    int, // the next line, or -1: the first one of the range
	last:  int, // the line before it
}

lines_begin :: proc "contextless" () -> Lines {
	return {at = -1, last = -1}
}

lines_next :: proc "contextless" (l: ^Lines) -> (line: int, ok: bool) {
	all := ranges()
	for l.index < len(all) {
		from, to := span(all[l.index])
		if l.at < 0 {
			l.at = line_start(from)
			if l.at <= l.last { // the range before it had this one
				l.at = line_end(l.last) + 1
			}
		}
		if l.at > max(previous(to), from) || l.at > g.count {
			l.index += 1
			l.at = -1
			continue
		}
		line = l.at
		l.last = line
		l.at = line_end(line) + 1
		return line, true
	}
	return
}

// In by so many steps, or out. Empty lines stay empty.
lines_indent :: proc "contextless" (steps: int) {
	g.group += 1
	edit_begin()
	g_edit.starts_stay = true
	lines := lines_begin()
	for line in lines_next(&lines) {
		start := text_start(line)
		if steps > 0 {
			if start < line_end(line) {
				edit_open(line, line)
				for _ in 0 ..< min(steps, 100) {
					edit_put(indent_text())
				}
			}
			continue
		}
		at := line
		for _ in 0 ..< min(-steps, 100) {
			if at < start && g.text[at] == '\t' {
				at += 1
				continue
			}
			for _ in 0 ..< (g.indent if g.indent > 0 else g_tab_width) {
				if at < start && g.text[at] == ' ' {
					at += 1
				}
			}
		}
		edit_add(line, at)
	}
	edit_end()
	g_mode = .Normal
}

// Makes one line of those that each selection has a part in, or of its line and the next.
lines_join :: proc "contextless" () {
	g.group += 1
	edit_begin()
	for r in ranges() {
		from, to := span(r)
		end := line_end(from)
		for once := true; end < g.count && (once || end + 1 < to); once = false {
			start := text_start(end + 1)
			if end >= g_edit.last {
				bare := start == line_end(start) || end == line_start(end) || class(previous(end)) == .Space
				edit_add(end, start, "" if bare else " ")
			}
			end = line_end(start)
		}
	}
	edit_end()
	g_mode = .Normal
}

// Puts the lines of each selection below themselves once more, and goes there.
lines_repeat :: proc "contextless" () {
	g.group += 1
	edit_begin()
	for r, i in ranges() {
		from, to := span(r)
		first, end := line_start(from), line_end(max(previous(to), from))
		edit_open(end, end)
		edit_put("\n")
		edit_put(text_of(first, end))
		fresh_add({r.anchor + g_edit.delta, r.head + g_edit.delta, -1}, is_primary(i))
	}
	edit_end()
	g.group += 1
}

// Makes the selected lines comments, or no comments if all of them are.
comment_change :: proc "contextless" () {
	open, close := comment_marks(g.language)
	if open == "" {
		status_set("There are no comments in this language, or it is not known")
		return
	}
	all, any, indent := true, false, max(int)
	lines := lines_begin()
	for line in lines_next(&lines) {
		if start, end := inner(line); start < end {
			any = true
			indent = min(indent, start - line)
			all &&= is_comment(start, end, open, close)
		}
	}
	if !any {
		return
	}
	g.group += 1
	edit_begin()
	g_edit.starts_stay = !are_gaps()
	lines = lines_begin()
	for line in lines_next(&lines) {
		start, end := inner(line)
		switch {
		case start == end:
		case all:
			behind := start + len(open)
			before := end - len(close)
			behind += 1 if behind < before && g.text[behind] == ' ' else 0
			before -= 1 if close != "" && before > behind && g.text[before - 1] == ' ' else 0
			edit_add(start, behind)
			if close != "" {
				edit_add(before, end)
			}
		case:
			edit_open(line + indent, line + indent)
			edit_put(open)
			edit_put(" ")
			if close != "" {
				edit_open(end, end)
				edit_put(" ")
				edit_put(close)
			}
		}
	}
	edit_end()
	g.group += 1
	if g_mode == .Select {
		g_mode = .Normal
	}
}

// A line without the space around what is in it.
@(private="file")
inner :: proc "contextless" (line: int) -> (start, end: int) {
	start, end = line, line_end(line)
	for start < end && class(start) == .Space {
		start += 1
	}
	for end > start && class(end - 1) == .Space {
		end -= 1
	}
	return
}

@(private="file")
is_comment :: proc "contextless" (start, end: int, open, close: string) -> bool {
	return end - start >= len(open) + len(close) && text_of(start, start + len(open)) == open && text_of(end - len(close), end) == close
}

// -- Selections among each other --

// Hands what each selection has to the next one, or to the one before it.
contents_rotate :: proc "contextless" (back: bool) {
	all := ranges()
	if len(all) < 2 {
		return
	}
	g.group += 1
	edit_begin()
	for r, i in all {
		other := all[(i + (1 if back else len(all) - 1)) % len(all)]
		a, b := span(other)
		from, to := span(r)
		start := from + g_edit.delta
		edit_add(from, to, text_of(a, b))
		fresh_add(range_new(start, text_of(a, b), r.head < r.anchor), is_primary(i))
	}
	edit_end()
	g_mode = .Normal
}

@(private="file")
g_align: struct {
	line, column: [RANGES_MOST]int, // of each range: where its line starts, and where it will be
	spaces:       [RANGES_MOST]int, // in front of it
}

// Puts spaces in front of the selections, so that the first ones of all lines are below each other, and so on.
ranges_align :: proc "contextless" () {
	a := &g_align
	all := ranges()
	p := patience()
	for r, i in all {
		from, to := span(r)
		a.line[i] = line_start(from)
		if to - 1 > line_end(from) {
			status_set("Each selection has to be in one line for that")
			return
		}
		a.spaces[i] = 0
		if is_late(&p) {
			return
		}
	}
	for number := 0; ; number += 1 { // the first of each line, then the second
		most, any := 0, false
		for pass in 0 ..< 2 {
			in_line, pushed := 0, 0
			for r, i in all {
				if i > 0 && a.line[i] == a.line[i - 1] {
					in_line += 1
				} else {
					in_line, pushed = 0, 0
				}
				if in_line == number {
					column := column_of(min(r.anchor, r.head)) + pushed
					if pass == 0 {
						most, any = max(most, column), true
					} else {
						a.spaces[i] = most - column
					}
				}
				pushed += a.spaces[i]
			}
		}
		if !any || is_late(&p, 1) {
			break
		}
	}
	g.group += 1
	edit_begin()
	for r, i in all {
		from := min(r.anchor, r.head)
		if a.spaces[i] > 0 {
			edit_open(from, from)
			for left := a.spaces[i]; left > 0; left -= INDENT_MOST {
				edit_put(g_spaces[:min(left, INDENT_MOST)])
			}
		}
	}
	edit_end()
	g_mode = .Normal
}

// -- Commands on what is selected --

@(private="file")
SORTED_MOST :: 128 * 1024 // our choice: lines, of 8 bytes each
@(private="file")
Piece :: struct {
	from, to: i32,
}

// Sorts what the selections have among them, or the lines of the only one.
pieces_sort :: proc "contextless" (reverse: bool) {
	memory, error := ipc.memory_try(SORTED_MOST * size_of(Piece))
	if error != .None {
		status_set(NO_ROOM)
		return
	}
	pieces := ([^]Piece)(memory)
	defer ipc.memory_free(([^]u8)(pieces), SORTED_MOST * size_of(Piece))
	count := 0
	all := ranges()
	first, end: int
	if len(all) == 1 {
		from, to := span(all[0])
		first, end = line_start(from), line_end(max(previous(to), from))
		for at := first; at <= end; {
			if count == SORTED_MOST {
				status_set("There are too many lines for that")
				return
			}
			stop := line_end(at)
			pieces[count] = {i32(at), i32(stop)}
			count += 1
			at = stop + 1
		}
		if count < 2 {
			status_set("Select some lines first, or several parts")
			return
		}
	} else {
		for r in all {
			from, to := span(r)
			pieces[count] = {i32(from), i32(to)}
			count += 1
		}
	}
	before :: proc "contextless" (a, b: ^Piece) -> bool {
		x, y := text_of(int(a.from), int(a.to)), text_of(int(b.from), int(b.to))
		return x < y if x != y else a.from < b.from
	}
	after :: proc "contextless" (a, b: ^Piece) -> bool {
		x, y := text_of(int(a.from), int(a.to)), text_of(int(b.from), int(b.to))
		return x > y if x != y else a.from < b.from
	}
	dsa.sort(pieces[:count], after if reverse else before)
	g.group += 1
	edit_begin()
	if len(all) == 1 {
		edit_open(first, end)
		for piece, i in pieces[:count] {
			if i > 0 {
				edit_put("\n")
			}
			edit_put(text_of(int(piece.from), int(piece.to)))
		}
		fresh_add(range_new(first, put_since(0)), true)
	} else {
		for r, i in all {
			from, to := span(r)
			start, text := from + g_edit.delta, text_of(int(pieces[i].from), int(pieces[i].to))
			edit_add(from, to, text)
			fresh_add(range_new(start, text), is_primary(i))
		}
	}
	edit_end()
}

REFLOW_WIDTH :: 80 // our choice, if none is given

// Breaks the lines of each selection anew, so that none is wider. Empty lines stay, and so does the indentation of the
// first line of a paragraph, with the marks of a comment.
lines_reflow :: proc "contextless" (width: int) {
	g.group += 1
	edit_begin()
	open, _ := comment_marks(g.language)
	for r, i in ranges() {
		from, to := span(r)
		first, end := line_start(from), line_end(max(previous(to), from))
		if first < g_edit.last || g_edit.count > 0 && first == g_edit.last {
			continue
		}
		start, since := first + g_edit.delta, g_edit.used
		edit_open(first, end)
		column := -1 // -1: no line has begun
		prefix: string
		for line := first; line <= end; {
			stop := line_end(line)
			at := text_start(line)
			if open != "" && at + len(open) <= stop && text_of(at, at + len(open)) == open {
				at += len(open)
				for at < stop && class(at) == .Space {
					at += 1
				}
			}
			if at >= stop { // nothing in it: a paragraph ends
				if line > first {
					edit_put("\n")
				}
				edit_put(text_of(line, stop))
				column = -1
				line = stop + 1
				continue
			}
			if column < 0 {
				if line > first {
					edit_put("\n")
				}
				prefix = text_of(line, at)
				edit_put(prefix)
				column = column_of(at)
			} else {
				edit_put(" ")
				column += 1
			}
			for at < stop {
				word := at
				columns := 0
				for at < stop && class(at) != .Space {
					at = next(at)
					columns += 1
				}
				if column + columns > width && column > prefix_columns(prefix) {
					// The space in front of it was written already
					g_edit.used -= 1
					g_edit.delta -= 1
					g_edit.changes[g_edit.count - 1].inserted -= 1
					edit_put("\n")
					edit_put(prefix)
					column = prefix_columns(prefix)
				}
				edit_put(text_of(word, at))
				column += columns
				for at < stop && class(at) == .Space {
					at += 1
				}
				if at < stop {
					edit_put(" ")
					column += 1
				}
			}
			line = stop + 1
		}
		fresh_add(range_new(start, put_since(since)), is_primary(i))
	}
	edit_end()
}

@(private="file")
prefix_columns :: proc "contextless" (prefix: string) -> (columns: int) {
	for i in 0 ..< len(prefix) {
		columns = column_after(columns, rune(prefix[i]))
	}
	return
}