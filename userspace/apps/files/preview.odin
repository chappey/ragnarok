package files

import "base:intrinsics"
import "lib:compress/zip"
import "lib:document/pdf"
import "lib:draw"
import "lib:dsa"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:strings"
import "lib:text/utf8"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
What the picked entry looks like, at the right side: the beginning of a text, a picture, the first page of a PDF, or the
names in a folder or an archive. It is only made when the picked entry has stayed the same for a moment. A page of a PDF
is given up when it does not any more; a picture is finished, but the list goes on moving meanwhile.

This reads files that come from anywhere, in a program that holds all volumes. So all of them have bounds here, and
nothing is decoded that is not on show. Services 23.18, Security 3.12
*/

// Our choices
LOOK_US      :: u64(120_000) // the pause
LOOK_WIDTH   :: 1024 // of a picture
LOOK_HEIGHT  :: 1280
LOOK_PIXELS  :: 48 << 20 // bytes that a picture can take before it is made small
LOOK_PDF     :: 4 << 20 // of a file
LOOK_PDF_MEMORY :: 8 << 20 // enough for a file of that size
LOOK_ZIP     :: 1 << 20 // of the list in an archive
LOOK_LINES   :: 2048
LOOK_NAMES_MOST :: 1024
LOOK_BYTES   :: 4096 // of a file that is no text
TAB_COLUMNS  :: 4
LOOK_ROOM    :: 72 // columns beside the places from which on it is there by itself,
LOOK_LEAST   :: 44 // and those that it needs at all

Look_Shown :: enum u8 {
	Auto, // if there is room
	On,
	Off,
}

@(rodata)
LOOK_NAMES := [Look_Shown]string{.Auto = "auto", .On = "on", .Off = "off"}

Look_Kind :: enum u8 {
	None,
	Note, // only why there is nothing
	Text,
	Bytes,
	Names,
	Picture,
}

g_look: struct {
	key:        u64, // of what is there: 0 is nothing
	place:      u64, // the same, but for what can change
	wanted:     u64,
	due_us:     u64,
	is_shown:   bool,
	room:       int, // pixels that there are for it and the list
	area:       [2]int, // for a picture
	kind:       Look_Kind,
	note:       ui.Phrase,
	about:      ui.Phrase, // for the lines below
	bytes:      [ipc.FILE_BYTES]u8,
	count:      int,
	lines:      [LOOK_LINES]struct { // where they begin
		at, count: u32,
		state:     Tint_State,
		is_folder: bool, // these are for names
		depth:     u8,
	},
	line_count: int,
	top:        int,
	rows:       int, // in sight
	dialect:    Dialect,
	pixels:     [^]u32, // LOOK_WIDTH in a row
	size:       [2]int,
}

g_look_document: pdf.Document
g_look_fonts: pdf.Fonts
g_look_archive: zip.Archive

// -- What there is to look at --

// The entry, as a path in one of the folders that were given. Not ok if there is none.
@(private="file")
look_at :: proc "contextless" () -> (at: int, path: string, entry: ^Entry, ok: bool) {
	if g.list.count == 0 {
		return
	}
	entry = picked_entry()
	if g.at == TOP {
		return int(g.shown[g.list.picked]), "", entry, true
	}
	name := entry.name
	if g.path_count + 1 + len(name) > PATH_MOST {
		return
	}
	path, ok = path_join(name)
	return g.at, path, entry, ok
}

key_add :: proc "contextless" (key: ^u64, bytes: string) { // FNV-1a, http://www.isthe.com/chongo/tech/comp/fnv/
	for i in 0 ..< len(bytes) {
		key^ = (key^ ~ u64(bytes[i])) * 0x100000001B3
	}
}

key_add_number :: proc "contextless" (key: ^u64, number: u64) {
	for shift := uint(0); shift < 64; shift += 8 {
		key^ = (key^ ~ (number >> shift & 0xFF)) * 0x100000001B3
	}
}

KEY_START :: u64(0xCBF29CE484222325)

@(private="file")
look_key :: proc "contextless" () -> (key, place: u64) {
	at, path, entry := look_at() or_else {}
	if entry == nil {
		return 0, 0
	}
	key = KEY_START
	key_add(&key, path)
	key_add_number(&key, u64(at))
	place = max(key, 1)
	key_add_number(&key, u64(entry.modified))
	key_add_number(&key, entry.size)
	name := entry.name
	if entry.is_folder {
		key_add_number(&key, g.seen)
	} else if picture_named(name) || strings.ends_fold(name, ".pdf") {
		key_add_number(&key, u64(g_look.area.x))
		key_add_number(&key, u64(g_look.area.y))
		key_add_number(&key, u64(theme.g_name))
	}
	return max(key, 1), place
}

