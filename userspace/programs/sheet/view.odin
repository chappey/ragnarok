package sheet

import "lib:app"
import "lib:calc"
import "lib:draw"
import "lib:ipc"
import "lib:paper"
import "lib:keys"
import "lib:sheet"
import "lib:theme"
import "lib:ui"

/*
The window. Only what is in sight is looked at, and lib:app shows only the rows of pixels that are new. Where the columns
and rows are in the last picture is kept, as mouse.odin has to know what a click was for.
*/

COLUMNS_SEEN :: 192 // at once
ROWS_SEEN    :: 256
REFS_MOST    :: 24 // names of cells that get a color in one formula
SPILL_MOST   :: 24 // our choice: columns to look back for a text that reaches into sight

Line :: struct {
	number:  i32, // of the column or row
	at, size: int, // pixels
}

g_cells: draw.Rect // the grid with its names
g_body: draw.Rect // and without
g_held: calc.Cell // so many columns and rows stay in sight. Fewer than the user wants if there is no room for more
g_columns: [COLUMNS_SEEN]Line
g_column_count: int
g_rows: [ROWS_SEEN]Line
g_row_count: int
g_rows_fit: int // whole ones that move
g_chart_fits: bool // there is room for one
g_bar: draw.Rect // beside the grid
g_handle: draw.Rect // the corner that fills
g_name_place: draw.Rect
g_type_place: draw.Rect // the cell that is typed, over the grid

g_summary: struct {
	using result: sheet.Summary,
	range:        calc.Range,
	revision:     u64, // which another sheet has too
}

Ref :: struct {
	first, end: int, // in the text
	range:      calc.Range,
	tab:        ^sheet.Tab,
	color:      u32,
}
g_refs: [REFS_MOST]Ref
g_ref_count: int

Button :: struct {
	text:  string,
	about: string,
	key:   keys.Key, // that it stands for
	rank:  int, // the lower, the longer it stays when there is no room
}

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	if g_question != .None {
		ui.dialog_begin(c)
	} else {
		paper.panel_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	key: keys.Key
	bar := ui.status_bar(c, &area)
	if g_reading.count == 0 {
		status_draw(c, bar)
	} else if g_watch.since_us != 0 {
		ui.label(c, bar, "Escape stops it", theme.MUTED_HI)
	}
	if g_reading.count > 0 {
		g_cells = {}
		ui.label(c, area, ui.phrase_text(&g_reading), theme.MUTED_HI, .Center)
	} else if g_mode == .List {
		g_cells = {}
		key = list_draw(c, area)
	} else if g_mode == .Parts {
		g_cells = {}
		key = parts_draw(c, area)
	} else if g_mode == .Report {
		report_draw(c, area)
	} else {
		line := ui.line_height(c)
		head: draw.Rect
		if area.h >= 9 * line {
			head = draw.split_top(&area, line + theme.GAP_IN)
			draw.split_top(&area, theme.GAP_IN)
		}
		refs_find()
		if area.h >= 5 * line {
			formula_draw(c, draw.split_top(&area, line + theme.GAP_IN), &key)
			draw.split_top(&area, theme.GAP_OUT)
		}
		tabs: draw.Rect
		if area.h >= 14 * line || !sheet.is_only(&g_sheet) && area.h >= 5 * line {
			tabs = draw.split_bottom(&area, line)
			draw.split_bottom(&area, theme.GAP_IN)
		}
		is_wide := area.w >= ui.columns(c, 90)
		g_chart_fits = area.h >= 8 * line if is_wide else area.h >= 14 * line && area.w >= ui.columns(c, 30)
		if g_sheet.chart != .None && g_chart_fits {
			place: draw.Rect
			if is_wide {
				place = draw.split_right(&area, area.w * 2 / 5)
				draw.split_right(&area, theme.GAP_OUT)
			} else {
				place = draw.split_bottom(&area, area.h * 2 / 5)
				draw.split_bottom(&area, theme.GAP_OUT)
			}
			chart_draw(c, place)
		}
		grid_draw(c, area)
		tabs_draw(c, tabs)
		head_draw(c, head, &key) // last, for what it says about a button
		if g_mode == .Format {
			format_draw(c, area)
		}
	}
	paper_changed := false
	if g_question == .None { // which stands in front of it, and nothing goes on until there is an answer
		paper_changed = paper.panel_draw(c, area)
	}
	answer: ui.Answer
	if g_question != .None {
		question, yes := "Quit and lose the changes?", "Lose them (y)"
		about := g_name
		#partial switch g_question {
		case .Leave: question = "Go to the list and lose the changes?"
		case .New:   question = "Begin a new sheet and lose the changes?"
		case .Take:  question = "Open the other file and lose the changes?"
		case .Loss:
			is_csv := is_csv_name(ui.field_text(&g_name))
			question = "A workbook cannot keep all of this. Save it anyway?"
			if is_csv {
				question = "A CSV only has the values of one sheet. Save it anyway?" if g_sheet.list.count > 1 else "A CSV only has the values. Save it anyway?"
			}
			yes = "Save it (y)"
			text := csv_loss_text() if is_csv else workbook_loss_text()
			ui.field_set(&about, ui.phrase_text(&text))
		}
		if (g_save_waits || paper.is_writing()) && g_question != .Loss {
			question, yes = "Go on without the PDF?" if paper.is_writing() else "Go on without saving?", "Go on (y)"
		}
		answer = ui.dialog(c, question, ui.field_text(&about), yes)
	}
	app.frame_end(c)
	MARK :: " [+]" // seen however long the name is
	w := ipc.g_window
	ipc.window_title(ui.field_text(&g_name) if !is_listing() else "sheet")
	if !is_listing() && is_unsaved() {
		w.title_count = min(w.title_count, u32(len(w.title) - len(MARK)))
		w.title_count += u32(copy(w.title[w.title_count:], MARK))
	}
	if answer != .None {
		answer_take(answer)
	}
	if key != 0 {
		g_note.count = 0
		#partial switch g_mode {
		case .Type:
			if type_end() {
				grid_key(key)
			}
		case .List: list_key(key)
		case .Parts: parts_key(key)
		case:
			g_mode = .Grid
			grid_key(key)
		}
	}
	if paper_changed {
		paper_say()
	}
	if answer != .None || key != 0 || paper_changed {
		view_draw()
	}
}

