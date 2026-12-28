/*
Shows a PDF, a Markdown file, a plain text, an EPUB book or a file of an office program to read. It follows the
file: a new version takes the place of the old one at the same place, so it can stand beside whatever writes it. It
cannot change what it reads, and saves a text as a PDF where the user wants it. Services 50
Try: run --file /a.pdf read

  read.odin      the keys, the mouse, and following the file
  move.odin      where in the document the window is
  view.odin      the window
  picker.odin    the files of a folder
  document.odin  what is shown, and loading it
  overview.odin  all pages of a PDF as small pictures
  pages.odin     pages of a PDF: where they are, and their letters
  tiles.odin     what is drawn of them
  flow.odin      lines of all others, made of the blocks of book.odin
  word.odin      blocks of the texts of office programs
  table.odin     the columns of their tables
  type.odin      their letters
  picture.odin   the pictures in them
  paper.odin     saving them as a PDF
  cited.odin     links between our own documents
  search.odin    the search, and what is selected
  tally.odin     how many matches there are
  state.odin     where each document was left
*/
package read

import "lib:document/pdf_export"
import "lib:encoding/charset"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

// Our choices
LINE_PIXELS   :: 60 // of a key, or a step of the wheel
FRAME_US      :: u64(16_000)
FLASH_STEP_US :: u64(50_000) // between two pictures of the bar as it fades
SETTLE_US     :: u64(40_000) // after a change of the file, for more of them
AGAIN_US      :: u64(500_000) // until a file that is not there, or not whole, is looked for again
AGAIN_MOST    :: 20
NOTE_US       :: u64(1_500_000)
CLICK_REACH   :: 3 // pixels that the mouse may move in a click

Focus :: enum u8 {
	Text,
	Outline,
	Search, // it is being typed
	Number,
	Encoding,
}

g_ui: ui.Context
g_chosen: app.Folder // the last file that the user has chosen, or nothing
g_name: string // of the file
g_path: [ipc.PATH_BYTES_MOST]u8 // in what we were given
g_path_count: int
g_focus: Focus
g_outline_open: bool
g_outline_list: ui.List
g_field: ui.Field
g_search_from: Place // where it was begun
g_message: string // until the next key
g_note: string // for a moment
g_note_until: u64
g_failed: bool // the newest version of the file cannot be shown
g_dark: bool // turned from light to dark
g_control, g_shift: bool
g_words: string // to look for once the file is there, or nothing
g_awaits: enum u8 { // what the next key is the name of
	Nothing,
	Mark, // to set
	Go, // to go to
}

g_seen: u64 // of the changes of the file
g_reload_us: u64 // when to look at it again; 0: no need
g_tries: int

g_press: struct {
	at:       [2]int,
	is_click: bool, // it has not moved yet
}