// Makes the preview if it is time for that. If not, `due_us` is when it will be.
look_follow :: proc "contextless" () -> (new: bool, due_us: u64) {
	l := &g_look
	if !l.is_shown || (g_mode != .List && g_mode != .Filter) || g_job.what != "" || g_unpacks {
		return
	}
	key, place := look_key()
	if key == 0 || key == l.key {
		return
	}
	if at, _, _ := look_at() or_else {}; volume_hangs(&app.g_folders[at].files) {
		return // it wakes us once it responds
	}
	now := ipc.now_us()
	if key != l.wanted {
		l.wanted, l.due_us = key, now + LOOK_US
	}
	if now < l.due_us {
		return false, l.due_us
	}
	if place != l.place {
		l.top = 0
	}
	l.key, l.place, l.wanted = key, place, 0
	l.kind, l.note.count, l.about.count, l.count, l.line_count = .None, 0, 0, 0, 0
	was := g_wait.what
	g_wait.what, g_wait.gave_up = .Aside, false
	made := look_make() && !g_wait.gave_up
	g_wait.what, g_wait.gave_up = was, false
	if !made {
		l.key, l.place, l.kind = 0, 0, .None
	}
	return true, 0
}

// Reads the file. False if it was given up because the user went on.
@(private="file")
look_make :: proc "contextless" () -> bool {
	l := &g_look
	@(static) path: Path_Text // pictures of the window come in between, which use the one of path_join
	at, joined, entry, ok := look_at()
	if !ok {
		return true
	}
	path.count = copy(path.bytes[:], joined)
	name := name_of(entry.name)
	files := &app.g_folders[at].files
	if error := ipc.fs_call(files, .Open, path_text(&path)); error != .None {
		return look_note(ipc.fs_error_text(error))
	}
	size := files.channel.size
	switch {
	case bool(files.channel.is_directory):
		folder_look(files)
	case size == 0:
		look_note("An empty file")
	case picture_named(ui.field_text(&name)):
		if l.area.x < 8 || l.area.y < 8 {
			return look_note("")
		}
		look_room()
		whole: [2]int
		l.size, whole = picture_make(files, path_text(&path), draw.surface(l.pixels, LOOK_WIDTH, min(l.area.x, LOOK_WIDTH), min(l.area.y, LOOK_HEIGHT)), LOOK_PIXELS)
		if l.size.x == 0 {
			return look_note("No preview: it is damaged or too large")
		}
		l.kind = .Picture
		ui.phrase_number(&l.about, u64(whole.x))
		ui.phrase_add(&l.about, " x ")
		ui.phrase_number(&l.about, u64(whole.y))
	case strings.ends_fold(ui.field_text(&name), ".pdf"):
		return pdf_look(files, int(min(size, LOOK_PDF + 1)))
	case strings.ends_fold(ui.field_text(&name), ".zip") || strings.ends_fold(ui.field_text(&name), ".epub"): // a book is one too
		zip_look(files, size)
	case:
		text_look(files, ui.field_text(&name))
	}
	return true
}

@(private="file")
look_note :: proc "contextless" (text: string) -> bool {
	g_look.kind, g_look.note.count = .Note, 0
	ui.phrase_add(&g_look.note, text)
	return true
}

@(private="file")
look_room :: proc "contextless" () {
	if g_look.pixels == nil {
		g_look.pixels = ([^]u32)(ipc.memory_new(LOOK_WIDTH * LOOK_HEIGHT * size_of(u32)))
	}
}

// -- Text --

@(private="file")
text_look :: proc "contextless" (files: ^ipc.Files, name: string) {
	l := &g_look
	data, error := ipc.fs_read(files, 0)
	if error != .None {
		look_note(ipc.fs_error_text(error))
		return
	}
	l.count = copy(l.bytes[:], data)
	if !is_text(l.bytes[:l.count]) {
		l.kind, l.count = .Bytes, min(l.count, LOOK_BYTES)
		return
	}
	l.kind, l.dialect = .Text, dialect_of(name)
	state: Tint_State
	for at := 0; at < l.count && l.line_count < LOOK_LINES; {
		end := at
		for end < l.count && l.bytes[end] != '\n' {
			end += 1
		}
		next := end + 1
		if end > at && l.bytes[end - 1] == '\r' {
			end -= 1
		}
		l.lines[l.line_count] = {at = u32(at), count = u32(end - at), state = state}
		l.line_count += 1
		line := string(l.bytes[at:end])
		for to := 0; to < len(line); {
			to, _ = tint_next(l.dialect, line, to, &state)
		}
		at = next
	}
}

