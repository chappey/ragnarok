package edit

import "lib:draw/font"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:ui/app"
import "lib:ui/theme"

// The picture.

GUTTER       :: 6 // columns: the number of the line, and a mark if it has changed
GUTTER_SMALL :: 2 // without the number
MARGIN       :: 3 // our choice: rows that are on show above and below the cursor

g_tab_ends: [TABS_MOST]int // the column behind each tab in the first row; 0: it is not on show
g_cursor_row: int // in the view with the keys

// The tabs have a row if there is more than one.
bar_rows :: proc "contextless" () -> int {
	return 1 if g_tab_count > 1 && app.g_grid.rows > 3 else 0
}

gutter :: proc "contextless" () -> int {
	return GUTTER if g_numbers && v.rect.columns >= 24 else GUTTER_SMALL if v.rect.columns >= 8 else 0
}

view_draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	views_place()
	end_us := ipc.now_us() + MARKING_US
	if g_view_count > 1 && !g_zoomed {
		focus, mode, classic := v, g_mode, g_classic
		for &view in g_views {
			if view.is_used && &view != focus { // as if it had the keys
				v, g, g_mode, g_classic = &view, view.b, .Normal, false
				text_draw(end_us, focus = false)
			}
		}
		v, g, g_mode, g_classic = focus, focus.b, mode, classic
		borders_draw()
	}
	text_draw(end_us, focus = true)
	if bar_rows() > 0 {
		bar_draw(app.row(0, theme.SURFACE))
	}
	popups_draw()
	status_draw(app.row(app.g_grid.rows - 1, theme.SURFACE))
	title_set()
	app.end()
}

// A part of a row of the window
cells_of :: proc "contextless" (row, from, columns: int) -> []font.Cell {
	line := app.row(row)
	first := clamp(from, 0, len(line))
	return line[first:clamp(from + columns, first, len(line))]
}

// Moves what is on show so that the cursor is, unless the wheel has moved it away.
view_follow :: proc "contextless" () {
	rows := v.rect.rows
	v.top = row_start(min(v.top, g.count))
	head := primary().head
	if !v.loose {
		margin := min(MARGIN, (rows - 1) / 2)
		target := row_start(head)
		if target < row_move(v.top, margin) {
			far := row_move(target, rows) < v.top
			v.top = min(row_move(target, -rows / 2 if far else -margin), v.top)
		} else if last := row_move(v.top, rows - 1 - margin); target > last {
			far := target > row_move(last, rows)
			v.top = row_move(target, -rows / 2 if far else -(rows - 1 - margin))
		}
	}
	if g_wrap {
		v.left = 0
		return
	}
	if !v.loose {
		column, columns := column_of(head), text_columns()
		if column < v.left {
			v.left = column
		} else if column >= v.left + columns {
			v.left = column - columns + 1
		}
	}
}

// The mouse wheel. The cursor stays where it is, and the next key goes back to it.
view_scroll :: proc "contextless" (event: ipc.Event, rows: int) {
	column, row := app.cell_at(event)
	focus := v
	if view := view_at(column, row); view != nil {
		v, g = view, view.b
	}
	rows_scroll(rows)
	v, g = focus, focus.b
}

rows_scroll :: proc "contextless" (rows: int) {
	v.top = row_move(row_start(min(v.top, g.count)), rows)
	v.loose = true
}

// The character at a cell of the window.
view_place :: proc "contextless" (column, row: int) -> int {
	down := clamp(row - v.rect.y, 0, max(v.rect.rows - 1, 0))
	return row_find(row_move(row_start(min(v.top, g.count)), down), max(column - v.rect.x - gutter(), 0) + v.left)
}