list_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> (key: keys.Key) {
	area := area
	title := ui.panel(c, draw.split_top(&area, ui.line_height(c) + 2 * theme.PADDING), theme.SURFACE)
	draw.split_top(&area, theme.GAP_OUT)
	ui.label(c, title, "Sheets", theme.MUTED_HI)
	rows, click := ui.list(c, area, &g_list)
	for row, i in ui.list_row(&rows) {
		if i == 0 {
			ui.label(c, row, "New sheet", theme.ACCENT)
		} else {
			ui.label(c, row, entry_name(&g_entries[i - 1]))
		}
	}
	return '\n' if click == .Again else 0
}

// The first of some texts that has room, or nothing
fitting :: proc "contextless" (c: ^ui.Context, width: int, texts: ..string) -> string {
	for text in texts {
		if text != "" && ui.columns(c, ui.text_columns(text)) <= width {
			return text
		}
	}
	return ""
}

// -- The status line --

status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	if paper.is_open() {
		ui.label(c, r, paper.hint(), theme.MUTED_HI)
		return
	}
	#partial switch g_mode {
	case .Find:
		ui.text_input(c, r, "Find: ", &g_input)
		return
	case .Go:
		ui.text_input(c, r, "Go to: ", &g_input)
		return
	case .Name:
		if g_note.count > 0 { // what is wrong with it
			text := ui.phrase_text(&g_note)
			ui.label(c, draw.split_right(&r, min(ui.columns(c, ui.text_columns(text)), r.w / 2)), text, theme.ERR)
			draw.split_right(&r, theme.GAP_OUT)
		}
		ui.text_input(c, r, "Name of the sheet: ", &g_tab_input)
		return
	}
	if g_note.count > 0 {
		ui.label_next(c, &r, ui.phrase_text(&g_note), theme.ERR if g_note_bad else theme.FG)
		if sheet.is_computing(&g_sheet) && !g_stopped {
			ui.label_next(c, &r, "   ")
			progress_draw(c, r)
		}
		return
	}
	#partial switch g_mode {
	case .List:
		ui.label(c, r, fitting(c, r.w, "j/k choose  Enter open  n new  O open from elsewhere  q quit", "j/k choose  Enter open  n new  q quit", "Enter open  q quit"), theme.MUTED_HI)
		return
	case .Format:
		ui.label(c, r, fitting(c, r.w, "j/k choose  Enter take it  Esc leave it", "Enter take it"), theme.MUTED_HI)
		return
	case .Parts:
		ui.label(c, r, fitting(c, r.w, "j/k choose  Enter open  h other files  q quit" if g_folder != nil else "", "Enter open  q quit"), theme.MUTED_HI)
		return
	case .Report:
		ui.label(c, r, fitting(c, r.w, "Enter shows the sheet  Alt+O comes back here", "Enter shows the sheet"), theme.MUTED_HI)
		return
	case .Type:
		offered, count := name_offered()
		name, about := function_around()
		if count > 0 {
			name, about = offered, calc.function_about(offered)
			ui.label_next(c, &r, "Tab ", theme.MUTED_HI)
		}
		if name != "" {
			ui.label_next(c, &r, name, theme.ACCENT)
			ui.label(c, r, about, theme.FG)
		} else if can_point() || g_type.points {
			ui.label(c, r, fitting(c, r.w, "Arrows or a click name a cell, with Shift a range  F4 puts $ before it  Enter done  Esc drop", "Arrows or a click name a cell  Enter done", "Enter done"), theme.MUTED_HI)
		} else {
			ui.label(c, r, fitting(c, r.w, "Enter done  Tab done, to the right  Alt+Enter new line  Esc drop", "Enter done  Esc drop"), theme.MUTED_HI)
		}
		return
	}
	range := selection()
	if range.first == range.last {
		at := sheet.cell_find(&g_sheet, g_cursor)
		if at != nil && at.kind == .Error && !sheet.is_waiting(&g_sheet, at) {
			error_draw(c, r, at.error)
			return
		}
	}
	if sheet.is_computing(&g_sheet) {
		progress_draw(c, r)
		return
	}
	if range.first == range.last {
		ui.label(c, r, fitting(c, r.w,
			"Type to fill  = formula  F2 change  Shift+arrows select  Ctrl+C/X/V  Ctrl+D fill down  Ctrl+F find  Ctrl+S save  Ctrl+Q quit",
			"Type to fill  = formula  F2 change  Ctrl+D fill down  Ctrl+F find  Ctrl+S save  Ctrl+Q quit",
			"Type to fill  = formula  F2 change  Ctrl+S save  Ctrl+Q quit",
			"= formula  F2 change  Ctrl+S save"), theme.MUTED_HI)
		return
	}
	s := &g_summary
	if s.range != range || s.revision != g_sheet.revision {
		s.range, s.revision = range, g_sheet.revision
		s.result = sheet.range_summary(&g_sheet, range)
	}
	columns, rows := calc.range_size(range)
	size: ui.Phrase
	ui.phrase_number(&size, u64(rows))
	ui.phrase_add(&size, " × ")
	ui.phrase_number(&size, u64(columns))
	if g_whole == .None && r.w >= ui.columns(c, 70) {
		width := ui.columns(c, ui.text_columns(ui.phrase_text(&size)))
		ui.label(c, draw.split_right(&r, width), ui.phrase_text(&size), theme.MUTED_HI)
	}
	if s.numbers == 0 {
		text: ui.Phrase
		ui.phrase_number(&text, u64(s.filled))
		ui.phrase_add(&text, " filled, without a number")
		ui.label(c, r, ui.phrase_text(&text), theme.MUTED_HI)
		return
	}
	hour_24 := bool(ipc.window_preferences().hour_24)
	format := format_now()
	if format.style in sheet.STYLES_WITH_PLACES {
		format.places = max(format.places, 2) if format.style != .Percent else format.places
	} else {
		format = {}
		#partial switch s.look {
		case .Date:   format.style = .Date
		case .Time:   format.style = .Time
		case .Moment: format.style = .Moment
		}
	}
	for name, i in ([3]string{"Sum ", "Average ", "Count "}) {
		buffer: [sheet.SHOW_BYTES]u8
		text: string
		switch i {
		case 0: // of dates it says nothing
			if s.look == .Date || s.look == .Moment {
				continue
			}
			text = short_show(s.sum, format, hour_24, &buffer)
		case 1: text = short_show(s.average, format, hour_24, &buffer)
		case 2: text = short_show(f64(s.numbers), {}, hour_24, &buffer)
		}
		ui.label_next(c, &r, name, theme.MUTED_HI)
		ui.label_next(c, &r, text, theme.FG_HI)
		ui.label_next(c, &r, "   ")
	}
	if s.error != .None {
		ui.label(c, r, "There are errors among them", theme.ERR)
	}
}