// UTF-8 without control characters, but for those of lines and pages. A character can be cut at the end.
@(private="file")
is_text :: proc "contextless" (bytes: []u8) -> bool {
	for at := 0; at < len(bytes); {
		c, count := utf8.decode_rune(bytes[at:])
		if count == 0 {
			return at > 0 && len(bytes) == ipc.FILE_BYTES && len(bytes) - at < 4
		}
		if c < ' ' && c != '\n' && c != '\r' && c != '\t' && c != '\f' && c != 0x1B {
			return false
		}
		at += count
	}
	return true
}

// -- Names --

// Adds a path, and the folders above it that the one before did not have: an archive need not list them. False if there
// is no more room.
@(private="file")
name_look :: proc "contextless" (path: string, is_folder: bool) -> bool {
	l := &g_look
	if l.count + len(path) > len(l.bytes) {
		return false
	}
	before := look_line(l.line_count - 1) if l.line_count > 0 else ""
	at := l.count
	l.count += copy(l.bytes[at:], path)
	for i in 0 ..= len(path) {
		is_whole := i == len(path)
		if !is_whole && (path[i] != '/' || i < len(before) && before[:i + 1] == path[:i + 1]) {
			continue
		}
		if l.line_count == LOOK_NAMES_MOST {
			return false
		}
		l.lines[l.line_count] = {at = u32(at), count = u32(i), is_folder = is_folder || !is_whole}
		l.line_count += 1
	}
	return true
}

// Sorts them as a tree, with folders first in each, and leaves of each path its last part.
@(private="file")
names_order :: proc "contextless" () {
	l := &g_look
	dsa.sort(l.lines[:l.line_count], proc "contextless" (a, b: ^type_of(g_look.lines[0])) -> bool {
		x, y := string(g_look.bytes[a.at:][:a.count]), string(g_look.bytes[b.at:][:b.count])
		for {
			p, q := part_next(&x), part_next(&y)
			p_folder, q_folder := x != "" || a.is_folder, y != "" || b.is_folder
			switch {
			case p_folder != q_folder: return p_folder
			case p != q:               return name_before(p, q)
			case x == "" || y == "":   return x == "" && y != ""
			}
		}
	})
	kept := 0
	before: string
	for line in l.lines[:l.line_count] {
		path := string(l.bytes[line.at:][:line.count])
		if kept > 0 && path == before && line.is_folder == l.lines[kept - 1].is_folder {
			continue
		}
		before = path
		new := line
		for i in 0 ..< len(path) {
			if path[i] == '/' {
				new.depth += 1 if new.depth < max(u8) else 0
				new.at, new.count = line.at + u32(i + 1), line.count - u32(i + 1)
			}
		}
		l.lines[kept] = new
		kept += 1
	}
	l.line_count = kept
}

// Takes the first part off a path.
@(private="file")
part_next :: proc "contextless" (path: ^string) -> string {
	whole := path^
	for i in 0 ..< len(whole) {
		if whole[i] == '/' {
			path^ = whole[i + 1:]
			return whole[:i]
		}
	}
	path^ = ""
	return whole
}

@(private="file")
look_line :: proc "contextless" (index: int) -> string {
	line := g_look.lines[index]
	return string(g_look.bytes[line.at:][:line.count])
}

@(private="file")
count_look :: proc "contextless" (count: int, more: bool) {
	ui.phrase_add(&g_look.about, "more than " if more else "")
	ui.phrase_number(&g_look.about, u64(count))
	ui.phrase_add(&g_look.about, " entry" if count == 1 else " entries")
}

@(private="file")
folder_look :: proc "contextless" (files: ^ipc.Files) {
	l := &g_look
	count := 0
	error: ipc.Fs_Error
	for count < ENTRIES_MOST {
		if error = ipc.fs_call(files, .Next); error != .None {
			break
		}
		c := files.channel
		name_look(string(c.name[:min(c.name_count, NAME_MOST)]), bool(c.is_directory))
		count += 1
	}
	if error != .None && error != .Not_Found {
		look_note(ipc.fs_error_text(error))
		return
	}
	names_order()
	count_look(count, count == ENTRIES_MOST)
	l.kind = .Names
	if count == 0 {
		look_note("An empty folder")
	}
}

