package sheet

import "lib:document/pdf"
import "lib:document/pdf_export"
import "lib:document/sheet"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"

// The sheet as a PDF. lib:document/sheet makes the pages, and lib:document/pdf_export has the panel, the file and the steps.

g_plan: sheet.Page_Plan
@(private = "file")
g_paper: struct {
	p:       ^pdf.Paper, // nil while the pages are only counted
	fonts:   sheet.Page_Fonts,
	title:   string,
	hour_24: bool,
	tab:     ^sheet.Tab, // that was open when the papers were shown, for who wants only that
	part:    ui.Phrase,
}

// Shows the papers.
paper_ask :: proc "contextless" () {
	g_drag, g_drag_next_us = .None, 0
	path: [2 * ipc.PATH_BYTES_MOST]u8
	g_paper.tab, g_paper.part = g_sheet.tab, {}
	if g_sheet.list.count > 1 {
		ui.phrase_add(&g_paper.part, "Only ", sheet.tab_name(g_sheet.tab))
	}
	pdf_export.ask(paper_source(), path_of(path[:]))
	paper_say()
}

// Writes it if the user has chosen a file.
paper_save :: proc "contextless" () {
	g_drag, g_drag_next_us = .None, 0
	if sheet.is_computing(&g_sheet) { // even if it was stopped
		compute_wanted()
	}
	path: [2 * ipc.PATH_BYTES_MOST]u8
	pdf_export.chosen_save(paper_source(), path_of(path[:]), ui.field_text(&g_name))
	paper_say()
}

// Where the sheet is, or only its name if it is not saved yet. Two that were never saved have the same name, and nothing here
// can tell them apart: if one took the place of the other while a file was chosen, it is the one that is written. The user sees
// which is open.
@(private = "file")
path_of :: proc "contextless" (into: []u8) -> string {
	name := ui.field_text(&g_name)
	folder := &g_chosen
	for &given in app.g_folders[:app.g_folder_count] {
		folder = &given if &given.files == g_files else folder
	}
	if g_files == nil || &folder.files != g_files {
		return name
	}
	path := app.folder_path(folder, into)
	if g_single {
		return path
	}
	return string(into[:len(path) + len(fmt.bprintf(into[len(path):], "/%s", name))])
}

// Goes on with counting or writing. True if that shows.
paper_step :: proc "contextless" () -> bool {
	shows := pdf_export.step(paper_source())
	paper_say()
	return shows
}

paper_say :: proc "contextless" () {
	if pdf_export.g_note.count > 0 {
		g_note, g_note_bad = pdf_export.g_note, pdf_export.g_is_trouble
	}
}

@(private = "file")
paper_source :: proc "contextless" () -> pdf_export.Pages {
	return pdf_export.Pages{pages_begin, pages_step, is_wide, computes, cut_say, ui.phrase_text(&g_paper.part)}
}

// The one sheet that the pages are of, or nil for all
@(private = "file")
tab_wanted :: proc "contextless" () -> ^sheet.Tab {
	return g_paper.tab if pdf_export.is_part() else nil
}

@(private = "file")
pages_begin :: proc "contextless" (p: ^pdf.Paper, size: [2]f64, fonts: pdf.Prose_Fonts, title: string, pages: int) {
	sheet.pages_plan(&g_sheet, &g_plan, size, tab_wanted())
	g_paper.p, g_paper.fonts, g_paper.title = p if pages > 0 else nil, {fonts.sans, fonts.strong}, title
	g_paper.hour_24 = bool(ipc.window_preferences().hour_24)
}

@(private = "file")
pages_step :: proc "contextless" () -> (page: int, done: bool) {
	if g_plan.is_too_long {
		return pdf.PAPER_PAGES_MOST + 1, true
	}
	if g_paper.p == nil { // the plan has counted them
		return g_plan.pages, true
	}
	done = sheet.pages_step(&g_sheet, &g_plan, &g_chart, g_paper.p, g_paper.fonts, g_paper.title, g_paper.hour_24)
	return g_plan.made, done
}

// Whether fewer pages stand beside each other then
@(private = "file")
is_wide :: proc "contextless" (size: [2]f64) -> bool {
	sheet.pages_plan(&g_sheet, &g_plan, size, g_sheet.tab)
	parts := g_plan.parts
	sheet.pages_plan(&g_sheet, &g_plan, size.yx, g_sheet.tab)
	return g_plan.parts < parts
}

@(private = "file")
computes :: proc "contextless" (into: ^ui.Phrase) -> (done, all: int, waits: bool) {
	if !sheet.is_computing(&g_sheet) {
		return
	}
	done, all = sheet.compute_progress(&g_sheet)
	into^ = progress_text(done, all)
	return done, all, true
}

@(private = "file")
cut_say :: proc "contextless" (into: ^ui.Phrase) {
	if g_plan.cut > 0 {
		ui.phrase_add(into, ". ")
		ui.phrase_number(into, u64(g_plan.cut))
		ui.phrase_add(into, " text is cut off" if g_plan.cut == 1 else " texts are cut off")
	}
}
