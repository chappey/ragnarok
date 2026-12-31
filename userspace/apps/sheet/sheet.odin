/*
A spreadsheet. lib:document/sheet has the cells, what they come to and their files; here is what the user does with them. type.odin
has the cell that is being typed, copy.odin the clipboard, files.odin the list, opening and saving, view.odin the window,
tabs.odin the sheets below it, paper.odin saving as a PDF, and chart.odin the chart. [doc:services/80-sheet#80]
*/
package sheet

import "lib:document/formulas"
import "lib:document/pdf_export"
import "lib:document/sheet"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

Mode :: enum u8 {
	List, // of the files in the folder
	Grid,
	Type, // into a cell
	Find,
	Go, // typing the name of a cell
	Name, // of a sheet
	Format, // choosing one
	Parts, // choosing a sheet of a workbook
	Report, // what did not come along from there
}

// What a dialog asks. The window shows the mode behind it
Question :: enum u8 {
	None,
	Quit,
	Leave, // for the list
	New,
	Take, // what was dropped here or chosen
	Loss, // a CSV or workbook cannot keep all of it
}

Whole :: enum u8 { // what is selected goes to the end of the sheet
	None,
	Columns,
	Rows,
	All,
}

MINUTE_US   :: 60_000_000
FROZEN_MOST :: 20 // our choice, as the next ones
FIRST_US    :: 60_000 // to compute after a change before it is shown, as most are done by then
SLICE_US    :: 10_000 // and later, before it looks for keys again
SHOWN_US    :: 250_000 // between pictures of how far it is
SLICE_WORK  :: 2000 // cells between two looks at the clock

g_sheet: sheet.Sheet
g_mode: Mode
g_question: Question
g_cursor: formulas.Cell
g_anchor: formulas.Cell // the other corner of what is selected
g_whole: Whole
g_first: formulas.Cell // at the top left, behind the lines that stay in sight
g_follows: bool // the next picture has the cursor in it
g_edits: u32 // so many changes were made
g_input: ui.Field // for the modes that take a line
g_found: ui.Field // what was looked for last
g_note: ui.Phrase // in the status line until the next key or click
g_note_bad: bool
g_offered: int // of app.g_dropped, those that are there since the last drop
g_ui: ui.Context
g_has_clipboard: bool
g_waiting: [32]struct { // what came while a workbook was read
	event: ipc.Event,
	key:   keys.Key,
}
g_waiting_count: int
g_next_minute_us: u64 // when what shows the time is computed again, or 0
g_computes: bool // something is still to come
g_stopped: bool // the user has stopped that
g_fresh: bool // nothing of it was shown yet
g_shown_us: u64 // when it was
g_grow: struct { // what widths_grow looks at once more when all is computed
	is_set: bool,
	range:  formulas.Range,
	tab:    u8,
	done:   int, // steps, as of then
}
@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "sheet")
	app.g_closes = .Later
	ipc.drop_accept(.Writes)
	for &m in start.messages.items { // lib:ui/app has taken them, but they are still there
		g_has_clipboard |= m.kind == .Connect && m.service == .Window && bool(m.clipboard)
	}
	if !sheet.make_empty(&g_sheet, {memory_take, memory_drop}) {
		ipc.exit("There is not enough memory")
	}
	now_set()
	if why := files_open(); why == STOPPED {
		refused_show(why)
	} else if why != "" {
		ipc.exit(why)
	}
	view_draw()
	for {
		due, idle := false, true
		for event, key in event_next() {
			idle = false
			due |= ui.event(&g_ui, event)
			due |= event_take(event)
			if key != 0 {
				due = true
				g_note.count = 0
				key_take(key)
			}
			if event.kind == .Button {
				view_draw()
				due = false
			}
			if app.g_closes == .Wished {
				app.g_closes = .Later
				due = true
				ask(.Quit)
			}
		}
		if g_next_minute_us != 0 && ipc.now_us() >= g_next_minute_us && !pdf_export.is_writing() { // that needs the sheet as it is
			now_set()
			if !sheet.is_computing(&g_sheet) {
				sheet.now_update(&g_sheet)
				compute_wanted()
			}
			g_next_minute_us = ipc.now_us() + MINUTE_US if g_computes || g_stopped || sheet.uses_now(&g_sheet) else 0
			due = true
		}
		due |= compute_some()
		if due || idle && !g_computes && !pdf_export.is_working() {
			view_draw()
		}
		if g_drag_next_us != 0 && ipc.now_us() >= g_drag_next_us {
			drag_scroll()
			view_draw()
		}
		if g_waiting_count > 0 { // a click has opened a workbook
			continue
		}
		if pdf_export.is_working() && g_question == .None {
			if paper_step() {
				view_draw()
			}
			continue
		}
		minute_us := 0 if pdf_export.is_writing() else g_next_minute_us
		app.wait(1 if g_computes else min(minute_us - 1, g_drag_next_us - 1) + 1) // 0 is never, and so the largest here
	}
}

