#+vet !unused-procedures
/*
The screen of a terminal, for programs that move about on it: it takes their bytes, and keeps a grid of characters.
Services 60

ECMA-48, 5th edition (June 1991): Control Functions for Coded Character Sets, by the section of each function below
https://invisible-island.net/xterm/ctlseqs/ctlseqs.html (xterm): what ECMA-48 does not have, all of it private

It is what programs expect that are told "xterm-256color", as far as they need it to look right. Left out: the mouse,
titles, tabs that are not every 8 columns, blinking, italics, margins at the sides, and pictures. They are read and
have no effect. Nothing that comes in can make it send more than where the cursor is and which kind of terminal it is.
*/
// [doc:services/60#60] [spec:ecma-48] [spec:ecma-48]
package vt

import "lib:fmt"

// 0 is the color of the terminal itself. Else the top byte says which of the two the rest is.
Color :: distinct u32
INDEXED :: Color(1 << 24) // one of 256
DIRECT  :: Color(2 << 24) // 0xRRGGBB

Mark :: enum u8 {
	Bold,
	Faint,
	Underline,
	Reverse,
	Hidden,
	Second, // the right half of a wide character, which stands in the cell before
}
Marks :: bit_set[Mark; u8]

Pen :: struct {
	color, ground: Color,
	marks:         Marks,
}

Cell :: struct {
	character: rune,
	using pen: Pen,
}

Scrolled :: #type proc "contextless" (user_ptr: rawptr, row: []Cell)

@(private)
Place :: struct {
	row, column: int,
	wraps:       bool, // the last column is full, so the next character goes to the next row
}

@(private)
Saved :: struct {
	at:       Place,
	pen:      Pen,
	graphics: [2]bool,
	shift:    int,
	origin:   bool,
}

@(private)
State :: enum u8 {
	Plain,
	Escape,
	Charset, // the next byte names a set for `slot`
	Skip_One,
	Sequence,
	Text, // of a control string, which nobody reads
	Text_Escape,
}

PARAMETERS_MOST :: 32 // our choice
@(private)
TAB :: 8 // columns from one to the next

Terminal :: struct {
	columns, rows: int,
	cells, other:  []Cell, // the screen that is on show, and the one that is not
	alternate:     bool,
	at:            Place,
	pen:           Pen,
	saved, saved_other: Saved,
	top, bottom:   int, // the rows that scroll, the last one not within
	origin:        bool, // rows count from `top`
	wrap:          bool,
	insert:        bool,
	cursor:        bool, // it is to be seen
	keys_as_application, brackets: bool, // see key_bytes and paste_marks
	graphics:      [2]bool, // whether G0 and G1 are lines and corners
	shift:         int, // which of them is in use
	last:          rune, // for REP
	scrolled:      Scrolled, // nil, or takes each row that leaves the main screen at the top
	user_ptr:      rawptr,

	answer:        [64]u8, // for the program. Whoever sends it sets answer_count to 0
	answer_count:  int,

	state:         State,
	slot:          int,
	private:       u8, // the sign in front of the parameters, or 0
	between:       u8, // the last byte between them and the end, or 0
	parameters:    [PARAMETERS_MOST]int,
	parts:         bit_set[0 ..< PARAMETERS_MOST; u32], // those that came behind a colon
	count:         int,
	character:     rune, // so far, of UTF-8
	more:          int, // bytes of it to come
	least:         rune, // that so many bytes are for
}

// The memory is for two screens. It stays as it is given, so `resize` makes them no larger than fits.
open :: proc "contextless" (t: ^Terminal, memory: []Cell, columns, rows: int, scrolled: Scrolled = nil, user_ptr: rawptr = nil) {
	half := len(memory) / 2
	t^ = {cells = memory[:half], other = memory[half:][:half], scrolled = scrolled, user_ptr = user_ptr}
	reset(t)
	resize(t, columns, rows)
	clear(t, 0, t.columns * t.rows)
}

