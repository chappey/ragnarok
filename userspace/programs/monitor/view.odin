package monitor

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:theme"
import "lib:ui"

LINES_FOR_TABS :: 10 // of text, below which the names of the pages give way
WIDE_COLUMNS   :: 90 // from here on memory is beside the processor
CORES_COLUMNS  :: 50 // and from here on, in a panel, the cores beside their sum
AMOUNT_COLUMNS :: 20 // behind a meter
NAME_LEAST     :: 9
GRAPH_LEAST    :: 14 // pixels: a graph that is lower gives way to a meter
SPARK_COLUMNS  :: 12

Page :: enum {
	Overview,
	Interrupts,
	Hardware,
}

g_ui: ui.Context
g_page: Page
g_by_core: bool // where there is room for only one of the two: each core, and not their sum
g_lists := [Page]ui.List{.Overview = {plain = true}, .Interrupts = {plain = true}, .Hardware = {plain = true}}

// A click on a name in the picture changes what it should show.
view_draw :: proc "contextless" (t: ^ipc.Telemetry) {
	for picture_draw(t) {}
}

// True if it has to be drawn again.
@(private = "file")
picture_draw :: proc "contextless" (t: ^ipc.Telemetry) -> (again: bool) {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	graphs_begin()
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	if t == nil {
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "Needs run --telemetry monitor", theme.WARN)
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "q leaves", theme.MUTED)
		return
	}
	line := ui.line_height(&g_ui)
	if area.h >= LINES_FOR_TABS * line {
		again |= tabs_draw(draw.split_top(&area, line + theme.GAP_IN))
		draw.split_top(&area, theme.GAP_OUT)
	}
	status_draw(ui.status_bar(&g_ui, &area))
	switch g_page {
	case .Overview:   again |= overview_draw(area)
	case .Interrupts: interrupts_draw(area)
	case .Hardware:   hardware_draw(area, t)
	}
	return
}

@(private = "file")
tabs_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	names := [Page]string{.Overview = "Overview", .Interrupts = "Interrupts", .Hardware = "Hardware"}
	rest := r
	each := min(ui.columns(&g_ui, 14), rest.w / len(Page))
	for name, page in names {
		if ui.button(&g_ui, draw.split_left(&rest, each), name, on = page == g_page) {
			g_page, g_typing, again = page, false, true
		}
	}
	if rest.w >= ui.columns(&g_ui, 20) {
		uptime := uptime_text()
		ui.label(&g_ui, rest, ui.phrase_text(&uptime), theme.MUTED_HI, .Right)
	}
	return
}

@(private = "file")
overview_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	area, line := r, ui.line_height(&g_ui)
	low, list_least := line + 2 * theme.PADDING, 5 * line + 2 * theme.PADDING
	is_wide := area.w >= ui.columns(&g_ui, WIDE_COLUMNS)
	if is_wide {
		// The graphs are the first to give way in a low window.
		height := clamp(min(area.h * 2 / 5, area.h - list_least - theme.GAP_OUT), low, 16 * line)
		top := draw.split_top(&area, height)
		processor_draw(draw.split_left(&top, top.w * 2 / 3))
		draw.split_left(&top, theme.GAP_OUT)
		memory_draw(top)
	} else {
		both := clamp(min(area.h / 2, area.h - list_least - 2 * theme.GAP_OUT), 2 * low, 20 * line)
		processor := max(both * 3 / 5, low)
		processor_draw(draw.split_top(&area, processor))
		draw.split_top(&area, theme.GAP_OUT)
		memory_draw(draw.split_top(&area, both - processor))
	}
	draw.split_top(&area, theme.GAP_OUT)
	if area.h >= 3 * line + 2 * theme.PADDING {
		again = threads_draw(area)
	}
	return
}

@(private = "file")
processor_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	area := ui.panel(c, r)
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	amount: ui.Phrase
	ui.phrase_number(&amount, u64(g_cores))
	ui.phrase_add(&amount, " cores" if g_cores != 1 else " core")
	if area.h < GRAPH_LEAST {
		percent_draw(head, "CPU ", g_load, amount, has_meter = true)
		return
	}
	cores, all := area, area
	has_both := g_cores > 1 && area.w >= ui.columns(c, CORES_COLUMNS)
	if has_both {
		all = draw.split_left(&cores, area.w * 2 / 5)
		draw.split_left(&cores, theme.PADDING)
	}
	if has_both || !g_by_core {
		graph_draw(all, &g_load_history)
		if read, ok := graph_read(all, &g_load_history); ok {
			amount = read
		}
	}
	if has_both || g_by_core {
		if read, ok := cores_draw(cores); ok {
			amount = read
		}
	}
	percent_draw(head, "CPU ", g_load, amount)
}

