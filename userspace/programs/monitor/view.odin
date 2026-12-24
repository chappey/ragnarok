package monitor

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:theme"
import "lib:ui"

WARN_PERCENT      :: 60
ERR_PERCENT       :: 85
HISTORY_ROWS_MOST :: 8 // lines of text it is as high as
WIDE_COLUMNS      :: 90 // from here on both lists are beside each other
AMOUNT_COLUMNS    :: 20 // behind a meter
NAME_LEAST        :: 9

Table :: enum {
	Threads,
	Interrupts,
}

g_ui: ui.Context
g_focus: Table // where the keys go
g_lists := [Table]ui.List{.Threads = {plain = true}, .Interrupts = {plain = true}}

view_draw :: proc "contextless" (has_telemetry: bool) {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	if !has_telemetry {
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "Needs run --telemetry monitor", theme.WARN)
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "q leaves", theme.MUTED)
		return
	}
	status_draw(ui.status_bar(&g_ui, &area))
	line := ui.line_height(&g_ui)

	// The history is the first to give way in a low window.
	height := clamp((area.h - 12 * line) / 3, 0, HISTORY_ROWS_MOST * line)
	load := ui.panel(&g_ui, draw.split_top(&area, line + height + 2 * theme.PADDING))
	draw.split_top(&area, theme.GAP_OUT)
	percent_draw(ui.line_take(&g_ui, &load), "CPU ", g_load, uptime_text())
	draw.split_top(&load, theme.GAP_IN)
	history_draw(load)
	memory := ui.panel(&g_ui, draw.split_top(&area, line + 2 * theme.PADDING))
	draw.split_top(&area, theme.GAP_OUT)
	percent_draw(memory, "MEM ", int(g_pages_used * 100 / max(g_pages_all, 1)), memory_text())

	if area.h < 3 * line + 2 * theme.PADDING {
		return // no room for a list
	}
	if area.w >= ui.columns(&g_ui, WIDE_COLUMNS) {
		threads_draw(draw.split_left(&area, area.w * 3 / 5))
		draw.split_left(&area, theme.GAP_OUT)
		interrupts_draw(area)
	} else if g_focus == .Threads {
		threads_draw(area)
	} else {
		interrupts_draw(area)
	}
}

status_draw :: proc "contextless" (r: draw.Rect) {
	@(static, rodata) orders := [Order]string{.Load = "load", .Time = "time", .Name = "name"}
	rest := r
	count: ui.Phrase
	ui.phrase_number(&count, u64(g_thread_count))
	ui.phrase_add(&count, " threads, by ")
	ui.label_next(&g_ui, &rest, ui.phrase_text(&count), theme.MUTED_HI)
	ui.label_next(&g_ui, &rest, orders[g_order], theme.ACCENT)
	ui.label(&g_ui, rest, "  s order  Tab list  j k scroll  q leave", theme.MUTED)
}

load_color :: proc "contextless" (percent: int) -> u32 {
	return theme.ERR if percent >= ERR_PERCENT else theme.WARN if percent >= WARN_PERCENT else theme.OK
}

// A label, the number, a meter and an amount. A percentage that is not known yet is below 0.
percent_draw :: proc "contextless" (r: draw.Rect, label: string, percent: int, amount: ui.Phrase) {
	rest, amount := r, amount
	ui.label_next(&g_ui, &rest, label, theme.MUTED_HI)
	number := draw.split_left(&rest, ui.columns(&g_ui, 4))
	color := load_color(percent)
	if percent < 0 {
		ui.label(&g_ui, number, "--%", theme.MUTED, .Right)
	} else {
		ui.label(&g_ui, draw.split_right(&number, g_ui.text.width), "%", color)
		ui.number(&g_ui, number, u64(percent), color)
	}
	if rest.w >= ui.columns(&g_ui, 2 * AMOUNT_COLUMNS) {
		ui.label(&g_ui, draw.split_right(&rest, ui.columns(&g_ui, AMOUNT_COLUMNS)), ui.phrase_text(&amount), theme.FG, .Right)
	}
	draw.split_left(&rest, g_ui.text.width)
	thick := g_ui.text.height / 2
	ui.meter(&g_ui, {rest.x, rest.y + (rest.h - thick) / 2, rest.w, thick}, u64(max(percent, 0)), 100, color)
}

// One bar for each second, the last one at the right.
history_draw :: proc "contextless" (r: draw.Rect) {
	draw.fill(g_ui.surface, r, theme.SURFACE)
	width := max(r.w / HISTORY_SECONDS, 2)
	rest := r
	for age in 0 ..< min(g_history_count, r.w / width) {
		percent := int(g_history[(g_history_next - 1 - age + HISTORY_SECONDS) % HISTORY_SECONDS])
		bar := draw.split_right(&rest, width)
		// Rounded up, so that a second with any load at all can be told from an idle one.
		draw.fill(g_ui.surface, draw.split_bottom(&bar, (percent * r.h + 99) / 100), load_color(percent))
	}
}