@(private="file")
short_show :: proc "contextless" (number: f64, format: sheet.Format, hour_24: bool, buffer: ^[sheet.SHOW_BYTES]u8) -> string {
	if format.style != .Auto {
		return sheet.number_show(g_sheet.comma, number, format, hour_24, buffer)
	}
	text := calc.number_fit((^[calc.FORMAT_BYTES]u8)(buffer), number, 14)
	if g_sheet.comma {
		for &b in (transmute([]u8)text) {
			b = ',' if b == '.' else b
		}
	}
	return text
}

progress_text :: proc "contextless" (done, all: int) -> (text: ui.Phrase) {
	if all > 0 {
		ui.phrase_add(&text, "Stopped after " if g_stopped else "Computed ")
		ui.phrase_number(&text, u64(done))
		ui.phrase_add(&text, " of ")
		ui.phrase_number(&text, u64(all))
		ui.phrase_add(&text, " formulas")
	} else {
		ui.phrase_add(&text, "Stopped" if g_stopped else "Looking for what has to be computed")
	}
	return
}

@(private="file")
progress_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	text := progress_text(sheet.compute_progress(&g_sheet))
	ui.label_next(c, &r, ui.phrase_text(&text), theme.WARN if g_stopped else theme.FG)
	if g_save_waits {
		ui.label_next(c, &r, ", then it is saved", theme.FG)
	}
	ui.label(c, r, "  F9 goes on" if g_stopped else "  Esc stops it", theme.MUTED_HI)
}