// https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Controls-beginning-with-ESC (RIS)
@(private)
reset :: proc "contextless" (t: ^Terminal) {
	if t.alternate {
		screen_change(t, false)
	}
	t.at, t.pen, t.saved, t.saved_other = {}, {}, {}, {}
	t.top, t.bottom = 0, t.rows
	t.origin, t.insert, t.keys_as_application, t.brackets = false, false, false, false
	t.wrap, t.cursor = true, true
	t.graphics, t.shift, t.last = {}, 0, 0
	clear(t, 0, t.columns * t.rows)
}

// What is on both stays from the top left on, but rows with the cursor in sight are more important.
resize :: proc "contextless" (t: ^Terminal, wide, high: int) {
	columns := clamp(wide, 2, max(len(t.cells), 2))
	rows := clamp(high, 1, max(len(t.cells) / columns, 1))
	if columns == t.columns && rows == t.rows {
		return
	}
	sight_keep(t, &t.at, rows)
	if t.alternate { // the main screen comes back with its cursor, and what it has no more room for leaves it as ever
		t.cells, t.other, t.alternate = t.other, t.cells, false
		sight_keep(t, &t.saved_other.at, rows)
		t.cells, t.other, t.alternate = t.other, t.cells, true
	}
	for screen in ([2][]Cell{t.cells, t.other}) {
		both := min(columns, t.columns)
		kept := min(rows, t.rows)
		if columns > t.columns {
			for row := rows - 1; row >= 0; row -= 1 {
				if row < kept {
					copy(screen[row * columns:][:both], screen[row * t.columns:][:both])
				}
				fill(screen[row * columns:][both if row < kept else 0:columns], {})
			}
		} else {
			for row in 0 ..< rows {
				if row < kept {
					part(screen, row * t.columns + columns)
					copy(screen[row * columns:][:both], screen[row * t.columns:][:both])
				} else {
					fill(screen[row * columns:][:columns], {})
				}
			}
		}
	}
	for at in ([3]^Place{&t.at, &t.saved.at, &t.saved_other.at}) {
		if at.wraps && columns > t.columns { // what was the last column is not any more
			at.column += 1
		}
		at^ = {clamp(at.row, 0, rows - 1), min(at.column, columns - 1), at.wraps && columns == t.columns}
	}
	t.columns, t.rows = columns, rows
	t.top, t.bottom = 0, rows
}

// Before there are fewer rows: this place moves up to where it is still in sight, and all that is above it.
@(private)
sight_keep :: proc "contextless" (t: ^Terminal, at: ^Place, rows: int) {
	over := at.row - (rows - 1)
	if over <= 0 || t.rows == 0 {
		return
	}
	top, bottom, wraps := t.top, t.bottom, t.at.wraps
	t.top, t.bottom = 0, t.rows
	rows_up(t, over)
	t.top, t.bottom, t.at.wraps = top, bottom, wraps
	at.row -= over
}

row :: proc "contextless" (t: ^Terminal, number: int) -> []Cell {
	return t.cells[number * t.columns:][:t.columns]
}

// -- What comes in --

write :: proc "contextless" (t: ^Terminal, data: []u8) {
	for byte in data {
		switch t.state {
		case .Plain: plain_take(t, byte)
		case .Escape: escape_take(t, byte)
		case .Charset:
			t.state = .Plain
			t.graphics[t.slot] = byte == '0' // DEC Special Character and Line Drawing Set
		case .Skip_One: t.state = .Plain
		case .Sequence: sequence_take(t, byte)
		case .Text: // [spec:ecma-48#5.6]
			if byte == 0x1B {
				t.state = .Text_Escape
			} else if byte == 0x07 || byte == 0x18 || byte == 0x1A { // xterm ends them with BEL too
				t.state = .Plain
			}
		case .Text_Escape:
			t.state = .Plain
			if byte != '\\' { // it was cut off by something else
				escape_take(t, byte)
			}
		}
	}
}

