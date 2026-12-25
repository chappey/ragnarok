package sheet

import "lib:app"
import "lib:calc"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:paper"
import "lib:keys"
import "lib:office"
import "lib:sheet"
import "lib:theme"
import "lib:ui"
import "lib:xml"

/*
Workbooks of other programs (.xlsx). lib:sheet reads all sheets of them into ours. Here is the choice of one if they are too
much together, and the list of what did not come along. The file that was opened is never written to by itself: it becomes a new .sheet.
*/

REPORT_BYTES :: 4096
REPORT_ROWS  :: 128

STOPPED :: "Not opened: you have stopped it"

g_watch: struct { // of the workbook that is read
	since_us: u64, // 0: there is none
	is_shown: bool, // the window says so
}
g_import: ^sheet.Import // nil until the first workbook is opened
g_compares: bool // what the file says that formulas come to waits for our results
g_parts: ui.List // the sheets of g_book
g_book: struct { // the one that is chosen from
	files:     ^ipc.Files,
	name:      ui.Field,
	is_single: bool,
}
g_report: struct {
	text:  [REPORT_BYTES]u8, // paragraphs
	count: int,
	rows:  [REPORT_ROWS][2]int, // of the last picture: where each begins and ends in `text`
	list:  ui.List,
}

is_workbook_name :: proc "contextless" (name: string) -> bool {
	for ending in ([4]string{".xlsx", ".xlsm", ".xltx", ".xltm"}) {
		if fmt.ends_fold(name, ending) {
			return true
		}
	}
	return false
}

// Reads the sheet of that number of the file that `files` has open, or all if it is below 0. If they cannot all be read, the
// user chooses one. Returns why it cannot, or "".
workbook_load :: proc "contextless" (files: ^ipc.Files, name: ui.Field, is_single: bool, index: int) -> string {
	@(static) said: ui.Phrase
	said = {}
	name := name
	if g_import == nil {
		memory := memory_take(size_of(sheet.Import))
		if memory == nil {
			return "Not opened: there is not enough memory"
		}
		g_import = (^sheet.Import)(raw_data(memory))
	}
	m := g_import
	defer if !g_compares {
		sheet.import_close(m)
	}
	g_compares = false
	reading_set(ui.field_text(&name))
	defer g_reading, g_watch = {}, {}
	g_watch.since_us = ipc.now_us()
	if files.channel.size > WORKBOOK_LONG {
		watch_draw()
	}
	error := sheet.import_open(m, files.channel.size, file_read, files, {memory_take, memory_drop}, reading_watch)
	if error == .Stopped {
		return STOPPED
	}
	if error != .None {
		ui.phrase_add(&said, "Cannot open it: " if error == .Archive else "", office.error_text(m, error))
		return ui.phrase_text(&said)
	}
	now_set()
	refusal: sheet.Refusal
	row: int
	if index >= m.sheet_count {
		return "This sheet is not there any more"
	}
	if error, refusal, row = sheet.import_read(m, index, &g_sheet); error == .Stopped {
		return STOPPED
	}
	if (error != .None || refusal != .None) && index < 0 && m.sheet_count > 1 {
		g_book = {files = files, name = name, is_single = is_single}
		g_parts = {count = m.sheet_count}
		for g_parts.picked < m.sheet_count - 1 && m.sheets[g_parts.picked].is_hidden {
			g_parts.picked += 1
		}
		g_mode = .Parts
		g_computes = false
		note_set(true, office.error_text(m, error) if error != .None else sheet.refusal_text(refusal), ". Choose one of them")
		return ""
	}
	if error != .None {
		return office.error_text(m, error)
	}
	if refusal != .None {
		if row > 0 {
			ui.phrase_add(&said, "Row ")
			ui.phrase_number(&said, u64(row))
			ui.phrase_add(&said, ": ")
		}
		ui.phrase_add(&said, sheet.refusal_text(refusal))
		return ui.phrase_text(&said)
	}
	office.workbook_close(m) // the results in it stay
	g_csv = {separator = ',', crlf = true}
	g_overwrites, g_loss_told = false, false
	g_fitted = {}
	open := g_sheet.tab
	for i in 0 ..< g_sheet.list.count {
		g_sheet.tab = sheet.tab_at(&g_sheet, i)
		fitted := &g_fitted[g_sheet.tab.index]
		for column in 0 ..< g_sheet.column_end {
			if g_sheet.widths[column] == 0 {
				fitted[column] = u8(max(width_wanted(column, 200, 4) + 1, 6))
				g_sheet.widths[column] = fitted[column]
			}
		}
	}
	g_sheet.tab = open
	view_reset()
	copy_begin(ui.field_text(&name), is_single)
	chosen_drop()
	paper.stop()
	g_next_minute_us, g_save_waits = 0, false
	g_compares = true
	report_make()
	if g_report.count > 0 {
		report_show()
	} else {
		note_set(false, "This is a copy. The workbook stays as it is")
	}
	compute_wanted()
	return ""
}

