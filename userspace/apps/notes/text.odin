package notes

import "lib:fmt"
import "lib:ipc"

/*
The text of a note: what each line is, where long ones wrap, and the changes to it. It knows nothing of files or
windows. Headings, lists and fences are those of CommonMark 0.31.2 (4.2, 4.5, 5.2), tasks those of GitHub Flavored
Markdown 0.29 (5.3), but each line is looked at alone, and lists and fences may stand further in.
*/

NOTE_BYTES  :: 256 * 1024 // our choice
TAB_COLUMNS :: 4
TASK_BEGIN  :: "- [ ] "

Kind :: enum u8 {
	Text,
	Heading,
	Task,
	Done,
	Item,
	Quote,
	Code, // in a fence, or the fence
}

// What a line is, by places in it.
Mark :: struct {
	kind:           Kind,
	indent, column: int, // columns in front of the mark, and that it takes itself in the window
	at:             int, // the mark
	box:            int, // of a task: what is between its brackets
	content:        int, // what is behind the mark
}

// An open fence, or 0 of nothing.
Fence :: struct {
	byte:  u8,
	count: int,
}

Line :: struct {
	start, end:     u32, // without the line feed and a carriage return in front of it
	row:            u32, // the first one
	at, box:        u32, // as in Mark, but from the start of the text, as is the next one
	content:        u32,
	indent, column: u16,
	kind:           Kind,
}

// What is in one line of the window.
Row :: struct {
	start, end: u32,
	line:       u32,
}

// A text cut into lines and rows. Every row has a byte of its own, if only the line feed, so there are at most
// NOTE_BYTES of either.
Page :: struct {
	lines:       []Line, // see table_fit
	rows:        []Row,
	line_count:  int,
	row_count:   int,
	tasks, done: int,
}

TABLE_LEAST :: 1024 // our choice

// Makes room behind the first `count` entries. A full table moves to memory of twice the size, so most notes need some
// KiB, and only one of nothing but line feeds needs all that NOTE_BYTES allow. No pointer into the table outlives this.
table_fit :: proc "contextless" (table: ^[]$T, count: int) {
	if count < len(table) {
		return
	}
	old, most := table^, max(2 * len(table), TABLE_LEAST)
	table^ = ([^]T)(ipc.memory_new(most * size_of(T)))[:most]
	copy(table^, old)
	if old != nil {
		ipc.memory_free(([^]u8)(raw_data(old)), len(old) * size_of(T))
	}
}

is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}

blanks_skip :: proc "contextless" (text: string, at: int) -> int {
	at := at
	for at < len(text) && is_blank(text[at]) {
		at += 1
	}
	return at
}

column_after :: proc "contextless" (column: int, c: rune) -> int {
	return (column / TAB_COLUMNS + 1) * TAB_COLUMNS if c == '\t' else column + 1
}

// A byte that is no UTF-8 is a character by itself. There has to be one.
character :: proc "contextless" (text: string) -> (c: rune, bytes: int) {
	if c, bytes = fmt.utf8_read(transmute([]u8)text); bytes == 0 {
		return 0xFFFD, 1
	}
	return
}

// Lines have to come in their order, as a fence lasts until it is closed.
line_parse :: proc "contextless" (line: string, fence: ^Fence) -> (m: Mark) {
	for m.at < len(line) && is_blank(line[m.at]) {
		m.indent = column_after(m.indent, rune(line[m.at]))
		m.at += 1
	}
	rest := line[m.at:]
	run := 0
	for run < len(rest) && rest[run] == rest[0] {
		run += 1
	}
	if fence.count > 0 {
		if run >= fence.count && rest[0] == fence.byte && blanks_skip(rest, run) == len(rest) {
			fence^ = {}
		}
		return {kind = .Code}
	}
	if rest == "" {
		return {} // however many blanks there are
	}
	m.content = m.at
	switch rest[0] {
	case '`', '~':
		if run >= 3 && (rest[0] == '~' || fmt.find_fold(rest[run:], "`") < 0) {
			fence^ = {rest[0], run}
			return {kind = .Code}
		}
	case '#':
		if run <= 6 && m.indent < 4 && (run == len(rest) || is_blank(rest[run])) {
			m.kind, m.column, m.content = .Heading, run + 1, blanks_skip(line, m.at + run)
		}
	case '>': m.kind, m.column, m.content = .Quote, 2, blanks_skip(line, m.at + 1)
	case '-', '+', '*', '0' ..= '9':
		_, digits := fmt.read_u64(rest)
		width := digits + 1
		if digits > 9 || width > len(rest) || (digits > 0 && rest[digits] != '.' && rest[digits] != ')') {
			break
		}
		if width < len(rest) && !is_blank(rest[width]) {
			break
		}
		m.kind, m.column, m.content = .Item, width + 1, blanks_skip(line, m.at + width)
		box := line[m.content:]
		if len(box) < 3 || box[0] != '[' || box[2] != ']' || (len(box) > 3 && !is_blank(box[3])) {
			break
		}
		switch box[1] {
		case ' ':      m.kind = .Task
		case 'x', 'X': m.kind = .Done
		case:          return
		}
		m.column, m.box, m.content = 3, m.content + 1, blanks_skip(line, m.content + 3)
	}
	return
}