// Events that came while a page was drawn, and that have to wait for its end
g_waiting: [32]struct {
	event: ipc.Event,
	key:   keys.Key,
}
g_waiting_count: int
g_drawn_us: u64

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "read")
	ipc.drop_accept(.Reads)
	app.g_closes = .Later
	g_found.unit = -1
	state_find()
	if given_count() == 0 {
		wrong_set("Press O to choose a file")
	} else {
		note_set("")
		wrong_set("Loading")
		view_draw()
		begin()
		g_words = words_given() if document().form != .None else ""
	}
	due, woken := true, false
	for {
		idle := true
		for _ in 0 ..< g_waiting_count { // it can only get less here
			w := g_waiting[0]
			copy(g_waiting[:], g_waiting[1:g_waiting_count])
			g_waiting_count -= 1
			due |= event_take(w.event, w.key)
		}
		for event, key in app.next() {
			idle = false
			due |= event_take(event, key)
		}
		if app.g_closes == .Wished {
			leave()
		}
		// From here on no key is taken out of its turn, so whatever reads the letters of a page can stop for one.
		g_letters_wait, g_letters_stopped = true, false
		defer g_letters_wait = false
		now := ipc.now_us()
		if !pdf_export.is_open() { // it needs the text as it is
			due |= reload_look(now)
		}
		due |= glide_step(now) | search_step()
		if g_note != "" && now >= g_note_until {
			g_note, due = "", true
		}
		if g_flash_us != 0 {
			due = true
			if now >= g_flash_us + FLASH_US {
				g_flash_us = 0
			}
		}
		if due || idle && woken { // waking for nothing may mean a new size
			view_draw()
		}
		if g_words != "" && g_area.h > 0 {
			words_find()
			due = true
			continue
		}
		if pdf_export.is_working() {
			due, woken = paper_step(), false
			continue
		}
		due, woken = state_look(now), false // behind the drawing, which settles where a document begins
		if due { // it could not be kept
			continue
		}
		if g_seeking.is_on {
			due = true
			continue
		}
		if tiles_step() {
			due = true
			continue
		}
		if g_glide_us == 0 {
			if sheets_step() {
				due = true
				continue
			}
			if worked, shows := tally_step(); worked {
				due = shows
				continue
			}
		}
		if g_waiting_count > 0 { // the mouse was moved while letters were read
			continue
		}
		until := max(u64)
		if g_glide_us != 0 {
			until = g_glide_us + FRAME_US
		}
		if g_flash_us != 0 {
			until = min(until, now + FLASH_STEP_US)
		}
		if at := state_due(); at != 0 && g_glide_us == 0 {
			until = min(until, at)
		}
		if g_reload_us != 0 && !pdf_export.is_open() {
			until = min(until, g_reload_us)
		}
		if g_note != "" {
			until = min(until, g_note_until)
		}
		app.wait(until if until != max(u64) else 0)
		woken = true
	}
}

// What stands behind the file: the argument that is not the path of something that we were given.
@(private = "file")
words_given :: proc "contextless" () -> string {
	at := 0
	next: for word in ipc.arg_next(&at) {
		for &f in app.g_folders[:app.g_folder_count] {
			path: [ipc.PATH_BYTES_MOST * 2]u8
			if app.folder_path(&f, path[:]) == word {
				continue next
			}
		}
		return word
	}
	return ""
}

// Ends the program.
@(private = "file")
leave :: proc "contextless" () -> ! {
	pdf_export.stop()
	state_end()
	ipc.exit()
}

// The file to read, or its folder: what the user has chosen since comes before what we were started with.
given :: proc "contextless" () -> ^app.Folder {
	return &g_chosen if g_chosen.channel != nil else &app.g_folders[0]
}

// Gives back what the user has chosen, once nothing of it is on show.
chosen_drop :: proc "contextless" () {
	if g_chosen.channel != nil {
		ipc.files_leave(&g_chosen.files)
	}
}

// What the user has chosen takes the place of the document. The folder stays.
@(private = "file")
chosen_open :: proc "contextless" () {
	file, ok := app.chosen_take()
	if !ok {
		return
	}
	state_end()
	document_drop(document())
	chosen_drop()
	g_chosen = file
	g_name = name_of(string(g_chosen.root[:g_chosen.root_count]))
	file_open("")
}


// Opens what we were given: a file, or the list of a folder.
@(private = "file")
begin :: proc "contextless" () {
	folder := &app.g_folders[0]
	if error := ipc.fs_call(&folder.files, .Open); error != .None {
		wrong_set(ipc.fs_error_text(error))
		return
	}
	if folder.channel.is_directory {
		g_picks = true
		picker_read()
		return
	}
	g_name = name_of(string(folder.root[:folder.root_count]))
	file_open("")
}

name_of :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return path[i + 1:]
		}
	}
	return path
}

// Shows another file, from its start, or `again` the one that could not be shown.
file_open :: proc "contextless" (path: string, again := false) {
	g_path_count = copy(g_path[:], path)
	if path != "" {
		g_name = name_of(string(g_path[:g_path_count]))
	}
	ipc.window_title(g_name)
	document_drop(document())
	places_forget()
	cited_forget()
	tiles_forget()
	g_failed, g_outline_open, g_overview, g_focus = false, false, false, .Text
	g_awaits, g_message, g_hover = .Nothing, "", {} // all of the last document
	pdf_export.stop()
	files := &given().files
	g_seen = ipc.fs_watch(files)
	g_reload_us = 0
	d := document()
	if !again {
		g_encoding = state_encoding()
	}
	if !document_load(d, files, string(g_path[:g_path_count]), g_name) {
		text := g_wrong
		document_drop(d)
		g_wrong = text
		return
	}
	g_outline_list = {count = d.outline_count}
	if title := string(d.flow.title[:d.flow.title_count]); title != "" {
		ipc.window_title(title)
	}
	state_begin(d)
	if g_place != {} {
		note_set("where you left it")
	}
}

