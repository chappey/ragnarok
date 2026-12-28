package files

import "lib:draw"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:system/launch"
import "lib:ui"
import "lib:ui/app"

ENTRIES_MOST :: 4096
PATH_MOST    :: ipc.PATH_BYTES_MOST
NAME_MOST    :: ipc.NAME_BYTES_MOST
TOP          :: -1 // where g.at is when the list is of the folders that were given

Name :: ui.Field // of an entry, or one that is being typed
#assert(ui.FIELD_BYTES == NAME_MOST)

Entry :: struct {
	name:      string, // in the `names` of its pane
	size:      u64,
	modified:  i64, // as in ipc.Fs_Channel
	is_folder: bool,
}

// One folder on show. There are two if the window is split.
Pane :: struct {
	at:         int, // which of the folders that were given, or TOP
	path:       [PATH_MOST]u8, // in that folder
	path_count: int,
	entries:    ^[ENTRIES_MOST]Entry, // nil for the second one until the window is split
	names:      ipc.Names,
	count:      int,
	more:       bool, // there are entries that found no room
	error:      ipc.Fs_Error, // why it could not be read, or not all of it, until it is read again
	reads:      bool, // it is being read
	waits:      bool, // that was given up, and is done again once the volume responds
	kept:       Name, // what was picked before that
	order:      [ENTRIES_MOST]u16, // the entries in the order of the list
	shown:      [ENTRIES_MOST]u16, // those of them that pass the filter
	list:       ui.List, // of `shown`
	filter:     Name,
	marks:      [ENTRIES_MOST]bool, // of `entries`
	mark_count: int,
	anchor:     int, // the row that Shift goes from
	seen:       u64, // for ipc.fs_changed
	tiles:      bool, // pictures, and not a list
	sort:       Sort,
	descending: bool,
	area:       draw.Rect, // in the last picture
}

g_panes: [2]Pane
g_pane: int // the one that the keys go to
g_split: bool
g: ^Pane // that one, but for a moment while the other is drawn or copied into
g_message: [512]u8
g_message_count: int

entries_new :: proc "contextless" () -> ^[ENTRIES_MOST]Entry {
	return (^[ENTRIES_MOST]Entry)(ipc.memory_new(ENTRIES_MOST * size_of(Entry)))
}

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
	return &g.entries[g.shown[g.list.picked]]
}

path_now :: proc "contextless" () -> string {
	return string(g.path[:g.path_count])
}

@(private)
g_joined: [PATH_MOST]u8 // of path_join
@(private)
g_full: [2 * PATH_MOST + 32]u8 // of path_full

// The path of something in the folder that is shown. False if no path can be that long.
path_join :: proc "contextless" (name: string) -> (path: string, ok: bool) {
	if is_alone() {
		return "", true
	}
	slash := 1 if g.path_count > 0 else 0
	if g.path_count + slash + len(name) > PATH_MOST {
		message_set("The path would be too long")
		return "", false
	}
	count := copy(g_joined[:], path_now())
	if slash > 0 {
		count += copy(g_joined[count:], "/")
	}
	count += copy(g_joined[count:], name)
	return string(g_joined[:count]), true
}

// As other programs name it, such as 1:/notes/a.txt.
path_full :: proc "contextless" (at: int, path: string) -> string {
	folder := &app.g_folders[at]
	root := string(folder.root[:folder.root_count])
	return fmt.bprintf(g_full[:], "%i:/%s%s%s", folder.files.volume, root, "/" if root != "" && path != "" else "", path)
}

// Which of those that were given are a file, as when an archive is opened from elsewhere. Its path is "", and there is
// nothing beside it.
g_given_files: [app.FOLDERS_MOST]bool

// Whether what is shown is such a file.
is_alone :: proc "contextless" () -> bool {
	return g.at != TOP && g_given_files[g.at]
}

// What was given is the entries, in its order and with whole paths.
given_read :: proc "contextless" () {
	for &f, at in app.g_folders[:app.g_folder_count] {
		entry := &g.entries[at]
		entry^ = {name = ipc.names_add(&g.names, path_full(at, "")), is_folder = true}
		was := g_wait.what
		if aside_begin(at) && ipc.fs_call(&f.files, .Open) == .None && !f.channel.is_directory {
			entry.is_folder, entry.size, entry.modified = false, f.channel.size, f.channel.modified
		}
		if aside_end(at, was) {
			g.waits = true
		} else {
			g_given_files[at] = !entry.is_folder
		}
	}
	g.count = app.g_folder_count
}
#assert(app.FOLDERS_MOST <= ENTRIES_MOST && ENTRIES_MOST <= ipc.NAMES_MOST)