// Only the list of files is read, by the checks that opening the archive makes.
@(private="file")
zip_look :: proc "contextless" (files: ^ipc.Files, size: u64) {
	memory := ipc.memory_new(LOOK_ZIP)
	defer ipc.memory_free(memory, LOOK_ZIP)
	if _, error := zip.open(&g_look_archive, size, archive_read, files, memory[:LOOK_ZIP]); error != .None {
		look_note("No preview: ")
		ui.phrase_add(&g_look.note, zip.error_text(error))
		return
	}
	at := 0
	bytes := u64(0)
	for _ in 0 ..< g_look_archive.entries {
		entry, error := zip.entry_next(&g_look_archive, &at)
		if error != .None {
			break
		}
		name_look(entry.name, entry.is_folder)
		bytes += entry.size
	}
	names_order()
	count_look(g_look_archive.entries, false)
	ui.phrase_add(&g_look.about, ", ")
	size_add(&g_look.about, bytes)
	g_look.kind = .Names
}

// -- PDF --

@(private="file")
pdf_look :: proc "contextless" (files: ^ipc.Files, size: int) -> bool {
	l := &g_look
	if size > LOOK_PDF || !memory_fits(size + LOOK_PDF_MEMORY + pdf.RENDER_BYTES_LEAST + LOOK_WIDTH * LOOK_HEIGHT * size_of(u32)) {
		return look_note("Too large for a preview")
	}
	if l.area.x < 8 || l.area.y < 8 {
		return look_note("")
	}
	bytes := ipc.memory_new(size)
	defer ipc.memory_free(bytes, size)
	count, broken := ipc.fs_load(files, bytes[:size])
	if broken != .None {
		return look_note(ipc.fs_error_text(broken))
	}
	memory := ipc.memory_new(LOOK_PDF_MEMORY)
	defer {
		ipc.memory_free(memory, LOOK_PDF_MEMORY)
		g_look_document = {} // it points there
	}
	d := &g_look_document
	if error := pdf.open(d, bytes[:count], memory[:LOOK_PDF_MEMORY]); error != .None {
		look_note("No preview: ")
		ui.phrase_add(&l.note, pdf.error_text(error))
		return true
	}
	pages := pdf.page_count(d)
	ui.phrase_number(&l.about, u64(pages))
	ui.phrase_add(&l.about, " page" if pages == 1 else " pages")
	title: [96]u8
	if text := pdf.info(d, .Title, title[:]); text != "" {
		ui.phrase_add(&l.about, ", ", text)
	}
	if g_look_fonts.sans == nil {
		g_look_fonts = {ipc.font_request(.Sans), ipc.font_request(.Serif), ipc.font_request(.Mono)}
	}
	look_room()
	whole := pdf.page_size(d, 0)
	room := [2]int{min(l.area.x, LOOK_WIDTH), min(l.area.y, LOOK_HEIGHT)}
	scale := min(f32(room.x) / max(whole.x, 1), f32(room.y) / max(whole.y, 1))
	l.size = {clamp(int(whole.x * scale), 1, room.x), clamp(int(whole.y * scale), 1, room.y)}
	work := ipc.memory_new(pdf.RENDER_BYTES_LEAST)
	defer ipc.memory_free(work, pdf.RENDER_BYTES_LEAST)
	to := draw.surface(l.pixels, LOOK_WIDTH, l.size.x, l.size.y)
	error := pdf.page_render(d, 0, to, {}, scale, &g_look_fonts, work[:pdf.RENDER_BYTES_LEAST], proc "contextless" (_: rawptr) -> bool {
		breathe(nil)
		key, _ := look_key()
		return key != g_look.key || keys_wait()
	})
	#partial switch error {
	case .Stopped: return false
	case .None, .Too_Complex: l.kind = .Picture // of which there is a part
	case:
		look_note("No preview: ")
		ui.phrase_add(&l.note, pdf.error_text(error))
	}
	return true
}

// -- The keys meanwhile --

// The next one, which stays where it is.
event_first :: proc "contextless" () -> (event: ipc.Event, ok: bool) {
	e := &ipc.g_window.events
	at := e.popped
	if at == intrinsics.atomic_load(&e.pushed) {
		return
	}
	return e.items[at % ipc.EVENTS_MOST], true
}