// -- Following the file --

// Loads the new version into the other document. What is shown stays until that is ready, and if it cannot be read.
@(private = "file")
reload_look :: proc "contextless" (now: u64) -> (shows: bool) {
	if g_name == "" {
		if g_picks && ipc.fs_changed(&app.g_folders[0].files, &g_seen) {
			picker_read()
			return true
		}
		return false
	}
	files := &given().files
	if ipc.fs_changed(files, &g_seen) {
		g_reload_us, g_tries = now + SETTLE_US, 0
	}
	if g_reload_us == 0 || now < g_reload_us {
		return false
	}
	g_reload_us = 0
	return reload(false)
}

reload :: proc "contextless" (wished: bool, other_encoding := false) -> bool {
	old := document()
	if old.form == .None {
		file_open(string(g_path[:g_path_count]), again = true)
		return true
	}
	new := &g_documents[1 - g_shown]
	text := g_wrong
	ok := document_load(new, &given().files, string(g_path[:g_path_count]), g_name)
	if !ok || new.is_cut && !old.is_cut {
		document_drop(new)
		g_wrong = text
		// Whoever writes it may not be done
		if g_tries < AGAIN_MOST {
			g_tries += 1
			g_reload_us = ipc.now_us() + AGAIN_US
		}
		was := g_failed
		g_failed = true
		return !was || wished
	}
	was := g_failed
	g_failed = false
	if new.mark == old.mark && !other_encoding {
		document_drop(new)
		if wished {
			note_set("nothing new")
		}
		return was || wished
	}
	change := change_find(old, new)
	new_place := place_moved(old, new, change, place_aim())
	for &p in g_past[:g_past_count] {
		p = place_moved(old, new, change, p)
	}
	for &m in g_marks {
		if m.is_set {
			m.place = place_moved(old, new, change, m.place)
		}
	}
	if g_left.is_set {
		g_left.place = place_moved(old, new, change, g_left.place)
	}
	g_search_from = place_moved(old, new, change, g_search_from)
	g_shown = 1 - g_shown
	document_drop(old)
	selection_clear()
	g_seeking.is_on = false
	g_found.unit = -1
	if g_marking {
		tally_begin()
	}
	g_overview &&= new.form == .Pages
	g_outline_list.count = new.outline_count
	if new.outline_count == 0 {
		g_outline_open = false
		g_focus = .Text if g_focus == .Outline else g_focus
	}
	place_keep(new_place)
	g_flash_us = ipc.now_us()
	note_set(charset.names[new.encoding if new.encoding != .Unknown else .Utf8] if other_encoding else "reloaded")
	return true
}

note_set :: proc "contextless" (text: string) {
	g_note, g_note_until = text, ipc.now_us() + NOTE_US
}

// -- While something takes long --

// While the letters of a page are read. Moving the mouse does not end that, and only its last place counts.
letters_stop :: proc "contextless" (_: rawptr) -> bool {
	stops := app.g_closes == .Wished
	for event, key in app.next() {
		waiting_add(event, key)
	}
	for w in g_waiting[:g_waiting_count] {
		stops ||= w.event.kind != .Motion || g_selecting
	}
	return stops || app.g_closes == .Wished
}

// Between two chapters of a book, so that the window can be closed meanwhile.
loading_check :: proc "contextless" () {
	for event, key in app.next() {
		if key == 'q' {
			ipc.exit()
		}
		waiting_add(event, key)
	}
	if app.g_closes == .Wished { // where the last document was left is written by now
		ipc.exit()
	}
}