memory_text :: proc "contextless" () -> (text: ui.Phrase) {
	ui.phrase_number(&text, g_pages_used / PAGES_PER_MIB)
	ui.phrase_add(&text, " / ")
	ui.phrase_number(&text, g_pages_all / PAGES_PER_MIB)
	ui.phrase_add(&text, " MiB")
	return
}

uptime_text :: proc "contextless" () -> (text: ui.Phrase) {
	seconds := g_now_us / SECOND
	ui.phrase_add(&text, "Up ")
	ui.phrase_number(&text, seconds / 86400)
	ui.phrase_add(&text, "d ")
	ui.phrase_number(&text, seconds / 3600 % 24, 2)
	ui.phrase_add(&text, ":")
	ui.phrase_number(&text, seconds / 60 % 60, 2)
	ui.phrase_add(&text, ":")
	ui.phrase_number(&text, seconds % 60, 2)
	return
}

// Takes the place of a column off the right. It is empty if the name would get too narrow.
column_take :: proc "contextless" (r: ^draw.Rect, count: int) -> draw.Rect {
	if r.w < ui.columns(&g_ui, count + NAME_LEAST) {
		return {}
	}
	return draw.split_right(r, ui.columns(&g_ui, count))
}

// A panel with a header and a list. The header is as wide as the rows. A click gives it the keys.
table_begin :: proc "contextless" (r: draw.Rect, table: Table, count: int) -> (header: draw.Rect, rows: ui.Rows) {
	if ui.clicked(&g_ui, r) {
		g_focus = table
	}
	area := ui.panel(&g_ui, r, border = theme.ACCENT if table == g_focus else theme.BORDER)
	header = ui.line_take(&g_ui, &area)
	draw.hline(g_ui.surface, header.x, header.y + header.h - 1, header.w, theme.BORDER)
	g_lists[table].count = count
	rows, _ = ui.list(&g_ui, area, &g_lists[table])
	header.x, header.w = rows.area.x + theme.PADDING, max(rows.area.w - 2 * theme.PADDING, 0)
	return
}

Thread_Columns :: struct {
	name, core, state, time, load: draw.Rect,
}

thread_columns :: proc "contextless" (row: draw.Rect) -> (c: Thread_Columns) {
	c.name = row
	c.load = column_take(&c.name, 6)
	c.time = column_take(&c.name, 11)
	c.state = column_take(&c.name, 9)
	c.core = column_take(&c.name, 6)
	draw.split_left(&c.state, 2 * g_ui.text.width)
	return
}

threads_draw :: proc "contextless" (r: draw.Rect) {
	header, rows := table_begin(r, .Threads, g_thread_count)
	c := thread_columns(header)
	ui.label(&g_ui, c.name, "Thread", theme.FG_HI)
	ui.label(&g_ui, c.core, "core", theme.MUTED_HI, .Right)
	ui.label(&g_ui, c.state, "state", theme.MUTED_HI)
	ui.label(&g_ui, c.time, "time", theme.MUTED_HI, .Right)
	ui.label(&g_ui, c.load, "load", theme.MUTED_HI, .Right)

	@(static, rodata) states := [ipc.Thread_State]string{.None = "", .Ready = "ready", .Running = "running", .Waiting = "waiting"}
	for row, index in ui.list_row(&rows) {
		thread := &g_threads[index]
		c = thread_columns(row)
		ui.label(&g_ui, c.name, ipc.name_text(&thread.name))
		ui.number(&g_ui, c.core, u64(thread.core), theme.MUTED_HI)
		ui.label(&g_ui, c.state, states[thread.state], theme.MUTED_HI)
		// Minutes, seconds and tenths.
		time: ui.Phrase
		ui.phrase_number(&time, thread.total / (60 * SECOND))
		ui.phrase_add(&time, ":")
		ui.phrase_number(&time, thread.total / SECOND % 60, 2)
		ui.phrase_add(&time, ".")
		ui.phrase_number(&time, thread.total / (SECOND / 10) % 10)
		ui.label(&g_ui, c.time, ui.phrase_text(&time), theme.FG, .Right)
		percent := int(min(thread.rate * 100 / SECOND, 100))
		load: ui.Phrase
		ui.phrase_number(&load, u64(percent))
		ui.phrase_add(&load, "%")
		ui.label(&g_ui, c.load, ui.phrase_text(&load), theme.MUTED if percent == 0 else load_color(percent), .Right)
	}
}

interrupts_draw :: proc "contextless" (r: draw.Rect) {
	header, rows := table_begin(r, .Interrupts, g_vector_count)
	rate := column_take(&header, 9)
	total := column_take(&header, 13)
	ui.label(&g_ui, header, "Interrupt", theme.FG_HI)
	ui.label(&g_ui, total, "in all", theme.MUTED_HI, .Right)
	ui.label(&g_ui, rate, "a sec", theme.MUTED_HI, .Right)
	for row, index in ui.list_row(&rows) {
		vector, name := &g_vectors[index], row
		rate, total = column_take(&name, 9), column_take(&name, 13)
		ui.label(&g_ui, name, ipc.name_text(&vector.name))
		ui.number(&g_ui, total, vector.total, theme.MUTED_HI)
		ui.number(&g_ui, rate, vector.rate, theme.MUTED if vector.rate == 0 else theme.ACCENT)
	}
}