// Whether there is something to do that `breathe` has left alone.
@(private="file")
keys_wait :: proc "contextless" () -> bool {
	event, ok := event_first()
	return ok && event.kind != .Motion && !(event.kind == .Key && !event.down)
}

// Called while something is decoded: moves in the list if the user does, and leaves all else that waits for later.
breathe :: proc "contextless" (_: rawptr) {
	if g_mode != .List || g_side_on || g_archive_memory != nil {
		return
	}
	was := g
	g = &g_panes[g_pane]
	defer g = was
	moved := false
	for {
		event, ok := event_first()
		if ok && event.kind == .Key && event.down {
			none: keys.State
			switch keys.take(&none, event.code, true, 0) {
			case 0, 'j', 'k', keys.UP, keys.DOWN, keys.PAGE_UP, keys.PAGE_DOWN: // 0 is Shift and the like
			case:
				return
			}
			if app.control_held() || app.shift_held() {
				return
			}
		} else if ok && event.kind != .Key && event.kind != .Motion {
			return
		} else if ok && event.kind == .Motion && g_press.on { // that may become a drag
			return
		}
		key: keys.Key
		event, key, ok = app.next() // without an event it can be a key that repeats
		if !ok {
			break
		}
		if event.kind == .Motion {
			ui.event(&g_ui, event)
		} else if key != 0 {
			moved |= move_key(key)
		}
	}
	if moved {
		g_message_count, g_told.count = 0, 0
		view_draw()
	}
}

// -- The picture --

// How wide it is, of what is left beside the places. 0 if it is not there.
look_width :: proc "contextless" (room: int) -> int {
	g_look.room = room
	each := ui.columns(&g_ui, 1)
	split := ui.columns(&g_ui, 28) if g_split else 0
	g_look.is_shown = g_view.look == .On && room >= LOOK_LEAST * each || g_view.look == .Auto && room >= LOOK_ROOM * each + split
	return clamp(room * 2 / 5, 20 * each, 90 * each) if g_look.is_shown else 0
}

look_toggle :: proc "contextless" () {
	g_view.look = .Off if g_look.is_shown else .On
	view_keep()
	if g_view.look == .On && g_look.room < ui.columns(&g_ui, LOOK_LEAST) && g_message_count == 0 {
		message_set("The window is too narrow for a preview")
	}
}

look_scroll :: proc "contextless" (by: int) {
	g_look.top = max(g_look.top + by, 0) // the next picture knows where it ends
}

look_draw :: proc "contextless" (r: draw.Rect) {
	l := &g_look
	area := ui.panel(&g_ui, r)
	line := ui.line_height(&g_ui)
	_, _, entry := look_at() or_else {}
	about := draw.split_bottom(&area, (4 if area.h >= 12 * line else 2) * line if area.h >= 5 * line else 0)
	draw.split_bottom(&area, theme.GAP_OUT)
	l.area = {area.w, area.h}
	if entry == nil {
		return
	}
	key, place := look_key()
	there := l.key != 0 && (l.key == key || l.place == place)

	draw.hline(g_ui.surface, about.x, about.y - theme.GAP_IN, about.w if about.h > 0 else 0, theme.BORDER)
	name := entry.name
	ui.label(&g_ui, ui.line_take(&g_ui, &about), name, theme.ACCENT if entry.is_folder else theme.FG_HI, .Tail)
	text: ui.Phrase
	ui.phrase_add(&text, "Volume" if g.at == TOP else kind_text(name, entry.is_folder))
	if !entry.is_folder {
		ui.phrase_add(&text, ", ")
		size_add(&text, entry.size)
	}
	ui.label(&g_ui, ui.line_take(&g_ui, &about), ui.phrase_text(&text), theme.MUTED_HI)
	if entry.modified != 0 {
		text.count = 0
		date_add(&text, entry.modified)
		ui.label(&g_ui, ui.line_take(&g_ui, &about), ui.phrase_text(&text), theme.MUTED_HI)
	}
	if !there {
		return
	}
	ui.label(&g_ui, ui.line_take(&g_ui, &about), ui.phrase_text(&l.about), theme.MUTED_HI)

	whole := g_ui.surface
	g_ui.surface = draw.clipped(whole, area)
	defer g_ui.surface = whole
	l.rows = area.h / line
	if g_ui.wheel != 0 && draw.contains(area, g_ui.pointer) {
		l.top -= 3 * g_ui.wheel
	}
	switch l.kind {
	case .None:
	case .Note:
		ui.label(&g_ui, area, ui.phrase_text(&l.note), theme.MUTED, .Center)
	case .Picture:
		x, y := area.x + (area.w - l.size.x) / 2, area.y + max((area.h - l.size.y) / 2, 0)
		draw.blit(g_ui.surface, x, y, draw.surface(l.pixels, LOOK_WIDTH, l.size.x, l.size.y), {0, 0, l.size.x, l.size.y}, theme.GAP_IN)
	case .Text, .Names:
		l.top = clamp(l.top, 0, max(l.line_count - l.rows, 0))
		for index in l.top ..< min(l.top + l.rows, l.line_count) {
			row := ui.line_take(&g_ui, &area)
			if text, about := look_line(index), l.lines[index]; l.kind == .Names {
				name_line_draw(row, text, about.is_folder, int(about.depth))
			} else {
				text_line_draw(row, text, about.state)
			}
		}
	case .Bytes:
		bytes_draw(area)
	}
}

