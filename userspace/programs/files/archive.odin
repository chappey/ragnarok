package files

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:opener"
import "lib:theme"
import "lib:ui"
import "lib:zip"

/*
What is in a ZIP archive. Only its list of files is read here. The tool `unzip` unpacks it, as a program of its own
that has the archive and one new folder, and nothing else. Services 7.10, Security 3.12
*/

ARCHIVE_BYTES :: 4 << 20 // our choice: of its list of files, as for unzip
FOLDERS_TRIED :: 99 // our choice: for a name that is not taken
MEMORY_BYTES  :: ARCHIVE_BYTES + size_of([zip.ENTRIES_MOST]u32)

g_archive: zip.Archive
g_archive_memory: [^]u8 // nil: none is shown
g_archive_name: Name // in the folder that is shown
g_archive_rows: ^[zip.ENTRIES_MOST]u32 // where each entry is in the list
g_archive_bytes: u64 // of all files in it
g_archive_list: ui.List
g_unpack_name: Name // the new folder
g_unpacked: int // entries so far
g_unpacks: bool // `unzip` runs
g_unpack_stopped: bool

archive_open :: proc "contextless" (path: string) {
	f := &app.g_folders[g.at].files
	if error := ipc.fs_call(f, .Open, path); error != .None {
		message_set("Cannot open: ", ipc.fs_error_text(error))
		return
	}
	size := f.channel.size
	memory := ipc.memory_new(MEMORY_BYTES)
	about, error := zip.open(&g_archive, size, archive_read, f, memory[:ARCHIVE_BYTES])
	if error != .None {
		message_set("Cannot look into it: ", zip.error_text(error), ": " if about != "" else "", about)
		ipc.memory_free(memory, MEMORY_BYTES)
		return
	}
	g_archive_memory = memory
	g_archive_rows = (^[zip.ENTRIES_MOST]u32)(memory[ARCHIVE_BYTES:])
	g_archive_name = name_of(picked_entry().name)
	g_archive_list = {count = g_archive.entries}
	g_archive_bytes = 0
	at := 0
	for i in 0 ..< g_archive.entries {
		g_archive_rows[i] = u32(at)
		entry, _ := zip.entry_next(&g_archive, &at)
		g_archive_bytes += entry.size
	}
}

archive_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	f := (^ipc.Files)(user_ptr)
	for done := 0; done < len(into); {
		data, error := ipc.fs_read(f, offset + u64(done), min(len(into) - done, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			return false
		}
		done += copy(into[done:], data)
	}
	return true
}

archive_leave :: proc "contextless" () {
	ipc.memory_free(g_archive_memory, MEMORY_BYTES)
	g_archive_memory = nil
}

archive_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'h', keys.LEFT, keys.BACKSPACE, keys.ESCAPE: archive_leave()
	case 'x':                                         unpack_ask()
	case 'q':                                         ipc.exit()
	}
}

// Finds a name for the new folder: that of the archive, or with a number behind it if there is one already.
unpack_ask :: proc "contextless" () {
	if !change_allowed() {
		return
	}
	name := ui.field_text(&g_archive_name)
	name = name[:len(name) - len(".zip")]
	if name == "" {
		name = "unpacked"
	}
	for number in 1 ..= FOLDERS_TRIED {
		text: [ipc.NAME_BYTES_MOST]u8
		g_unpack_name = name_of(name if number == 1 else fmt.bprintf(text[:], "%s-%i", ipc.name_cut(name, ipc.NAME_UNITS_MOST - 8), number))
		path, ok := path_join(ui.field_text(&g_unpack_name))
		if !ok {
			return
		}
		if ipc.fs_call(&app.g_folders[g.at].files, .Open, path) == .Not_Found {
			g_mode = .Unpack
			return
		}
	}
	message_set("There are too many folders with that name")
}

unpack_begin :: proc "contextless" () {
	f := &app.g_folders[g.at].files
	ipc.run_begin({.Pipes})
	ipc.run_add("tools")
	ipc.run_add("unzip")
	path, ok := path_join(ui.field_text(&g_archive_name))
	ok = ok && ipc.run_give(f, path, read_only = true)
	if ok {
		path, ok = path_join(ui.field_text(&g_unpack_name))
		ok = ok && ipc.run_give(f, path, folder = true)
	}
	if !ok {
		message_set("The path is too long")
		return
	}
	ipc.run_end()
	if !folder_change(.Make_Directory, ui.field_text(&g_unpack_name), "", "Cannot make the folder: ") {
		return
	}
	if wrong := opener.refusal("unzip", ipc.request(.Run)); wrong != "" {
		message_set(wrong)
		folder_change(.Remove, ui.field_text(&g_unpack_name), "", "Cannot remove: ")
		return
	}
	app.g_awaited = ipc.g_start.request.id
	g_unpacks, g_unpacked, g_unpack_stopped = true, 0, false
}