// A small graph for each core, side by side as they are about as wide as three times their height. Without the room
// for that a bar for each.
@(private = "file")
cores_draw :: proc "contextless" (r: draw.Rect) -> (text: ui.Phrase, ok: bool) {
	c := &g_ui
	count := min(g_cores, CORES_MOST)
	least := [2]int{ui.columns(c, 8), c.text.height + 2}
	across := 0
	for n in 1 ..= count {
		width, height := r.w / n, r.h / ((count + n - 1) / n)
		if width < least.x {
			break
		}
		if height >= least.y {
			across = n
			if width <= 3 * height {
				break
			}
		}
	}
	if across == 0 {
		for i in 0 ..< count {
			x, end := r.x + r.w * i / count, r.x + r.w * (i + 1) / count
			high := (g_core_loads[i] * r.h + 99) / 100
			draw.fill(c.surface, {x, r.y + r.h - high, max(end - x - 1, 1), high}, load_color(g_core_loads[i]))
		}
		return
	}
	lines := (count + across - 1) / across
	for i in 0 ..< count {
		column, row := i % across, i / across
		x, end := r.x + r.w * column / across, r.x + r.w * (column + 1) / across
		y, bottom := r.y + r.h * row / lines, r.y + r.h * (row + 1) / lines
		place := draw.Rect{x, y, end - x - theme.GAP_IN, bottom - y - 2}
		draw.fill(c.surface, place, theme.SURFACE)
		graph := place
		if graph.h >= c.text.height + 2 * GRAPH_LEAST { // else the numbers lie on top of it
			draw.split_top(&graph, c.text.height)
		}
		graph_draw(graph, &g_core_histories[i], with_lines = false)
		if read, there := graph_read(graph, &g_core_histories[i]); there {
			ui.phrase_add(&text, "Core ")
			ui.phrase_number(&text, u64(i))
			ui.phrase_add(&text, ": ", ui.phrase_text(&read))
			ok = true
		}
		label := draw.Rect{place.x + theme.GAP_IN, place.y, max(place.w - 2 * theme.GAP_IN, 0), min(c.text.height, place.h)}
		load: ui.Phrase
		ui.phrase_number(&load, u64(g_core_loads[i]))
		ui.phrase_add(&load, "%")
		ui.number(c, label, u64(i), theme.MUTED_HI, .Left)
		ui.label(c, label, ui.phrase_text(&load), theme.FG, .Right)
	}
	return
}

@(private = "file")
memory_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	area := ui.panel(c, r)
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	percent, amount := int(g_pages_used * 100 / max(g_pages_all, 1)), memory_text()
	if area.h < GRAPH_LEAST {
		percent_draw(head, "MEM ", percent, amount, has_meter = true)
		return
	}
	graph_draw(area, &g_memory_history, theme.ACCENT)
	if read, ok := graph_read(area, &g_memory_history); ok {
		amount = read
	}
	percent_draw(head, "MEM ", percent, amount)
}

@(private = "file")
status_draw :: proc "contextless" (r: draw.Rect) {
	c, rest := &g_ui, r
	if g_typing {
		ui.text_input(c, rest, "/ ", &g_filter)
		return
	}
	if g_paused {
		ui.label_next(c, &rest, "Paused  ", theme.WARN)
	}
	hint := "Tab page  j k scroll  p pause  q quit"
	if g_page == .Overview {
		count: ui.Phrase
		ui.phrase_number(&count, u64(g_thread_count))
		if g_filter.count > 0 {
			ui.phrase_add(&count, " of ")
			ui.phrase_number(&count, u64(g_thread_all))
		}
		ui.phrase_add(&count, " threads  ")
		ui.label_next(c, &rest, ui.phrase_text(&count), theme.MUTED_HI)
		if g_filter.count > 0 {
			ui.label_next(c, &rest, ui.field_text(&g_filter), theme.ACCENT)
			draw.split_left(&rest, ui.columns(c, 2))
		}
		hint = "Tab page  s sort  r turn around  / filter  c cores  p pause  q quit"
		if ui.columns(c, len(hint)) > rest.w {
			hint = "s sort  / filter  q quit"
		}
	}
	ui.label(c, rest, hint, theme.MUTED)
}

