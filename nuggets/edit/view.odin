package edit

import "../../userspace/lib/sys"
import "../font"
import "../window"

// The picture: a grid of characters, of which only those that changed are drawn.

CELLS_MOST :: 48 * 1024 // our choice: more than a screen has
GUTTER     :: 6 // columns: the number of the line, and a space

GROUND :: u32(0x0B0E14)
SLATE  :: u32(0x3B4252)
DIM    :: u32(0x5E6B82)
ASH    :: u32(0xD8DEE9)
FROST  :: u32(0x88C0D0)
GREEN  :: u32(0x76B87A)
GOLD   :: u32(0xEBCB8B)

Cell :: struct {
	c:             rune,
	color, ground: u32,
}

g_wanted, g_shown: [CELLS_MOST]Cell
g_columns, g_rows: int
g_top: int // the start of the first line on show
g_left: int // the first column on show

view_open :: proc "contextless" () {
	file := ([^]u8)(uintptr(d) + uintptr(d.font_at))[:d.font_bytes]
	size := clamp(int(w.text_size), 14, 48)
	if !font.text_open(&g_draw, file, size) {
		kernel_ask(.Close)
	}
}

view_rows :: proc "contextless" () -> int {
	return max(g_rows - 1, 1)
}

// Takes on the size that the desktop wants. False while it wants none.
view_resize :: proc "contextless" () -> bool {
	width, height := int(w.width), int(w.height)
	if width == int(w.drawn_width) && height == int(w.drawn_height) {
		return width > 0
	}
	if width <= 0 || height <= 0 || width > 1 << 15 || height > 1 << 15 || size_of(window.Window) + width * height * size_of(u32) > int(d.window_bytes) {
		return false
	}
	g_columns, g_rows = width / g_draw.width, height / g_draw.height
	if g_columns * g_rows > CELLS_MOST {
		g_rows = CELLS_MOST / g_columns
	}
	w.drawn_width, w.drawn_height = u32(width), u32(height)
	for &pixel in window.pixels(w)[:width * height] {
		pixel = GROUND
	}
	for &cell in g_shown {
		cell = {}
	}
	window.change(w, 0, height)
	return true
}

view_draw :: proc "contextless" () {
	if !view_resize() {
		return
	}
	view_follow()
	wanted := g_wanted[:g_columns * g_rows]
	for &cell in wanted {
		cell = {' ', ASH, GROUND}
	}
	at, number := g_top, line_number(g_top)
	from, to := selected()
	for row in 0 ..< g_rows - 1 {
		line := wanted[row * g_columns:][:g_columns]
		if at <= g_count && at >= 0 {
			put_number(line, number + 1, ASH if g_head >= at && g_head <= line_end(at) else DIM)
			at = line_draw(line, at, from, to)
			number += 1
		}
	}
	if g_rows > 0 {
		status_draw(wanted[(g_rows - 1) * g_columns:])
	}
	title_set()

	first, last := g_rows, -1
	target := font.Target{window.pixels(w), int(w.drawn_width), int(w.drawn_width), int(w.drawn_height)}
	for cell, i in wanted {
		if cell != g_shown[i] {
			g_shown[i] = cell
			row := i / g_columns
			font.text_put(&g_draw, target, i % g_columns * g_draw.width, row * g_draw.height, cell.c, cell.color, cell.ground)
			first, last = min(first, row), row
		}
	}
	if last >= 0 {
		window.change(w, first * g_draw.height, (last + 1) * g_draw.height)
	}
	sys.event_raise(window.CHANGED)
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
	column, columns := column_of(g_head), max(g_columns - GUTTER, 1)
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
	row := clamp(y / g_draw.height, 0, view_rows() - 1)
	return column_find(line_move(g_top, row), max(x / g_draw.width - GUTTER, 0) + g_left)
}

// Draws one line of the text, and returns the start of the next; -1 if there is none.
line_draw :: proc "contextless" (line: []Cell, start, from, to: int) -> int {
	column, at := 0, start
	for {
		c, bytes := character(at)
		after := column_after(column, c)
		ground := GROUND
		if at >= from && at < to {
			ground = SLATE
		}
		for i in column ..< after {
			x := GUTTER + i - g_left
			if x < GUTTER || x >= len(line) {
				continue
			}
			cell := &line[x]
			cell.ground = ground
			cell.c = ' ' if c == '\t' || c == '\n' || c == 0 else c if c >= ' ' && c != 0x7F else 0xB7
			if at == g_head && i == column {
				cell.color, cell.ground = GROUND, GREEN if g_mode == .Insert else ASH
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

put :: proc "contextless" (line: []Cell, x: int, text: string, color: u32) -> int {
	x := x
	for c in text {
		if x < len(line) {
			line[x].c, line[x].color = c, color
		}
		x += 1
	}
	return x
}

// So that it ends before the last column of the gutter.
put_number :: proc "contextless" (line: []Cell, number: int, color: u32) {
	number := number
	for x := GUTTER - 2; x >= 0; x -= 1 {
		if x < len(line) {
			line[x].c, line[x].color = '0' + rune(number % 10), color
		}
		number /= 10
		if number == 0 {
			break
		}
	}
}

status_draw :: proc "contextless" (line: []Cell) {
	#partial switch g_mode {
	case .Command, .Search:
		x := put(line, 0, ":" if g_mode == .Command else "/", GOLD)
		x = put(line, x, string(g_prompt[:g_prompt_count]), ASH)
		if x < len(line) {
			line[x].ground = ASH
		}
		return
	}
	x := put(line, 0, "INS" if g_mode == .Insert else "SEL" if g_mode == .Select else "NOR", GREEN if g_mode == .Insert else FROST)
	put(line, x + 2, g_message, GOLD)
	number := len(line) - 6
	if number > 16 {
		put_number(line[number:], column_of(g_head) + 1, DIM)
		put_number(line[number - 6:], line_number(g_head) + 1, DIM)
	}
}

// Its name, and whether it has changes, for the desktop to show.
title_set :: proc "contextless" () {
	path := string(d.path[:min(int(d.path_count), len(d.path))])
	n := copy(w.title[:], path[max(len(path) - len(w.title) + 4, 0):])
	if g_modified {
		n += copy(w.title[n:], " [+]")
	}
	w.title_count = u32(n)
}