entries_read :: proc "contextless" () -> ipc.Fs_Error {
	folder := &app.g_folders[g.at]
	g.seen = ipc.fs_watch(&folder.files)
	ipc.fs_call(&folder.files, .Open, path_now()) or_return
	if g.path_count == 0 {
		g_given_files[g.at] = !folder.channel.is_directory
	}
	if is_alone() { // it is its own only entry
		root := string(folder.root[:folder.root_count])
		start := len(root)
		for start > 0 && root[start - 1] != '/' {
			start -= 1
		}
		g.entries[0] = {name = ipc.names_add(&g.names, root[start:]), size = folder.channel.size, modified = folder.channel.modified}
		g.count = 1
		return .None
	}
	for {
		if error := ipc.fs_call(&folder.files, .Next); error != .None {
			return .None if error == .Not_Found else error // that is the end of the listing
		}
		if g.count == ENTRIES_MOST {
			g.more = true
			return .None
		}
		channel := folder.channel
		if g.path_count == 0 && folder.root_count == 0 && string(channel.name[:min(channel.name_count, NAME_MOST)]) == TRASH {
			continue // T shows it
		}
		g.entries[g.count] = {
			name      = ipc.names_add(&g.names, string(channel.name[:min(channel.name_count, NAME_MOST)])),
			size      = u64(channel.size),
			modified  = channel.modified,
			is_folder = bool(channel.is_directory),
		}
		g.count += 1
	}
}

// Reads the folder that g.at and g.path say, and picks the entry of that name,
// or else the one at that place.
folder_read :: proc "contextless" (pick: string, place := 0) {
	// A copy, as it may be of an entry that is about to be overwritten.
	kept := name_of(pick)
	g_choose.moved = false
	// The window can be drawn before the new list is there.
	g.list, g.count = {}, 0
	marks_clear()
	wants_forget()
	ipc.names_clear(&g.names)
	g.more, g.error, g.reads, g.waits = false, .None, true, false
	if g.at == TOP {
		given_read()
		for at in 0 ..< app.g_folder_count {
			room_read(at)
		}
	} else {
		g_wait.gave_up = false
		g.error = entries_read()
		if is_late(&app.g_folders[g.at].files, g.error) { // a part of a list would only mislead
			g.count, g.waits, g.kept = 0, true, kept
		}
		room_read(g.at)
	}
	g.reads = false
	entries_order()
	filter_apply()
	g.list.picked = clamp(place, 0, max(g.list.count - 1, 0))
	picked_find(ui.field_text(&kept))
}

// Picks the entry of that name, if it is in the list.
picked_find :: proc "contextless" (name: string) {
	for index in 0 ..< g.list.count {
		if g.entries[g.shown[index]].name == name {
			g.list.picked = index
			break
		}
	}
}

// The same for another folder than before, or one where a filter could hide what is picked.
folder_show :: proc "contextless" (pick: string, place := 0) {
	g.filter.count = 0
	folder_read(pick, place)
}

folder_reread :: proc "contextless" () {
	kept: Name
	if g.list.count > 0 {
		kept = name_of(picked_entry().name)
	} else if g.waits {
		kept = g.kept
	}
	top := g.list.top
	folder_read(ui.field_text(&kept), g.list.picked)
	g.list.top = top // the next picture sees to it that this fits
}

// The folders at the top stay as they were given.
entries_order :: proc "contextless" () {
	for i in 0 ..< g.count {
		g.order[i] = u16(i)
	}
	if g.at != TOP {
		dsa.sort(g.order[:g.count], proc "contextless" (a, b: ^u16) -> bool {
			return entry_before(&g.entries[a^], &g.entries[b^], g.sort, g.descending)
		})
	}
}

filter_apply :: proc "contextless" () {
	part := ui.field_text(&g.filter)
	// The picked entry stays picked if it passes.
	was := int(g.shown[g.list.picked]) if g.list.picked < g.list.count else -1
	g.list = {picked = g.list.picked}
	for index in g.order[:g.count] {
		if strings.find_fold(g.entries[index].name, part) >= 0 && choose_shows(&g.entries[index]) {
			if int(index) == was {
				g.list.picked = g.list.count
			}
			g.shown[g.list.count] = index
			g.list.count += 1
		}
	}
	g.list.picked = clamp(g.list.picked, 0, max(g.list.count - 1, 0))
}