// What came while a workbook was read, and then what comes now. It is as app.next.
@(private="file")
event_next :: proc "contextless" () -> (event: ipc.Event, key: keys.Key, ok: bool) {
	if g_waiting_count == 0 {
		return app.next()
	}
	first := g_waiting[0]
	g_waiting_count -= 1
	copy(g_waiting[:], g_waiting[1:][:g_waiting_count])
	return first.event, first.key, true
}

waiting_add :: proc "contextless" (event: ipc.Event, key: keys.Key) {
	if event.kind == .Motion && g_waiting_count > 0 && g_waiting[g_waiting_count - 1].event.kind == .Motion {
		g_waiting_count -= 1
	}
	if g_waiting_count < len(g_waiting) {
		g_waiting[g_waiting_count] = {event, key}
		g_waiting_count += 1
	}
}

// Whether there is a list in place of a sheet
is_listing :: proc "contextless" () -> bool {
	return g_mode == .List || g_mode == .Parts
}

// -- Computing --

// After any change: what it did not compute at once is computed between the keys of the user.
compute_wanted :: proc "contextless" () {
	g_computes, g_stopped, g_fresh = true, false, true
}

// Computes for a moment. True if there is something new to show.
compute_some :: proc "contextless" () -> bool {
	if !g_computes {
		return false
	}
	end_us := ipc.now_us() + (FIRST_US if g_fresh else SLICE_US)
	is_first := g_fresh
	g_fresh = false
	for !sheet.compute_go(&g_sheet, SLICE_WORK) {
		now_us := ipc.now_us()
		if now_us < end_us {
			continue
		}
		if !is_first && now_us - g_shown_us < SHOWN_US {
			return false
		}
		g_shown_us = now_us
		return true
	}
	if g_grow.is_set {
		g_grow.is_set = false
		if g_grow.done == g_sheet.done && g_grow.tab == g_sheet.tab.index && sheet.is_modified(&g_sheet) { // no change after it was saved
			widths_grow(g_grow.range)
		}
	}
	g_computes = false
	workbook_compare()
	if g_next_minute_us == 0 && sheet.uses_now(&g_sheet) {
		g_next_minute_us = ipc.now_us() + MINUTE_US
	}
	if g_save_waits {
		g_save_waits = false
		save()
		if g_question != .Loss {
			name_restore()
		}
	}
	return true
}

compute_stop :: proc "contextless" () {
	g_computes, g_stopped = false, true
	if g_save_waits {
		note_set(true, "Not saved: this kind of file needs all results. F9 computes the rest")
		waiting_save_drop()
	}
}

// Memory that does not end the program if there is none
memory_take :: proc "contextless" (bytes: int) -> []u8 {
	at, error := ipc.memory_try(bytes)
	return at[:bytes] if error == .None else nil
}

memory_drop :: proc "contextless" (part: []u8) {
	ipc.memory_free(raw_data(part), len(part))
}

// The time as clocks here show it, as a number of days
now_set :: proc "contextless" () {
	seconds := ipc.now_unix() + i64(ipc.window_preferences().utc_offset_min) * 60
	g_sheet.now = f64(seconds - seconds % 60) / 86400 - formulas.DAY_ZERO
}

// Says something in the status line. Returns false, for whoever has failed.
note_set :: proc "contextless" (bad: bool, parts: ..string) -> bool {
	g_note, g_note_bad = {}, bad
	ui.phrase_add(&g_note, ..parts)
	return false
}

// -- What is selected --

selection :: proc "contextless" () -> formulas.Range {
	r := formulas.range_make(g_anchor, g_cursor)
	if g_whole == .Columns || g_whole == .All {
		r.first.row, r.last.row = 0, formulas.ROWS_MOST - 1
	}
	if g_whole == .Rows || g_whole == .All {
		r.first.column, r.last.column = 0, formulas.COLUMNS_MOST - 1
	}
	return r
}

