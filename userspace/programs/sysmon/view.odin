package sysmon

import "lib:app"
import "lib:font"
import "lib:proto"
import "lib:theme"

WARN_PERCENT      :: 60
ERR_PERCENT       :: 85
HISTORY_ROWS_MOST :: 8
WIDE_COLUMNS      :: 90 // from here on both lists are beside each other
NAME_LEAST        :: 9

g_focus: int
g_top: [2]int
g_top_most: [2]int
g_page: int

view_draw :: proc "contextless" (has_telemetry: bool) {
	if !app.begin() {
		return
	}
	defer app.end()
	rows, columns := app.g_grid.rows, app.g_grid.columns
	if !has_telemetry {
		text := "Needs run --telemetry sysmon  (q leaves)"
		for line := 0; len(text) > 0 && line < rows; line += 1 {
			app.put(app.row(line), 0, text, theme.WARN)
			text = text[min(columns, len(text)):]
		}
		return
	}
	last := rows - 1
	// The history is the first to give way in a low window.
	height := clamp((rows - 8) / 3, 0, HISTORY_ROWS_MOST)
	y := 0
	if y < last {
		percent_draw(app.row(y), "CPU ", g_load, columns)
		y += 1
	}
	history_draw(y, height, columns)
	y += height
	if y < last {
		memory_draw(app.row(y), columns)
		y += 1
	}
	if y < last {
		uptime_draw(app.row(y))
		y += 1
	}

	if columns >= WIDE_COLUMNS {
		left := columns * 3 / 5
		threads_draw(y, last, 0, left - 1)
		interrupts_draw(y, last, left + 1, columns)
	} else if g_focus == 0 {
		threads_draw(y, last, 0, columns)
	} else {
		interrupts_draw(y, last, 0, columns)
	}

	@(static, rodata) orders := [Order]string{.Load = "load", .Time = "time", .Name = "name"}
	cells := app.row(last, theme.SURFACE)
	x := app.put_number(cells, 0, u64(g_thread_count), 0, theme.FG_HI)
	x = app.put(cells, x, " threads, by ", theme.MUTED_HI)
	x = app.put(cells, x, orders[g_order], theme.ACCENT)
	app.put(cells, x + 2, "s order  Tab list  j k scroll  q leave", theme.MUTED)
}

load_color :: proc "contextless" (percent: int) -> u32 {
	return theme.ERR if percent >= ERR_PERCENT else theme.WARN if percent >= WARN_PERCENT else theme.OK
}

// A label, the number and a bar up to the column `end`. A percentage that is not known yet is below 0.
percent_draw :: proc "contextless" (cells: []font.Cell, label: string, percent, end: int) {
	x := app.put(cells, 0, label, theme.MUTED_HI)
	if percent < 0 {
		app.put(cells, x, " --%", theme.MUTED)
		return
	}
	color := load_color(percent)
	x = app.put_number(cells, x, u64(percent), 3, color)
	x = app.put(cells, x, "%", color) + 1
	filled := x + ((end - x) * percent + 50) / 100
	// A colored ground and not a block element, which leaves seams between cells.
	for column in x ..< min(end, len(cells)) {
		cells[column].ground = color if column < filled else theme.SURFACE
	}
}

history_draw :: proc "contextless" (y, height, columns: int) {
	@(static, rodata) eighths := [8]rune{' ', '▁', '▂', '▃', '▄', '▅', '▆', '▇'}
	for line in 0 ..< height {
		cells := app.row(y + line, theme.SURFACE)
		below := (height - 1 - line) * 8
		for age in 0 ..< min(g_history_count, columns, len(cells)) {
			percent := int(g_history[(g_history_next - 1 - age + HISTORY_SECONDS) % HISTORY_SECONDS])
			// Rounded up, so that a second with any load at all can be told from an idle one.
			level := (percent * height * 8 + 99) / 100 - below
			cell := &cells[columns - 1 - age]
			if level >= 8 {
				cell.ground = load_color(percent)
			} else {
				cell.character = eighths[max(level, 0)]
				cell.color = load_color(percent)
			}
		}
	}
}

memory_draw :: proc "contextless" (cells: []font.Cell, columns: int) {
	// The amounts stand behind the bar if there is room for both.
	end := columns - 20 if columns >= 39 else columns
	percent_draw(cells, "MEM ", int(g_pages_used * 100 / max(g_pages_all, 1)), end)
	if end < columns {
		x := app.put_number(cells, end + 1, g_pages_used / PAGES_PER_MIB, 6, theme.FG)
		x = app.put(cells, x, " / ", theme.MUTED)
		x = app.put_number(cells, x, g_pages_all / PAGES_PER_MIB, 0, theme.FG)
		app.put(cells, x, " MiB", theme.MUTED_HI)
	}
}

