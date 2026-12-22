package edit

import "lib:app"
import "lib:font"
import "lib:proto"
import "lib:theme"

// The picture.

GUTTER :: 6 // columns: the number of the line, and a space

g_top: int // the start of the first line on show
g_left: int // the first column on show

view_rows :: proc "contextless" () -> int {
	return max(app.g_grid.rows - 1, 1)
}

view_draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	view_follow()
	at, number := g_top, line_number(g_top)
	here := line_number(g_head)
	from, to := selected()
	bracket := g_head if g_mode != .Insert || bracket_find(g_head) >= 0 else g_head - 1
	other := bracket_find(bracket)
	bracket = bracket if other >= 0 else -1
	lexer := lexer_open(g_top)
	end_us := proto.now_us() + MARKING_US
	for row in 0 ..< app.g_grid.rows - 1 {
		if at < 0 {
			break
		}
		line := app.row(row, theme.HOVER if number == here else theme.BG)
		if number == here {
			put_number(line, number + 1, theme.FG_HI)
		} else { // how far it is to this one
			put_number(line, abs(number - here), theme.MUTED)
		}
		lexer_line(&lexer, at)
		marks := marks_begin(at, end_us)
		for place in ([?]int{bracket, other}) { // under the rest
			if place < at || place > marks.end {
				continue
			}
			if x := GUTTER + column_of(place) - g_left; x >= GUTTER && x < len(line) {
				line[x].ground = theme.BORDER_HI
			}
		}
		at = line_draw(line, at, from, to, &lexer, &marks)
		lexer_finish(&lexer)
		number += 1
	}
	status_draw(app.row(app.g_grid.rows - 1, theme.SURFACE))
	title_set()
	app.end()
}

// Moves what is on show so that the cursor is.
view_follow :: proc "contextless" () {
	rows := view_rows()
	g_top = min(g_top, line_start(g_count))
	g_top = line_start(g_top)
	line, top := line_number(g_head), line_number(g_top)
	if line < top || line >= top + 2 * rows {
		g_top = line_move(g_head, -rows / 2 if line != top - 1 else 0)
	} else if line >= top + rows {
		g_top = line_move(g_top, line - top - rows + 1)
	}
	column, columns := column_of(g_head), max(app.g_grid.columns - GUTTER, 1)
	if column < g_left {
		g_left = column
	} else if column >= g_left + columns {
		g_left = column - columns + 1
	}
}

// The mouse wheel: the cursor comes along if it would be left behind.
view_scroll :: proc "contextless" (lines: int) {
	g_top = line_move(g_top, lines)
	line, top := line_number(g_head), line_number(g_top)
	if by := clamp(line, top, top + view_rows() - 1) - line; by != 0 {
		move_lines(by)
	}
}

// The character at a pixel.
view_place :: proc "contextless" (x, y: int) -> int {
	row := clamp((y - app.g_grid.padding) / app.g_grid.height, 0, view_rows() - 1)
	return column_find(line_move(g_top, row), max((x - app.g_grid.padding) / app.g_grid.width - GUTTER, 0) + g_left)
}

// Draws one line of the text, and returns the start of the next; -1 if there is none.
line_draw :: proc "contextless" (line: []font.Cell, start, from, to: int, lexer: ^Lexer, marks: ^Marks) -> int {
	column, at := 0, start
	for {
		c, bytes := character(at)
		after := column_after(column, c)
		color, marked := lexer_color(lexer, at), is_marked(marks, at)
		for i in column ..< after {
			x := GUTTER + i - g_left
			if x < GUTTER || x >= len(line) {
				continue
			}
			cell := &line[x]
			cell.color = color
			if marked {
				cell.ground = theme.FOUND
			}
			if at >= from && at < to && (g_mode != .Insert || to - from > 1) {
				cell.ground = theme.SELECTED
			}
			switch c {
			case '\t', '\n', 0:   cell.character = ' '
			case 1 ..< ' ', 0x7F: cell.character = 0xB7 // a dot in the middle
			case:                 cell.character = c
			}
			if at == g_head && i == column {
				#partial switch g_mode {
				case .Insert: cell.cursor, cell.color = .Bar, theme.FG_HI
				case .Select: cell.cursor, cell.color = .Underline, theme.ACCENT
				case:         cell.cursor, cell.color, cell.ground = .Block, theme.FG_HI, theme.BG
				}
			}
		}
		if bytes == 0 {
			return -1
		}
		at += bytes
		if c == '\n' {
			return at
		}
		column = after
		if column - g_left > len(line) {
			end := line_end(at)
			return end + 1 if end < g_count else -1
		}
	}
}

// So that it ends before the last column of the gutter. Only its last digits if there are more.
put_number :: proc "contextless" (line: []font.Cell, number: int, color: u32) {
	buffer: [20]u8
	digits := proto.format_u64(&buffer, u64(number))
	digits = digits[max(len(digits) - GUTTER + 1, 0):]
	app.put(line, GUTTER - 1 - len(digits), digits, color)
}

status_draw :: proc "contextless" (line: []font.Cell) {
	x: int
	switch g_mode {
	case .Normal: x = app.put(line, 1, "NOR", theme.ACCENT)
	case .Insert: x = app.put(line, 1, "INS", theme.OK)
	case .Select: x = app.put(line, 1, "SEL", theme.WARN)
	case .Command, .Search:
		x = app.put(line, 0, ":" if g_mode == .Command else "/", theme.WARN)
		x = app.put(line, x, string(g_prompt[:g_prompt_count]), theme.FG_HI)
		if x < len(line) {
			line[x].cursor = .Bar
		}
		return
	}
	// On the right: the keys that wait for more, and where the cursor is. The rest has what is left.
	buffers: [3][20]u8
	number := proto.format_u64(&buffers[0], u64(line_number(g_head) + 1))
	column := proto.format_u64(&buffers[1], u64(column_of(g_head) + 1))
	place := len(line) - len(number) - len(column) - 2
	if place <= x + 12 {
		return
	}
	app.put(line, app.put(line, app.put(line, place, number, theme.FG), ":", theme.MUTED_HI), column, theme.FG)
	place -= 10
	waiting := app.put(line, place, proto.format_u64(&buffers[2], u64(g_times)), theme.WARN) if g_times > 0 else place
	if g_pending > ' ' {
		app.put(line, waiting, string(([^]u8)(&g_pending)[:1]), theme.WARN)
	}
	rest := line[:place - 1]
	x += 2
	if g_message == "" || x + len(g_path) + len(g_message) + 6 <= len(rest) {
		x = app.put(rest, x, g_path, theme.FG)
		x = app.put(rest, x + 1, "[+]", theme.WARN) if g_modified else x
		x += 2
	}
	app.put(rest, x, g_message, theme.WARN)
}

// Its name, and whether it has changes, for the bar.
title_set :: proc "contextless" () {
	w := proto.g_window
	n := copy(w.title[:], g_path[max(len(g_path) - len(w.title) + 4, 0):])
	if g_modified {
		n += copy(w.title[n:], " [+]")
	}
	w.title_count = u32(n)
}