is_single :: proc "contextless" () -> bool {
	return g_whole == .None && g_anchor == g_cursor
}

select :: proc "contextless" (r: formulas.Range) {
	g_anchor, g_cursor, g_whole = r.last, r.first, .None
	if r.first.row == 0 && r.last.row == formulas.ROWS_MOST - 1 {
		g_whole = .All if r.first.column == 0 && r.last.column == formulas.COLUMNS_MOST - 1 else .Columns
	} else if r.first.column == 0 && r.last.column == formulas.COLUMNS_MOST - 1 {
		g_whole = .Rows
	}
	if g_whole != .None {
		if g_whole != .Rows {
			g_anchor.row = 0
		}
		if g_whole != .Columns {
			g_anchor.column = 0
		}
	}
	g_follows = true
}

cursor_set :: proc "contextless" (at: formulas.Cell, extends := false) {
	g_cursor = {clamp(at.column, 0, formulas.COLUMNS_MOST - 1), clamp(at.row, 0, formulas.ROWS_MOST - 1)}
	if !extends {
		g_anchor, g_whole = g_cursor, .None
	}
	g_follows = true
}

cursor_move :: proc "contextless" (columns, rows: int, extends := false) {
	cursor_set({g_cursor.column + i32(columns), g_cursor.row + i32(rows)}, extends)
}

is_filled :: proc "contextless" (at: formulas.Cell) -> bool {
	c := sheet.cell_find(&g_sheet, at)
	return c != nil && c.source.count > 0
}

// To the end of the filled cells in that direction, or to the next one that is filled, or as far as anything is
edge_find :: proc "contextless" (from: formulas.Cell, columns, rows: i32) -> formulas.Cell {
	end := sheet.extent(&g_sheet).last
	inside :: proc "contextless" (at, end: formulas.Cell) -> bool {
		return at.column >= 0 && at.row >= 0 && at.column <= end.column && at.row <= end.row
	}
	at, next := from, formulas.Cell{from.column + columns, from.row + rows}
	if !inside(next, end) {
		return {clamp(from.column, 0, max(end.column, from.column)), from.row}
	}
	runs := is_filled(from) && is_filled(next)
	for inside(next, end) {
		if runs && !is_filled(next) {
			return at
		}
		at = next
		if !runs && is_filled(at) {
			return at
		}
		next = {at.column + columns, at.row + rows}
	}
	return at
}

// The cells around the cursor up to blank rows and columns, for what works on a table without anything selected
region_find :: proc "contextless" () -> formulas.Range {
	r := formulas.Range{g_cursor, g_cursor}
	// Each side goes as far as it can before the next one is looked at, as looking along a long side takes long
	has :: proc "contextless" (r: formulas.Range) -> bool {
		if r.first.column < 0 || r.first.row < 0 {
			return false
		}
		walk: formulas.Walk
		_, ok := sheet.cell_next(&g_sheet, r, &walk)
		return ok
	}
	for grows := true; grows; {
		grows = false
		for has({{r.first.column, r.last.row + 1}, {r.last.column, r.last.row + 1}}) {
			r.last.row += 1
			grows = true
		}
		for has({{r.first.column, r.first.row - 1}, {r.last.column, r.first.row - 1}}) {
			r.first.row -= 1
			grows = true
		}
		for has({{r.last.column + 1, r.first.row}, {r.last.column + 1, r.last.row}}) {
			r.last.column += 1
			grows = true
		}
		for has({{r.first.column - 1, r.first.row}, {r.first.column - 1, r.last.row}}) {
			r.first.column -= 1
			grows = true
		}
	}
	return r
}

// -- Changes --

step_begin :: proc "contextless" () {
	sheet.step_begin(&g_sheet, selection())
}

step_end :: proc "contextless" () -> bool {
	g_edits += 1
	ok := sheet.step_end(&g_sheet)
	compute_wanted()
	return ok || note_set(true, sheet.refusal_text(g_sheet.refusal))
}

