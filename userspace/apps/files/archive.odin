package files

import "lib:compress/zip"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:system/launch"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
What is in an archive. Of a ZIP file only the list of files is read here, and of a tar archive, which has none, nothing: the
tool `tar` lists it. That and `unzip` unpack them, as programs of their own that have the archive and one new folder, and
nothing else. [doc:services/07-tools#7] (7.10, 7.15) and [doc:services/23-files#23] (23.5), [doc:security#3] (3.12)
*/

ARCHIVE_BYTES :: 4 << 20 // our choice: of its list of files, as for unzip
FOLDERS_TRIED :: 99 // our choice: for a name that is not taken
TAR_NAME_AT   :: 14 // in a line of `tar t`, behind the size
MEMORY_BYTES  :: ARCHIVE_BYTES + size_of([zip.ENTRIES_MOST]u32)
NO_MEMORY     :: "There is not enough memory to look into it"

g_archive: zip.Archive
g_archive_memory: [^]u8 // nil: none is shown
g_archive_name: Name // in the folder that is shown
g_archive_rows: ^[zip.ENTRIES_MOST]u32 // where each entry is in the list
g_archive_bytes: u64 // of all files in it
g_archive_list: ui.List
g_archive_text: int // bytes of the list that `tar` has put out so far. It is at the front of the memory
g_unpack_name: Name // the new folder
g_unpacked: int // entries so far
g_unpacks: bool // `unzip` or `tar` runs
g_unpack_lists: bool // and only lists what is in it
g_unpack_failed: bool
g_unpack_stopped: bool

archive_open :: proc "contextless" (path: string) {
	if kind, _ := launch.archive_of(picked_entry().name); kind == .Tar {
		tar_open(path)
		return
	}
	f := &app.g_folders[g.at].files
	if error := ipc.fs_call(f, .Open, path); error != .None {
		message_set("Cannot open: ", error_text(error))
		return
	}
	size := f.channel.size
	memory, short := ipc.memory_try(MEMORY_BYTES)
	if short != .None {
		message_set(NO_MEMORY)
		return
	}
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
	g_archive_bytes, g_archive_text = 0, 0
	at := 0
	for i in 0 ..< g_archive.entries {
		g_archive_rows[i] = u32(at)
		entry, _ := zip.entry_next(&g_archive, &at)
		g_archive_bytes += entry.size
	}
}

// Has `tar` list what is in it. That comes in unpack_follow.
tar_open :: proc "contextless" (path: string) {
	memory, short := ipc.memory_try(MEMORY_BYTES)
	if short != .None {
		message_set(NO_MEMORY)
		return
	}
	runs := false
	defer if !runs {
		ipc.memory_free(memory, MEMORY_BYTES)
	}
	ipc.run_begin({.Pipes})
	ipc.run_add("tools")
	ipc.run_add("tar")
	ipc.run_add("t")
	if !ipc.run_give(&app.g_folders[g.at].files, path, read_only = true) {
		message_set("The path is too long")
		return
	}
	ipc.run_end()
	if wrong := launch.refusal("tar", ipc.request(.Run)); wrong != "" {
		message_set(wrong)
		return
	}
	runs = true
	app.g_awaited = ipc.g_start.request.id
	g_archive_memory = memory
	g_archive_rows = (^[zip.ENTRIES_MOST]u32)(g_archive_memory[ARCHIVE_BYTES:])
	g_archive_name = name_of(picked_entry().name)
	g_archive_list = {}
	g_archive.entries, g_archive_bytes, g_archive_text = 0, 0, 0
	g_unpacks, g_unpack_lists, g_unpack_failed, g_unpack_stopped = true, true, false, false
}

// Keeps the lines that came, each with a size and a name. False if there is no more room.
tar_lines_take :: proc "contextless" (data: []u8) -> bool {
	for c in data {
		if g_archive.entries == zip.ENTRIES_MOST || g_archive_text == ARCHIVE_BYTES {
			return false
		}
		g_archive_memory[g_archive_text] = c
		g_archive_text += 1
		if c == '\n' {
			g_archive.entries += 1
			g_archive_bytes += archive_entry(g_archive.entries - 1).size
			if g_archive.entries < zip.ENTRIES_MOST {
				g_archive_rows[g_archive.entries] = u32(g_archive_text)
			}
		}
	}
	return true
}

archive_entry :: proc "contextless" (index: int) -> (e: zip.Entry) {
	at := int(g_archive_rows[index])
	if g_archive_text == 0 {
		e, _ = zip.entry_next(&g_archive, &at)
		return
	}
	end := at
	for end < g_archive_text && g_archive_memory[end] != '\n' {
		end += 1
	}
	line := string(g_archive_memory[at:end])
	if len(line) <= TAR_NAME_AT {
		return
	}
	for c in transmute([]u8)line[:TAR_NAME_AT] {
		if c >= '0' && c <= '9' {
			e.size = e.size * 10 + u64(c - '0')
		}
	}
	e.name = line[TAR_NAME_AT:]
	if e.name != "" && e.name[len(e.name) - 1] == '/' {
		e.name, e.is_folder = e.name[:len(e.name) - 1], true
	}
	return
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
	_, ending := launch.archive_of(name)
	name = name[:len(name) - len(ending)]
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
	is_tar := g_archive_text > 0
	ipc.run_add("tar" if is_tar else "unzip")
	if is_tar {
		ipc.run_add("x")
	}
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
	if wrong := launch.refusal("tar" if is_tar else "unzip", ipc.request(.Run)); wrong != "" {
		message_set(wrong)
		folder_change(.Remove, ui.field_text(&g_unpack_name), "", "Cannot remove: ")
		return
	}
	app.g_awaited = ipc.g_start.request.id
	g_unpacks, g_unpacked, g_unpack_stopped = true, 0, false
	g_unpack_lists, g_unpack_failed = false, false
}

unpack_stop :: proc "contextless" () {
	ipc.g_start.request.id = app.g_awaited
	if app.g_awaited != 0 && ipc.request(.Stop) == .None {
		g_unpack_stopped = true
	}
}

// Counts the names that come from `unzip` or `tar`, or keeps them for the list, and ends it all when that has ended. True if
// there is something new.
unpack_follow :: proc "contextless" () -> (new: bool) {
	if !g_unpacks {
		return false
	}
	for app.g_drain.pipe != nil {
		data, ok := ipc.pipe_look(&app.g_drain)
		if !ok || len(data) == 0 {
			break
		}
		if g_unpack_lists {
			if !g_unpack_stopped && !tar_lines_take(data) {
				message_set("There is too much in it to list. The prompt can unpack it: tar x")
				g_unpack_failed = true
				unpack_stop()
			}
		} else {
			for c in data {
				g_unpacked += 1 if c == '\n' else 0
			}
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
	failed := g_unpack_failed || app.g_trouble_count > 0 || g_unpack_stopped
	if g_unpack_lists {
		g_unpack_lists = false
		g_archive_list = {count = g_archive.entries}
		if failed || g_archive.entries == 0 {
			archive_leave()
			if g_unpack_stopped && !g_unpack_failed {
				message_set("Stopped")
			} else if !failed {
				message_set("There is nothing in it")
			}
		}
		return true
	}
	name := g_unpack_name
	if failed {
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
		entry := archive_entry(index)
		line := row
		packed, size := archive_columns(&line)
		if !entry.is_folder {
			text: [fmt.SIZE_BYTES]u8
			if g_archive_text == 0 { // a tar archive is packed as a whole
				ui.label(&g_ui, packed, fmt.size_text(text[:], entry.packed_size), theme.MUTED_HI, .Right)
			}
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
	ui.label(&g_ui, packed, "Packed" if g_archive_text == 0 && !g_unpack_lists else "", theme.MUTED_HI, .Right)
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
	if g_unpack_lists {
		found: ui.Phrase
		ui.phrase_number(&found, u64(g_archive.entries))
		ui.phrase_add(&found, " entries so far")
		progress_draw(area, "Reading", ui.field_text(&g_archive_name), ui.phrase_text(&found), 0, 0)
		return
	}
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
		ui.label(&g_ui, r, "Reading ...  Escape stops" if g_unpack_lists else "Unpacking ...  Escape stops", theme.MUTED_HI)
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
