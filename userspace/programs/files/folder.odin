package files

import "lib:app"
import "lib:proto"

ENTRIES_MOST :: 4096
PATH_MOST    :: proto.PATH_BYTES_MOST
NAME_MOST    :: proto.NAME_BYTES_MOST
TOP          :: -1 // where g_at is when the list is of the folders that were given

Text :: struct {
	bytes: [NAME_MOST]u8,
	count: int,
}

Entry :: struct {
	name:      Text,
	size:      u64,
	is_folder: bool,
}

g_at: int
g_path: [PATH_MOST]u8
g_path_count, g_count, g_shown_count, g_picked, g_top: int
g_entries: [ENTRIES_MOST]Entry
g_more: bool
// The entries in the order of the list, and those of them that pass the filter.
g_order, g_shown: [ENTRIES_MOST]u16
g_filter: Text
g_message: [512]u8
g_message_count: int
g_message_bad: bool

message_set :: proc "contextless" (bad: bool, parts: ..string) {
	g_message_count = 0
	g_message_bad = bad
	for part in parts {
		g_message_count += copy(g_message[g_message_count:], part)
	}
}

text_string :: proc "contextless" (text: ^Text) -> string {
	return string(text.bytes[:text.count])
}

// Cut to the length that a name can have.
text_of :: proc "contextless" (s: string) -> (text: Text) {
	text.count = copy(text.bytes[:], s)
	return
}

picked_entry :: proc "contextless" () -> ^Entry {
	return &g_entries[g_shown[g_picked]]
}

path_now :: proc "contextless" () -> string {
	return string(g_path[:g_path_count])
}

