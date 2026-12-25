#+vet !unused-procedures
package lib_paper

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:pdf"
import "lib:sys"
import "lib:theme"
import "lib:ui"

/*
Saving a text as a PDF, the same way in each program: Ctrl+P shows a small list of papers with how many pages the text
takes on each, then the user says where to save, and the file is there as a whole or not at all. The program says what the
text is, see pdf.Prose_Source.

	case keys.CONTROL | 'p': paper.ask(source_make(), "Title", "welcome.md")
	if paper.is_asking() { paper.key(key) }           // while the list is there, all keys are for it
	paper.panel_begin(c)                              // in front of all that is drawn
	paper.panel_draw(c, area)                         // and behind it, as the list stands above all else
	if paper.step(source_make()) { draw again }       // behind that
	case .Chosen: if paper.takes_chosen() { paper.chosen_save(source_make(), "Title") } else { ... }

What came of it is in g_note, for the program to show. Services 55.26
*/

PAGES_LONG :: 100 // our choice: from here on `wait_say` is called first

g_note: ui.Phrase // what there is to say after a call, or nothing
g_is_trouble: bool // and it is something that went wrong

@(private, rodata)
g_papers := [?]struct {
	name: string,
	size: [2]f64,
}{{"A4", pdf.PAPER_A4}, {"Letter", pdf.PAPER_LETTER}}

@(private)
g_list: ui.List
@(private)
g_pages: [len(g_papers)]int
@(private)
g_is_open: bool
@(private)
g_file: ui.Field // the name to suggest
@(private)
g_is_asked: bool // the last question where to save was ours
@(private)
g_size: [2]f64 // for that one
@(private)
g_prose: pdf.Prose
@(private)
g_save: ipc.Save
@(private)
g_target: app.Folder // what it is written to

// Whoever has the time in 12 hours, and lives in the Americas, most likely has the paper from there.
prefers_letter :: proc "contextless" () -> bool {
	p := ipc.window_preferences()
	return !bool(p.hour_24) && p.utc_offset_min <= -120
}

// The name of a file with another ending
name_make :: proc "contextless" (file: string) -> (name: ui.Field) {
	stem := file
	for i := len(file) - 1; i > 0; i -= 1 {
		if file[i] == '.' {
			stem = file[:i]
			break
		}
	}
	ui.field_set(&name, ipc.name_cut(stem, ipc.NAME_UNITS_MOST - 4))
	ui.field_put(&name, ".pdf")
	return
}

// Shows the papers, if there is anything to make pages of. `file` is the name of what the text comes from.
ask :: proc "contextless" (source: pdf.Prose_Source, file: string) {
	note_clear()
	p := paper_take()
	if p == nil {
		return
	}
	defer paper_drop(p)
	picked := g_list.picked if g_list.count > 0 else 1 if prefers_letter() else 0
	g_pages = -1
	g_pages[picked] = pages_count(p, source, g_papers[picked].size)
	if g_pages[picked] == 0 {
		trouble_say("There is nothing to make pages of")
		return
	}
	g_file = name_make(file)
	g_is_open = true
	g_list = {count = len(g_papers), picked = picked}
}

// Counts the pages of one more paper while the list is there, as that can take seconds for a very long text. True if there
// is something new to draw.
step :: proc "contextless" (source: pdf.Prose_Source) -> bool {
	for &pages, i in g_pages {
		if !g_is_open || pages >= 0 {
			continue
		}
		p := paper_take()
		if p == nil {
			g_is_open = false
			return true
		}
		pages = pages_count(p, source, g_papers[i].size)
		paper_drop(p)
		return true
	}
	return false
}

@(private)
pages_count :: proc "contextless" (p: ^pdf.Paper, source: pdf.Prose_Source, size: [2]f64) -> int {
	pdf.paper_begin(p, proc "contextless" (_: rawptr, _: []u8) -> bool {return true}, nil, "", "")
	return pdf.prose_pages(&g_prose, p, source, size, fonts_add(p))
}

is_asking :: proc "contextless" () -> bool {
	return g_is_open
}

// Takes the list away, as the text is another one now.
stop :: proc "contextless" () {
	g_is_open = false
}

key :: proc "contextless" (key: keys.Key) {
	note_clear()
	if ui.list_key(&g_list, key) {
		return
	}
	switch key {
	case '\n':                                 paper_pick()
	case keys.ESCAPE, 'q', keys.CONTROL | 'p': g_is_open = false
	}
}

@(private)
paper_pick :: proc "contextless" () {
	g_is_open = false
	if g_pages[g_list.picked] > pdf.PAPER_PAGES_MOST {
		trouble_say("That would be more than 16384 pages")
		return
	}
	if !app.choose_save(ui.field_text(&g_file), ".pdf") {
		trouble_say("First choose the file that was asked for before")
		return
	}
	g_is_asked, g_size = true, g_papers[g_list.picked].size
}

// While the list is there, no click gets to what is drawn from here on.
panel_begin :: proc "contextless" (c: ^ui.Context) {
	if g_is_open {
		ui.dialog_begin(c)
	}
}