@(private = "file")
waiting_add :: proc "contextless" (event: ipc.Event, key: keys.Key) {
	if event.kind == .Motion && g_waiting_count > 0 && g_waiting[g_waiting_count - 1].event.kind == .Motion {
		g_waiting_count -= 1
	}
	if g_waiting_count < len(g_waiting) {
		g_waiting[g_waiting_count] = {event, key}
		g_waiting_count += 1
	}
}

// While a page is drawn the window can still be moved over what is there. All that needs the PDF has to wait, and
// ends the drawing. True for that.
meanwhile :: proc "contextless" (user_ptr: rawptr) -> bool {
	now := ipc.now_us()
	due := false
	for event, key in app.next() {
		if g_waiting_count == 0 && (key_only_moves(key) || event.kind == .Wheel && !g_control || event.kind == .Motion && !g_selecting) {
			due |= event_take(event, key)
		} else {
			waiting_add(event, key)
		}
	}
	if now >= g_drawn_us + FRAME_US {
		due |= glide_step(now)
		if due {
			view_draw()
			g_drawn_us = ipc.now_us()
		}
	}
	return g_waiting_count > 0 || app.g_closes == .Wished || !drawing_is_wanted()
}

@(private = "file")
key_only_moves :: proc "contextless" (key: keys.Key) -> bool {
	return key != 0 && g_focus == .Text && !g_overview && g_awaits == .Nothing && !is_picking() && key_is_move(key)
}

// -- Keys and the mouse --

event_take :: proc "contextless" (event: ipc.Event, key: keys.Key) -> (due: bool) {
	#partial switch event.kind {
	case .Key:
		switch event.code {
		case 0xE0, 0xE4: g_control = event.down // HID Usage Tables, 10
		case 0xE1, 0xE5: g_shift = event.down
		}
	case .Blur: g_control, g_shift, g_selecting = false, false, false
	case .Drop:
		if app.g_dropped_count > 0 {
			pdf_export.stop()
			state_end()
			document_drop(document())
			places_forget()
			chosen_drop()
			app.dropped_take(keep_last = g_has_state)
			g_name, g_picks, g_reload_us = "", false, 0
			begin()
			paper_say() // if one was being written
		}
		return true
	case .Chosen:
		if pdf_export.takes_chosen() {
			paper_save()
		} else {
			chosen_open()
		}
		return true
	case .Paste:
		if g_focus == .Search || g_focus == .Number || g_focus == .Encoding {
			ui.field_paste(&g_field, ipc.clip_pasted())
			prompt_changed()
		}
		return true
	}
	due = ui.event(&g_ui, event)
	at := [2]int{int(event.x), int(event.y)}
	is_shown := document().form != .None && !is_picking()
	#partial switch event.kind {
	case .Button:
		if is_shown && !g_overview && !pdf_export.is_open() {
			mouse_take(event.code, event.down, at)
		}
		view_draw() // or a second click could take the place of the first
	case .Motion:
		if !is_shown || g_overview {
			break
		}
		if g_press.is_click && max(abs(at.x - g_press.at.x), abs(at.y - g_press.at.y)) > CLICK_REACH {
			g_press.is_click = false
			g_selecting = true
		}
		if g_selecting {
			g_caret = caret_at(at)
			due = true
		} else {
			due |= hover_look(at)
		}
	case .Wheel:
		if is_shown && !g_overview && draw_contains_area(g_ui.pointer) {
			if g_control {
				zoom_step(1 if event.y > 0 else -1, g_ui.pointer.y - g_area.y)
			} else {
				scroll(-int(event.y) * LINE_PIXELS)
			}
			g_ui.wheel = 0
		}
	}
	if key != 0 {
		key_take(key)
		due = true
	}
	return
}

@(private = "file")
mouse_take :: proc "contextless" (button: u8, down: bool, at: [2]int) {
	if button != 1 {
		return
	}
	if down {
		if draw_contains_area(at) {
			g_message = ""
			g_focus, g_awaits = .Text, .Nothing
			g_press.at, g_press.is_click = at, true
			g_anchor = caret_at(at)
			g_caret = g_anchor
		}
		return
	}
	if g_press.is_click {
		if target, uri, ok := link_at(at); ok {
			#partial switch target.kind {
			case .Page: jump(target_place(target))
			case .Uri:
				if cited_open(uri) {
					break
				}
				if !app.address_open(uri) { // or else the user is asked
					g_link_count = copy(g_link[:], uri)
					g_message = string(g_link[:g_link_count])
				}
			case:       g_message = "That link leads out of the file"
			}
		}
	}
	g_press.is_click, g_selecting = false, false
}