@(private="file")
text_draw :: proc "contextless" (end_us: u64, focus: bool) {
	view_follow()
	marks_update()
	r := v.rect
	if r.rows < 1 || r.columns < 1 {
		return
	}
	margin := gutter()
	head := primary().head
	at := v.top
	number, here := line_number(at), line_number(head)
	other := bracket_find(head) if !are_gaps() else -1
	bracket := head
	if are_gaps() {
		bracket = head - 1
		if other = bracket_find(bracket); other < 0 {
			bracket = head
			other = bracket_find(head)
		}
	}
	bracket = bracket if other >= 0 else -1

	d := Drawing{focus = focus, bracket = bracket, other = other, left = v.left, margin = margin}
	first := line_start(at)
	for low, high := 0, v.count; low < high; { // the first range that ends on show
		middle := (low + high) / 2
		if max(v.ranges[middle].anchor, v.ranges[middle].head) < at {
			low = middle + 1
		} else {
			high = middle
		}
		d.range = low
	}
	lexer := lexer_open(first)
	begins := at == first
	marks: Marks
	if !begins {
		lexer_line(&lexer, first)
		marks = marks_begin(first, end_us)
		d.text = text_start(first)
	}
	for row in 0 ..< r.rows {
		if at < 0 || at > g.count {
			break
		}
		line := cells_of(r.y + row, r.x, r.columns)
		if number == here {
			for &cell in line {
				cell.ground = theme.HOVER
			}
		}
		if begins {
			lexer_line(&lexer, at)
			marks = marks_begin(at, end_us)
			d.text = text_start(at)
			if d.text >= g.count || g.text[d.text] == '\n' {
				d.text = at // no guides in an empty line
			}
			if margin == GUTTER {
				shown := number + 1 if number == here || g_absolute else abs(number - here)
				put_number(line, shown, theme.FG_HI if number == here else theme.MUTED)
			}
		} else if margin == GUTTER && len(line) > 4 {
			line[4].character, line[4].color = 0xB7, theme.MUTED // a dot in the middle: the line goes on here
		}
		if margin > 0 && len(line) >= margin {
			#partial switch mark_at(number) {
			case .Added:   line[margin - 1].character, line[margin - 1].color = 0x258E, theme.OK // the left quarter
			case .Changed: line[margin - 1].character, line[margin - 1].color = 0x258E, theme.WARN
			case .Gone:
				if begins {
					line[margin - 1].character, line[margin - 1].color = 0x2594, theme.ERR // the upper eighth
				}
			}
		}
		if focus && head >= at {
			g_cursor_row = row
		}
		end, in_line := row_end(at)
		row_draw(&d, line, at, end, &lexer, &marks)
		at = end
		begins = !in_line
		if begins {
			lexer_finish(&lexer)
			number += 1
		}
	}
}

// What all rows of a view have in common
@(private="file")
Drawing :: struct {
	focus:          bool,
	bracket, other: int, // two that belong together, or -1
	left, margin:   int,
	range:          int, // the first one that does not end before the next place
	text:           int, // the first character of the line that is no space
}

@(private="file")
row_draw :: proc "contextless" (d: ^Drawing, line: []font.Cell, start, end: int, lexer: ^Lexer, marks: ^Marks) {
	column, at := 0, start
	step := g.indent if g.indent > 0 else g_tab_width
	gaps := are_gaps()
	for at < end {
		c, bytes := character(at)
		after := column_after(column, c)
		color, marked := lexer_color(lexer, at), is_marked(marks, at)
		for d.range < v.count && max(v.ranges[d.range].anchor, v.ranges[d.range].head) < at {
			d.range += 1
		}
		is_selected, cursor := false, -1
		for i in max(d.range - 1, 0) ..< min(d.range + 2, v.count) {
			r := v.ranges[i]
			from, to := min(r.anchor, r.head), max(r.anchor, r.head)
			is_selected ||= at >= from && (at < to || at == to && !gaps)
			cursor = i if r.head == at else cursor
		}
		for i in column ..< after {
			x := d.margin + i - d.left
			if x < d.margin || x >= len(line) {
				continue
			}
			cell := &line[x]
			cell.color = color
			if marked {
				cell.ground = theme.FOUND
			}
			if at == d.bracket || at == d.other {
				cell.ground = theme.BORDER_HI
			}
			if is_selected {
				cell.ground = theme.SELECTED
			}
			switch c {
			case '\t', '\n', 0:   cell.character = ' '
			case 1 ..< ' ', 0x7F: cell.character = 0xB7 // a dot in the middle
			case:                 cell.character = c
			}
			if g_guides && at < d.text && i % step == 0 && (c == ' ' || c == '\t') {
				cell.character, cell.color = 0x2502, theme.BORDER // a line from top to bottom
			}
			if cursor >= 0 && i == column {
				cursor_draw(cell, d.focus, cursor == v.primary)
			}
		}
		if bytes == 0 {
			return
		}
		at += bytes
		column = after
		if column - d.left > len(line) {
			return
		}
	}
}