two_digits_put :: proc "contextless" (cells: []font.Cell, column: int, value: u64) -> int {
	return app.put_number(cells, app.put_number(cells, column, value / 10 % 10, 0, theme.FG), value % 10, 0, theme.FG)
}

uptime_draw :: proc "contextless" (cells: []font.Cell) {
	seconds := g_now_us / SECOND
	x := app.put(cells, 0, "Up ", theme.MUTED_HI)
	x = app.put_number(cells, x, seconds / 86400, 0, theme.FG)
	x = app.put(cells, x, "d ", theme.MUTED_HI)
	x = two_digits_put(cells, x, seconds / 3600 % 24)
	x = app.put(cells, x, ":", theme.MUTED_HI)
	x = two_digits_put(cells, x, seconds / 60 % 60)
	x = app.put(cells, x, ":", theme.MUTED_HI)
	two_digits_put(cells, x, seconds % 60)
}

// A column of a list is placed from the right, and left out if the name would get too narrow.
column_take :: proc "contextless" (cells: []font.Cell, edge: ^int, left, width: int, title: string) -> int {
	if edge^ - width - left < NAME_LEAST {
		edge^ = left
		return -1
	}
	edge^ -= width
	app.put(cells, edge^ + width - len(title), title, theme.MUTED_HI)
	return edge^
}

// The header of a list, and which of its entries are in the window.
list_begin :: proc "contextless" (list, y, last, left, right: int, title: string, entries: []Entry) -> (header: []font.Cell, shown: []Entry) {
	if y >= last {
		return
	}
	header = app.row(y)[:right]
	for &cell in header[left:] {
		cell.ground = theme.SELECTED if list == g_focus else theme.SURFACE
	}
	app.put(header, left, title, theme.FG_HI)
	page := last - y - 1
	if list == g_focus {
		g_page = page
	}
	g_top_most[list] = max(len(entries) - page, 0)
	g_top[list] = min(g_top[list], g_top_most[list])
	return header, entries[g_top[list]:][:min(page, len(entries) - g_top[list])]
}

threads_draw :: proc "contextless" (y, last, left, right: int) {
	header, shown := list_begin(0, y, last, left, right, "Thread", g_threads[:g_thread_count])
	if header == nil {
		return
	}
	edge := right
	load_x := column_take(header, &edge, left, 5, "load")
	time_x := column_take(header, &edge, left, 10, "time")
	state_x := column_take(header, &edge, left, 9, "state   ")
	core_x := column_take(header, &edge, left, 5, "core")
	// The name ends where the leftmost column that was kept begins.
	name_end := core_x if core_x >= 0 else state_x if state_x >= 0 else time_x if time_x >= 0 else load_x if load_x >= 0 else right

	@(static, rodata) states := [proto.Thread_State]string{.None = "", .Ready = "ready", .Running = "running", .Waiting = "waiting"}
	for &thread, i in shown {
		cells := app.row(y + 1 + i)[:right]
		app.put(cells[:name_end], left, entry_name(&thread), theme.FG)
		if core_x >= 0 {
			app.put_number(cells, core_x, u64(thread.core), 5, theme.MUTED_HI)
		}
		if state_x >= 0 {
			app.put(cells, state_x + 1, states[thread.state], theme.MUTED_HI)
		}
		if time_x >= 0 {
			// Minutes, seconds and tenths.
			x := app.put_number(cells, time_x, thread.total / (60 * SECOND), 5, theme.FG)
			x = app.put(cells, x, ":", theme.MUTED_HI)
			x = two_digits_put(cells, x, thread.total / SECOND % 60)
			x = app.put(cells, x, ".", theme.MUTED_HI)
			app.put_number(cells, x, thread.total / (SECOND / 10) % 10, 0, theme.FG)
		}
		if load_x >= 0 {
			percent := int(min(thread.rate * 100 / SECOND, 100))
			color := theme.MUTED if percent == 0 else load_color(percent)
			x := app.put_number(cells, load_x, u64(percent), 4, color)
			app.put(cells, x, "%", color)
		}
	}
}

interrupts_draw :: proc "contextless" (y, last, left, right: int) {
	header, shown := list_begin(1, y, last, left, right, "Interrupt", g_vectors[:g_vector_count])
	if header == nil {
		return
	}
	edge := right
	rate_x := column_take(header, &edge, left, 8, "a sec")
	total_x := column_take(header, &edge, left, 12, "in all")
	name_end := total_x if total_x >= 0 else rate_x if rate_x >= 0 else right

	for &vector, i in shown {
		cells := app.row(y + 1 + i)[:right]
		app.put(cells[:name_end], left, entry_name(&vector), theme.FG)
		if total_x >= 0 {
			app.put_number(cells, total_x, vector.total, 12, theme.MUTED_HI)
		}
		if rate_x >= 0 {
			app.put_number(cells, rate_x, vector.rate, 8, theme.MUTED if vector.rate == 0 else theme.ACCENT)
		}
	}
}