// The list, at the top right of a part of the window. True if a click has ended it.
panel_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	if !g_is_open {
		return false
	}
	c.input = c.kept
	w := min(ui.columns(c, 28) + 2 * theme.PADDING, r.w)
	h := min(len(g_papers) * ui.line_height(c) + 2 * theme.PADDING, r.h)
	place := draw.Rect{r.x + r.w - w, r.y, w, h}
	draw.shadow(c.surface, place, theme.RADIUS, 2 * theme.GAP_OUT, 100, theme.GAP_IN)
	if c.pressed && !draw.contains(place, c.pointer) {
		g_is_open = false
		return true
	}
	rows, click := ui.list(c, ui.panel(c, place, theme.SURFACE, theme.ACCENT), &g_list)
	for row, i in ui.list_row(&rows) {
		text: ui.Phrase
		if g_pages[i] < 0 {
			ui.phrase_add(&text, "…")
		} else if g_pages[i] > pdf.PAPER_PAGES_MOST {
			ui.phrase_add(&text, "too many pages")
		} else {
			pages_say(&text, g_pages[i])
		}
		ui.label(c, row, ui.phrase_text(&text), theme.MUTED_HI, .Right)
		ui.label(c, row, g_papers[i].name)
	}
	if click == .None {
		return false
	}
	note_clear()
	paper_pick()
	return true
}

// Whether a Chosen event is about our question. Ask only once for each, before anything else takes the file.
takes_chosen :: proc "contextless" () -> bool {
	ours := g_is_asked && app.g_choosing == .Save
	g_is_asked = false
	return ours
}

// Writes the text into the file that the user has chosen, if they have. What was there before stays until the new one is
// whole. `prepare` can put pictures into the document in front of all pages.
chosen_save :: proc "contextless" (source: pdf.Prose_Source, title: string, prepare: proc "contextless" (p: ^pdf.Paper) = nil, wait_say: proc "contextless" (pages: int) = nil) {
	note_clear()
	ok: bool
	if g_target, ok = app.chosen_take(); !ok {
		return
	}
	file := &g_target
	defer ipc.files_leave(&file.files)
	p := paper_take()
	if p == nil {
		return
	}
	defer paper_drop(p)
	pages := pages_count(p, source, g_size) // it may have changed since
	if pages == 0 || pages > pdf.PAPER_PAGES_MOST {
		trouble_say("Not saved: there is nothing to make pages of any more" if pages == 0 else "Not saved: that would be more than 16384 pages")
		return
	}
	if pages >= PAGES_LONG && wait_say != nil {
		wait_say(pages)
	}
	if error := ipc.save_begin(&g_save, &file.files, ""); error != .None {
		trouble_say("Not saved: ", ipc.fs_error_text(error))
		return
	}
	pdf.paper_begin(p, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		return ipc.save_put(&g_save, bytes)
	}, nil, title, "")
	fonts := fonts_add(p)
	if prepare != nil {
		prepare(p)
	}
	pdf.prose_write(&g_prose, p, source, g_size, fonts, title, pages)
	why := pdf.paper_end(p)
	if why != .None && g_save.error == .None {
		ipc.save_forget(&g_save)
		trouble_say("Not saved: ", pdf.paper_error_text(why))
		return
	}
	if error := ipc.save_keep(&g_save); error != .None {
		trouble_say("Not saved: ", ipc.fs_error_text(error))
		return
	}
	path := string(file.root[:file.root_count])
	name := path
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			name = path[i + 1:]
			break
		}
	}
	ui.phrase_add(&g_note, "Saved ", name, ", ")
	pages_say(&g_note, pages)
}

@(private)
pages_say :: proc "contextless" (into: ^ui.Phrase, pages: int) {
	ui.phrase_number(into, u64(pages))
	ui.phrase_add(into, " page" if pages == 1 else " pages")
}

@(private)
note_clear :: proc "contextless" () {
	g_note, g_is_trouble = {}, false
}

@(private)
trouble_say :: proc "contextless" (parts: ..string) {
	note_clear()
	ui.phrase_add(&g_note, ..parts)
	g_is_trouble = true
}

@(private)
fonts_add :: proc "contextless" (p: ^pdf.Paper) -> (fonts: pdf.Prose_Fonts) {
	@(static) files: [3][]u8
	for which, i in ([3]ipc.Font_Name{.Mono, .Sans, .Sans_Bold}) {
		if files[i] == nil {
			files[i] = ipc.font_request(which)
		}
	}
	fonts.mono = pdf.paper_font(p, files[0])
	fonts.sans = pdf.paper_font(p, files[1], fonts.mono)
	fonts.strong = pdf.paper_font(p, files[2], fonts.mono)
	return
}

// Memory only for as long as pages are made. Nil if there is none, which g_note says.
@(private)
paper_take :: proc "contextless" () -> ^pdf.Paper {
	r, error := sys.region_new((size_of(pdf.Paper) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	at: rawptr
	if error == .None {
		at, error = sys.region_map(r, {.Read, .Write})
		sys.handle_close(r) // the mapping keeps it
	}
	if error != .None {
		trouble_say("There is not enough memory for it")
		return nil
	}
	return (^pdf.Paper)(at)
}

@(private)
paper_drop :: proc "contextless" (p: ^pdf.Paper) {
	ipc.memory_free(([^]u8)(p), size_of(pdf.Paper))
}