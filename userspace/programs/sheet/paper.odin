package sheet

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:pdf"
import "lib:sheet"
import "lib:theme"
import "lib:ui"

// Saving as a PDF: the user picks the paper from a small list, then where, and lib:sheet makes the pages.

PAGES_LONG :: 100 // our choice: from here on the window says that it writes

@(rodata)
g_papers := [?]struct {
	name: string,
	size: [2]f64,
}{
	{"A4", pdf.PAPER_A4},
	{"A4 across", {pdf.PAPER_A4.y, pdf.PAPER_A4.x}},
	{"Letter", pdf.PAPER_LETTER},
	{"Letter across", {pdf.PAPER_LETTER.y, pdf.PAPER_LETTER.x}},
}

g_paper_list: ui.List
g_paper_plans: [len(g_papers)]struct {
	pages, parts: int, // 0: too many
}
g_paper_asked: bool // the last question where to save was for a PDF
g_paper_size: [2]f64 // for that one
g_paper: struct { // that is written, or waits until all is computed if the file has a channel
	file: app.Folder,
	size: [2]f64,
}
g_plan: sheet.Page_Plan

paper_begin :: proc "contextless" () {
	for paper, i in g_papers {
		sheet.pages_plan(&g_sheet, &g_plan, paper.size)
		g_paper_plans[i] = {g_plan.pages, g_plan.parts}
	}
	if g_plan.pages == 0 && !g_plan.is_too_long {
		note_set(true, "There is nothing on this sheet to make pages of")
		return
	}
	g_mode = .Paper
	picked := g_paper_list.picked
	if g_paper_list.count == 0 {
		// Whoever has the time in 12 hours, and lives in the Americas, most likely has the paper from there.
		p := ipc.window_preferences()
		picked = 2 if !bool(p.hour_24) && p.utc_offset_min <= -120 else 0
	}
	picked &~= 1
	if g_paper_plans[picked + 1].parts < g_paper_plans[picked].parts {
		picked += 1
	}
	g_paper_list = {count = len(g_papers), picked = picked}
}

paper_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_paper_list, key) {
		return
	}
	switch key {
	case '\n':             paper_pick()
	case keys.ESCAPE, 'q': g_mode = .Grid
	}
}

paper_pick :: proc "contextless" () {
	g_mode = .Grid
	if g_paper_plans[g_paper_list.picked].pages == 0 {
		note_set(true, "That would be more than 16384 pages")
		return
	}
	name: ui.Field
	text := ui.field_text(&g_name)
	if is_sheet_name(text) {
		for text != "" && text[len(text) - 1] != '.' {
			text = text[:len(text) - 1]
		}
		text = text[:max(len(text) - 1, 0)]
	}
	ui.field_set(&name, ipc.name_cut(text, ipc.NAME_UNITS_MOST - 4))
	ui.field_put(&name, ".pdf")
	if !app.choose_save(ui.field_text(&name), ".pdf") {
		note_set(true, ASKED)
		return
	}
	g_paper_asked, g_paper_size = true, g_papers[g_paper_list.picked].size
}

// Takes the file that the user has chosen for it.
paper_chosen :: proc "contextless" (file: app.Folder) {
	g_paper_asked = false
	paper_forget()
	g_paper = {file, g_paper_size}
	if sheet.is_computing(&g_sheet) {
		compute_wanted()
		return
	}
	paper_save()
}

paper_waits :: proc "contextless" () -> bool {
	return g_paper.file.channel != nil
}

paper_forget :: proc "contextless" () {
	if paper_waits() {
		ipc.files_leave(&g_paper.file.files)
		g_paper = {}
	}
}

// Writes it. What was there before stays until the new one is whole.
paper_save :: proc "contextless" () {
	defer paper_forget()
	name: ui.Field
	ui.field_set(&name, name_of(&g_paper.file))
	sheet.pages_plan(&g_sheet, &g_plan, g_paper.size)
	if g_plan.pages == 0 {
		note_set(true, "Not saved: that would be more than 16384 pages" if g_plan.is_too_long else "Not saved: there is nothing on this sheet any more")
		return
	}
	@(static) fonts: [3][]u8
	for which, i in ([3]ipc.Font_Name{.Mono, .Sans, .Sans_Bold}) {
		if fonts[i] == nil {
			fonts[i] = ipc.font_request(which)
		}
	}
	memory := memory_take(size_of(pdf.Paper))
	if memory == nil {
		note_set(true, "Not saved: ", sheet.refusal_text(.Memory))
		return
	}
	defer memory_drop(memory)
	if error := ipc.save_begin(&g_save, &g_paper.file.files, ""); error != .None {
		note_set(true, "Not saved: ", ipc.fs_error_text(error))
		return
	}
	if g_plan.pages >= PAGES_LONG {
		g_note.count, g_reading = 0, {}
		ui.phrase_add(&g_reading, "Writing ", ui.field_text(&name), " …")
		view_draw()
		g_reading = {}
	}
	p := (^pdf.Paper)(raw_data(memory))
	title := ui.field_text(&g_name)
	pdf.paper_begin(p, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		return ipc.save_put(&g_save, bytes)
	}, nil, title, "")
	mono := pdf.paper_font(p, fonts[0])
	sans := pdf.paper_font(p, fonts[1], mono)
	strong := pdf.paper_font(p, fonts[2], mono)
	cut := sheet.pages_write(&g_sheet, &g_plan, &g_chart, p, {sans, strong}, title, bool(ipc.window_preferences().hour_24))
	why := pdf.paper_end(p)
	if why != .None && g_save.error == .None {
		ipc.save_forget(&g_save)
		note_set(true, "Not saved: ", pdf.paper_error_text(why))
		return
	}
	if error := ipc.save_keep(&g_save); error != .None {
		note_set(true, "Not saved: ", ipc.fs_error_text(error))
		return
	}
	note_set(false, "Saved ", ui.field_text(&name), ", ")
	ui.phrase_number(&g_note, u64(g_plan.pages))
	ui.phrase_add(&g_note, " page" if g_plan.pages == 1 else " pages")
	if cut > 0 {
		ui.phrase_add(&g_note, ". ")
		ui.phrase_number(&g_note, u64(cut))
		ui.phrase_add(&g_note, " text is cut off" if cut == 1 else " texts are cut off")
	}
}

paper_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	line := ui.line_height(c)
	w := min(ui.columns(c, 36) + 2 * theme.PADDING, r.w)
	h := min(len(g_papers) * line + 2 * theme.PADDING, r.h)
	place := draw.Rect{r.x + r.w - w, r.y, w, h}
	draw.shadow(c.surface, place, theme.RADIUS, 2 * theme.GAP_OUT, 100, theme.GAP_IN)
	area := ui.panel(c, place, theme.SURFACE, theme.ACCENT)
	rows, click := ui.list(c, area, &g_paper_list)
	for row, i in ui.list_row(&rows) {
		text: ui.Phrase
		if pages := g_paper_plans[i].pages; pages == 0 {
			ui.phrase_add(&text, "too many pages")
		} else {
			ui.phrase_number(&text, u64(pages))
			ui.phrase_add(&text, " page" if pages == 1 else " pages")
		}
		ui.label(c, row, ui.phrase_text(&text), theme.MUTED_HI, .Right)
		ui.label(c, row, g_papers[i].name)
	}
	if click != .None { // seen in the next picture, which comes when the button goes up
		paper_pick()
	}
}