// Why there is an error in the cell, and where it comes from
@(private="file")
error_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, error: calc.Error) {
	// Looking for it can take longer than all of the picture
	Reason :: struct {
		is_set:   bool,
		at:       calc.Cell,
		revision: u64,
		circle:   [sheet.CIRCLE_BYTES]u8,
		count:    int, // of it
		from:     calc.Cell,
		tab:      ^sheet.Tab,
		name:     [sheet.NAME_BYTES]u8, // of a sheet that is not there
		named:    int,
	}
	@(static) reason: Reason
	if !reason.is_set || reason.at != g_cursor || reason.revision != g_sheet.revision {
		reason = {is_set = true, at = g_cursor, revision = g_sheet.revision, from = g_cursor, tab = g_sheet.tab}
		if error == .Circle {
			reason.count = len(sheet.circle_text(&g_sheet, g_cursor, reason.circle[:]))
		}
		if reason.count == 0 {
			reason.from, reason.tab = sheet.error_origin(&g_sheet, g_cursor)
		}
		if error == .No_Sheet {
			reason.named = len(sheet.missing_name(&g_sheet, reason.from, reason.tab, &reason.name))
		}
	}
	r := r
	if reason.named > 0 {
		ui.label_next(c, &r, "There is no sheet ", theme.ERR)
		ui.label_next(c, &r, string(reason.name[:reason.named]), theme.FG_HI)
	} else {
		ui.label_next(c, &r, calc.error_text(error), theme.ERR)
	}
	if reason.count > 0 {
		ui.label_next(c, &r, ": ", theme.ERR)
		ui.label(c, r, string(reason.circle[:reason.count]), theme.FG)
	} else if reason.from != g_cursor || reason.tab != g_sheet.tab {
		buffer: [sheet.PREFIX_BYTES + calc.REFERENCE_BYTES]u8
		count := len(calc.prefix_write(buffer[:], sheet.tab_name(reason.tab))) if reason.tab != g_sheet.tab else 0
		count += calc.cell_write(buffer[count:], reason.from)
		ui.label_next(c, &r, ", from ", theme.MUTED_HI)
		ui.label(c, r, string(buffer[:count]), theme.FG_HI)
	}
}

// -- Above the grid --

head_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, key: ^keys.Key) {
	if draw.is_empty(r) {
		return
	}
	r := r
	buttons := [?]Button {
		{"Files", "The list of files, Ctrl+O", keys.CONTROL | 'o', 4},
		{"Open", "A file from anywhere, Ctrl+Shift+O", keys.CONTROL | keys.SHIFT | 'o', 5},
		{"Save", "Ctrl+S", keys.CONTROL | 's', 1},
		{"Save as", "Anywhere, and by another name, Ctrl+Shift+S", keys.CONTROL | keys.SHIFT | 's', 6},
		{"PDF", "Pages to print or to give away, Ctrl+P", keys.CONTROL | 'p', 5},
		{"Sum", "The sum of what is above, Alt+=", keys.ALT | '=', 3},
		{"Format", "How numbers look, Ctrl+1", keys.CONTROL | '1', 2},
		{"Sort", "Rows by this column, Alt+A. From the last: Alt+Z", keys.ALT | 'a', 5},
		{"Freeze", "What is above and left of the cell stays in sight, Alt+F", keys.ALT | 'f', 6},
		{"Chart", "Bars, lines or none of what is selected, Alt+C", keys.ALT | 'c', 3},
		{"Left out", "What of the workbook is different here, Alt+O", keys.ALT | 'o', 7},
	}
	room := r.w - ui.columns(c, 14) // for the name of the file
	rank_last := 0
	for rank in 1 ..= 7 {
		for b in buttons {
			room -= ui.columns(c, len(b.text) + 2) if b.rank == rank && (rank < 7 || g_report.count > 0) else 0
		}
		if room < 0 {
			break
		}
		rank_last = rank
	}
	about: string
	place: draw.Rect
	#reverse for b in buttons {
		if b.rank > rank_last || b.key == keys.CONTROL | 'o' && g_folder == nil || b.rank == 7 && g_report.count == 0 {
			continue
		}
		at := draw.split_right(&r, ui.columns(c, len(b.text) + 2))
		on := b.key == keys.ALT | 'f' && g_sheet.frozen != {} || b.key == keys.ALT | 'c' && g_sheet.chart != .None
		if ui.button(c, at, b.text, color = theme.ACCENT if on || b.rank == 1 else theme.FG) {
			key^ = b.key
		}
		if draw.contains(at, c.pointer) {
			about, place = b.about, at
		}
	}
	draw.split_right(&r, theme.GAP_OUT)
	if is_unsaved() {
		ui.label_next(c, &r, "* ", theme.WARN)
	}
	ui.label(c, r, ui.field_text(&g_name), theme.FG_HI, .Tail)
	if about != "" {
		ui.tooltip(c, place, about)
	}
}

