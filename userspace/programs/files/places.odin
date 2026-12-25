package files

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

/*
The places at the left side: the folders that were given, those that apps keep their files in as far as they are there,
the trash, and what the user has pinned. The pins and the looks of the window are kept in a file on the first volume that
can be written, if that was given as a whole. Services 23.17
*/

VIEW_FILE    :: "files.ini"
PINS_MOST    :: 32 // our choice
PLACES_US    :: u64(1_000_000) // our choice: between two looks whether they are there
SIDE_COLUMNS :: 17

@(rodata)
FOLDERS_KNOWN := [8]string{"samples", "documents", "notes", "pictures", "screenshots", "videos", "downloads", "music"}

Place :: struct {
	path:  Name, // a whole one, such as 1:/notes
	label: string, // or "": the end of the path
	kind:  enum u8 {Given, Folder, Trash, Pin},
}

g_places: [app.FOLDERS_MOST + len(FOLDERS_KNOWN) + 1 + PINS_MOST]Place
g_places_seen: [app.FOLDERS_MOST]u64 // for ipc.fs_changed
g_places_old: bool
g_places_us: u64 // when to look again
g_pins: [PINS_MOST]Name
g_pin_count: int
g_side_list: ui.List
g_side_on: bool // the keys go there

// What is kept.
g_view: struct {
	look:       Look_Shown,
	no_side:    bool,
	sort:       Sort,
	descending: bool,
}

// The first volume that was given as a whole and can be written, or nil.
volume_first :: proc "contextless" () -> (first: ^app.Folder, at: int) {
	for &f, i in app.g_folders[:app.g_folder_count] {
		if f.writable && f.root_count == 0 && (first == nil || f.volume < first.volume) {
			first, at = &f, i
		}
	}
	return
}

// -- Finding them --

places_read :: proc "contextless" () {
	view_read(only_pins = true) // another window may have changed them
	count := 0
	add :: proc "contextless" (count: ^int, path, label: string, kind: type_of(Place{}.kind)) {
		if count^ < len(g_places) && len(path) <= NAME_MOST {
			g_places[count^] = {name_of(path), label, kind}
			count^ += 1
		}
	}
	for i in 0 ..< app.g_folder_count {
		add(&count, path_full(i, ""), "", .Given)
	}
	for name in FOLDERS_KNOWN {
		find: for writable in ([2]bool{true, false}) {
			for &f, i in app.g_folders[:app.g_folder_count] {
				if f.root_count == 0 && f.writable == writable && ipc.fs_call(&f.files, .Open, name) == .None && f.channel.is_directory {
					add(&count, path_full(i, name), name, .Folder)
					break find
				}
			}
		}
	}
	if f, i := volume_first(); f != nil && ipc.fs_call(&f.files, .Open, TRASH_FILES) == .None {
		add(&count, path_full(i, TRASH_FILES), "trash", .Trash)
	}
	for &pin in g_pins[:g_pin_count] {
		add(&count, ui.field_text(&pin), "", .Pin)
	}
	g_side_list = {count = count, picked = min(g_side_list.picked, max(count - 1, 0)), top = g_side_list.top}
}

// Looks again if something has changed, but not all the time while somebody writes a long file. True if there may be
// something new.
places_follow :: proc "contextless" () -> (new: bool, due_us: u64) {
	for &f, i in app.g_folders[:app.g_folder_count] {
		g_places_old |= ipc.fs_changed(&f.files, &g_places_seen[i])
	}
	if !g_places_old || g_unpacks {
		return false, 0
	}
	now := ipc.now_us()
	if now < g_places_us {
		return false, g_places_us
	}
	g_places_old, g_places_us = false, now + PLACES_US
	places_read()
	return true, 0
}

// -- What is kept --

@(private="file")
g_view_text: [ini.BYTES_MOST]u8