@(private="file")
cursor_draw :: proc "contextless" (cell: ^font.Cell, focus, is_primary: bool) {
	switch {
	case !focus || g_mode == .Pick:
		cell.ground = theme.BORDER_HI
	case are_gaps():
		cell.cursor, cell.color = .Bar, theme.FG_HI if is_primary else theme.ACCENT
	case !is_primary:
		cell.color, cell.ground = theme.BG, theme.MUTED_HI
	case g_mode == .Select:
		cell.cursor, cell.color, cell.ground = .Block, theme.WARN, theme.BG
	case:
		cell.cursor, cell.color, cell.ground = .Block, theme.FG_HI, theme.BG
	}
}

// So that it ends before the last column of the gutter. Only its last digits if there are more.
@(private="file")
put_number :: proc "contextless" (line: []font.Cell, number: int, color: u32) {
	buffer: [20]u8
	digits := strconv.format_u64(&buffer, u64(number))
	digits = digits[max(len(digits) - GUTTER + 1, 0):]
	app.put(line, GUTTER - 1 - len(digits), digits, color)
}

name_of :: proc "contextless" (b: ^Buffer) -> string {
	start := len(b.path)
	for start > 0 && b.path[start - 1] != '/' {
		start -= 1
	}
	return b.path[start:]
}

// The names of the views, and the lines between them
@(private="file")
borders_draw :: proc "contextless" () {
	for &view in g_views {
		if !view.is_used {
			continue
		}
		r := view.rect
		line := cells_of(r.y + r.rows, r.x, r.columns)
		focus := &view == v
		for &cell in line {
			cell.ground = theme.SELECTED if focus else theme.SURFACE
		}
		x := app.put(line, 1, name_of(view.b), theme.FG_HI if focus else theme.MUTED_HI)
		if is_unsaved(view.b) {
			app.put(line, x + 1, "[+]", theme.WARN)
		}
		if r.x > 0 {
			for y in r.y ..= r.y + r.rows {
				for &cell in cells_of(y, r.x - 1, 1) {
					cell = {0x2502, theme.BORDER_HI, theme.BG, .None}
				}
			}
		}
	}
}

// The names of the files. If there is no room for all, those on the left give way to the one on show.
@(private="file")
bar_draw :: proc "contextless" (line: []font.Cell) {
	SIGNS :: 24 // our choice: of a name
	g_tab_ends = {}
	first, room := g_tab, len(line)
	for ; first >= 0; first -= 1 {
		room -= min(len(name_of(g_tabs[first])), SIGNS) + 4
		if room < 0 {
			break
		}
	}
	x := 0
	for i in min(first + 1, g_tab) ..< g_tab_count {
		b := g_tabs[i]
		name, start := name_of(b), x
		color := theme.FG_HI if i == g_tab else theme.MUTED_HI
		x = app.put(line, x + 1, name[:min(len(name), SIGNS)], color)
		x = app.put(line, x, "+ " if is_unsaved(b) else "  ", theme.ERR if b.stale else theme.WARN)
		x += 1
		g_tab_ends[i] = x
		if i == g_tab {
			for &cell in line[min(start, len(line)):min(x, len(line))] {
				cell.ground = theme.SELECTED
			}
		}
	}
}

// The tab at a pixel, or -1.
bar_place :: proc "contextless" (x, y: int) -> int {
	if bar_rows() == 0 || y >= app.g_grid.padding + app.g_grid.height {
		return -1
	}
	column := (x - app.g_grid.padding) / max(app.g_grid.width, 1)
	for end, i in g_tab_ends[:g_tab_count] {
		if column < end {
			return i
		}
	}
	return -1
}