// After a change: columns that nobody has set get wide enough for numbers and dates that now would be a row of #. It is
// undone with that change.
widths_grow :: proc "contextless" (r: formulas.Range) {
	CELLS_LOOKED :: 5000 // our choice
	defer g_grow.done = g_sheet.done
	if sheet.is_computing(&g_sheet) {
		g_grow.range = {
			{min(r.first.column, g_grow.range.first.column), min(r.first.row, g_grow.range.first.row)},
			{max(r.last.column, g_grow.range.last.column), max(r.last.row, g_grow.range.last.row)},
		} if g_grow.is_set else r
		g_grow.is_set, g_grow.tab = true, g_sheet.tab.index
	}
	hour_24 := bool(ipc.window_preferences().hour_24)
	wanted: [formulas.COLUMNS_MOST]u8
	any := false
	walk: formulas.Walk
	looked := 0
	for c in sheet.cell_next(&g_sheet, r, &walk) {
		if looked += 1; looked > CELLS_LOOKED {
			break
		}
		buffer: [sheet.SHOW_BYTES]u8
		if c.kind != .Number || sheet.is_waiting(&g_sheet, c) || g_sheet.widths[c.column] != g_fitted[g_sheet.tab.index][c.column] {
			continue
		}
		if text := sheet.cell_show(&g_sheet, c, sheet.width_of(&g_sheet, int(c.column)), hour_24, &buffer); text == "" || text[0] != '#' {
			continue
		}
		text := sheet.cell_show(&g_sheet, c, sheet.WIDTH_MOST, hour_24, &buffer)
		wanted[c.column] = max(wanted[c.column], u8(min(ui.text_columns(text), sheet.WIDTH_MOST)))
		any = true
	}
	if !any {
		return
	}
	before := g_sheet.done
	sheet.step_begin(&g_sheet, r)
	for width, column in wanted {
		if width > 0 {
			sheet.width_set(&g_sheet, column, int(width))
		}
	}
	if sheet.step_end(&g_sheet) && g_sheet.done == before + 1 {
		sheet.step_join(&g_sheet)
	}
	compute_wanted()
}

undo_do :: proc "contextless" (again: bool) {
	range: formulas.Range
	ok: bool
	if again {
		range, ok = sheet.redo(&g_sheet)
	} else {
		range, ok = sheet.undo(&g_sheet)
	}
	compute_wanted()
	if !ok {
		if g_sheet.refusal != .None {
			note_set(true, sheet.refusal_text(g_sheet.refusal))
		} else {
			note_set(false, "Nothing to redo" if again else "Nothing to undo")
		}
		return
	}
	g_edits += 1
	view_follow()
	select(range)
}

lines_change :: proc "contextless" (inserts: bool) {
	r := selection()
	axis := sheet.Axis.Columns if g_whole == .Columns else .Rows
	if g_whole == .All {
		note_set(true, "Select rows or columns first")
		return
	}
	columns, rows := formulas.range_size(r)
	at, count := int(r.first.row), rows
	if axis == .Columns {
		at, count = int(r.first.column), columns
	}
	step_begin()
	if inserts {
		sheet.lines_insert(&g_sheet, axis, at, count)
	} else {
		sheet.lines_delete(&g_sheet, axis, at, count)
	}
	if step_end() {
		phrase: ui.Phrase
		ui.phrase_number(&phrase, u64(count))
		note_set(false, "Inserted " if inserts else "Deleted ", ui.phrase_text(&phrase), " column" if axis == .Columns else " row", "" if count == 1 else "s")
		if !inserts {
			cursor_set(r.first)
		}
	}
}

// Down or to the right, from the first line of what is selected or, if that is a single cell, from the one before
fill_do :: proc "contextless" (axis: sheet.Axis) {
	r := selection()
	columns, rows := formulas.range_size(r)
	if axis == .Rows && rows == 1 {
		if r.first.row == 0 {
			return
		}
		r.first.row -= 1
	}
	if axis == .Columns && columns == 1 {
		if r.first.column == 0 {
			return
		}
		r.first.column -= 1
	}
	if r.last.row == formulas.ROWS_MOST - 1 || r.last.column == formulas.COLUMNS_MOST - 1 {
		note_set(true, "Select the cells to fill, and not all of a row or column")
		return
	}
	step_begin()
	sheet.range_fill(&g_sheet, r, axis, 1, series = false)
	step_end()
}

// Whether a formula in that row reads several rows above it: the total below a table, which has to stay there.
adds_up :: proc "contextless" (r: formulas.Range, row: i32) -> bool {
	walk: formulas.Walk
	for c in sheet.cell_next(&g_sheet, {{r.first.column, row}, {r.last.column, row}}, &walk) {
		if !c.is_formula {
			continue
		}
		text, at := sheet.source_of(&g_sheet, c.at), 0
		for {
			ref, _ := formulas.reference_next(text, &at) or_break
			if !ref.is_broken && ref.prefix == 0 && ref.first.row < ref.last.row && ref.first.row >= r.first.row && ref.last.row <= row {
				return true
			}
		}
	}
	return false
}

