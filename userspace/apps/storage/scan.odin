package storage

import "lib:dsa"
import "lib:ipc"
import "lib:strings"
import "lib:system/launch"
import "lib:ui"
import "lib:ui/app"

/*
Lists folders, one after another, as a connection has only one open: every folder once for the table, and the one that
is shown once more for its files, of which only the sums are kept otherwise.
*/

PATH_MOST    :: ipc.PATH_BYTES_MOST
NAME_MOST    :: ipc.NAME_BYTES_MOST
FILES_MOST   :: 4096 // our choice: the largest ones of a folder are shown
ENTRIES_MOST :: 1 << 20 // our choice: in one folder, as a damaged one may have no end

File :: struct {
	name:       [NAME_MOST]u8,
	name_count: int,
	size:       u64,
	kind:       Kind,
}

g_open := NONE // the folder that is shown, or NONE: a list of those that were given
g_files: []File // in it. See table_fit
g_file_count: int
g_least: int // the smallest of them, once there is no more room
g_others: int // files that found none
g_others_size: u64
g_files_due: bool // the files of g_open are still to be listed

// What is in the list: the number of a folder, or FOLDERS_MOST and the number of a file.
Row :: i32
g_rows: []Row
g_list: ui.List // of g_rows
g_followed := Row(NONE) // the picked row, which stays so wherever it goes; NONE: the place in the list stays

Listing :: struct {
	folder:  int,
	scans:   bool, // for the table
	shows:   bool, // for g_files
	files:   int,
	size:    u64,
	kinds:   Kind_Sizes,
	entries: int,
}
g_listing := Listing{folder = NONE}

g_return: [PATH_MOST]u8 // the way back to the folder that was shown before all was read anew
g_return_at, g_return_count: int

g_wanted: [KEPT_NAME_BYTES]u8 // how the name of a file begins that is to be picked once the files are there
g_wanted_count: int

work_is_left :: proc "contextless" () -> bool {
	return g_listing.folder != NONE || g_files_due || tree_next() != NONE
}

// Goes on until that time. True if the files that are shown are complete now.
work :: proc "contextless" (until_us: u64) -> (shown: bool) {
	for work_is_left() && ipc.now_us() < until_us {
		if g_listing.folder == NONE {
			shown |= listing_begin()
		} else {
			shown |= listing_step()
		}
	}
	return
}

scan_begin :: proc "contextless" () {
	g_return_at, g_return_count = 0, 0
	given := NONE
	if g_open != NONE {
		g_return_count = len(folder_path(g_open, &g_return))
		given = int(g_folders[g_open].given)
	}
	g_listing.folder = NONE
	tree_clear(app.g_folder_count)
	rooms_read()
	marks_read()
	g_kept_count, g_trash_new = 0, {}
	folder_show(given)
}

g_rooms: [app.FOLDERS_MOST]ipc.Fs_Room // `total` 0: it was not given as a whole, or nothing can be put there

rooms_read :: proc "contextless" () {
	for &f, i in app.g_folders[:app.g_folder_count] {
		g_rooms[i], _ = ipc.fs_room(&f.files)
	}
}

files_of :: proc "contextless" (folder: int) -> ^ipc.Files {
	return &app.g_folders[g_folders[folder].given].files
}

listing_begin :: proc "contextless" () -> (shown: bool) {
	at := g_open if g_files_due else tree_next()
	f := &g_folders[at]
	g_listing = {folder = at, scans = !f.is_listed, shows = g_files_due}
	f.is_listed, g_files_due = true, false
	path: [PATH_MOST]u8
	files := files_of(at)
	error := ipc.fs_call(files, .Open, folder_path(at, &path))
	if error == .None && !files.channel.is_directory {
		error = .Not_Found
	}
	return listing_end(error) if error != .None else false
}

listing_step :: proc "contextless" () -> (shown: bool) {
	l := &g_listing
	files := files_of(l.folder)
	error := ipc.fs_call(files, .Next)
	if error == .Not_Found {
		return listing_end(.None)
	}
	if l.entries += 1; error == .None && l.entries > ENTRIES_MOST {
		error = .Broken
	}
	if error != .None {
		return listing_end(error)
	}
	c := files.channel
	name := string(c.name[:min(c.name_count, NAME_MOST)])
	if c.is_directory {
		if l.scans {
			folder_add(l.folder, name)
		}
		return false
	}
	l.files += 1
	l.size = size_add(l.size, c.size)
	kind := kind_of(name)
	l.kinds[kind] = size_add(l.kinds[kind], c.size)
	if l.scans {
		kept_add(l.folder, name, kind, c.size)
	}
	if l.shows {
		file_add(name, kind, c.size)
	}
	return false
}