// UTF-8. [spec:rfc-3629#3]
@(private)
plain_take :: proc "contextless" (t: ^Terminal, byte: u8) {
	if t.more > 0 {
		if byte & 0xC0 == 0x80 {
			t.character = t.character << 6 | rune(byte & 0x3F)
			t.more -= 1
			if t.more == 0 {
				c := t.character
				good := c >= t.least && c <= 0x10FFFF && (c < 0xD800 || c > 0xDFFF)
				if !good || c >= 0xA0 { // 0x80 to 0x9F are controls, which nobody sends like that
					put(t, c if good else 0xFFFD)
				}
			}
			return
		}
		t.more = 0
		put(t, 0xFFFD)
	}
	switch {
	case byte < 0x20 || byte == 0x7F: control(t, byte)
	case byte < 0x80:  put(t, rune(byte))
	case byte < 0xC2 || byte > 0xF4: put(t, 0xFFFD)
	case byte < 0xE0:  t.character, t.more, t.least = rune(byte & 0x1F), 1, 0x80
	case byte < 0xF0:  t.character, t.more, t.least = rune(byte & 0x0F), 2, 0x800
	case:              t.character, t.more, t.least = rune(byte & 0x07), 3, 0x10000
	}
}

// [spec:ecma-48#5.2], and what xterm does with it
@(private)
control :: proc "contextless" (t: ^Terminal, byte: u8) {
	switch byte {
	case '\b': // 8.3.5
		t.at.column = max(t.at.column - 1, 0)
		t.at.wraps = false
	case '\t': // 8.3.60
		t.at.column = min((t.at.column / TAB + 1) * TAB, t.columns - 1)
		t.at.wraps = false
	case '\n', 0x0B, 0x0C: // 8.3.74, 8.3.161, 8.3.51
		line_feed(t)
	case '\r': // 8.3.15
		t.at.column, t.at.wraps = 0, false
	case 0x0E: t.shift = 1
	case 0x0F: t.shift = 0
	case 0x18, 0x1A: t.state = .Plain
	case 0x1B: t.state, t.between = .Escape, 0
	}
}

// https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Controls-beginning-with-ESC
@(private)
escape_take :: proc "contextless" (t: ^Terminal, byte: u8) {
	t.state = .Plain
	switch byte {
	case 0x00 ..= 0x1F: // still counts in the middle of a sequence
		t.state = .Escape
		control(t, byte)
	case '[':
		t.state, t.private, t.between, t.count, t.parts, t.parameters = .Sequence, 0, 0, 0, {}, {}
	// [spec:ecma-48#8.3.89], [spec:ecma-48#8.3.27], [spec:ecma-48#8.3.143], [spec:ecma-48#8.3.94], [spec:ecma-48#8.3.2]
	case ']', 'P', 'X', '^', '_': t.state = .Text
	case '(', ')': t.state, t.slot = .Charset, int(byte - '(')
	case '*', '+', '-', '.', '/', '%', '#', ' ': t.state = .Skip_One
	case '7': cursor_save(t)
	case '8': cursor_restore(t)
	case '=', '>': // the keypad, whose keys are all the same here
	case 'D': line_feed(t)
	case 'E': // [spec:ecma-48#8.3.86]
		t.at.column = 0
		line_feed(t)
	case 'M': // 8.3.104
		if t.at.row == t.top {
			rows_down(t, 1)
		} else {
			t.at.row = max(t.at.row - 1, 0)
		}
		t.at.wraps = false
	case 'c': reset(t)
	}
}

// [spec:ecma-48#5.4]
@(private)
sequence_take :: proc "contextless" (t: ^Terminal, byte: u8) {
	switch byte {
	case '0' ..= '9':
		if t.count == 0 {
			t.count = 1
		}
		value := &t.parameters[t.count - 1]
		value^ = min(value^ * 10 + int(byte - '0'), 1 << 16)
	case ';', ':':
		t.count = max(t.count, 1)
		if t.count < PARAMETERS_MOST {
			t.count += 1
			if byte == ':' {
				t.parts += {t.count - 1}
			}
		} else {
			t.parameters[t.count - 1] = 0 // too many, so nothing that is right can be made of the last
		}
	case '<' ..= '?': t.private = byte
	case ' ' ..= '/': t.between = byte
	case '@' ..= '~':
		t.state = .Plain
		sequence_do(t, byte)
	case 0x00 ..= 0x1F: control(t, byte)
	}
}

