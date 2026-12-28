#+vet !unused-procedures
package lib_pdf_export

import "lib:document/pdf"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
Saving as a PDF, the same way in each program: Ctrl+P shows a small list of papers with how many pages it takes on each,
then the user says where to save, and the file is there as a whole or not at all. The program says what the text is, see
pdf.Prose_Source, or makes the pages itself. All that takes long is done in steps between its events, and Escape ends it.

	case keys.CONTROL | 'p': paper.ask(source_make(), "welcome.md")
	if paper.is_open() { paper.key(key) }             // all keys are for it, and the text has to stay as it is
	paper.panel_begin(c)                              // in front of all that is drawn
	paper.panel_draw(c, area)                         // and behind it, as the panel stands above all else
	if paper.is_working() {                           // behind that, and then no waiting for events
		if paper.step(source_make()) { draw again }
	}
	case .Chosen: if paper.takes_chosen() { paper.chosen_save(source_make(), "welcome.md", "Title") } else { ... }

What went wrong stands in the panel. What went well is in g_note, for the program to show. Services 55.26
*/

// Our choices
FIRST_US :: u64(100_000) // the first step, in which a short text is done without a word about it
STEP_US  :: u64(30_000)
SHOWN_US :: u64(150_000) // between two pictures of how far it is
LETTERS  :: 4000 // between two looks at the clock

Source :: union #no_nil {
	pdf.Prose_Source, // a text, which gets its pages from lib:document/pdf
	Pages,
}

// For a program that makes the pages itself
Pages :: struct {
	// Goes back to in front of the first page. If `pages` is 0, they are only to be counted, and nothing comes on paper.
	begin:   proc "contextless" (p: ^pdf.Paper, size: [2]f64, fonts: pdf.Prose_Fonts, title: string, pages: int),
	// Makes or counts a few pages. `page` is how many there are so far.
	step:    proc "contextless" () -> (page: int, done: bool),
	// Whether such a paper is better used across. These sources have both ways in the list.
	is_wide: proc "contextless" (size: [2]f64) -> bool,
	// Whether they cannot be written yet, how far that is, and what to say about it. The program goes on with it itself.
	waits:   proc "contextless" (into: ^ui.Phrase) -> (done, all: int, waits: bool),
	// Adds what there is to say about the file besides its pages.
	about:   proc "contextless" (into: ^ui.Phrase),
	// What a line that takes less of it is called, such as "Only Costs", or nothing. The user turns it on and off, and it is off
	// whenever the papers are shown. `begin` gets only that part then, as is_part says.
	part:    string,
}

g_note: ui.Phrase // what there is to say after a call, or nothing
g_is_trouble: bool // and it is not what the user wanted

@(private, rodata)
g_papers := [?]struct {
	name: string,
	size: [2]f64,
}{
	{"A4", pdf.PAPER_A4},
	{"A4 across", {pdf.PAPER_A4.y, pdf.PAPER_A4.x}},
	{"Letter", pdf.PAPER_LETTER},
	{"Letter across", {pdf.PAPER_LETTER.y, pdf.PAPER_LETTER.x}},
}

@(private)
Panel :: enum u8 {
	None,
	List,
	Writing,
	Trouble,
}

@(private)
Work :: enum u8 {
	None,
	Begin, // counting all anew
	Count, // the pages of a paper, for the list
	Wait, // for the program
	Count_Again, // before it is written, as the text may have changed since
	Prepare,
	Write,
}

@(private)
g_panel: Panel
@(private)
g_trouble: ui.Phrase
@(private)
g_list: ui.List // of papers
@(private)
g_every: int // so many of g_papers are one line of it, of which it has the first
@(private)
g_pages: [len(g_papers)]int // by line. -1: not known yet
@(private)
g_part: ui.Phrase
@(private)
g_is_part: bool
@(private)
g_file: struct { // what the text comes from, as of the last question
	bytes: [2 * ipc.PATH_BYTES_MOST]u8,
	count: int,
}
@(private)
g_is_asked: bool // the last question where to save was ours
@(private)
g_size: [2]f64 // for that one