// A label, the number and an amount, with a meter between them if there is no graph. A percentage that is not known yet is
// below 0.
@(private = "file")
percent_draw :: proc "contextless" (r: draw.Rect, label: string, percent: int, amount: ui.Phrase, has_meter := false) {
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
	draw.split_left(&rest, g_ui.text.width)
	if !has_meter {
		if ui.columns(&g_ui, amount.count) <= rest.w {
			ui.label(&g_ui, rest, ui.phrase_text(&amount), theme.FG, .Right)
		}
		return
	}
	if rest.w >= ui.columns(&g_ui, 2 * AMOUNT_COLUMNS) {
		ui.label(&g_ui, draw.split_right(&rest, ui.columns(&g_ui, AMOUNT_COLUMNS)), ui.phrase_text(&amount), theme.FG, .Right)
	}
	thick := g_ui.text.height / 2
	ui.meter(&g_ui, {rest.x, rest.y + (rest.h - thick) / 2, rest.w, thick}, u64(max(percent, 0)), 100, color)
}

@(private = "file")
memory_text :: proc "contextless" () -> (text: ui.Phrase) {
	ui.phrase_number(&text, g_pages_used / PAGES_PER_MIB)
	ui.phrase_add(&text, " / ")
	ui.phrase_number(&text, g_pages_all / PAGES_PER_MIB)
	ui.phrase_add(&text, " MiB")
	return
}

// With tenths, as many programs have only a few.
@(private = "file")
mebibytes_text :: proc "contextless" (pages: u64) -> (text: ui.Phrase) {
	tenths := pages * 10 / PAGES_PER_MIB
	ui.phrase_number(&text, tenths / 10)
	ui.phrase_add(&text, ".")
	ui.phrase_number(&text, tenths % 10)
	ui.phrase_add(&text, " MiB")
	return
}

@(private = "file")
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
@(private = "file")
column_take :: proc "contextless" (r: ^draw.Rect, count: int) -> draw.Rect {
	if r.w < ui.columns(&g_ui, count + NAME_LEAST) {
		return {}
	}
	return draw.split_right(r, ui.columns(&g_ui, count))
}

// A header and a list. The header is as wide as the rows.
@(private = "file")
table_begin :: proc "contextless" (r: draw.Rect, page: Page, count: int) -> (header: draw.Rect, rows: ui.Rows) {
	area := r
	header = ui.line_take(&g_ui, &area)
	draw.hline(g_ui.surface, header.x, header.y + header.h - 1, header.w, theme.BORDER)
	g_lists[page].count = count
	rows, _ = ui.list(&g_ui, area, &g_lists[page])
	header.x, header.w = rows.area.x + theme.PADDING, max(rows.area.w - 2 * theme.PADDING, 0)
	return
}

@(private = "file")
Thread_Columns :: struct {
	name, core, state, memory, shared, time, load, spark: draw.Rect,
}

@(private = "file")
thread_columns :: proc "contextless" (row: draw.Rect) -> (c: Thread_Columns) {
	c.name = row
	c.load = column_take(&c.name, 7)
	c.time = column_take(&c.name, 11)
	c.memory = column_take(&c.name, 11)
	if c.name.w >= ui.columns(&g_ui, 60) { // the least that anybody asks for
		c.shared = column_take(&c.name, 11)
	}
	c.state = column_take(&c.name, 9)
	c.core = column_take(&c.name, 7)
	if c.name.w >= ui.columns(&g_ui, SPARK_COLUMNS + 24) {
		c.spark = column_take(&c.name, SPARK_COLUMNS)
	}
	draw.split_left(&c.state, 2 * g_ui.text.width)
	return
}

