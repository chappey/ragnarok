package files

import "lib:app"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:tool"
import "lib:ui"

ENTRIES_MOST :: 4096
PATH_MOST    :: ipc.PATH_BYTES_MOST
NAME_MOST    :: ipc.NAME_BYTES_MOST
TOP          :: -1 // where g_at is when the list is of the folders that were given

Name :: ui.Field // of an entry, or one that is being typed
#assert(ui.FIELD_BYTES == NAME_MOST)

Entry :: struct {
	name:      Name,
	size:      u64,
	modified:  i64, // as in ipc.Fs_Channel
	is_folder: bool,
}

g_at: int // which of the folders that were given, or TOP
g_path: [PATH_MOST]u8 // in that folder
g_path_count: int
g_entries: [ENTRIES_MOST]Entry
g_count: int
g_more: bool // there are entries that found no room
g_order: [ENTRIES_MOST]u16 // the entries in the order of the list
g_shown: [ENTRIES_MOST]u16 // those of them that pass the filter
g_list: ui.List // of g_shown
g_filter: Name
g_message: [512]u8
g_message_count: int

// Says in the status line what went wrong, until the next key.
message_set :: proc "contextless" (parts: ..string) {
	g_message_count = 0
	for part in parts {
		g_message_count += copy(g_message[g_message_count:], part)
	}
}

// Cut to the length that a name can have.
name_of :: proc "contextless" (text: string) -> (name: Name) {
	name.count = copy(name.bytes[:], text)
	return
}

picked_entry :: proc "contextless" () -> ^Entry {
	return &g_entries[g_shown[g_list.picked]]
}

path_now :: proc "contextless" () -> string {
	return string(g_path[:g_path_count])
}

// The path of something in the folder that is shown. False if no path can be that long.
path_join :: proc "contextless" (name: string) -> (path: string, ok: bool) {
	@(static) joined: [PATH_MOST]u8
	slash := 1 if g_path_count > 0 else 0
	if g_path_count + slash + len(name) > PATH_MOST {
		message_set("The path would be too long")
		return "", false
	}
	count := copy(joined[:], path_now())
	if slash > 0 {
		count += copy(joined[count:], "/")
	}
	count += copy(joined[count:], name)
	return string(joined[:count]), true
}

// As other programs name it, such as 1:/notes/a.txt.
path_full :: proc "contextless" (at: int, path: string) -> string {
	@(static) full: [2 * PATH_MOST + 32]u8
	folder := &app.g_folders[at]
	root := string(folder.root[:folder.root_count])
	return fmt.bprintf(full[:], "%i:/%s%s%s", folder.files.volume, root, "/" if root != "" && path != "" else "", path)
}

// The folders that were given are the entries, in their order and with their whole paths.
given_read :: proc "contextless" () {
	for at in 0 ..< app.g_folder_count {
		g_entries[at] = {
			name      = name_of(path_full(at, "")),
			is_folder = true,
		}
	}
	g_count = app.g_folder_count
}
#assert(app.FOLDERS_MOST <= ENTRIES_MOST)

entries_read :: proc "contextless" () {
	folder := &app.g_folders[g_at]
	if error := ipc.fs_call(&folder.files, .Open, path_now()); error != .None {
		message_set("Cannot read the folder: ", ipc.fs_error_text(error))
		return
	}
	for {
		error := ipc.fs_call(&folder.files, .Next)
		if error == .Not_Found { // the end of the listing
			return
		}
		if error != .None {
			message_set("Cannot read the folder: ", ipc.fs_error_text(error))
			return
		}
		if g_count == ENTRIES_MOST {
			g_more = true
			return
		}
		channel := folder.channel
		g_entries[g_count] = {
			name      = name_of(string(channel.name[:min(channel.name_count, NAME_MOST)])),
			size      = u64(channel.size),
			modified  = channel.modified,
			is_folder = bool(channel.is_directory),
		}
		g_count += 1
	}
}

// Reads the folder that g_at and g_path say, and picks the entry of that name,
// or else the one at that place.
folder_read :: proc "contextless" (pick: string, place := 0) {
	// A copy, as it may be of an entry that is about to be overwritten.
	kept := name_of(pick)
	g_count = 0
	g_more = false
	if g_at == TOP {
		given_read()
	} else {
		entries_read()
	}
	for i in 0 ..< g_count {
		g_order[i] = u16(i)
	}
	if g_at != TOP {
		dsa.sort(g_order[:g_count], proc "contextless" (a, b: ^u16) -> bool {
			return entry_before(&g_entries[a^], &g_entries[b^])
		})
	}
	g_list = {}
	filter_apply()
	g_list.picked = clamp(place, 0, max(g_list.count - 1, 0))
	for index in 0 ..< g_list.count {
		if ui.field_text(&g_entries[g_shown[index]].name) == ui.field_text(&kept) {
			g_list.picked = index
			break
		}
	}
}