@(private)
g_work: struct {
	kind:     Work,
	p:        ^pdf.Paper, // only for as long as there is work
	which:    int, // the line of the list
	page:     int, // so many are counted or written
	pages:    int, // that are to be written
	index:    int, // how often `prepare` was called
	shown_us: u64,
	fonts:    pdf.Prose_Fonts,
	title:    [256]u8,
	title_count: int,
	prepare:  proc "contextless" (p: ^pdf.Paper, index: int) -> bool,
	target:   app.Folder, // what it is written to
}
@(private)
g_prose: pdf.Prose
@(private)
g_waits: struct { // what the program said when it was asked last
	text:      ui.Phrase,
	done, all: int,
}
@(private)
g_save: ipc.Save

@(private)
file_name :: proc "contextless" () -> string {
	return name_last(string(g_file.bytes[:g_file.count]))
}

// What stands behind the last / of a path
@(private)
name_last :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return path[i + 1:]
		}
	}
	return path
}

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

// Shows the papers, if there is anything to make pages of. `file` is what the text comes from, with its path if it can have
// one, as files elsewhere may have the same name.
ask :: proc "contextless" (source: Source, file: string) {
	stop()
	note_clear()
	paper := g_list.picked * g_every if g_list.count > 0 else 2 if prefers_letter() else 0
	g_every = 2
	if pages, ok := source.(Pages); ok {
		g_every = 1
		paper &~= 1
		paper += 1 if pages.is_wide(g_papers[paper].size) else 0
	}
	g_pages = -1
	g_part, g_is_part = {}, false
	if pages, ok := source.(Pages); ok {
		if pages.part != "" {
			ui.phrase_add(&g_part, pages.part, " (o)")
		}
	}
	g_file.count = copy(g_file.bytes[:], file)
	g_list = {count = len(g_papers) / g_every, picked = paper / g_every}
	g_panel = .List
	if count_begin(source, .Count, g_list.picked) {
		steps_do(source, FIRST_US)
	}
}

// Whether it has the keys, for the list, for how far it is, or for what went wrong
is_open :: proc "contextless" () -> bool {
	return g_panel != .None
}

is_working :: proc "contextless" () -> bool {
	return g_work.kind != .None
}

// Whether the user wants only what `Pages.part` names
is_part :: proc "contextless" () -> bool {
	return g_is_part
}

@(private)
part_change :: proc "contextless" () {
	if g_part.count > 0 {
		work_drop()
		g_is_part, g_pages = !g_is_part, -1
		g_work.kind = .Begin
	}
}

// Whether there is a file that is not there yet
is_writing :: proc "contextless" () -> bool {
	return g_panel == .Writing
}

// What the keys do now, for the bar
hint :: proc "contextless" () -> string {
	switch g_panel {
	case .None:
	case .List:    return "Save as a PDF for which paper?  Enter where  Esc back"
	case .Writing: return "Esc gives up"
	case .Trouble: return "Esc closes"
	}
	return ""
}

// Goes on with what takes long. True if there is something new to draw.
step :: proc "contextless" (source: Source) -> bool {
	panel, pages, kind := g_panel, g_pages, g_work.kind
	steps_do(source, STEP_US)
	now := ipc.now_us()
	if panel == g_panel && pages == g_pages && kind == g_work.kind && now - g_work.shown_us < SHOWN_US {
		return false
	}
	g_work.shown_us = now
	return true
}

// Gives up whatever there is. The file that was to be written stays as it was.
stop :: proc "contextless" () {
	if g_panel == .Writing {
		note_clear()
		ui.phrase_add(&g_note, "Stopped, not saved")
		g_is_trouble = true
	}
	work_drop()
	g_panel = .None
}