// The window answers while a workbook is read: Escape stops that, and it can be closed. All else is for what comes then.
@(private="file")
reading_watch :: proc "contextless" (_: rawptr) -> bool {
	stops := false
	for event, key in app.next() {
		if key == keys.ESCAPE {
			stops = true
		} else {
			waiting_add(event, key)
		}
	}
	if app.g_closes == .Wished { // the sheet before it is saved, or the user has given it up
		ipc.exit()
	}
	if app.is_picture_due() || !g_watch.is_shown && ipc.now_us() - g_watch.since_us > SHOWN_US {
		watch_draw()
	}
	return !stops
}

@(private="file")
watch_draw :: proc "contextless" () {
	g_watch.is_shown = true
	view_draw()
}

@(private="file")
file_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	for done := 0; done < len(into); {
		data, error := ipc.fs_read((^ipc.Files)(user_ptr), offset + u64(done), min(len(into) - done, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			return false
		}
		done += copy(into[done:], data)
	}
	return true
}

// Once all is computed: looks whether it is what the file says, unless something was changed meanwhile.
workbook_compare :: proc "contextless" () {
	if !g_compares {
		return
	}
	g_compares = false
	if !sheet.is_modified(&g_sheet) {
		sheet.kept_compare(g_import, &g_sheet)
	}
	sheet.import_close(g_import)
	if g_import.losses.differs == 0 {
		return
	}
	report_make()
	if g_mode == .Grid || g_mode == .Report {
		report_show()
	}
}

workbook_forget :: proc "contextless" () {
	if g_compares {
		g_compares = false
		sheet.import_close(g_import)
	}
	g_report.count = 0
}

// -- Choosing a sheet --

parts_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_parts, key) {
		return
	}
	switch key {
	case '\n', 'l', keys.RIGHT:
		b := &g_book
		why := ipc.fs_error_text(ipc.fs_call(b.files, .Open, "" if b.is_single else ui.field_text(&b.name)))
		if why == "" {
			why = workbook_load(b.files, b.name, b.is_single, g_parts.picked)
		}
		if why != "" {
			note_set(true, why)
		}
	case 'O', keys.CONTROL | 'o': open_ask()
	case 'h', keys.LEFT:
		if g_folder != nil {
			list_show()
		}
	case 'q', keys.ESCAPE, keys.CONTROL | 'q', keys.CONTROL | 'w': ask(.Quit)
	}
}

parts_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> (key: keys.Key) {
	area := area
	title := ui.panel(c, draw.split_top(&area, ui.line_height(c) + 2 * theme.PADDING), theme.SURFACE)
	draw.split_top(&area, theme.GAP_OUT)
	ui.label_next(c, &title, "Sheets in ", theme.MUTED_HI)
	ui.label(c, title, ui.field_text(&g_book.name), theme.FG_HI, .Tail)
	rows, click := ui.list(c, area, &g_parts)
	for row, i in ui.list_row(&rows) {
		sheet_ := &g_import.sheets[i]
		row := row
		ui.label_next(c, &row, sheet_.name, theme.MUTED_HI if sheet_.is_hidden else theme.FG)
		if sheet_.is_hidden {
			ui.label(c, row, "  hidden", theme.MUTED_HI)
		}
	}
	return '\n' if click == .Again else 0
}