// A parameter, where 0 and none at all mean the same for most.
@(private)
parameter :: proc "contextless" (t: ^Terminal, number: int, otherwise := 1) -> int {
	value := t.parameters[number] if number < t.count else 0
	return value if value != 0 else otherwise
}

@(private)
sequence_do :: proc "contextless" (t: ^Terminal, byte: u8) {
	n := parameter(t, 0)
	here := t.at.row * t.columns + t.at.column
	line := t.at.row * t.columns
	if t.private != 0 || t.between != 0 {
		if t.private == '?' && t.between == 0 && (byte == 'h' || byte == 'l') {
			for i in 0 ..< t.count {
				mode_private(t, t.parameters[i], byte == 'h')
			}
		}
		if t.private == '?' && (byte == 'J' || byte == 'K') { // the same, but for what cannot be erased
			t.private = 0
			sequence_do(t, byte)
		}
		if t.between == '!' && byte == 'p' { // DECSTR
			t.pen, t.top, t.bottom, t.origin, t.insert, t.cursor = {}, 0, t.rows, false, false, true
			t.keys_as_application = false
		}
		return
	}
	switch byte {
	case '@': cells_insert(t, n) // [spec:ecma-48#8.3.64]
	case 'A': move(t, -n, 0) // 8.3.22
	case 'B', 'e': move(t, n, 0) // 8.3.19, 8.3.160
	case 'C', 'a': move(t, 0, n) // 8.3.20, 8.3.59
	case 'D': move(t, 0, -n) // 8.3.18
	case 'E': // 8.3.12
		move(t, n, 0)
		t.at.column = 0
	case 'F': // 8.3.13
		move(t, -n, 0)
		t.at.column = 0
	case 'G', '`': // 8.3.9, 8.3.57
		t.at.column, t.at.wraps = min(n, t.columns) - 1, false
	case 'H', 'f': go(t, n - 1, parameter(t, 1) - 1) // 8.3.21, 8.3.63
	case 'I': // 8.3.10
		t.at.column, t.at.wraps = min((t.at.column / TAB + n) * TAB, t.columns - 1), false
	case 'Z': // 8.3.7
		t.at.column, t.at.wraps = max(((t.at.column + TAB - 1) / TAB - n) * TAB, 0), false
	case 'J': // 8.3.39
		switch parameter(t, 0, 0) {
		case 0: clear(t, here, t.columns * t.rows)
		case 1: clear(t, 0, here + 1)
		case 2: clear(t, 0, t.columns * t.rows)
		}
	case 'K': // 8.3.41
		switch parameter(t, 0, 0) {
		case 0: clear(t, here, line + t.columns)
		case 1: clear(t, line, here + 1)
		case 2: clear(t, line, line + t.columns)
		}
	case 'L', 'M': // 8.3.67, 8.3.32
		if t.at.row >= t.top && t.at.row < t.bottom {
			top := t.top
			t.top = t.at.row
			if byte == 'L' {
				rows_down(t, n)
			} else {
				rows_up(t, n, false)
			}
			t.top = top
			t.at.column, t.at.wraps = 0, false
		}
	case 'P': // 8.3.26
		count := min(n, t.columns - t.at.column)
		part(t.cells, here)
		part(t.cells, here + count)
		copy(t.cells[here:line + t.columns - count], t.cells[here + count:line + t.columns])
		fill(t.cells[line + t.columns - count:line + t.columns], {pen = {ground = t.pen.ground}})
		t.at.wraps = false
	case 'S': rows_up(t, n) // 8.3.147
	case 'T': // 8.3.113. With more parameters it is about the mouse
		if t.count <= 1 {
			rows_down(t, n)
		}
	case 'X': clear(t, here, min(here + n, line + t.columns)) // 8.3.38
	case 'b': // 8.3.103
		if t.last != 0 {
			for _ in 0 ..< min(n, t.columns) { // our choice: more would fill the screen again and again, for a few bytes each
				put(t, t.last)
			}
		}
	case 'c': // 8.3.24: a VT102
		if parameter(t, 0, 0) == 0 {
			answer_add(t, "\x1B[?6c")
		}
	case 'd': go(t, n - 1, t.at.column) // 8.3.158
	case 'h', 'l': // 8.3.125, 8.3.106: only IRM, 7.2.10
		for i in 0 ..< t.count {
			if t.parameters[i] == 4 {
				t.insert = byte == 'h'
			}
		}
	case 'm': pen_set(t) // 8.3.117
	case 'n': // 8.3.35, and 8.3.14
		buffer: [32]u8
		switch parameter(t, 0, 0) {
		case 5: answer_add(t, "\x1B[0n")
		case 6: answer_add(t, fmt.bprintf(buffer[:], "\x1B[%i;%iR", t.at.row + 1 - (t.top if t.origin else 0), t.at.column + 1))
		}
	case 'r': // DECSTBM. https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Functions-using-CSI-_-ordered-by-the-final-character_s_
		bottom := min(parameter(t, 1, t.rows), t.rows)
		if n < bottom {
			t.top, t.bottom = n - 1, bottom
			go(t, 0, 0)
		}
	case 's': cursor_save(t)
	case 'u': cursor_restore(t)
	}
}