key :: proc "contextless" (key: keys.Key) {
	note_clear()
	switch g_panel {
	case .None:
	case .Trouble: g_panel = .None
	case .Writing:
		if key == keys.ESCAPE || key == 'q' {
			stop()
		}
	case .List:
		if ui.list_key(&g_list, key) {
			return
		}
		switch key {
		case '\n':                                 paper_pick()
		case 'o':                                  part_change()
		case keys.ESCAPE, 'q', keys.CONTROL | 'p': stop()
		}
	}
}

@(private)
paper_pick :: proc "contextless" () {
	stop()
	if g_pages[g_list.picked] > pdf.PAPER_PAGES_MOST {
		trouble_say("That would be more than 16384 pages")
		return
	}
	name := name_make(file_name())
	if !app.choose_save(ui.field_text(&name), ".pdf") {
		trouble_say("First choose the file that was asked for before")
		return
	}
	g_is_asked, g_size = true, g_papers[g_list.picked * g_every].size
}

// Whether a Chosen event is about our question. Ask only once for each, before anything else takes the file.
takes_chosen :: proc "contextless" () -> bool {
	ours := g_is_asked && app.g_choosing == .Save
	g_is_asked = false
	return ours
}

// Writes the text into the file that the user has chosen, if they have. What was there before stays until the new one is
// whole. `file` is as for `ask`: if another one is open by now, nothing is written, as the name was chosen for that text.
// `prepare` can put pictures into the document in front of all pages: it is called with 0, 1, and so on, for as long as it
// returns true.
chosen_save :: proc "contextless" (source: Source, file, title: string, prepare: proc "contextless" (p: ^pdf.Paper, index: int) -> bool = nil) {
	stop()
	note_clear()
	w := &g_work
	ok: bool
	if w.target, ok = app.chosen_take(); !ok {
		return
	}
	if file[:min(len(file), len(g_file.bytes))] != string(g_file.bytes[:g_file.count]) {
		trouble_say("Not saved, as something else is open now than ", file_name())
		return
	}
	w.prepare = prepare
	w.title_count = copy(w.title[:], title)
	for len(title) > w.title_count && w.title_count > 0 && title[w.title_count] & 0xC0 == 0x80 { // whole characters
		w.title_count -= 1
	}
	g_panel, w.kind = .Writing, .Wait
	steps_do(source, FIRST_US)
}

// -- Work --

@(private)
steps_do :: proc "contextless" (source: Source, time_us: u64) {
	until := ipc.now_us() + time_us
	for g_work.kind != .None {
		work_step(source)
		if g_work.kind == .Wait || ipc.now_us() >= until {
			break
		}
	}
}

@(private)
pages_begin :: proc "contextless" (source: Source, size: [2]f64, fonts: pdf.Prose_Fonts, title: string, pages: int) {
	g_work.page = 0
	switch s in source {
	case pdf.Prose_Source: pdf.prose_begin(&g_prose, g_work.p, size, fonts, title, pages)
	case Pages:            s.begin(g_work.p, size, fonts, title, pages)
	}
}

// True if that were all.
@(private)
pages_step :: proc "contextless" (source: Source) -> (done: bool) {
	switch s in source {
	case pdf.Prose_Source:
		done = pdf.prose_step(&g_prose, s, LETTERS)
		g_work.page = g_prose.page
	case Pages:
		g_work.page, done = s.step()
	}
	return
}

// The size is that of the line `which`, or for Count_Again the one that was picked. False if there is no memory for it.
@(private)
count_begin :: proc "contextless" (source: Source, kind: Work, which := 0) -> bool {
	w := &g_work
	if w.p == nil {
		if w.p = paper_take(); w.p == nil {
			trouble_say("Not saved: " if kind == .Count_Again else "", "there is not enough memory for it")
			return false
		}
	}
	w.kind, w.which = kind, which
	pdf.paper_begin(w.p, proc "contextless" (_: rawptr, _: []u8) -> bool {return true}, nil, "", "")
	pages_begin(source, g_papers[which * g_every].size if kind == .Count else g_size, fonts_add(w.p), "", 0)
	return true
}