unpack_stop :: proc "contextless" () {
	ipc.g_start.request.id = app.g_awaited
	if app.g_awaited != 0 && ipc.request(.Stop) == .None {
		g_unpack_stopped = true
	}
}

// Counts the names that come from `unzip`, and ends it all when that has ended. True if there is something new.
unpack_follow :: proc "contextless" () -> (new: bool) {
	if !g_unpacks {
		return false
	}
	for app.g_drain.pipe != nil {
		data, ok := ipc.pipe_look(&app.g_drain)
		if !ok || len(data) == 0 {
			break
		}
		for c in data {
			g_unpacked += 1 if c == '\n' else 0
		}
		ipc.pipe_take(&app.g_drain, len(data))
		new = true
	}
	if app.g_awaited != 0 {
		return
	}
	ipc.pipe_close(&app.g_feed)
	ipc.pipe_close(&app.g_drain)
	g_unpacks = false
	name := g_unpack_name
	if app.g_trouble_count > 0 || g_unpack_stopped {
		// Goes only if it is empty, as it is if something was wrong with the archive.
		if path, ok := path_join(ui.field_text(&name)); ok {
			ipc.fs_call(&app.g_folders[g.at].files, .Remove, path)
		}
		if g_unpack_stopped {
			message_set("Stopped")
		}
		folder_reread()
		return true
	}
	ipc.window_note("Unpacked into ", ui.field_text(&name))
	archive_leave()
	folder_show(ui.field_text(&name))
	return true
}

// -- The picture --

archive_draw :: proc "contextless" (area: ^draw.Rect) {
	head := ui.line_take(&g_ui, area)
	rows, _ := ui.list(&g_ui, area^, &g_archive_list)
	for row, index in ui.list_row(&rows) {
		at := int(g_archive_rows[index])
		entry, _ := zip.entry_next(&g_archive, &at)
		line := row
		packed, size := archive_columns(&line)
		if !entry.is_folder {
			text: [fmt.SIZE_BYTES]u8
			ui.label(&g_ui, packed, fmt.size_text(text[:], entry.packed_size), theme.MUTED_HI, .Right)
			ui.label(&g_ui, size, fmt.size_text(text[:], entry.size), theme.MUTED_HI, .Right)
			ui.label(&g_ui, line, entry.name)
			continue
		}
		line.w = min(line.w, ui.columns(&g_ui, ui.text_columns(entry.name) + 1))
		ui.label(&g_ui, draw.split_right(&line, g_ui.text.width), "/", theme.ACCENT)
		ui.label(&g_ui, line, entry.name, theme.ACCENT)
	}
	head = {rows.area.x + theme.PADDING, head.y, max(rows.area.w - 2 * theme.PADDING, 0), head.h}
	packed, size := archive_columns(&head)
	ui.label(&g_ui, head, "In the archive", theme.MUTED_HI)
	ui.label(&g_ui, packed, "Packed", theme.MUTED_HI, .Right)
	ui.label(&g_ui, size, "Size", theme.MUTED_HI, .Right)
}

archive_columns :: proc "contextless" (row: ^draw.Rect) -> (packed, size: draw.Rect) {
	if row.w >= ui.columns(&g_ui, NAME_LEAST + SIZE_WIDTH) {
		size = draw.split_right(row, ui.columns(&g_ui, SIZE_WIDTH))
	}
	if row.w >= ui.columns(&g_ui, NAME_LEAST + SIZE_WIDTH) {
		packed = draw.split_right(row, ui.columns(&g_ui, SIZE_WIDTH))
	}
	return
}

unpack_draw :: proc "contextless" (area: draw.Rect) {
	part, whole := u64(min(g_unpacked, g_archive.entries)), u64(g_archive.entries)
	about: ui.Phrase
	ui.phrase_number(&about, part)
	ui.phrase_add(&about, " of ")
	ui.phrase_number(&about, whole)
	progress_draw(area, "Unpacking", ui.field_text(&g_archive_name), ui.phrase_text(&about), part, whole)
}

archive_status_draw :: proc "contextless" (r: draw.Rect) {
	rest := r
	text: ui.Phrase
	if g_unpacks {
		ui.label(&g_ui, r, "Unpacking ...  Escape stops", theme.MUTED_HI)
		return
	}
	ui.phrase_number(&text, u64(g_archive_list.picked + 1 if g_archive_list.count > 0 else 0))
	ui.phrase_add(&text, "/")
	ui.phrase_number(&text, u64(g_archive_list.count))
	ui.phrase_add(&text, " entries, ")
	size_add(&text, g_archive_bytes)
	ui.label_next(&g_ui, &rest, ui.phrase_text(&text), theme.MUTED_HI)
	ui.label(&g_ui, rest, "  h back  q quit" if is_alone() else "  x unpack  h back", theme.MUTED_HI, .Right)
}