// DECSET. https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Functions-using-CSI-_-ordered-by-the-final-character_s_
@(private)
mode_private :: proc "contextless" (t: ^Terminal, mode: int, on: bool) {
	switch mode {
	case 1: t.keys_as_application = on
	case 6:
		t.origin = on
		go(t, 0, 0)
	case 7: t.wrap, t.at.wraps = on, false
	case 25: t.cursor = on
	case 47, 1047: screen_change(t, on)
	case 1048:
		if on {
			cursor_save(t)
		} else {
			cursor_restore(t)
		}
	case 1049: // https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h2-The-Alternate-Screen-Buffer
		if on && !t.alternate {
			cursor_save(t)
			screen_change(t, true)
			clear(t, 0, t.columns * t.rows)
		} else if !on && t.alternate {
			screen_change(t, false)
			cursor_restore(t)
		}
	case 2004: t.brackets = on // https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h2-Bracketed-Paste-Mode
	}
}

// [spec:ecma-48#8.3.117]. The parts of a color are divided by ; as xterm began it, or by : as it was meant.
@(private)
pen_set :: proc "contextless" (t: ^Terminal) {
	if t.count == 0 {
		t.pen = {}
	}
	for i := 0; i < t.count; i += 1 {
		if i in t.parts {
			continue // of something that is not known, or was done with
		}
		p := t.parameters[i]
		switch p {
		case 0:  t.pen = {}
		case 1:  t.pen.marks += {.Bold}
		case 2:  t.pen.marks += {.Faint}
		case 4:
			if i + 1 < t.count && i + 1 in t.parts && t.parameters[i + 1] == 0 {
				t.pen.marks -= {.Underline}
			} else {
				t.pen.marks += {.Underline}
			}
		case 7:  t.pen.marks += {.Reverse}
		case 8:  t.pen.marks += {.Hidden}
		case 21: t.pen.marks += {.Underline} // twice
		case 22: t.pen.marks -= {.Bold, .Faint}
		case 24: t.pen.marks -= {.Underline}
		case 27: t.pen.marks -= {.Reverse}
		case 28: t.pen.marks -= {.Hidden}
		case 30 ..= 37:   t.pen.color = INDEXED | Color(p - 30)
		case 39:          t.pen.color = 0
		case 40 ..= 47:   t.pen.ground = INDEXED | Color(p - 40)
		case 49:          t.pen.ground = 0
		case 90 ..= 97:   t.pen.color = INDEXED | Color(p - 90 + 8)
		case 100 ..= 107: t.pen.ground = INDEXED | Color(p - 100 + 8)
		case 38, 48, 58: // the last is for lines under the text, which have its color here
			color, used := color_read(t, i + 1)
			i += used
			if used > 0 && p == 38 {
				t.pen.color = color
			} else if used > 0 && p == 48 {
				t.pen.ground = color
			}
		}
	}
}