@(private)
work_step :: proc "contextless" (source: Source) {
	w := &g_work
	switch w.kind {
	case .None:
	case .Begin: count_begin(source, .Count, g_list.picked)
	case .Count:
		if !pages_step(source) {
			return
		}
		g_pages[w.which] = w.page
		if w.page == 0 {
			trouble_say("There is nothing to make pages of")
			return
		}
		for pages, i in g_pages[:g_list.count] {
			if pages < 0 {
				count_begin(source, .Count, i)
				return
			}
		}
		work_drop()
	case .Wait:
		g_waits = {}
		if pages, ok := source.(Pages); ok {
			if g_waits.done, g_waits.all, ok = pages.waits(&g_waits.text); ok {
				return
			}
		}
		count_begin(source, .Count_Again)
	case .Count_Again:
		if !pages_step(source) {
			return
		}
		w.pages = w.page
		if w.pages == 0 || w.pages > pdf.PAPER_PAGES_MOST {
			trouble_say("Not saved: there is nothing to make pages of any more" if w.pages == 0 else "Not saved: that would be more than 16384 pages")
			return
		}
		if error := ipc.save_begin(&g_save, &w.target.files, ""); error != .None {
			trouble_say("Not saved: ", ipc.fs_error_text(error))
			return
		}
		pdf.paper_begin(w.p, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
			return ipc.save_put(&g_save, bytes)
		}, nil, string(w.title[:w.title_count]), "")
		w.fonts = fonts_add(w.p)
		w.kind, w.index = .Prepare, 0
	case .Prepare:
		if w.prepare != nil && w.prepare(w.p, w.index) {
			w.index += 1
			return
		}
		pages_begin(source, g_size, w.fonts, string(w.title[:w.title_count]), w.pages)
		w.kind = .Write
	case .Write:
		if pages_step(source) {
			write_end(source)
		}
	}
}

@(private)
write_end :: proc "contextless" (source: Source) {
	w := &g_work
	why := pdf.paper_end(w.p)
	if why != .None && g_save.error == .None {
		trouble_say("Not saved: ", pdf.paper_error_text(why))
		return
	}
	error := ipc.save_keep(&g_save)
	w.kind = .Count_Again // there is no new file any more
	if error != .None {
		trouble_say("Not saved: ", ipc.fs_error_text(error))
		return
	}
	ui.phrase_add(&g_note, "Saved ", name_last(string(w.target.root[:w.target.root_count])), ", ")
	pages_say(&g_note, w.pages)
	if pages, ok := source.(Pages); ok {
		pages.about(&g_note)
	}
	work_drop()
	g_panel = .None
}