picked_open :: proc "contextless" () {
	if g.list.count == 0 {
		return
	}
	entry := picked_entry()
	if g.at == TOP {
		g.at = int(g.shown[g.list.picked])
		folder_show("")
		alone_open()
		return
	}
	path, ok := path_join(entry.name)
	if !ok {
		return
	}
	if !entry.is_folder {
		file_open(path, entry.name)
		return
	}
	// Stay here if it cannot be opened.
	if error := ipc.fs_call(&app.g_folders[g.at].files, .Open, path); error != .None {
		message_set("Cannot open: ", error_text(error))
		return
	}
	g.path_count = copy(g.path[:], path)
	folder_show("")
}

folder_leave :: proc "contextless" () {
	if g.path_count > 0 {
		slash := g.path_count - 1
		for slash >= 0 && g.path[slash] != '/' {
			slash -= 1
		}
		left := name_of(path_now()[slash + 1:])
		g.path_count = max(slash, 0)
		folder_show(ui.field_text(&left))
	} else if g.at != TOP && app.g_folder_count > 1 {
		left := g.at
		g.at = TOP
		folder_show("", left)
	}
}

file_open :: proc "contextless" (path, name: string) {
	if g_choose.on {
		choose_file(path)
	} else {
		with_look()
		if program := launch.app_for(name); program == "files" { // an archive
			archive_open(path)
		} else {
			program_start(program, path)
		}
	}
}

// Opens the only file that is shown, if it is that.
alone_open :: proc "contextless" () {
	if is_alone() && g.list.count > 0 {
		picked_open()
	}
}

// Plays the picked file, or all in the picked folder.
picked_play :: proc "contextless" () {
	if g.list.count == 0 {
		return
	}
	if g.at == TOP {
		program_start("play", "", picked_entry().is_folder, int(g.shown[g.list.picked]))
	} else if path, ok := path_join(picked_entry().name); ok {
		program_start("play", path, picked_entry().is_folder)
	}
}

// Shows the bytes of the picked file, whatever it is.
picked_inspect :: proc "contextless" () {
	if g.list.count == 0 || g.at == TOP {
		return
	}
	if picked_entry().is_folder {
		message_set("Only a file can be opened in inspect")
	} else if path, ok := path_join(picked_entry().name); ok {
		program_start("inspect", path)
	}
}

picked_read :: proc "contextless" () {
	if g.list.count == 0 || g.at == TOP {
		return
	}
	if picked_entry().is_folder {
		message_set("Only a file can be read")
	} else if path, ok := path_join(picked_entry().name); ok {
		program_start("read", path)
	}
}

// Opens the picked file to change it, whatever Enter does with it.
picked_edit :: proc "contextless" () {
	if g.list.count == 0 || g.at == TOP || picked_entry().is_folder {
		message_set("Only a file can be edited")
	} else if path, ok := path_join(picked_entry().name); ok {
		program_start("paint" if strings.ends_fold(picked_entry().name, ".png") else "edit", path)
	}
}

// Opens an app with a file or folder in the one that is shown, or in another that was given.
program_start :: proc "contextless" (program, path: string, folder := false, at := TOP) {
	at := at if at != TOP else g.at
	if wrong := launch.start(program, &app.g_folders[at].files, path, folder); wrong != "" {
		message_set(wrong)
	}
}

change_allowed :: proc "contextless" () -> bool {
	if g.at == TOP {
		message_set("Open a folder first")
		return false
	}
	if is_alone() {
		message_set("Only this file was given, and not its folder")
		return false
	}
	if !app.g_folders[g.at].files.writable {
		message_set("This folder can only be read")
		return false
	}
	return true
}

// False, with the reason in the status line, if that cannot be the name of anything.
name_usable :: proc "contextless" (name: string) -> bool {
	if strings.contains_byte(name, '/') {
		message_set("A name cannot have a slash")
		return false
	}
	return name != "" && name != "." && name != ".."
}

// Does one of the three changes to what is in the folder shown. False, and why, if it cannot.
folder_change :: proc "contextless" (op: ipc.Fs_Op, entry, name, failed: string) -> bool {
	path := path_join(entry) or_return
	error := ipc.fs_call(&app.g_folders[g.at].files, op, path, name)
	if error != .None {
		message_set(failed, error_text(error))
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
	files := &app.g_folders[g.at].files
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
		message_set("Cannot make it: ", error_text(error))
		return
	}
	folder_show(name)
}

picked_rename :: proc "contextless" () {
	name := ui.field_text(&g_input)
	old := picked_entry().name
	if name != old && name_usable(name) && folder_change(.Rename, old, name, "Cannot rename: ") {
		folder_show(name)
	}
}