sort_do :: proc "contextless" (back: bool) {
	r := selection()
	without_total := false
	column := g_cursor.column
	if is_single() || g_whole != .None {
		r = region_find()
		if g_whole == .Columns {
			column = min(g_anchor.column, g_cursor.column)
		}
		if r.last.row > r.first.row + 1 && adds_up(r, r.last.row) && !adds_up(r, r.last.row - 1) {
			r.last.row -= 1
			without_total = true
		}
	}
	if sheet.has_names(&g_sheet, r) || r.first.row < g_sheet.frozen.row && r.last.row >= g_sheet.frozen.row {
		r.first.row = max(r.first.row + 1, g_sheet.frozen.row if r.first.row == 0 else 0)
	}
	if r.first.row >= r.last.row || column < r.first.column || column > r.last.column {
		note_set(true, "There is nothing to sort around this cell")
		return
	}
	step_begin()
	sheet.range_sort(&g_sheet, r, column, back)
	if step_end() {
		buffer: [formulas.REFERENCE_BYTES]u8
		name: [2]u8
		note_set(false, "Sorted ", formulas.range_write(&buffer, r), " by column ", string(name[:formulas.column_write(name[:], column)]), ", from the last" if back else "", ", without the total" if without_total else "")
	}
}

format_now :: proc "contextless" () -> sheet.Format {
	return sheet.format_of(&g_sheet, g_cursor)
}

format_do :: proc "contextless" (format: sheet.Format) {
	step_begin()
	sheet.format_set(&g_sheet, selection(), format)
	if step_end() {
		widths_grow(selection())
	}
}

// One decimal more or less
places_change :: proc "contextless" (by: int) {
	f := format_now()
	if f.style not_in sheet.STYLES_WITH_PLACES {
		// As many as it shows now
		f.style, f.places = .Number, 0
		if c := sheet.cell_find(&g_sheet, g_cursor); c != nil && c.kind == .Number {
			buffer: [formulas.FORMAT_BYTES]u8
			text := formulas.number_format(&buffer, c.number)
			for i in 0 ..< len(text) {
				if text[i] == '.' {
					f.places = u8(min(len(text) - i - 1, 4))
				}
			}
		}
	}
	f.places = u8(clamp(int(f.places) + by, 0, formulas.PLACES_MOST))
	format_do(f)
}

freeze_toggle :: proc "contextless" () {
	settings := g_sheet.settings
	settings.frozen = g_cursor if settings.frozen == {} else {}
	if settings.frozen.column > FROZEN_MOST || settings.frozen.row > FROZEN_MOST {
		note_set(true, "At most 20 rows and columns can stay in sight")
		return
	}
	step_begin()
	sheet.settings_set(&g_sheet, settings)
	step_end()
	g_first = {max(g_first.column, settings.frozen.column), max(g_first.row, settings.frozen.row)}
	if g_sheet.frozen == {} {
		note_set(false, "All rows and columns move" if settings == g_sheet.settings else "")
	} else {
		note_set(false, "What is above and left of here stays in sight")
	}
}

// Bars, then lines, then none, of what is selected
chart_toggle :: proc "contextless" () {
	settings := g_sheet.settings
	r := selection()
	if is_single() {
		r = region_find()
	}
	end := sheet.extent(&g_sheet).last
	r.last = {max(min(r.last.column, end.column), r.first.column), max(min(r.last.row, end.row), r.first.row)}
	if settings.chart != .None && (is_single() || r == settings.chart_range) {
		settings.chart = .Lines if settings.chart == .Bars else .None
	} else {
		settings.chart, settings.chart_range = .Bars, r
		if r.first == r.last {
			note_set(true, "Select the numbers for a chart first")
			return
		}
	}
	if settings.chart == .None {
		settings.chart_range = {}
	}
	step_begin()
	sheet.settings_set(&g_sheet, settings)
	if step_end() && settings.chart != .None && !g_chart_fits {
		note_set(false, "The chart is there, but this window is too small for it")
	}
}