@(rodata)
g_prompts := #partial [Mode]string {
	.Command = ":", .Search = "/", .Line = "Go to line ", .Open = "Open ", .Find = "Find ", .With = "Replace with ",
	.Narrow = "Select ", .Split = "Split at ", .Keep = "Keep those with ", .Drop = "Drop those with ",
}

@(private="file")
status_draw :: proc "contextless" (line: []font.Cell) {
	x: int
	#partial switch g_mode {
	case .Insert:        x = pill_put(line, " EDIT " if g_classic else " INS ", theme.OK)
	case .Select:        x = pill_put(line, " SEL ", theme.WARN)
	case .Ask:
		x = app.put(line, 1, "Replace this one?  ", theme.WARN)
		for part, i in ([?]string{"y ", "yes  ", "n ", "no  ", "a ", "all that are left  ", "Esc ", "end"}) {
			x = app.put(line, x, part, theme.ACCENT if i % 2 == 0 else theme.FG)
		}
		return
	case .Normal, .Pick: x = pill_put(line, " NOR ", theme.ACCENT)
	case:
		x = app.put(line, 0, g_prompts[g_mode], theme.WARN)
		room := len(line) - x - 1
		if left := room - len(g_message) - 2; g_message != "" && left >= 8 {
			room = left
		}
		x = app.put(line, x, prompt_end_of(room), theme.FG_HI)
		if x < len(line) {
			line[x].cursor, line[x].color = .Bar, theme.FG_HI
		}
		if x + 2 + len(g_message) < len(line) {
			app.put(line, len(line) - len(g_message) - 1, g_message, theme.WARN)
		}
		return
	}
	// On the right: how many cursors there are, the keys that wait for more, and where the cursor is. The rest has
	// what is left.
	head := primary().head
	buffer: [64]u8
	place := fmt.bprintf(buffer[:], "%i:%i", line_number(head) + 1, column_of(head) + 1)
	right := len(line) - len(place) - 1
	if right <= x + 2 {
		return
	}
	app.put(line, right, place, theme.FG)
	if text := encoding_text(g); text != "" && right - len(text) - 2 > x + 2 {
		right -= len(text) + 2
		app.put(line, right, text, theme.MUTED_HI)
	}
	if v.count > 1 {
		many := fmt.bprintf(buffer[:], "%i/%i sel", v.primary + 1, v.count)
		if right - len(many) - 2 > x + 2 {
			right -= len(many) + 2
			app.put(line, right, many, theme.ACCENT)
		}
	}
	if g_times > 0 || g_pending != .None {
		key := [1]u8{u8(g_pending_key)}
		waiting := pending_text(g_pending) if g_pending != .To_Character else string(key[:])
		typed := fmt.bprintf(buffer[:], "%i%s", g_times, waiting) if g_times > 0 else waiting
		if right - len(typed) - 2 > x + 2 {
			right -= len(typed) + 2
			app.put(line, right, typed, theme.WARN)
		}
	}
	rest := line[:right - 1]
	x += 1
	if g_message == "" || x + len(g.path) + len(g_message) + 6 <= len(rest) {
		x = app.put(rest, x, g.path, theme.FG)
		x = app.put(rest, x + 1, "[+]", theme.WARN) if is_unsaved(g) else x
		x += 2
	}
	app.put(rest, x, g_message, theme.WARN)
}

@(private="file")
pill_put :: proc "contextless" (line: []font.Cell, text: string, ground: u32) -> int {
	for &cell in line[:min(len(text), len(line))] {
		cell.ground = ground
	}
	return app.put(line, 0, text, theme.ON_ACCENT)
}

// Its name, and whether it has changes, for the bar.
@(private="file")
title_set :: proc "contextless" () {
	w := ipc.g_window
	n := copy(w.title[:], g.path[max(len(g.path) - len(w.title) + 4, 0):])
	if is_unsaved(g) {
		n += copy(w.title[n:], " [+]")
	}
	w.title_count = u32(n)
}