@(private)
color_read :: proc "contextless" (t: ^Terminal, from: int) -> (color: Color, used: int) {
	if from + 1 >= t.count {
		return 0, 0
	}
	switch t.parameters[from] {
	case 5: return INDEXED | Color(t.parameters[from + 1] & 0xFF), 2
	case 2:
		at := from + 1
		if from in t.parts { // 38:2:space:r:g:b, though many leave out the space
			end := from
			for end < t.count && (end in t.parts) {
				end += 1
			}
			at += 1 if end - from >= 5 else 0
		}
		if at + 2 < t.count {
			r, g, b := t.parameters[at], t.parameters[at + 1], t.parameters[at + 2]
			return DIRECT | Color(min(r, 255) << 16 | min(g, 255) << 8 | min(b, 255)), at + 3 - from
		}
	}
	return 0, 0
}

@(private)
answer_add :: proc "contextless" (t: ^Terminal, text: string) {
	if t.answer_count + len(text) <= len(t.answer) {
		t.answer_count += copy(t.answer[t.answer_count:], text)
	}
}

// -- The grid --

// From one cell to before another. They get the ground of the pen, as xterm's do.
@(private)
clear :: proc "contextless" (t: ^Terminal, from, to: int) {
	part(t.cells, from)
	part(t.cells, to)
	fill(t.cells[from:to], {pen = {ground = t.pen.ground}})
	t.at.wraps = false
}

// Half of a wide character does not stay: if one ends in this cell, neither half does.
@(private)
part :: proc "contextless" (cells: []Cell, at: int) {
	if at > 0 && at < len(cells) && .Second in cells[at].marks {
		cells[at - 1].character, cells[at].character = 0, 0
		cells[at].marks -= {.Second}
	}
}

@(private)
fill :: proc "contextless" (cells: []Cell, with: Cell) {
	for &cell in cells {
		cell = with
	}
}

@(private)
put :: proc "contextless" (t: ^Terminal, character: rune) {
	c := character
	if t.graphics[t.shift] && c >= '`' && c <= '~' {
		c = GRAPHICS[c - '`']
	}
	width := width_of(c)
	if width == 0 {
		return // it belongs to the character before, and there is one in each cell here
	}
	if t.at.wraps || t.at.column + width > t.columns {
		if t.wrap {
			t.at.column = 0
			line_feed(t)
		} else {
			t.at.column = t.columns - width
		}
	}
	if t.insert {
		cells_insert(t, width)
	}
	line := row(t, t.at.row)
	last := t.at.column + width - 1
	part(line, t.at.column)
	part(line, last + 1)
	line[t.at.column] = {c, t.pen}
	if width == 2 {
		line[last] = {' ', t.pen}
		line[last].marks += {.Second}
	}
	t.last = character
	t.at.wraps = last + 1 == t.columns && t.wrap
	t.at.column = min(last + 1, t.columns - 1)
}

// `, a, ... ~ as VT100 graphics: lines, corners, and some signs
@(private, rodata)
GRAPHICS := [31]rune {
	'◆', '▒', '␉', '␌', '␍', '␊', '°', '±', '␤', '␋', '┘', '┐', '┌', '└', '┼', '⎺',
	'⎻', '─', '⎼', '⎽', '├', '┤', '┴', '┬', '│', '≤', '≥', 'π', '≠', '£', '·',
}