// Types the sum of the numbers above, or of those to the left, for the user to look at
sum_type :: proc "contextless" () {
	r := selection()
	columns, rows := formulas.range_size(r)
	if !is_single() && g_whole == .None && (rows > 1 || columns > 1) {
		// Below each column, or behind the row
		step_begin()
		if rows > 1 {
			for column in r.first.column ..= r.last.column {
				sum_put({column, r.last.row + 1}, {{column, r.first.row}, {column, r.last.row}})
			}
		} else {
			sum_put({r.last.column + 1, r.last.row}, r)
		}
		step_end()
		return
	}
	at := r.first
	is_number :: proc "contextless" (at: formulas.Cell) -> bool {
		c := sheet.cell_find(&g_sheet, at)
		return c != nil && (c.kind == .Number || sheet.is_waiting(&g_sheet, c))
	}
	above, left := at, at
	for above.row > 0 && is_number({above.column, above.row - 1}) {
		above.row -= 1
	}
	for left.column > 0 && is_number({left.column - 1, left.row}) {
		left.column -= 1
	}
	from: formulas.Range
	switch {
	case above != at: from = {above, {at.column, at.row - 1}}
	case left != at:  from = {left, {at.column - 1, at.row}}
	case:
		type_begin("=SUM(")
		return
	}
	text: ui.Phrase
	buffer: [formulas.REFERENCE_BYTES]u8
	ui.phrase_add(&text, "=SUM(", formulas.range_write(&buffer, from), ")")
	type_begin(ui.phrase_text(&text))
}

sum_put :: proc "contextless" (at: formulas.Cell, from: formulas.Range) {
	text: ui.Phrase
	buffer: [formulas.REFERENCE_BYTES]u8
	ui.phrase_add(&text, "=SUM(", formulas.range_write(&buffer, from), ")")
	sheet.source_set(&g_sheet, at, ui.phrase_text(&text))
}

// As wide as the widest cell needs it, for all selected columns
widths_fit :: proc "contextless" () {
	r := selection()
	step_begin()
	for column in r.first.column ..= min(r.last.column, max(i32(g_sheet.column_end) - 1, r.first.column)) {
		sheet.width_set(&g_sheet, int(column), width_wanted(int(column), formulas.ROWS_MOST, 3))
	}
	step_end()
}

// The characters of the widest cell in the first rows of a column
width_wanted :: proc "contextless" (column, rows, least: int) -> int {
	widest := least
	walk: formulas.Walk
	seen := 0
	for c in sheet.cell_next(&g_sheet, {{i32(column), 0}, {i32(column), formulas.ROWS_MOST - 1}}, &walk) {
		if seen += 1; seen > rows {
			break
		}
		buffer: [sheet.SHOW_BYTES]u8
		text := sheet.cell_show(&g_sheet, c, 16 if c.is_formula else sheet.WIDTH_MOST, bool(ipc.window_preferences().hour_24), &buffer)
		widest = max(widest, ui.text_columns(sheet.first_line(text)))
	}
	return min(widest, 60) // our choice
}

find_do :: proc "contextless" (back: bool) {
	if g_found.count == 0 {
		g_mode, g_input = .Find, {}
		return
	}
	text := ui.field_text(&g_found)
	at, ok := sheet.find_next(&g_sheet, text, g_cursor, back)
	if !ok {
		note_set(true, "Not found: ", text)
		return
	}
	cursor_set(at)
}

go_do :: proc "contextless" () {
	text := formulas.trim(ui.field_text(&g_input))
	r, ok := formulas.reference_read(text)
	if !ok || r.count != len(text) || r.is_broken {
		if t := sheet.tab_find(&g_sheet, text); t != nil {
			tab_show(t)
			return
		}
		note_set(true, "The name of a cell is such as B12, of a range B2:D9, and of one on another sheet Costs!B12")
		return
	}
	if r.prefix > 0 {
		name: [sheet.NAME_BYTES]u8
		t := sheet.tab_find(&g_sheet, sheet.prefix_name(text[:r.prefix], &name))
		if t == nil {
			note_set(true, "There is no sheet ", sheet.prefix_name(text[:r.prefix], &name))
			return
		}
		tab_show(t)
	}
	select(formulas.range_make(r.first, r.last))
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	if g_question != .None {
		answer_take(ui.dialog_key(key))
		return
	}
	if pdf_export.is_open() {
		if key == keys.CONTROL | 'q' || key == keys.CONTROL | 'w' {
			ask(.Quit)
			return
		}
		pdf_export.key(key)
		paper_say()
		return
	}
	switch g_mode {
	case .List:   list_key(key)
	case .Grid:   grid_key(key)
	case .Type:   type_key(key)
	case .Format: format_key(key)
	case .Parts:  parts_key(key)
	case .Report: report_key(key)
	case .Name:
		switch key {
		case '\n':        name_end()
		case keys.ESCAPE: g_mode = .Grid
		case:             ui.field_key(&g_tab_input, key)
		}
	case .Find, .Go:
		switch key {
		case '\n':
			mode := g_mode
			g_mode = .Grid
			#partial switch mode {
			case .Find:
				g_found = g_input
				if g_found.count > 0 {
					find_do(app.shift_held())
				}
			case .Go: go_do()
			}
		case keys.ESCAPE: g_mode = .Grid
		case:             ui.field_key(&g_input, key)
		}
	}
}