// Those that only move, and so can be taken at any time.
@(private = "file")
key_is_move :: proc "contextless" (key: keys.Key) -> bool {
	switch key {
	case 'j', 'k', 'h', 'l', ' ', keys.SHIFT | ' ', keys.DOWN, keys.UP, keys.LEFT, keys.RIGHT, keys.PAGE_DOWN, keys.PAGE_UP, keys.CONTROL | 'd', keys.CONTROL | 'u':
		return true
	}
	return false
}

key_moves :: proc "contextless" (key: keys.Key) -> bool {
	page := max(g_area.h - LINE_PIXELS / 2, LINE_PIXELS)
	switch key {
	case 'j', keys.DOWN:                   scroll(LINE_PIXELS)
	case 'k', keys.UP:                     scroll(-LINE_PIXELS)
	case 'h', keys.LEFT:                   pan(-LINE_PIXELS)
	case 'l', keys.RIGHT:                  pan(LINE_PIXELS)
	case ' ':                              scroll(-page if g_shift else page)
	case keys.PAGE_DOWN:                   scroll(page)
	case keys.PAGE_UP, keys.SHIFT | ' ':   scroll(-page)
	case keys.CONTROL | 'd':               scroll(page / 2)
	case keys.CONTROL | 'u':               scroll(-page / 2)
	case:                                  return false
	}
	return true
}

key_take :: proc "contextless" (key: keys.Key) {
	g_message = ""
	if is_picking() {
		picker_key(key)
		return
	}
	if pdf_export.is_open() {
		pdf_export.key(key)
		paper_say()
		return
	}
	if g_focus == .Encoding {
		prompt_key(key)
		return
	}
	if document().form == .None {
		switch key {
		case 'E':                     encoding_ask()
		case 'q', keys.ESCAPE:        quit()
		case 'o':                     picker_show()
		case 'O', keys.CONTROL | 'o': file_ask()
		case 'r':
			if g_name != "" {
				reload(true)
			}
		}
		return
	}
	if g_awaits != .Nothing {
		mark_key(key)
		return
	}
	if g_overview {
		overview_key(key)
		return
	}
	switch g_focus {
	case .Search, .Number, .Encoding:
		prompt_key(key)
		return
	case .Outline:
		if ui.list_key(&g_outline_list, key) {
			return
		}
		switch key {
		case '\n':
			outline_choose()
			return
		case keys.ESCAPE:
			outline_toggle()
			return
		}
	case .Text:
	}
	if g_outline_open && !outline_is_beside() && key != keys.TAB && key != 'q' {
		g_outline_open, g_focus = false, .Text // it hides what the key is about
	}
	if key_moves(key) {
		return
	}
	switch key {
	case 'g', keys.HOME:                             jump({})
	case 'G', keys.END:                              jump(place_last())
	case '+', '=':                                   zoom_step(1, 0)
	case '-':                                        zoom_step(-1, 0)
	case '0':                                        zoom_set(.None, 100, 0)
	case 's':                                        zoom_set(.Width, 100, 0)
	case 'a':                                        zoom_set(.Page, 100, 0)
	case 'd':                                        spread_set(!g_dual, g_cover)
	case 'D':                                        spread_set(true, !g_cover if g_dual else g_cover)
	case 't':                                        overview_toggle()
	case 'm':                                        g_awaits = .Mark
	case '\'':                                       g_awaits = .Go
	case 'i':                                        g_dark = !g_dark
	case 'r':                                        reload(true)
	case 'E':                                        encoding_ask()
	case 'o':                                        picker_show()
	case 'O', keys.CONTROL | 'o':                    file_ask()
	case 'F':                                        app.place_show(given(), string(g_path[:g_path_count]))
	case 'n':                                        search(true, place_aim())
	case 'N':                                        search(false, place_aim())
	case keys.TAB:                                   outline_toggle()
	case '[', keys.BACKSPACE, keys.ALT | keys.LEFT:  past_go(-1)
	case ']', keys.ALT | keys.RIGHT:                 past_go(1)
	case keys.CONTROL | 'c':                         selection_copy()
	case keys.CONTROL | 'p':                         paper_ask()
	case '/':
		g_focus, g_field.count, g_search_from = .Search, 0, place_aim()
	case ':':
		g_focus, g_field.count = .Number, 0
	case keys.ESCAPE:
		switch {
		case g_marking:
			g_marking, g_seeking.is_on = false, false
		case g_anchor != g_caret: selection_clear()
		case:                     quit()
		}
	case 'q': quit()
	}
}