// The name of the cell and what was typed there
formula_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, key: ^keys.Key) {
	r := r
	types := g_mode == .Type
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.ACCENT if types else theme.BORDER_LO)
	r = {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}
	buffer: [calc.REFERENCE_BYTES]u8
	typed := g_views[g_type.tab.index].cursor if is_away() else g_cursor
	name := calc.range_write(&buffer, selection()) if g_mode != .Type else calc.range_write(&buffer, {typed, typed})
	g_name_place = draw.split_left(&r, ui.columns(c, max(len(name), 7) + 1))
	if ui.clicked(c, g_name_place) {
		key^ = keys.CONTROL | 'g'
	}
	ui.label(c, g_name_place, name, theme.ACCENT)
	draw.fill(c.surface, {r.x, r.y + theme.GAP_IN, 1, r.h - 2 * theme.GAP_IN}, theme.BORDER)
	draw.split_left(&r, theme.PADDING)
	if types {
		source_draw(c, r, type_text(), g_type.at)
	} else {
		source_draw(c, r, sheet.source_of(&g_sheet, g_cursor), -1)
	}
}

// The names of cells in the formula that is typed, each with a color of its own
refs_find :: proc "contextless" () {
	g_ref_count = 0
	if g_mode != .Type || !is_formula() {
		return
	}
	at, colors := 0, 0
	text := type_text()[1:]
	for g_ref_count < REFS_MOST {
		r, start := calc.reference_next(text, &at) or_break
		if r.is_broken {
			continue
		}
		ref := Ref{first = start + 1, end = at + 1, range = calc.range_make(r.first, r.last), tab = sheet.tab_read(&g_sheet, text, start, r, g_type.tab)}
		if ref.tab == nil { // there is no such sheet, so it stays without a color
			continue
		}
		for &other in g_refs[:g_ref_count] {
			if other.range == ref.range && other.tab == ref.tab {
				ref.color = other.color
			}
		}
		if ref.color == 0 {
			ref.color = series_color(colors % sheet.CHART_SERIES_MOST)
			colors += 1
		}
		g_refs[g_ref_count] = ref
		g_ref_count += 1
	}
}

// A text of any length in one line, with a cursor before that byte if it is not below 0, which stays in sight. Returns
// the pixels that it takes.
source_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string, cursor: int) -> int {
	room := r.w / max(c.text.width, 1)
	if room <= 0 {
		return 0
	}
	first := 0
	if cursor >= 0 {
		before := ui.text_columns(text[:cursor])
		first = max(before - room + 1 + min(4, room / 2), 0) if before >= room else 0
	}
	column := 0
	x := r.x
	at := 0
	for character, i in text {
		if column - first >= room {
			break
		}
		if column >= first {
			size := 1
			for i + size < len(text) && text[i + size] & 0xC0 == 0x80 {
				size += 1
			}
			color := theme.FG_HI if cursor >= 0 else theme.FG
			for ref in g_refs[:g_ref_count] {
				if cursor >= 0 && i >= ref.first && i < ref.end {
					color = ref.color
				}
			}
			part := text[i:][:size]
			if character < ' ' {
				part, color = "¶" if character == '\n' else " ", theme.MUTED
			}
			ui.label(c, {x, r.y, c.text.width, r.h}, part, color)
			if i == cursor {
				at = x
			}
			x += c.text.width
		}
		column += 1
	}
	if cursor >= 0 {
		at = x if cursor == len(text) else at
		draw.fill(draw.clipped(c.surface, r), {min(at, r.x + r.w - theme.BORDER_SIZE), r.y + (r.h - c.text.height) / 2, theme.BORDER_SIZE, c.text.height}, theme.FG_HI)
	}
	return x - r.x
}

format_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	line := ui.line_height(c)
	w := min(ui.columns(c, 36) + 2 * theme.PADDING, r.w)
	h := min(len(g_formats) * line + 2 * theme.PADDING, r.h)
	place := draw.Rect{r.x + r.w - w, r.y, w, h}
	draw.shadow(c.surface, place, theme.RADIUS, 2 * theme.GAP_OUT, 100, theme.GAP_IN)
	area := ui.panel(c, place, theme.SURFACE, theme.ACCENT)
	rows, click := ui.list(c, area, &g_format_list)
	for row, i in ui.list_row(&rows) {
		ui.label(c, row, g_formats[i].sample, theme.MUTED_HI, .Right)
		ui.label(c, row, g_formats[i].name)
	}
	if click != .None { // seen in the next picture, which comes when the button goes up
		format_pick()
	}
}

// -- The grid --

// Pixels between the lines beside a column
column_pixels :: proc "contextless" (c: ^ui.Context, column: int) -> int {
	width := g_width_new if g_drag == .Width && column == g_width_column else sheet.width_of(&g_sheet, column)
	return ui.columns(c, width) + 2 * theme.GAP_IN + 1
}