// Gives back all that the work has. A file that is not whole goes, and the one before stays.
@(private)
work_drop :: proc "contextless" () {
	w := &g_work
	if w.kind == .Prepare || w.kind == .Write {
		ipc.save_forget(&g_save)
	}
	w.kind = .None
	if w.target.channel != nil {
		ipc.files_leave(&w.target.files)
		w.target = {}
	}
	if w.p != nil {
		ipc.memory_free(([^]u8)(w.p), size_of(pdf.Paper))
		w.p = nil
	}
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

// Ends the work and says why in the panel, which has room for all of it in any window.
@(private)
trouble_say :: proc "contextless" (parts: ..string) {
	work_drop()
	g_trouble = {}
	ui.phrase_add(&g_trouble, ..parts)
	g_panel = .Trouble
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

// Nil if there is none.
@(private)
paper_take :: proc "contextless" () -> ^pdf.Paper {
	r, error := sys.region_new((size_of(pdf.Paper) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	at: rawptr
	if error == .None {
		at, error = sys.region_map(r, {.Read, .Write})
		sys.handle_close(r) // the mapping keeps it
	}
	return (^pdf.Paper)(at) if error == .None else nil
}

// -- The panel --

// While it is there, no click gets to what is drawn from here on.
panel_begin :: proc "contextless" (c: ^ui.Context) {
	if is_open() {
		ui.dialog_begin(c)
	}
}

// The panel, at the top right of a part of the window. True if a click has changed it.
panel_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	if !is_open() {
		return false
	}
	c.input = c.kept
	line := ui.line_height(c)
	w := min(ui.columns(c, 36) + 2 * theme.PADDING, r.w)
	lines := g_list.count + (1 if g_part.count > 0 else 0)
	trouble := ui.phrase_text(&g_trouble)
	columns := max((w - 2 * theme.PADDING) / c.text.width, 1)
	#partial switch g_panel {
	case .Writing: lines = 3
	case .Trouble:
		lines = 0
		for rest := trouble; rest != ""; lines += 1 {
			_, rest = words_cut(rest, columns)
		}
	}
	h := min(lines * line + 2 * theme.PADDING, r.h)
	place := draw.Rect{r.x + r.w - w, r.y, w, h}
	draw.shadow(c.surface, place, theme.RADIUS, 2 * theme.GAP_OUT, 100, theme.GAP_IN)
	area := ui.panel(c, place, theme.SURFACE, theme.WARN if g_panel == .Trouble else theme.ACCENT)
	switch g_panel {
	case .None:
	case .Trouble:
		for rest := trouble; rest != ""; {
			part: string
			part, rest = words_cut(rest, columns)
			ui.label(c, ui.line_take(c, &area), part, theme.WARN)
		}
		if c.pressed {
			g_panel = .None
			return true
		}
	case .Writing:
		text: ui.Phrase
		done, all := 0, g_work.pages
		#partial switch g_work.kind {
		case .Wait:
			text, done, all = g_waits.text, g_waits.done, g_waits.all
		case .Write:
			done = g_work.page
			ui.phrase_add(&text, "Writing page ")
			ui.phrase_number(&text, u64(done))
			ui.phrase_add(&text, " of ")
			ui.phrase_number(&text, u64(all))
		case:
			ui.phrase_add(&text, "Counting page ")
			ui.phrase_number(&text, u64(g_work.page))
		}
		ui.label(c, ui.line_take(c, &area), ui.phrase_text(&text))
		bar := ui.line_take(c, &area)
		ui.meter(c, {bar.x, bar.y + (bar.h - theme.GAP_IN) / 2, bar.w, theme.GAP_IN}, u64(done), u64(max(all, 1)), theme.ACCENT)
		if ui.button(c, area, "Give up (Esc)") {
			stop()
			return true
		}
	case .List:
		if c.pressed && !draw.contains(place, c.pointer) {
			stop()
			return true
		}
		if g_part.count > 0 {
			if ui.button(c, draw.split_bottom(&area, line), ui.phrase_text(&g_part), on = g_is_part) {
				part_change()
				return true
			}
		}
		rows, click := ui.list(c, area, &g_list)
		for row, i in ui.list_row(&rows) {
			text: ui.Phrase
			switch {
			case g_pages[i] < 0:                    ui.phrase_add(&text, "…")
			case g_pages[i] > pdf.PAPER_PAGES_MOST: ui.phrase_add(&text, "too many pages")
			case:                                   pages_say(&text, g_pages[i])
			}
			ui.label(c, row, ui.phrase_text(&text), theme.MUTED_HI, .Right)
			ui.label(c, row, g_papers[i * g_every].name)
		}
		if click != .None {
			note_clear()
			paper_pick()
			return true
		}
	}
	return false
}

// As many whole words of a text as fit into a line, and what is left. A longer word is broken.
@(private)
words_cut :: proc "contextless" (text: string, columns: int) -> (part, rest: string) {
	most, count := len(text), 0
	for i in 0 ..< len(text) {
		if text[i] & 0xC0 != 0x80 {
			if count == columns {
				most = i
				break
			}
			count += 1
		}
	}
	if most == len(text) {
		return text, ""
	}
	for i := most; i > 0; i -= 1 {
		if text[i] == ' ' {
			return text[:i], text[i + 1:]
		}
	}
	return text[:most], text[most:]
}