// The key behind m or '.
@(private = "file")
mark_key :: proc "contextless" (key: keys.Key) {
	awaits := g_awaits
	g_awaits = .Nothing
	switch key {
	case 'a' ..= 'z':
		if awaits == .Mark {
			mark_set(u8(key))
		} else {
			mark_go(u8(key))
		}
	case '\'':
		if awaits == .Go {
			mark_left()
		}
	case keys.ESCAPE:
	case: g_message = "Marks are named a to z"
	}
}

quit :: proc "contextless" () {
	if g_picks {
		picker_show()
		return
	}
	leave()
}

@(private = "file")
prompt_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case '\n':
		if g_focus == .Encoding {
			encoding_choose(ui.field_text(&g_field))
		} else if g_focus == .Number {
			if number, ok := number_read(ui.field_text(&g_field)); ok && number > 0 {
				jump(place_of_page(number - 1))
			} else {
				g_message = "That is not the number of a page"
			}
		} else {
			past_add(g_search_from)
		}
		g_focus = .Text
	case keys.ESCAPE:
		if g_focus == .Search {
			g_marking, g_seeking.is_on = false, false
			height_glide(place_height(g_search_from))
		}
		g_focus = .Text
	case:
		if ui.field_key(&g_field, key) {
			prompt_changed()
		}
	}
}

@(private = "file")
encoding_ask :: proc "contextless" () {
	d := document()
	switch {
	case g_name == "":
	case d.form != .None && !d.is_text: g_message = "This file says itself how its letters are written"
	case:                              g_focus, g_field.count = .Encoding, 0
	}
}

// Reads the text as another encoding, or as what it says itself. It is kept with the place.
@(private = "file")
encoding_choose :: proc "contextless" (label: string) {
	encoding := charset.encoding_find(label, .Unknown)
	if encoding == .Unknown && label != "" {
		g_message = "Such as utf-8, utf-16, windows-1252, or koi8-r"
		return
	}
	was := g_encoding
	g_encoding = encoding
	reload(true, other_encoding = true)
	if g_failed && document().form != .None {
		g_encoding, g_failed, g_reload_us = was, false, 0
		g_message = "It cannot be read as that"
	}
}

// What is searched for goes with what is typed or pasted.
prompt_changed :: proc "contextless" () {
	if g_focus == .Search && !search_begin(g_search_from) {
		height_glide(place_height(g_search_from))
	}
}

@(private = "file")
number_read :: proc "contextless" (text: string) -> (number: int, ok: bool) {
	for i in 0 ..< len(text) {
		digit := int(text[i]) - '0'
		if digit < 0 || digit > 9 || number > 1 << 30 {
			return 0, false
		}
		number = number * 10 + digit
	}
	return number, len(text) > 0
}

outline_toggle :: proc "contextless" () {
	d := document()
	if d.outline_count == 0 {
		g_message = "There is no table of contents"
		return
	}
	g_outline_open = !g_outline_open
	g_focus = .Outline if g_outline_open else .Text
	g_outline_list.picked = max(outline_at(d, g_place), 0)
}

// The contents go away if they stand in the place of the text.
outline_choose :: proc "contextless" () {
	d := document()
	if e := d.outline[g_outline_list.picked]; e.place.unit >= 0 {
		if !outline_is_beside() {
			g_outline_open, g_focus = false, .Text
		}
		jump(e.place)
	} else {
		g_message = "That leads to no page"
	}
}
