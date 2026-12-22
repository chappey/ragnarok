package edit

import "lib:font"
import "lib:proto"
import "lib:theme"

// The picture.

GUTTER :: 6 // columns: the number of the line, and a space

g_top: int // the start of the first line on show
g_left: int // the first column on show

view_open :: proc "contextless" () {
	g_draw.padding = theme.PADDING
	if !font.text_open(&g_draw.renderer, proto.font_map(), int(clamp(g_window.text_size, 8, 48))) {
		proto.exit("There is no font")
	}
}

view_rows :: proc "contextless" () -> int {
	return max(g_draw.rows - 1, 1)
}

view_draw :: proc "contextless" () {
	width, height, new, ok := proto.window_resize()
	if !ok {
		return
	}
	target := font.Target{proto.pixels(g_window), width, width, height}
	if new || g_draw.columns == 0 {
		font.grid_resize(&g_draw, target, theme.BG)
	}
	view_follow()
	font.grid_clear(&g_draw, theme.FG, theme.BG)
	at, number := g_top, line_number(g_top)
	here := line_number(g_head)
	from, to := selected()
	for row in 0 ..< g_draw.rows - 1 {
		line := font.grid_row(&g_draw, row)
		if at >= 0 && at <= g_count {
			if number == here { // the others say how far it is to them
				for &cell in line {
					cell.ground = theme.HOVER
				}
			}
			put_number(line, number + 1 if number == here else abs(number - here), theme.FG_HI if number == here else theme.MUTED)
			at = line_draw(line, at, from, to)
			number += 1
		}
	}
	status_draw(font.grid_row(&g_draw, g_draw.rows - 1))
	title_set()
	top, end := font.grid_show(&g_draw, target)
	if new {
		top, end = 0, height
	}
	if end > 0 {
		proto.window_show(top, end)
	}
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
	column, columns := column_of(g_head), max(g_draw.columns - GUTTER, 1)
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
	row := clamp((y - g_draw.padding) / g_draw.height, 0, view_rows() - 1)
	return column_find(line_move(g_top, row), max((x - g_draw.padding) / g_draw.width - GUTTER, 0) + g_left)
}

// Draws one line of the text, and returns the start of the next; -1 if there is none.
line_draw :: proc "contextless" (line: []font.Cell, start, from, to: int) -> int {
	column, at := 0, start
	for {
		c, bytes := character(at)
		after := column_after(column, c)
		for i in column ..< after {
			x := GUTTER + i - g_left
			if x < GUTTER || x >= len(line) {
				continue
			}
			cell := &line[x]
			if at >= from && at < to && (g_mode != .Insert || to - from > 1) {
				cell.ground = theme.SELECTED
			}
			cell.character = ' ' if c == '\t' || c == '\n' || c == 0 else c if c >= ' ' && c != 0x7F else 0xB7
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

// So that it ends before the last column of the gutter.
put_number :: proc "contextless" (line: []font.Cell, number: int, color: u32) {
	number := number
	for x := GUTTER - 2; x >= 0; x -= 1 {
		if x < len(line) {
			line[x].character, line[x].color = '0' + rune(number % 10), color
		}
		number /= 10
		if number == 0 {
			break
		}
	}
}

status_draw :: proc "contextless" (line: []font.Cell) {
	for &cell in line {
		cell.ground = theme.SURFACE
	}
	#partial switch g_mode {
	case .Command, .Search:
		x := font.grid_put(line, 0, ":" if g_mode == .Command else "/", theme.WARN)
		x = font.grid_put(line, x, string(g_prompt[:g_prompt_count]), theme.FG_HI)
		if x < len(line) {
			line[x].cursor = .Bar
		}
		return
	}
	x := font.grid_put(line, 0, "INS" if g_mode == .Insert else "SEL" if g_mode == .Select else "NOR", theme.OK if g_mode == .Insert else theme.WARN if g_mode == .Select else theme.ACCENT)
	font.grid_put(line, x + 2, g_message, theme.WARN)
	number := len(line) - 6
	if number > 16 {
		put_number(line[number:], column_of(g_head) + 1, theme.MUTED_HI)
		put_number(line[number - 6:], line_number(g_head) + 1, theme.MUTED_HI)
	}
}

// Its name, and whether it has changes, for the bar.
title_set :: proc "contextless" () {
	w := g_window
	n := copy(w.title[:], g_path[max(len(g_path) - len(w.title) + 4, 0):])
	if g_modified {
		n += copy(w.title[n:], " [+]")
	}
	w.title_count = u32(n)
}