// Not ok if there is a file that cannot be read, so it is not to be written over.
view_read :: proc "contextless" (only_pins: bool) -> bool {
	f, _ := volume_first()
	if f == nil {
		return true
	}
	error := ipc.fs_call(&f.files, .Open, VIEW_FILE)
	if error == .Not_Found {
		if only_pins {
			g_pin_count, g_chosen_count = 0, 0
		}
		return true
	}
	if error != .None || f.channel.is_directory || f.channel.size > ini.BYTES_MOST {
		return false
	}
	count: int
	if count, error = ipc.fs_load(&f.files, g_view_text[:]); error != .None {
		return false
	}
	g_pin_count, g_chosen_count = 0, 0
	r := ini.reader(string(g_view_text[:count]))
	for section, key, value in ini.next(&r) {
		switch section {
		case "pins":
			if key == "pin" && len(value) <= NAME_MOST && pin_find(value) < 0 && g_pin_count < PINS_MOST {
				g_pins[g_pin_count] = name_of(value)
				g_pin_count += 1
			}
		case "chosen":
			if len(key) <= NAME_MOST && len(value) <= NAME_MOST && g_chosen_count < CHOSEN_MOST {
				g_chosen[g_chosen_count] = {name_of(key), name_of(value)}
				g_chosen_count += 1
			}
		case "view":
			if only_pins {
				continue
			}
			switch key {
			case "preview":
				for name, shown in LOOK_NAMES {
					g_view.look = shown if name == value else g_view.look
				}
			case "places":
				if shown, ok := ini.parse_bool(value); ok {
					g_view.no_side = !shown
				}
			case "sort":
				for name, sort in SORT_NAMES {
					g_view.sort = sort if fmt.equal_fold(name, value) else g_view.sort
				}
			case "descending":
				g_view.descending = ini.parse_bool(value) or_else g_view.descending
			}
		}
	}
	return true
}

// Writes all of it. Without a volume it is only kept until the end.
view_write :: proc "contextless" () {
	f, _ := volume_first()
	if f == nil {
		return
	}
	w := ini.Writer{into = g_view_text[:ipc.FILE_BYTES - 1]} // one chunk
	ini.put(&w, "view", "preview", LOOK_NAMES[g_view.look])
	ini.put(&w, "view", "places", "false" if g_view.no_side else "true")
	ini.put(&w, "view", "sort", SORT_NAMES[g_view.sort])
	ini.put(&w, "view", "descending", "true" if g_view.descending else "false")
	for &pin in g_pins[:g_pin_count] {
		ini.put(&w, "pins", "pin", ui.field_text(&pin))
	}
	for &last in g_chosen[:g_chosen_count] {
		ini.put(&w, "chosen", ui.field_text(&last.who), ui.field_text(&last.path))
	}
	#assert(PINS_MOST * (NAME_MOST + 16) + CHOSEN_MOST * (2 * NAME_MOST + 16) + 1024 < ipc.FILE_BYTES)
	if error := file_write(&f.files, VIEW_FILE, string(w.into[:w.count])); error != .None {
		message_set("Cannot write ", VIEW_FILE, ": ", ipc.fs_error_text(error))
	}
}

// Keeps the looks. Another window may have changed the pins meanwhile, so these are read again.
view_keep :: proc "contextless" () {
	if view_read(only_pins = true) {
		view_write()
	}
}

@(private="file")
pin_find :: proc "contextless" (path: string) -> int {
	for &pin, i in g_pins[:g_pin_count] {
		if fmt.equal_fold(ui.field_text(&pin), path) {
			return i
		}
	}
	return -1
}

// Pins a folder, or takes its pin away.
pin_toggle :: proc "contextless" (path: string) {
	if !view_read(only_pins = true) {
		message_set("Cannot read ", VIEW_FILE)
		return
	}
	path := name_of(path) // it may be of a place that goes
	text := ui.field_text(&path)
	if at := pin_find(text); at >= 0 {
		copy(g_pins[at:], g_pins[at + 1:g_pin_count])
		g_pin_count -= 1
		told_text("No longer pinned: ", text)
	} else if g_pin_count == PINS_MOST {
		message_set("There is no room for more pins")
		return
	} else {
		probe: [NAME_MOST + 64]u8
		w := ini.Writer{into = probe[:]}
		if ini.put(&w, "pins", "pin", text) != .None {
			message_set("A folder with such a name cannot be pinned")
			return
		}
		g_pins[g_pin_count] = path
		g_pin_count += 1
		told_text("Pinned: ", text)
	}
	view_write()
	places_read()
}