listing_end :: proc "contextless" (error: ipc.Fs_Error) -> (shown: bool) {
	l := &g_listing
	if error != .None && l.scans {
		missed_add(l.folder)
	}
	if error == .None || l.scans { // else what it was before is nearer to the truth
		files_set(l.folder, l.files, l.size)
		g_kinds[l.folder] = l.kinds
	}
	if error != .None && l.shows {
		message_set("Cannot read the folder: ", ipc.fs_error_text(error))
	}
	l.folder = NONE
	if l.shows && g_return_at < g_return_count {
		return_step()
	}
	return l.shows
}

// Opens the next folder on the way back, if it is still there.
return_step :: proc "contextless" () {
	rest := string(g_return[g_return_at:g_return_count])
	name, _ := ipc.path_next(&rest)
	g_return_at = g_return_count - len(rest)
	first, end := folders_in(g_open)
	for at in first ..< end {
		if folder_name(at) == name {
			folder_show(at)
			return
		}
	}
	g_return_at = g_return_count
}

file_add :: proc "contextless" (name: string, kind: Kind, size: u64) {
	at := g_file_count
	if at == FILES_MOST {
		at = g_least
		g_others += 1
		g_others_size = size_add(g_others_size, min(size, g_files[at].size))
		if size <= g_files[at].size {
			return
		}
	} else {
		table_fit(&g_files, at)
		g_file_count += 1
	}
	f := &g_files[at]
	f.name_count, f.size, f.kind = copy(f.name[:], name), size, kind
	if g_file_count == FILES_MOST {
		g_least = 0
		for &file, i in g_files[:g_file_count] {
			if file.size < g_files[g_least].size {
				g_least = i
			}
		}
	}
}

// Shows another folder. Its folders are known if it was listed before; its files come later.
folder_show :: proc "contextless" (at: int, followed := NONE) {
	if g_listing.shows && !g_listing.scans {
		g_listing.folder = NONE // nobody looks at that one any more
	}
	g_listing.shows = false
	g_open, g_files_due = at, at != NONE
	g_file_count, g_others, g_others_size = 0, 0, 0
	g_list, g_followed, g_wanted_count = {}, Row(followed), 0
	rows_build()
}

// The same for the user, who may go to where something has changed since all was read.
folder_go :: proc "contextless" (at: int, followed := NONE) {
	g_return_at = g_return_count
	folder_show(at, followed)
	if trash_is_new(at) {
		scan_begin()
	}
}

// -- The list --

row_size :: proc "contextless" (row: Row) -> u64 {
	return g_folders[row].size if row < FOLDERS_MOST else g_files[row - FOLDERS_MOST].size
}

row_name :: proc "contextless" (row: Row) -> string {
	if row < FOLDERS_MOST {
		return folder_name(int(row))
	}
	return file_name(int(row - FOLDERS_MOST))
}

file_name :: proc "contextless" (at: int) -> string {
	f := &g_files[at]
	return string(f.name[:f.name_count])
}

// The largest first, then folders before files, then by name.
row_before :: proc "contextless" (a, b: ^Row) -> bool {
	if x, y := row_size(a^), row_size(b^); x != y {
		return x > y
	}
	if (a^ < FOLDERS_MOST) != (b^ < FOLDERS_MOST) {
		return a^ < b^
	}
	x, y := row_name(a^), row_name(b^)
	if strings.before_fold(x, y) || strings.before_fold(y, x) {
		return strings.before_fold(x, y)
	}
	return a^ < b^
}

// Puts what is known now in order.
rows_build :: proc "contextless" () {
	first, end := 0, app.g_folder_count
	if g_open != NONE {
		first, end = folders_in(g_open)
	}
	table_fit(&g_rows, end - first + g_file_count)
	count := 0
	for at in first ..< end {
		if !g_folders[at].is_removed {
			g_rows[count] = Row(at)
			count += 1
		}
	}
	for i in 0 ..< g_file_count {
		g_rows[count] = Row(FOLDERS_MOST + i)
		count += 1
	}
	dsa.sort(g_rows[:count], row_before)
	map_forget()
	if g_wanted_count > 0 && !g_files_due && !g_listing.shows {
		for i in 0 ..< g_file_count {
			if strings.starts_fold(file_name(i), string(g_wanted[:g_wanted_count])) {
				g_followed = Row(FOLDERS_MOST + i)
				break
			}
		}
		g_wanted_count = 0
	}
	g_list = {count = count, picked = clamp(g_list.picked, 0, max(count - 1, 0)), top = g_list.top}
	if g_followed != NONE {
		for row, i in g_rows[:count] {
			if row == g_followed {
				g_list.picked = i
				break
			}
		}
	}
}