// The same for another folder than before, or one where a filter could hide what is picked.
folder_show :: proc "contextless" (pick: string, place := 0) {
	g_filter.count = 0
	folder_read(pick, place)
}

folder_reread :: proc "contextless" () {
	kept: Name
	if g_list.count > 0 {
		kept = picked_entry().name
	}
	folder_read(ui.field_text(&kept), g_list.picked)
}

// Folders first, then by name without regard to case (of ASCII letters only).
entry_before :: proc "contextless" (a, b: ^Entry) -> bool {
	if a.is_folder != b.is_folder {
		return a.is_folder
	}
	return fmt.before_fold(ui.field_text(&a.name), ui.field_text(&b.name))
}

filter_apply :: proc "contextless" () {
	part := ui.field_text(&g_filter)
	// The picked entry stays picked if it passes.
	was := int(g_shown[g_list.picked]) if g_list.picked < g_list.count else -1
	g_list = {picked = g_list.picked}
	for index in g_order[:g_count] {
		if fmt.find_fold(ui.field_text(&g_entries[index].name), part) >= 0 {
			if int(index) == was {
				g_list.picked = g_list.count
			}
			g_shown[g_list.count] = index
			g_list.count += 1
		}
	}
	g_list.picked = clamp(g_list.picked, 0, max(g_list.count - 1, 0))
}

picked_open :: proc "contextless" () {
	if g_list.count == 0 {
		return
	}
	entry := picked_entry()
	if g_at == TOP {
		g_at = int(g_shown[g_list.picked])
		folder_show("")
		return
	}
	path, ok := path_join(ui.field_text(&entry.name))
	if !ok {
		return
	}
	if !entry.is_folder {
		file_open(path)
		return
	}
	// Stay here if it cannot be opened.
	if error := ipc.fs_call(&app.g_folders[g_at].files, .Open, path); error != .None {
		message_set("Cannot open: ", ipc.fs_error_text(error))
		return
	}
	g_path_count = copy(g_path[:], path)
	folder_show("")
}

folder_leave :: proc "contextless" () {
	if g_path_count > 0 {
		slash := g_path_count - 1
		for slash >= 0 && g_path[slash] != '/' {
			slash -= 1
		}
		left := name_of(path_now()[slash + 1:])
		g_path_count = max(slash, 0)
		folder_show(ui.field_text(&left))
	} else if g_at != TOP && app.g_folder_count > 1 {
		left := g_at
		g_at = TOP
		folder_show("", left)
	}
}

file_open :: proc "contextless" (path: string) {
	switch {
	case fmt.ends_fold(path, ".png") || fmt.ends_fold(path, ".jpg") || fmt.ends_fold(path, ".jpeg"):
		program_start("view", path)
	case fmt.ends_fold(path, ".flac") || fmt.ends_fold(path, ".wav") || fmt.ends_fold(path, ".mkv"): program_start("play", path)
	case fmt.ends_fold(path, ".wad"):                                 program_start("doom", path)
	case fmt.ends_fold(path, ".pdf") || fmt.ends_fold(path, ".epub"), fmt.ends_fold(path, ".md") || fmt.ends_fold(path, ".txt"):
		program_start("read", path)
	case fmt.ends_fold(path, ".zip"):                                 archive_open(path)
	case:                                                             program_start("edit", path)
	}
}

// Plays the picked file, or all in the picked folder.
picked_play :: proc "contextless" () {
	if g_list.count == 0 {
		return
	}
	if g_at == TOP {
		program_start("play", "", folder = true, at = int(g_shown[g_list.picked]))
	} else if path, ok := path_join(ui.field_text(&picked_entry().name)); ok {
		program_start("play", path, picked_entry().is_folder)
	}
}

// Shows the bytes of the picked file, whatever it is.
picked_inspect :: proc "contextless" () {
	if g_list.count == 0 || g_at == TOP {
		return
	}
	if picked_entry().is_folder {
		message_set("Only a file can be opened in hexedit")
	} else if path, ok := path_join(ui.field_text(&picked_entry().name)); ok {
		program_start("hexedit", path)
	}
}