// -- What did not come along --

report_show :: proc "contextless" () {
	g_mode = .Report
	g_report.list = {plain = true}
}

report_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_report.list, key) {
		return
	}
	switch key {
	case '\n', ' ', 'q', keys.ESCAPE: g_mode = .Grid
	case:
		if key & keys.CONTROL != 0 {
			g_mode = .Grid
			grid_key(key)
		}
	}
}

@(private="file")
report_add :: proc "contextless" (parts: ..string) {
	for part in parts {
		g_report.count += copy(g_report.text[g_report.count:], part)
	}
}

// Such as "3 pictures" or "1 picture"
@(private="file")
report_count :: proc "contextless" (count: int, one, more: string) {
	digits: [20]u8
	report_add(fmt.format_u64(&digits, u64(count)), " ", one if count == 1 else more)
}

// With the name of its sheet if there are several
@(private="file")
report_cell :: proc "contextless" (at: calc.Cell, tab: u8) {
	name: [sheet.PREFIX_BYTES + calc.REFERENCE_BYTES]u8
	count := len(calc.prefix_write(name[:], sheet.tab_name(&g_sheet.tabs[tab]))) if g_sheet.list.count > 1 else 0
	count += calc.cell_write(name[count:], at)
	report_add(string(name[:count]))
}

@(private="file")
report_make :: proc "contextless" () {
	g_report.count = 0
	m := g_import
	l := &m.losses
	if l.renamed > 0 {
		report_add("The sheet ", m.sheets[l.renamed_first].name, " is called ", sheet.tab_name(&g_sheet.tabs[l.renamed_first if m.is_whole else 0]), " here, as that name cannot be one")
		if l.renamed > 1 {
			report_add(", and ")
			report_count(l.renamed - 1, "other has", "others have")
			report_add(" another one too")
		}
		report_add(".\n")
	}
	if count := l.unknown + l.unknown_text; count > 0 {
		report_count(count, "formula could not come along. It is in ", "formulas could not come along. The first is in ")
		report_cell(l.first, l.first_tab)
		switch l.why {
		case .None, .Other: report_add(", and is written in a way that is not known here.")
		case .Name:         report_add(", and uses ", string(l.name[:l.name_count]), ", which is not known here.")
		case .Other_Sheet:  report_add(", and reads a sheet that is not there." if m.is_whole else ", and reads another sheet of the workbook.")
		case .Sheets:       report_add(", and reads several sheets at once.")
		case .Other_File:   report_add(", and reads another file.")
		case .Array:        report_add(", and fills more than its own cell.")
		case .Power:        report_add(", and has a ^ that means something else here, as in -2^2.")
		case .Outside:      report_add(", and reads cells behind ZZ262144.")
		}
		if l.unknown > 0 {
			report_add(" In their place " if l.unknown > 1 else " In its place ", "stand the results from the file." if l.unknown > 1 else "stands the result from the file.")
		}
		if l.unknown_text > 0 {
			report_add(" ")
			report_count(l.unknown_text, "of them has no result there, and is a text now.", "of them have no result there, and are texts now.")
		}
		report_add("\n")
	}
	if l.differs > 0 {
		report_count(l.differs, "formula comes to something else here than in the file. It is in ", "formulas come to something else here than in the file. The first is in ")
		report_cell(l.differs_first, l.differs_tab)
		report_add(".\n")
	}
	if l.looks > 0 {
		report_count(l.looks, "number is", "numbers are")
		report_add(" the same but shown in another way: without zeroes in front, a unit, or as a fraction.\n")
	}
	if l.outside > 0 {
		report_count(l.outside, "cell behind ZZ262144 is", "cells behind ZZ262144 are")
		report_add(" left out.\n")
	}
	if l.cut > 0 {
		report_count(l.cut, "text is", "texts are")
		report_add(" cut to 32,766 bytes.\n")
	}
	if l.blank > 0 {
		report_count(l.blank, "empty cell has", "empty cells have")
		report_add(" lost the number format, as there are too many cells.\n")
	}
	x := &m.extras
	if x[.Merged] > 0 {
		report_count(x[.Merged], "merged range is", "merged ranges are")
		report_add(" single cells again, with the text in the first one.\n")
	}
	if rows, columns := x[.Hidden_Rows], x[.Hidden_Columns]; rows + columns + l.hidden > 0 {
		if l.hidden > 0 {
			report_count(l.hidden, "hidden sheet", "hidden sheets")
			report_add(", " if rows > 0 && columns > 0 else " and " if rows + columns > 0 else "")
		}
		if rows > 0 {
			report_count(rows, "hidden row", "hidden rows")
		}
		report_add(" and " if rows > 0 && columns > 0 else "")
		if columns > 0 {
			report_count(columns, "hidden column", "hidden columns")
		}
		report_add(" can be seen here.\n")
	}
	first := g_report.count
	OTHERS := [?]struct {
		extra:     office.Extra,
		one, more: string,
	} {
		{.Charts, "chart", "charts"}, {.Pictures, "picture", "pictures"}, {.Pivot_Tables, "pivot table", "pivot tables"}, {.Objects, "embedded object", "embedded objects"},
		{.Controls, "button or field", "buttons and fields"}, {.Links, "link to another workbook", "links to other workbooks"},
		{.Rules, "rule for colors", "rules for colors"}, {.Checks, "rule for what may be typed", "rules for what may be typed"},
	}
	for other in OTHERS {
		if count := x[other.extra]; count > 0 {
			report_add("Left out: " if g_report.count == first else ", ")
			report_count(count, other.one, other.more)
		}
	}
	if x[.Comments] > 0 {
		report_add("Left out: comments" if g_report.count == first else ", comments")
	}
	report_add(".\n" if g_report.count > first else "")
	if x[.Macros] > 0 {
		report_add("The workbook has macros. They never run here.\n")
	}
	if g_report.count > 0 {
		report_add("Colors, fonts, and borders are never shown. This is a copy, and the workbook stays as it is.\n")
	}
}