grid_key :: proc "contextless" (key: keys.Key) {
	extends := app.shift_held()
	page := max(g_rows_fit - 1, 1)
	switch key {
	case keys.LEFT, keys.SHIFT | keys.LEFT, keys.ALT | 'h', keys.ALT | 'H':    cursor_move(-1, 0, extends)
	case keys.RIGHT, keys.SHIFT | keys.RIGHT, keys.ALT | 'l', keys.ALT | 'L':  cursor_move(1, 0, extends)
	case keys.UP, keys.SHIFT | keys.UP, keys.ALT | 'k', keys.ALT | 'K':        cursor_move(0, -1, extends)
	case keys.DOWN, keys.SHIFT | keys.DOWN, keys.ALT | 'j', keys.ALT | 'J':    cursor_move(0, 1, extends)
	case keys.TAB:                                                             cursor_move(-1 if extends else 1, 0)
	case keys.ENTER:                                                           cursor_move(0, -1 if extends else 1)
	case keys.PAGE_UP, keys.SHIFT | keys.PAGE_UP:
		g_first.row = max(g_first.row - i32(page), g_held.row)
		cursor_move(0, -page, extends)
	case keys.PAGE_DOWN, keys.SHIFT | keys.PAGE_DOWN:
		g_first.row = min(g_first.row + i32(page), formulas.ROWS_MOST - 1)
		cursor_move(0, page, extends)
	case keys.CONTROL | keys.PAGE_UP:   tab_step(-1)
	case keys.CONTROL | keys.PAGE_DOWN: tab_step(1)
	case keys.CONTROL | keys.SHIFT | keys.PAGE_UP:   tab_move(g_sheet.tab, sheet.tab_place(&g_sheet, g_sheet.tab) - 1)
	case keys.CONTROL | keys.SHIFT | keys.PAGE_DOWN: tab_move(g_sheet.tab, sheet.tab_place(&g_sheet, g_sheet.tab) + 1)
	case keys.SHIFT | keys.F11:     tab_new()
	case keys.ALT | 'r':            name_begin()
	case keys.ALT | keys.DELETE:    tab_delete()
	case keys.ALT | keys.PAGE_UP:   cursor_move(-max(g_column_count - 1, 1), 0)
	case keys.ALT | keys.PAGE_DOWN: cursor_move(max(g_column_count - 1, 1), 0)
	case keys.HOME, keys.SHIFT | keys.HOME: cursor_set({0, g_cursor.row}, extends)
	case keys.END, keys.SHIFT | keys.END:
		at := formulas.Cell{max(i32(g_sheet.column_end) - 1, 0), g_cursor.row}
		for at.column > 0 && !is_filled(at) {
			at.column -= 1
		}
		cursor_set(at, extends)
	case keys.CONTROL | keys.HOME, keys.CONTROL | keys.SHIFT | keys.HOME: cursor_set({} if extends else g_sheet.frozen, extends)
	case keys.CONTROL | keys.END, keys.CONTROL | keys.SHIFT | keys.END: cursor_set(sheet.extent(&g_sheet).last, extends)
	case keys.CONTROL | keys.LEFT, keys.CONTROL | keys.SHIFT | keys.LEFT:   cursor_set(edge_find(g_cursor, -1, 0), extends)
	case keys.CONTROL | keys.RIGHT, keys.CONTROL | keys.SHIFT | keys.RIGHT: cursor_set(edge_find(g_cursor, 1, 0), extends)
	case keys.CONTROL | keys.UP, keys.CONTROL | keys.SHIFT | keys.UP:       cursor_set(edge_find(g_cursor, 0, -1), extends)
	case keys.CONTROL | keys.DOWN, keys.CONTROL | keys.SHIFT | keys.DOWN:   cursor_set(edge_find(g_cursor, 0, 1), extends)
	case keys.CONTROL | 'a':
		if r := region_find(); is_single() && r.first != r.last {
			select(r)
			g_follows = false
		} else {
			g_whole = .All
		}
	case keys.CONTROL | ' ': g_whole = .All if g_whole == .Rows else .Columns
	case ' ':
		if extends {
			g_whole = .All if g_whole == .Columns else .Rows
		} else {
			type_begin(" ")
		}
	case keys.ESCAPE:
		if g_computes {
			compute_stop()
			return
		}
		g_copied.marked = false
		g_anchor, g_whole = g_cursor, .None
	case keys.F2:                  type_begin(sheet.source_of(&g_sheet, g_cursor), again = true)
	case keys.BACKSPACE, keys.DELETE:
		step_begin()
		sheet.range_clear(&g_sheet, selection(), formats = false)
		step_end()
	case keys.CONTROL | 'c':       copy_do(cuts = false)
	case keys.CONTROL | 'x':       copy_do(cuts = true)
	case keys.CONTROL | 'v':       paste_ask()
	case keys.CONTROL | 'z':       undo_do(again = extends)
	case keys.CONTROL | 'y':       undo_do(again = true)
	case keys.CONTROL | 'd':       fill_do(.Rows)
	case keys.CONTROL | 'r':       fill_do(.Columns)
	case keys.CONTROL | '=', keys.CONTROL | '+': lines_change(inserts = true)
	case keys.CONTROL | '-':       lines_change(inserts = false)
	case keys.CONTROL | 'f':       g_mode, g_input = .Find, {}
	case keys.F3, keys.SHIFT | keys.F3: find_do(extends)
	case keys.CONTROL | 'g', keys.F5: g_mode, g_input = .Go, {}
	case keys.F9:
		now_set()
		if !sheet.is_computing(&g_sheet) {
			sheet.compute_all(&g_sheet)
			note_set(false, "All formulas are computed anew")
		}
		compute_wanted()
	case keys.CONTROL | 's':
		if extends {
			save_ask()
		} else {
			save()
		}
	case keys.F12, keys.CONTROL | keys.SHIFT | 's': save_ask()
	case keys.CONTROL | 'o':
		if extends || g_folder == nil {
			open_ask()
		} else {
			ask(.Leave)
		}
	case keys.CONTROL | keys.SHIFT | 'o': open_ask()
	case keys.CONTROL | 'n':       ask(.New)
	case keys.CONTROL | 'q', keys.CONTROL | 'w': ask(.Quit)
	case keys.CONTROL | '1':       format_begin()
	case keys.CONTROL | 'p':       paper_ask()
	case keys.ALT | '.':           places_change(1)
	case keys.ALT | ',':           places_change(-1)
	case keys.ALT | '=':           sum_type()
	case keys.ALT | 'a':           sort_do(back = false)
	case keys.ALT | 'z':           sort_do(back = true)
	case keys.ALT | 'f':           freeze_toggle()
	case keys.ALT | 'c':           chart_toggle()
	case keys.ALT | 'w':           widths_fit()
	case keys.ALT | 'o':
		if g_report.count > 0 {
			report_show()
		}
	case '!' ..= '~':
		c := [1]u8{u8(key)}
		type_begin(string(c[:]))
	}
}

// -- Leaving --

// Asks first if something would be lost.
ask :: proc "contextless" (question: Question) {
	if g_question != .None {
		return
	}
	if g_mode == .Type && !type_end() {
		app.dropped_forget()
		app.chosen_forget()
		return // it says what is wrong with the formula
	}
	if !is_listing() {
		g_mode = .Grid
	}
	g_question = question
	if is_listing() || !is_unsaved() {
		answer_take(.Yes)
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	question := g_question
	switch answer {
	case .None: return
	case .No:
		g_question = .None
		app.dropped_forget()
		app.chosen_forget()
		if question == .Loss {
			name_restore()
			note_set(false, "Not saved. Ctrl+Shift+S keeps all of it in a .sheet")
		}
	case .Yes:
		g_question = .None
		if question != .Loss {
			pdf_export.stop()
		}
		switch question {
		case .None:
		case .Quit:  ipc.exit()
		case .Leave: list_show()
		case .New:   sheet_new()
		case .Take:
			if file, ok := app.chosen_take(); ok {
				chosen_open(file)
			} else {
				dropped_open()
			}
		case .Loss:
			g_loss_told = true
			save()
			if !g_save_waits {
				name_restore()
			}
		}
	}
}