// A thin line leads down from each folder that it is in.
@(private="file")
name_line_draw :: proc "contextless" (row: draw.Rect, name: string, is_folder: bool, depth: int) {
	STEP :: 2 // columns
	row := row
	for _ in 0 ..< min(depth, row.w / (2 * STEP * g_ui.text.width)) { // half of it stays for the name
		part := draw.split_left(&row, STEP * g_ui.text.width)
		draw.fill(g_ui.surface, {part.x + g_ui.text.width / 2, part.y, 1, part.h}, theme.BORDER_HI)
	}
	if is_folder {
		slash := row
		slash.x += min(ui.columns(&g_ui, ui.text_columns(name)), max(row.w - g_ui.text.width, 0))
		slash.w = g_ui.text.width
		ui.label(&g_ui, slash, "/", theme.ACCENT)
		row.w -= g_ui.text.width
	}
	ui.label(&g_ui, row, name, theme.ACCENT if is_folder else theme.FG)
}

@(private="file")
text_line_draw :: proc "contextless" (row: draw.Rect, line: string, state: Tint_State) {
	state := state
	room := row.w / g_ui.text.width
	column := 0
	for at := 0; at < len(line) && column <= room; {
		end, color := tint_next(g_look.dialect, line, at, &state)
		for at < end && column <= room { // tabs are in between
			stop := at
			for stop < end && line[stop] != '\t' {
				stop += 1
			}
			if stop > at {
				part := line[at:min(stop, at + 4 * (room + 1))] // no character is longer
				x := column * g_ui.text.width
				ui.label(&g_ui, {row.x + x, row.y, row.w - x, row.h}, part, color)
				column += ui.text_columns(line[at:stop])
			}
			if stop < end {
				column += TAB_COLUMNS - column % TAB_COLUMNS
				stop += 1
			}
			at = stop
		}
		at = end
	}
}

// Where they are, as numbers, and as characters.
@(private="file")
bytes_draw :: proc "contextless" (area: draw.Rect) {
	l := &g_look
	area := area
	room := area.w / g_ui.text.width
	each := 16 if room >= 71 else 8 if room >= 39 else 4
	l.top = clamp(l.top, 0, max((l.count + each - 1) / each - l.rows, 0))
	for from := l.top * each; from < min(l.count, (l.top + l.rows) * each); from += each {
		row := ui.line_take(&g_ui, &area)
		place, numbers, signs: ui.Phrase
		digits: [4]u8
		ui.phrase_add(&place, hex.format(digits[:], u64(from), upper = true))
		for i in from ..< from + each {
			if i >= l.count {
				ui.phrase_add(&numbers, "   ")
				continue
			}
			b := l.bytes[i]
			ui.phrase_add(&numbers, hex.format(digits[:2], u64(b), upper = true), " ")
			ui.phrase_add(&signs, string(l.bytes[i:][:1]) if b >= ' ' && b < 0x7F else ".")
		}
		ui.phrase_add(&place, "  ")
		ui.label_next(&g_ui, &row, ui.phrase_text(&place), theme.MUTED)
		ui.label_next(&g_ui, &row, ui.phrase_text(&numbers), theme.FG)
		ui.label(&g_ui, row, ui.phrase_text(&signs), theme.CODE_STRING)
	}
}