// Finds out which columns and rows are in sight.
layout_make :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	line := ui.line_height(c)
	if g_cells.w != r.w || g_cells.h != r.h { // a cursor that was in sight stays there
		rows := g_cursor.row < g_held.row || g_cursor.row >= g_first.row && g_cursor.row < g_first.row + i32(g_rows_fit)
		columns := false
		for column in g_columns[:g_column_count] {
			columns ||= column.number == g_cursor.column
		}
		g_follows ||= rows && columns
	}
	g_cells = r
	area := r
	draw.split_top(&area, line)
	// Rows first, as the names beside them have to fit
	fit := max(area.h / line, 1)
	g_held.row = clamp(g_sheet.frozen.row, 0, i32(max(fit - 3, 0)))
	moving := max(fit - int(g_held.row), 1)
	g_rows_fit = moving
	if g_follows && g_cursor.row >= g_held.row {
		g_first.row = clamp(g_first.row, g_cursor.row - i32(moving) + 1, g_cursor.row)
	}
	g_first.row = clamp(g_first.row, g_held.row, max(calc.ROWS_MOST - i32(moving), g_held.row))
	digits := 3
	for n := (int(g_first.row) + moving + 1) / 1000; n > 0; n /= 10 {
		digits += 1
	}
	draw.split_left(&area, ui.columns(c, digits) + 2 * theme.GAP_IN + 1)
	g_bar = draw.split_right(&area, theme.GAP_OUT)
	g_body = area

	g_held.column = 0
	x := 0
	for column in 0 ..< int(g_sheet.frozen.column) {
		x += column_pixels(c, column)
		if x > area.w / 2 {
			break
		}
		g_held.column += 1
	}
	held := 0
	for column in 0 ..< int(g_held.column) {
		held += column_pixels(c, column)
	}
	g_first.column = clamp(g_first.column, g_held.column, calc.COLUMNS_MOST - 1)
	if g_follows && g_cursor.column >= g_held.column {
		if g_cursor.column < g_first.column {
			g_first.column = g_cursor.column
		}
		// The first from which the cursor still has room
		room, from := area.w - held - column_pixels(c, int(g_cursor.column)), g_cursor.column
		for from > g_first.column {
			if room -= column_pixels(c, int(from) - 1); room < 0 {
				break
			}
			from -= 1
		}
		g_first.column = from
	}
	g_follows = false

	g_column_count, x = 0, area.x
	for column := 0; column < calc.COLUMNS_MOST && x < area.x + area.w && g_column_count < COLUMNS_SEEN; {
		size := column_pixels(c, column)
		g_columns[g_column_count] = {i32(column), x, size}
		g_column_count += 1
		x += size
		column += 1
		if column == int(g_held.column) {
			column = int(g_first.column)
		} else if g_held.column == 0 && column == 1 && g_first.column > 0 {
			g_column_count, x, column = 0, area.x, int(g_first.column)
		}
	}
	g_row_count = 0
	y := area.y
	for row := 0 if g_held.row > 0 else int(g_first.row); row < calc.ROWS_MOST && y < area.y + area.h && g_row_count < ROWS_SEEN; {
		g_rows[g_row_count] = {i32(row), y, line}
		g_row_count += 1
		y += line
		row += 1
		if row == int(g_held.row) {
			row = int(g_first.row)
		}
	}
}

// The pixels of the part of a range that is in sight. Empty if none is.
range_rect :: proc "contextless" (r: calc.Range) -> (place: draw.Rect) {
	x0, y0, x1, y1 := max(int), max(int), min(int), min(int)
	for line in g_columns[:g_column_count] {
		if line.number >= r.first.column && line.number <= r.last.column {
			x0, x1 = min(x0, line.at), max(x1, line.at + line.size)
		}
	}
	for line in g_rows[:g_row_count] {
		if line.number >= r.first.row && line.number <= r.last.row {
			y0, y1 = min(y0, line.at), max(y1, line.at + line.size)
		}
	}
	if x0 >= x1 || y0 >= y1 {
		return {}
	}
	return {x0, y0, x1 - x0, y1 - y0}
}