// Breaks its paragraphs into rows of that many characters.
@(private="file")
report_rows :: proc "contextless" (width: int) -> (count: int) {
	text := string(g_report.text[:g_report.count])
	for at := 0; at < len(text) && count < REPORT_ROWS; {
		end, last, columns := at, -1, 0 // `last` is a blank where it can break
		for end < len(text) && text[end] != '\n' && columns < width {
			last = end if text[end] == ' ' else last
			columns += 1 if text[end] & 0xC0 != 0x80 else 0
			end += 1
		}
		if end < len(text) && text[end] != '\n' && !xml.is_space(text[end]) && last > at {
			end = last
		}
		g_report.rows[count] = {at, end}
		count += 1
		at = end
		if at < len(text) && text[at] == '\n' {
			at += 1
			if at < len(text) && count < REPORT_ROWS { // a gap between two
				g_report.rows[count] = {at, at}
				count += 1
			}
		} else {
			for at < len(text) && text[at] == ' ' {
				at += 1
			}
		}
	}
	return
}

report_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	area := area
	title := ui.panel(c, draw.split_top(&area, ui.line_height(c) + 2 * theme.PADDING), theme.SURFACE)
	draw.split_top(&area, theme.GAP_OUT)
	ui.label(c, title, "What of the workbook is different here", theme.MUTED_HI)
	g_report.list.count = report_rows(clamp(area.w / max(ui.columns(c, 1), 1) - 4, 10, 90))
	rows, _ := ui.list(c, area, &g_report.list)
	for row, i in ui.list_row(&rows) {
		r := g_report.rows[i]
		ui.label(c, row, string(g_report.text[r[0]:r[1]]), theme.FG)
	}
}