@(private = "file")
threads_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	header, rows := table_begin(ui.panel(&g_ui, r), .Overview, g_thread_count)
	c := thread_columns(header)
	head :: proc "contextless" (r: draw.Rect, text: string, order: Order, align: ui.Align) -> bool {
		mark := (" ^" if g_backward else " v") if order == g_order else ""
		words: ui.Phrase
		ui.phrase_add(&words, text, mark)
		ui.label(&g_ui, r, ui.phrase_text(&words), theme.ACCENT if order == g_order else theme.MUTED_HI, align)
		if ui.clicked(&g_ui, r) {
			order_set(order)
			return true
		}
		return false
	}
	again |= head(c.name, "Thread", .Name, .Left)
	again |= head(c.core, "core", .Core, .Right)
	again |= head(c.state, "state", .State, .Left)
	again |= head(c.memory, "memory", .Memory, .Right)
	ui.label(&g_ui, c.shared, "shared", theme.MUTED_HI, .Right)
	again |= head(c.time, "time", .Time, .Right)
	again |= head(c.load, "load", .Load, .Right)

	@(static, rodata) states := [ipc.Thread_State]string{.None = "", .Ready = "ready", .Running = "running", .Waiting = "waiting"}
	for row, index in ui.list_row(&rows) {
		thread := &g_threads[index]
		c = thread_columns(row)
		ui.label(&g_ui, c.name, ipc.name_text(&thread.name))
		if c.spark.w > 0 {
			spark_draw({c.spark.x, c.spark.y + 3, c.spark.w, max(c.spark.h - 6, 0)}, &g_thread_histories[thread.slot])
		}
		ui.number(&g_ui, c.core, u64(thread.core), theme.MUTED_HI)
		if thread.state <= max(ipc.Thread_State) {
			ui.label(&g_ui, c.state, states[thread.state], theme.OK if thread.state == .Running else theme.MUTED_HI)
		}
		if thread.memory.own != 0 { // a thread of the kernel has none of its own
			own, shared := mebibytes_text(thread.memory.own), mebibytes_text(thread.memory.shared)
			ui.label(&g_ui, c.memory, ui.phrase_text(&own), theme.FG, .Right)
			ui.label(&g_ui, c.shared, ui.phrase_text(&shared), theme.MUTED_HI, .Right)
		}
		// Minutes, seconds and tenths.
		time: ui.Phrase
		ui.phrase_number(&time, thread.total / (60 * SECOND))
		ui.phrase_add(&time, ":")
		ui.phrase_number(&time, thread.total / SECOND % 60, 2)
		ui.phrase_add(&time, ".")
		ui.phrase_number(&time, thread.total / (SECOND / 10) % 10)
		ui.label(&g_ui, c.time, ui.phrase_text(&time), theme.FG, .Right)
		tenths := min(thread.rate * 1000 / SECOND, 1000)
		load: ui.Phrase
		ui.phrase_number(&load, tenths / 10)
		ui.phrase_add(&load, ".")
		ui.phrase_number(&load, tenths % 10)
		ui.phrase_add(&load, "%")
		ui.label(&g_ui, c.load, ui.phrase_text(&load), theme.MUTED if tenths == 0 else load_color(int(tenths / 10)), .Right)
	}
	if g_thread_count == 0 && g_filter.count > 0 {
		ui.label(&g_ui, rows.area, "Nothing matches", theme.MUTED_HI, .Center)
	}
	return
}

@(private = "file")
interrupts_draw :: proc "contextless" (r: draw.Rect) {
	area := ui.panel(&g_ui, r)
	if g_desktop.is_there && area.h >= 6 * ui.line_height(&g_ui) {
		desktop_draw(ui.line_take(&g_ui, &area))
		draw.split_top(&area, theme.GAP_IN)
	}
	header, rows := table_begin(area, .Interrupts, g_vector_count)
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

// What the window manager does: pictures of the screen, how much of it was new, and how long they took to put together
@(private = "file")
desktop_draw :: proc "contextless" (r: draw.Rect) {
	c, rest, d := &g_ui, r, &g_desktop
	parts := [?]struct {
		label: string,
		value: u64,
		unit:  string,
	} {
		{"Desktop ", d.frames_rate, " pictures/s  "},
		{"new ", d.bytes_rate / 1024, " KiB/s  "},
		{"last ", u64(d.last_us), " us  "},
		{"slowest ", u64(d.max_us), " us"},
	}
	for part in parts {
		text: ui.Phrase
		ui.phrase_number(&text, part.value)
		ui.phrase_add(&text, part.unit)
		if ui.columns(c, len(part.label) + text.count - 2) > rest.w {
			break
		}
		ui.label_next(c, &rest, part.label, theme.MUTED_HI)
		ui.label_next(c, &rest, ui.phrase_text(&text))
	}
}