grid_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	line := ui.line_height(c)
	if r.w < ui.columns(c, 12) || r.h < 2 * line {
		g_cells = {}
		return
	}
	if c.wheel != 0 && draw.contains(g_cells, c.pointer) && g_mode != .Format {
		if app.shift_held() {
			g_first.column -= i32(clamp(c.wheel, -20, 20))
		} else {
			g_first.row -= i32(3 * clamp(c.wheel, -1000, 1000))
		}
	}
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.BG, theme.BORDER)
	layout_make(c, draw.inset(r, 1))
	whole := c.surface
	defer c.surface = whole
	selected := selection()
	hour_24 := bool(ipc.window_preferences().hour_24)

	// Names of columns and rows
	names := draw.Rect{g_cells.x, g_cells.y, g_cells.w, g_body.y - g_cells.y}
	side := draw.Rect{g_cells.x, g_body.y, g_body.x - g_cells.x, g_body.h}
	draw.rounded_rect(draw.clipped(whole, names), {names.x, names.y, names.w, names.h + theme.RADIUS}, theme.RADIUS, theme.SURFACE)
	draw.rounded_rect(draw.clipped(whole, side), {side.x, side.y - theme.RADIUS, side.w + theme.RADIUS, side.h + theme.RADIUS}, theme.RADIUS, theme.SURFACE)
	c.surface = draw.clipped(whole, {g_body.x, names.y, g_body.w, names.h})
	for column in g_columns[:g_column_count] {
		place := draw.Rect{column.at, names.y, column.size - 1, names.h}
		is_in := column.number >= selected.first.column && column.number <= selected.last.column
		if is_in {
			draw.fill(c.surface, place, theme.SELECTED)
		}
		buffer: [2]u8
		ui.label(c, place, string(buffer[:calc.column_write(buffer[:], column.number)]), theme.FG_HI if is_in else theme.MUTED_HI, .Center)
		draw.fill(c.surface, {place.x + place.w, place.y, 1, place.h}, theme.BORDER)
	}
	c.surface = draw.clipped(whole, side)
	for row in g_rows[:g_row_count] {
		place := draw.Rect{side.x, row.at, side.w - 1, row.size}
		is_in := row.number >= selected.first.row && row.number <= selected.last.row
		if is_in {
			draw.fill(c.surface, {place.x, place.y, place.w, place.h - 1}, theme.SELECTED)
		}
		ui.number(c, {place.x, place.y, place.w - theme.GAP_IN, place.h - 1}, u64(row.number + 1), theme.FG_HI if is_in else theme.MUTED_HI)
	}
	c.surface = draw.clipped(whole, g_cells)
	draw.fill(c.surface, {g_cells.x, g_body.y - 1, g_body.x + g_body.w - g_cells.x, 1}, theme.BORDER)
	draw.fill(c.surface, {g_body.x - 1, g_cells.y, 1, g_cells.h}, theme.BORDER)

	c.surface = draw.clipped(whole, g_body)
	body := &c.surface
	ground := range_rect(selected)
	if g_mode != .Type && selected.first != selected.last {
		draw.fill(body^, ground, theme.SELECTED)
	}
	at := range_rect({g_cursor, g_cursor})
	draw.fill(body^, at, theme.BG)
	for column in g_columns[:g_column_count] {
		draw.fill(body^, {column.at + column.size - 1, g_body.y, 1, g_body.h}, theme.BORDER)
	}
	for row in g_rows[:g_row_count] {
		draw.fill(body^, {g_body.x, row.at + row.size - 1, g_body.w, 1}, theme.BORDER)
	}
	for row in g_rows[:g_row_count] {
		if int(row.number) < g_sheet.row_end {
			row_draw(c, row, hour_24, selected)
		}
	}

	// What moves ends at a line that is easier to see
	if g_held.column > 0 && g_column_count > int(g_held.column) {
		last := g_columns[g_held.column - 1]
		draw.fill(body^, {last.at + last.size - 1, g_body.y, 1, g_body.h}, theme.MUTED)
	}
	if g_held.row > 0 && g_row_count > int(g_held.row) {
		last := g_rows[g_held.row - 1]
		draw.fill(body^, {g_body.x, last.at + last.size - 1, g_body.w, 1}, theme.MUTED)
	}
	outline :: proc "contextless" (c: ^ui.Context, r: draw.Rect, thick: int, color: u32) {
		if !draw.is_empty(r) {
			draw.stroke(c.surface, {r.x - 1, r.y - 1, r.w + 1, r.h + 1}, thick, color)
		}
	}
	if g_copied.marked && g_copied.edits == g_edits && g_copied.tab == g_sheet.tab {
		outline(c, range_rect(g_copied.range), 1, theme.OK if !g_copied.cut else theme.WARN)
	}
	for ref in g_refs[:g_ref_count] {
		if ref.tab == g_sheet.tab {
			outline(c, range_rect(ref.range), 2, ref.color)
		}
	}
	g_handle = {}
	if g_mode != .Type {
		if selected.first != selected.last {
			outline(c, ground, 1, theme.ACCENT)
		}
		outline(c, at, 2, theme.ACCENT)
		if g_drag == .Fill {
			outline(c, range_rect(g_fill_range), 2, theme.OK)
		} else if last := range_rect({selected.last, selected.last}); g_whole == .None && !draw.is_empty(last) {
			g_handle = {last.x + last.w - 4, last.y + last.h - 4, 7, 7}
			draw.fill(body^, g_handle, theme.BG)
			draw.fill(body^, draw.inset(g_handle, 1), theme.ACCENT)
		}
	} else if !draw.is_empty(at) && !is_away() {
		// As wide as the text, over what is beside it
		width := ui.columns(c, ui.text_columns(type_text()) + 1) + 2 * theme.GAP_IN + 1
		place := draw.Rect{at.x - 1, at.y - 1, clamp(width, at.w, max(g_body.x + g_body.w - at.x, 0)) + 1, at.h + 1}
		if place.w < min(width, ui.columns(c, 24)) { // it is at the right edge
			place.w = min(width, ui.columns(c, 24), g_body.w)
			place.x = g_body.x + g_body.w - place.w
		}
		draw.fill(body^, place, theme.BG)
		draw.stroke(body^, place, 2, theme.ACCENT)
		source_draw(c, {place.x + 1 + theme.GAP_IN, place.y, place.w - 2 - theme.GAP_IN, place.h}, type_text(), g_type.at)
		g_type_place = place
	}
	c.surface = whole
	ui.scrollbar(c, {g_bar.x, g_bar.y, g_bar.w - 2, g_bar.h}, int(g_first.row - g_held.row), g_rows_fit, rows_all())
}