picked_read :: proc "contextless" () {
	if g_list.count == 0 || g_at == TOP {
		return
	}
	if picked_entry().is_folder {
		message_set("Only a file can be read")
	} else if path, ok := path_join(ui.field_text(&picked_entry().name)); ok {
		program_start("read", path)
	}
}

// Opens the picked file to change it, whatever Enter does with it.
picked_edit :: proc "contextless" () {
	if g_list.count == 0 || g_at == TOP || picked_entry().is_folder {
		message_set("Only a file can be edited")
	} else if path, ok := path_join(ui.field_text(&picked_entry().name)); ok {
		program_start("sketch" if fmt.ends_fold(path, ".png") else "edit", path)
	}
}

// Opens an app with a file or folder in the one that is shown, or in another that was given. An app that also wants a
// folder, as `doom` does for saved games and `view` for the next picture, gets the one that the file is in.
program_start :: proc "contextless" (program, path: string, folder := false, at := g_at) {
	entry := tool.app_find(program)
	grants := entry.grants - {.Clipboard} // which we do not have ourselves
	ipc.run_begin(grants if app.g_sound != nil else grants - {.Audio})
	ipc.run_add(program)
	files := &app.g_folders[at].files
	fits := ipc.run_give(files, path, folder, entry.reads)
	if len(entry.args) > 1 && entry.args[1].type == .Folder {
		slash := len(path)
		for slash > 0 && path[slash - 1] != '/' {
			slash -= 1
		}
		fits &&= ipc.run_give(files, path[:max(slash - 1, 0)], true)
	}
	if entry.makes != "" {
		first: ^app.Folder
		for &f in app.g_folders[:app.g_folder_count] {
			if f.writable && f.root_count == 0 && (first == nil || f.volume < first.volume) {
				first = &f
			}
		}
		fits &&= first == nil || ipc.run_give_made(&first.files, entry.makes)
	}
	if !fits {
		message_set("The path is too long")
		return
	}
	ipc.run_end()
	if error := ipc.request(.Run); error != .None {
		// The general words for .Refused are about files.
		why := "not allowed to start programs (run --launch)" if error == .Refused else ipc.fs_error_text(error)
		message_set("Cannot start ", program, ": ", why)
	}
}

change_allowed :: proc "contextless" () -> bool {
	if g_at == TOP {
		message_set("Open a folder first")
		return false
	}
	if !app.g_folders[g_at].files.writable {
		message_set("This folder can only be read")
		return false
	}
	return true
}

// False, with the reason in the status line, if that cannot be the name of anything.
name_usable :: proc "contextless" (name: string) -> bool {
	if ipc.has(name, '/') {
		message_set("A name cannot have a slash")
		return false
	}
	return name != "" && name != "." && name != ".."
}

// Does one of the three changes to what is in the folder shown. False, and why, if it cannot.
folder_change :: proc "contextless" (op: ipc.Fs_Op, entry, name, failed: string) -> bool {
	path := path_join(entry) or_return
	error := ipc.fs_call(&app.g_folders[g_at].files, op, path, name)
	if error != .None {
		message_set(failed, ipc.fs_error_text(error))
	}
	return error == .None
}

folder_make :: proc "contextless" () {
	name := ui.field_text(&g_input)
	if name_usable(name) && folder_change(.Make_Directory, name, "", "Cannot make it: ") {
		folder_show(name)
	}
}

// An empty file. One that is there stays: Create would replace it.
file_make :: proc "contextless" () {
	name := ui.field_text(&g_input)
	if !name_usable(name) {
		return
	}
	path, ok := path_join(name)
	if !ok {
		return
	}
	files := &app.g_folders[g_at].files
	error := ipc.fs_call(files, .Open, path)
	if error == .None {
		error = .Exists
	} else if error == .Not_Found {
		error = ipc.fs_call(files, .Create, path)
		if error == .None {
			files.channel.count = 0
			error = ipc.fs_call(files, .Write)
			end := ipc.fs_call(files, .Keep if error == .None else .Forget)
			error = end if error == .None else error
		}
	}
	if error != .None {
		message_set("Cannot make it: ", ipc.fs_error_text(error))
		return
	}
	folder_show(name)
}

picked_rename :: proc "contextless" () {
	name := ui.field_text(&g_input)
	old := ui.field_text(&picked_entry().name)
	if name != old && name_usable(name) && folder_change(.Rename, old, name, "Cannot rename: ") {
		folder_show(name)
	}
}

picked_remove :: proc "contextless" () {
	if folder_change(.Remove, ui.field_text(&picked_entry().name), "", "Cannot remove: ") {
		folder_reread()
	}
}