// How many cells other terminals give it, roughly: Unicode Standard Annex #11 has the whole list, and #44 that of the
// signs that stand on others. https://www.unicode.org/reports/tr11/
width_of :: proc "contextless" (c: rune) -> int {
	switch c {
	case 0x300 ..= 0x36F, 0x200B ..= 0x200F, 0x20D0 ..= 0x20FF, 0xFE00 ..= 0xFE0F, 0xFEFF: return 0
	case 0x1100 ..= 0x115F, 0x2E80 ..= 0x303E, 0x3041 ..= 0xA4CF, 0xAC00 ..= 0xD7A3, 0xF900 ..= 0xFAFF,
	     0xFE30 ..= 0xFE6F, 0xFF00 ..= 0xFF60, 0xFFE0 ..= 0xFFE6, 0x1F300 ..= 0x1F64F, 0x1F900 ..= 0x1F9FF,
	     0x20000 ..= 0x3FFFD: return 2
	}
	return 1
}

@(private)
move :: proc "contextless" (t: ^Terminal, rows, columns: int) {
	// Whoever is within the rows that scroll stays there.
	least := t.top if t.at.row >= t.top else 0
	most := t.bottom - 1 if t.at.row < t.bottom else t.rows - 1
	t.at.row = clamp(t.at.row + rows, least, most)
	t.at.column = clamp(t.at.column + columns, 0, t.columns - 1)
	t.at.wraps = false
}

@(private)
go :: proc "contextless" (t: ^Terminal, row, column: int) {
	from, to := 0, t.rows
	if t.origin {
		from, to = t.top, t.bottom
	}
	t.at = {clamp(from + row, from, to - 1), clamp(column, 0, t.columns - 1), false}
}

@(private)
line_feed :: proc "contextless" (t: ^Terminal) {
	t.at.wraps = false
	if t.at.row == t.bottom - 1 {
		rows_up(t, 1)
	} else if t.at.row < t.rows - 1 {
		t.at.row += 1
	}
}

@(private)
rows_up :: proc "contextless" (t: ^Terminal, most: int, leaves := true) {
	count := min(most, t.bottom - t.top)
	if leaves && t.top == 0 && !t.alternate && t.scrolled != nil {
		for i in 0 ..< count {
			t.scrolled(t.user_ptr, row(t, i))
		}
	}
	from, to := t.top * t.columns, t.bottom * t.columns
	copy(t.cells[from:to], t.cells[from + count * t.columns:to])
	clear(t, to - count * t.columns, to)
}

@(private)
rows_down :: proc "contextless" (t: ^Terminal, most: int) {
	count := min(most, t.bottom - t.top)
	from, to := t.top * t.columns, t.bottom * t.columns
	copy(t.cells[from + count * t.columns:to], t.cells[from:to])
	clear(t, from, from + count * t.columns)
}

@(private)
cells_insert :: proc "contextless" (t: ^Terminal, most: int) {
	count := min(most, t.columns - t.at.column)
	line := row(t, t.at.row)[t.at.column:]
	part(line, len(line) - count) // the end of the row, where one is cut off
	copy(line[count:], line)
	from := t.at.row * t.columns + t.at.column
	clear(t, from, from + count)
}

@(private)
cursor_save :: proc "contextless" (t: ^Terminal) {
	t.saved = {t.at, t.pen, t.graphics, t.shift, t.origin}
}

@(private)
cursor_restore :: proc "contextless" (t: ^Terminal) {
	s := &t.saved
	t.at, t.pen, t.graphics, t.shift, t.origin = s.at, s.pen, s.graphics, s.shift, s.origin
	if t.origin { // the rows that scroll can be others by now
		t.at.row = clamp(t.at.row, t.top, t.bottom - 1)
	}
}

@(private)
screen_change :: proc "contextless" (t: ^Terminal, alternate: bool) {
	if alternate != t.alternate {
		t.alternate = alternate
		t.cells, t.other = t.other, t.cells
		t.saved, t.saved_other = t.saved_other, t.saved
		if alternate { // the place is the same on both, and is saved for each
			t.saved = t.saved_other
		}
	}
}