// After the user has moved. The top of the list stays picked while others come up there.
row_follow :: proc "contextless" () {
	g_followed = g_rows[g_list.picked] if g_list.picked > 0 && g_list.picked < g_list.count else NONE
}

// -- What the user does --

row_open :: proc "contextless" () {
	if g_list.count == 0 {
		return
	}
	row := g_rows[g_list.picked]
	if row >= FOLDERS_MOST {
		message_set("That is a file")
		return
	}
	folder_go(int(row))
}

// Goes to what was clicked on the map: into the innermost folder there, or to a file of this one.
tile_open :: proc "contextless" (at: int) {
	t := g_tiles[at]
	switch t.what {
	case .Folder:
		folder_go(int(t.at))
		return
	case .Small:
		if t.depth == 0 {
			message_set("Too small for the map: t lists them")
			return
		}
	case .File:
		for row, i in g_rows[:g_list.count] {
			if row == FOLDERS_MOST + t.at {
				g_list.picked = i
				row_follow()
			}
		}
	case .Kept, .Rest, .Moved:
	}
	if t.depth > 0 {
		folder_go(int(t.folder))
		if t.what == .Kept {
			g_wanted_count = copy(g_wanted[:], kept_name(&g_kept[t.at]))
		}
	}
}

// Opens the picked folder in `files`, or the one that the picked file is in.
folder_start :: proc "contextless" () {
	at := g_open
	if g_list.count > 0 && g_rows[g_list.picked] < FOLDERS_MOST {
		at = int(g_rows[g_list.picked])
	}
	if at == NONE {
		return
	}
	path: [PATH_MOST]u8
	if wrong := launch.start("files", files_of(at), folder_path(at, &path), folder = true); wrong != "" {
		message_set(wrong)
	}
}

folder_leave :: proc "contextless" () {
	if g_open == NONE || (g_folders[g_open].parent == NONE && app.g_folder_count == 1) {
		return
	}
	folder_go(int(g_folders[g_open].parent), g_open)
}

// How the picked row can be deleted, or None and why not. With `for_good` nothing goes to the trash.
row_removable :: proc "contextless" (for_good := false) -> Asks {
	if g_open == NONE {
		message_set("Open a folder first")
		return .None
	}
	if g_list.count == 0 {
		return .None
	}
	row := g_rows[g_list.picked]
	switch {
	case !files_of(g_open).writable:
		message_set("This folder can only be read")
		return .None
	case work_is_left():
		message_set("Wait until all is read")
		return .None
	case g_folders[g_open].parent == NONE && in_trash(row_name(row)):
		message_set("That is the trash, which files empties")
		return .None
	case !for_good && trash_there(): return .Trash
	case row < FOLDERS_MOST && !folder_is_empty(int(row)):
		message_set("Only empty folders can be deleted for good")
		return .None
	}
	return .Delete
}

// Deletes the picked row in that way, and corrects the sums of all that it was in.
row_remove :: proc "contextless" (how: Asks) {
	row := g_rows[g_list.picked]
	name := row_name(row)
	files := files_of(g_open)
	folder: [PATH_MOST]u8
	@(static) path: Path
	above := folder_path(g_open, &folder)
	if !path_set(&path, above, "/" if above != "" else "", name) {
		return
	}
	if how == .Trash {
		if !trash_put(files, path_text(&path), name) {
			return
		}
	} else if error := ipc.fs_call(files, .Remove, path_text(&path)); error != .None {
		message_set("Cannot delete it: ", ipc.fs_error_text(error))
		return
	} else if strings.equal_fold(above, TRASH_FILES) && app.g_folders[g_folders[g_open].given].root_count == 0 {
		trash_note_remove(files, name)
	}
	count, size, missed := 1, row_size(row), 0
	if row < FOLDERS_MOST {
		f := &g_folders[row]
		f.is_removed = true
		count, missed = f.files, f.missed
		sums_change(g_open, count, size, missed, -1)
	} else {
		f := &g_folders[g_open]
		file := &g_files[row - FOLDERS_MOST]
		kept_remove(g_open, name)
		g_kinds[g_open][file.kind] -= min(size, g_kinds[g_open][file.kind])
		files_set(g_open, f.own_files - 1, f.own_size - min(size, f.own_size))
		g_file_count -= 1
		file^ = g_files[g_file_count]
	}
	if how == .Trash {
		trash_count(int(g_folders[g_open].given), count, size, missed)
	}
	g_followed = NONE // the next one comes to its place
	rooms_read()
	rows_build()
}