// Where the next row begins, in a line that goes on at `at`: behind the last blank that fits, or in the middle of a
// word that is wider than the window. Blanks at the end of a row may stand over its edge.
row_end :: proc "contextless" (line: string, at, width: int) -> int {
	i, column, broken := at, 0, at
	for i < len(line) {
		c, bytes := character(line[i:])
		column = column_after(column, c)
		if column > width && i > at {
			if is_blank(line[i]) {
				return blanks_skip(line, i)
			}
			return broken if broken > at else i
		}
		i += bytes
		if is_blank(line[i - 1]) {
			broken = i
		}
	}
	return i
}

// Where the first line begins: a byte order mark is none of it.
text_begin :: proc "contextless" (text: string) -> int {
	return 3 if len(text) >= 3 && text[:3] == "\uFEFF" else 0
}

// The text has at most NOTE_BYTES.
page_make :: proc "contextless" (p: ^Page, text: string, width: int) {
	p.line_count, p.row_count, p.tasks, p.done = 0, 0, 0, 0
	table_fit(&p.lines, 0) // an empty text has none, but its first line and row can still be asked for
	table_fit(&p.rows, 0)
	fence: Fence
	for start := text_begin(text); start < len(text); {
		feed := start
		for feed < len(text) && text[feed] != '\n' {
			feed += 1
		}
		end := feed - 1 if feed > start && feed < len(text) && text[feed - 1] == '\r' else feed
		line := text[start:end]
		m := line_parse(line, &fence)
		p.tasks += 1 if m.kind == .Task || m.kind == .Done else 0
		p.done += 1 if m.kind == .Done else 0
		indent := min(m.indent, width / 2)
		table_fit(&p.lines, p.line_count)
		p.lines[p.line_count] = {
			start   = u32(start),
			end     = u32(end),
			row     = u32(p.row_count),
			at      = u32(start + m.at),
			box     = u32(start + m.box),
			content = u32(start + m.content),
			indent  = u16(indent),
			column  = u16(m.column),
			kind    = m.kind,
		}
		at := m.content
		for {
			next := row_end(line, at, max(width - indent - m.column, 1))
			table_fit(&p.rows, p.row_count)
			p.rows[p.row_count] = {u32(start + at), u32(start + next), u32(p.line_count)}
			p.row_count += 1
			at = next
			if at >= len(line) {
				break
			}
		}
		p.line_count += 1
		start = feed + 1
	}
}

// -- Changes. Each writes the whole new text, and is false if it has no room --

// The text with something else in place of the bytes from `from` to `to`.
text_splice :: proc "contextless" (into: []u8, text: string, from, to: int, parts: ..string) -> (count: int, ok: bool) {
	size := len(text) - (to - from)
	for part in parts {
		size += len(part)
	}
	if size > len(into) {
		return 0, false
	}
	count = copy(into, text[:from])
	for part in parts {
		count += copy(into[count:], part)
	}
	count += copy(into[count:], text[to:])
	return count, true
}

// How the lines of a text end, by the first one.
line_feed :: proc "contextless" (text: string) -> string {
	for i in 0 ..< len(text) {
		if text[i] == '\n' {
			return "\r\n" if i > 0 && text[i - 1] == '\r' else "\n"
		}
	}
	return "\n"
}

// Adds a line at `at`, which is where a line begins, or the end of the text.
line_insert :: proc "contextless" (into: []u8, text: string, at: int, line: string) -> (count: int, ok: bool) {
	feed := line_feed(text)
	begun := at == len(text) && at > text_begin(text) && text[at - 1] != '\n' // the last line has no end yet
	return text_splice(into, text, at, at, feed if begun else "", line, feed)
}

// A line that goes on with the list that `line` is in: the same mark, and nothing done. Empty if there is no list, or
// one with numbers.
list_continue :: proc "contextless" (into: []u8, line: string) -> (count: int) {
	none: Fence
	m := line_parse(line, &none)
	is_task := m.kind == .Task || m.kind == .Done
	if (m.kind != .Item && !is_task) || (m.kind == .Item && line[m.at] >= '0') || m.content + 1 > len(into) {
		return 0
	}
	count = copy(into, line[:m.content])
	if is_task {
		into[m.box] = ' '
	}
	if !is_blank(into[count - 1]) {
		into[count] = ' '
		count += 1
	}
	return
}

// Makes a line a task, or a task a line, for whoever is typing it.
task_switch :: proc "contextless" (into: []u8, line: string) -> (count: int, ok: bool) {
	none: Fence
	m := line_parse(line, &none)
	is_task := m.kind == .Task || m.kind == .Done
	return text_splice(into, line, m.at, m.content if is_task || m.kind == .Item else m.at, "" if is_task else TASK_BEGIN)
}