// The picked folder, or if that is a file, the one on show.
picked_pin :: proc "contextless" () {
	path: string
	switch {
	case g.at == TOP && g.list.count > 0:
		path = path_full(int(g.shown[g.list.picked]), "")
	case g.at == TOP: return
	case g.list.count > 0 && picked_entry().is_folder:
		path = path_full(g.at, path_join(ui.field_text(&picked_entry().name)) or_else "")
	case:
		path = path_full(g.at, path_now())
	}
	if len(path) > NAME_MOST {
		message_set("The path is too long to pin it")
		return
	}
	pin_toggle(path)
}

// -- The keys --

side_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'b', 'q', 'h', keys.ESCAPE, keys.TAB, keys.LEFT: g_side_on = false
	case '\n', 'l', keys.RIGHT:                           place_open(g_side_list.picked)
	case 'd', 'B', keys.DELETE:
		if g_side_list.count > 0 && g_places[g_side_list.picked].kind == .Pin {
			pin_toggle(ui.field_text(&g_places[g_side_list.picked].path))
		} else {
			message_set("Only pins can be taken away")
		}
	case: ui.list_key(&g_side_list, key)
	}
}

place_open :: proc "contextless" (index: int) {
	if index < 0 || index >= g_side_list.count {
		return
	}
	g_side_on = false
	if g_archive_memory != nil {
		archive_leave()
	}
	path_show(ui.field_text(&g_places[index].path))
}

side_toggle :: proc "contextless" () {
	g_view.no_side = !g_view.no_side
	g_side_on = false
	view_keep()
}

// -- The picture --

// Returns the place that was clicked, or -1.
side_draw :: proc "contextless" (r: draw.Rect) -> int {
	area := ui.panel(&g_ui, r, theme.BG, theme.ACCENT if g_side_on else theme.BORDER)
	here := path_full(g.at, path_now()) if g.at != TOP else ""
	g_side_list.plain = !g_side_on
	rows, click := ui.list(&g_ui, area, &g_side_list)
	for row, index in ui.list_row(&rows) {
		row, place := row, &g_places[index]
		row.x, row.w = row.x - theme.GAP_IN, row.w + 2 * theme.GAP_IN
		sign := draw.split_left(&row, 4 * theme.GAP_IN)
		color: u32
		switch place.kind {
		case .Given:  color = theme.MUTED_HI
		case .Folder: color = theme.ACCENT
		case .Trash:  color = theme.ERR
		case .Pin:    color = theme.WARN
		}
		side := min(2 * theme.GAP_IN, sign.w, sign.h)
		draw.rounded_rect(g_ui.surface, {sign.x, sign.y + (sign.h - side) / 2, side, side}, side / 2 if place.kind == .Pin else 2, color)
		text := place.label
		path := ui.field_text(&place.path)
		if text == "" {
			text = path
			if place.kind == .Pin {
				for i := len(path) - 2; i >= 0; i -= 1 {
					if path[i] == '/' {
						text = path[i + 1:]
						break
					}
				}
			}
		}
		is_here := fmt.equal_fold(path, here)
		ui.label(&g_ui, row, text, theme.FG_HI if is_here else theme.FG if draw.contains(row, g_ui.pointer) else theme.MUTED_HI, .Tail)
		if is_here {
			draw.fill(g_ui.surface, {r.x + 1, row.y + 2, theme.BORDER_SIZE, row.h - 4}, theme.ACCENT)
		}
	}
	return g_side_list.picked if click != .None else -1
}