// The rows that the bar beside the grid stands for: those that move
rows_all :: proc "contextless" () -> int {
	return max(g_sheet.row_end, int(g_first.row) + g_rows_fit, int(g_cursor.row) + 1) - int(g_held.row)
}

@(private="file")
row_draw :: proc "contextless" (c: ^ui.Context, row: Line, hour_24: bool, selected: calc.Range) {
	line_end := g_body.x + g_body.w
	for i := 0; i < g_column_count; i += 1 {
		column := g_columns[i]
		record := sheet.cell_find(&g_sheet, {column.number, row.number})
		x, is_far := column.at, false
		if record == nil || record.source.count == 0 {
			// The text of a cell that is out of sight can reach here
			if column.number != g_first.column || column.number == g_held.column {
				continue
			}
			for back := column.number - 1; back >= max(g_held.column, column.number - SPILL_MOST); back -= 1 {
				x -= column_pixels(c, int(back))
				if record = sheet.cell_find(&g_sheet, {back, row.number}); record != nil && record.source.count > 0 {
					is_far = record.kind == .Text
					break
				}
			}
			if !is_far {
				continue
			}
		}
		if g_mode == .Type && record.at == g_cursor && !is_away() {
			continue
		}
		width := sheet.width_of(&g_sheet, int(record.column))
		buffer: [sheet.SHOW_BYTES]u8
		text := sheet.cell_show(&g_sheet, record, width, hour_24, &buffer)
		place := draw.Rect{x + theme.GAP_IN, row.at, column.size - 1 - 2 * theme.GAP_IN, row.size - 1}
		color, align := theme.FG, ui.Align.Left
		more := false // lines below the first one
		if sheet.is_waiting(&g_sheet, record) {
			ui.label(c, place, text, theme.MUTED_HI, .Center)
			continue
		}
		switch record.kind {
		case .Number:                align = .Right
		case .Boolean:               align = .Center
		case .Error:                 color, align = theme.ERR, .Center
		case .Text, .Blank, .Range:
			line := sheet.first_line(text)
			more = len(line) < len(text)
			text = line
			// Over the cells beside it, as long as they are blank
			need := ui.columns(c, ui.text_columns(text) + (1 if more else 0))
			end := column.at + column.size - 1
			last := i
			for next := i + 1; end - place.x < need && next < g_column_count; next += 1 {
				beside := sheet.cell_find(&g_sheet, {g_columns[next].number, row.number})
				if beside != nil && beside.source.count > 0 || g_columns[next].number == g_held.column && next > 0 && g_held.column > 0 {
					break
				}
				end, last = g_columns[next].at + g_columns[next].size - 1, next
			}
			if place.x + need > g_columns[i].at + g_columns[i].size - 1 {
				for k in i ..< last { // the lines between them
					edge := g_columns[k].at + g_columns[k].size - 1
					next := calc.Cell{g_columns[k + 1].number, row.number}
					under := theme.SELECTED if g_mode != .Type && selected.first != selected.last && calc.range_has(selected, next) else theme.BG
					draw.fill(c.surface, {edge, row.at, 1, row.size - 1}, under)
				}
			}
			place.w = min(end, line_end) - place.x
			i = last
		}
		if place.w > 0 {
			whole := c.surface
			if is_far || g_held.column > 0 && column.number >= g_held.column {
				c.surface = draw.clipped(whole, {column.at, row.at, line_end - column.at, row.size})
			}
			if end := ui.label(c, place, text, color, align); more && end + c.text.width <= place.x + place.w {
				ui.label(c, {end, place.y, c.text.width, place.h}, "…", theme.MUTED_HI)
			}
			c.surface = whole
		}
	}
}