// The path of something in the folder that is shown. False if no path can be that long.
path_join :: proc "contextless" (name: string) -> (path: string, ok: bool) {
	@(static) joined: [PATH_MOST]u8
	slash := 1 if g_path_count > 0 else 0
	if g_path_count + slash + len(name) > PATH_MOST {
		message_set(true, "The path would be too long")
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
	digits: [20]u8
	count := copy(full[:], proto.format_u64(&digits, u64(folder.files.volume)))
	count += copy(full[count:], ":/")
	root := string(folder.root[:min(int(folder.root_count), len(folder.root))])
	count += copy(full[count:], root)
	if root != "" && path != "" {
		count += copy(full[count:], "/")
	}
	count += copy(full[count:], path)
	return string(full[:count])
}

// Reads the folder that g_at and g_path say, and picks the entry of that name,
// or else the one at that place.
folder_read :: proc "contextless" (pick: string, place := 0) {
	// A copy, as it may be of an entry that is about to be overwritten.
	kept := text_of(pick)
	g_count, g_more = 0, false
	if g_at == TOP {
		for at in 0 ..< min(app.g_folder_count, ENTRIES_MOST) {
			g_entries[g_count] = {name = text_of(path_full(at, "")), is_folder = true}
			g_count += 1
		}
	} else {
		folder := &app.g_folders[g_at]
		error := proto.fs_call(&folder.files, .Open, path_now())
		opened := error == .None
		for error == .None {
			if error = proto.fs_call(&folder.files, .Next); error != .None {
				break
			}
			if g_count == ENTRIES_MOST {
				g_more = true
				break
			}
			channel := folder.channel
			count := clamp(int(channel.name_count), 0, NAME_MOST)
			g_entries[g_count] = {text_of(string(channel.name[:count])), u64(channel.size), bool(channel.is_directory)}
			g_count += 1
		}
		// .Not_Found ends a listing, but from .Open it says that the folder is gone.
		if error != .None && (!opened || error != .Not_Found) {
			message_set(true, "Cannot read the folder: ", proto.fs_error_text(error))
		}
	}
	for i in 0 ..< g_count {
		g_order[i] = u16(i)
	}
	if g_at != TOP {
		order_sort()
	}
	g_picked, g_top, g_shown_count = 0, 0, 0
	filter_apply()
	g_picked = clamp(place, 0, max(g_shown_count - 1, 0))
	for index in 0 ..< g_shown_count {
		if text_string(&g_entries[g_shown[index]].name) == text_string(&kept) {
			g_picked = index
			break
		}
	}
}

folder_reread :: proc "contextless" () {
	kept: Text
	if g_shown_count > 0 {
		kept = picked_entry().name
	}
	folder_read(text_string(&kept), g_picked)
}

byte_lower :: proc "contextless" (b: u8) -> u8 {
	return b + 32 if b >= 'A' && b <= 'Z' else b
}

// Folders first, then by name without regard to case (of ASCII letters only).
entry_before :: proc "contextless" (a, b: ^Entry) -> bool {
	if a.is_folder != b.is_folder {
		return a.is_folder
	}
	x, y := text_string(&a.name), text_string(&b.name)
	for i in 0 ..< min(len(x), len(y)) {
		if byte_lower(x[i]) != byte_lower(y[i]) {
			return byte_lower(x[i]) < byte_lower(y[i])
		}
	}
	return len(x) < len(y)
}

// Shell's sort: there is no library, and 4096 entries need better than one by one.
order_sort :: proc "contextless" () {
	for gap := g_count / 2; gap > 0; gap /= 2 {
		for i in gap ..< g_count {
			moved := g_order[i]
			j := i
			for ; j >= gap && entry_before(&g_entries[moved], &g_entries[g_order[j - gap]]); j -= gap {
				g_order[j] = g_order[j - gap]
			}
			g_order[j] = moved
		}
	}
}

name_has :: proc "contextless" (name, part: string) -> bool {
	outer: for start in 0 ..= len(name) - len(part) {
		for i in 0 ..< len(part) {
			if byte_lower(name[start + i]) != byte_lower(part[i]) {
				continue outer
			}
		}
		return true
	}
	return false
}

filter_apply :: proc "contextless" () {
	part := text_string(&g_filter)
	// The picked entry stays picked if it passes.
	was := int(g_shown[g_picked]) if g_picked < g_shown_count else -1
	g_shown_count = 0
	for index in g_order[:g_count] {
		if name_has(text_string(&g_entries[index].name), part) {
			if int(index) == was {
				g_picked = g_shown_count
			}
			g_shown[g_shown_count] = index
			g_shown_count += 1
		}
	}
	g_picked = clamp(g_picked, 0, max(g_shown_count - 1, 0))
}

list_move :: proc "contextless" (by: int) {
	g_picked = clamp(g_picked + by, 0, max(g_shown_count - 1, 0))
}

// Moves the view, and takes the picked row along so that it stays in sight.
list_scroll :: proc "contextless" (by: int) {
	height := list_height()
	g_top = clamp(g_top + by, 0, max(g_shown_count - height, 0))
	g_picked = clamp(g_picked, g_top, max(min(g_top + height, g_shown_count) - 1, 0))
}

picked_open :: proc "contextless" () {
	if g_shown_count == 0 {
		return
	}
	entry := picked_entry()
	if g_at == TOP {
		g_at = int(g_shown[g_picked])
		g_filter.count = 0
		folder_read("")
		return
	}
	path, ok := path_join(text_string(&entry.name))
	if !ok {
		return
	}
	if !entry.is_folder {
		file_open(path)
		return
	}
	// Stay here if it cannot be opened.
	if error := proto.fs_call(&app.g_folders[g_at].files, .Open, path); error != .None {
		message_set(true, "Cannot open: ", proto.fs_error_text(error))
		return
	}
	g_path_count = copy(g_path[:], path)
	g_filter.count = 0
	folder_read("")
}

folder_leave :: proc "contextless" () {
	if g_path_count > 0 {
		slash := g_path_count - 1
		for slash >= 0 && g_path[slash] != '/' {
			slash -= 1
		}
		left := text_of(path_now()[slash + 1:])
		g_path_count = max(slash, 0)
		g_filter.count = 0
		folder_read(text_string(&left))
	} else if g_at != TOP && app.g_folder_count > 1 {
		left := g_at
		g_at = TOP
		g_filter.count = 0
		folder_read("", left)
	}
}

file_open :: proc "contextless" (path: string) {
	png := len(path) >= 4 && name_has(path[len(path) - 4:], ".png")
	program := "imgview" if png else "edit"
	proto.run_begin({})
	proto.run_add(program)
	if !proto.run_add(path_full(g_at, path), mark = proto.FILE_MARK) {
		message_set(true, "The path is too long")
		return
	}
	proto.run_end()
	if error := proto.request(.Run); error != .None {
		// The general words for .Refused are about files.
		why := "not allowed to start programs (run --launch)" if error == .Refused else proto.fs_error_text(error)
		message_set(true, "Cannot start ", program, ": ", why)
	}
}

change_allowed :: proc "contextless" () -> bool {
	if g_at == TOP {
		message_set(true, "Open a folder first")
	} else if !app.g_folders[g_at].files.writable {
		message_set(true, "This folder can only be read")
	} else {
		return true
	}
	return false
}

// False, with the reason in the status line, if that cannot be the name of anything.
name_usable :: proc "contextless" (name: string) -> bool {
	if name_has(name, "/") {
		message_set(true, "A name cannot have a slash")
		return false
	}
	return name != "" && name != "." && name != ".."
}

// Does one of the three changes to what is in the folder shown. False, and why, if it cannot.
folder_change :: proc "contextless" (op: proto.Fs_Op, entry, name, failed: string) -> bool {
	path := path_join(entry) or_return
	error := proto.fs_call(&app.g_folders[g_at].files, op, path, name)
	if error != .None {
		message_set(true, failed, proto.fs_error_text(error))
	}
	return error == .None
}

folder_make :: proc "contextless" () {
	name := text_string(&g_input)
	if name_usable(name) && folder_change(.Make_Directory, name, "", "Cannot make it: ") {
		g_filter.count = 0
		folder_read(name)
	}
}

picked_rename :: proc "contextless" () {
	name := text_string(&g_input)
	old := text_string(&picked_entry().name)
	if name != old && name_usable(name) && folder_change(.Rename, old, name, "Cannot rename: ") {
		g_filter.count = 0
		folder_read(name)
	}
}

picked_remove :: proc "contextless" () {
	if folder_change(.Remove, text_string(&picked_entry().name), "", "Cannot remove: ") {
		folder_reread()
	}
}
