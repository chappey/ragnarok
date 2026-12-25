package inspect

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"

// Loading and saving. Only what was changed is written, where it is, and never over a file that somebody else has changed.

// What tells one state of the file on the disk from another
Stamp :: struct {
	size:     u64,
	modified: i64,
}

READ_ONLY :: "This file can only be read: S saves it as another one"

g_file: ^ipc.Files
g_stamp: Stamp // of what was loaded or saved
g_is_stale: bool // the file is another one now, so nothing more of it can be read

// As ipc.memory_new, but nil if there is none: that would end the program, and with it what is not saved.
memory_try :: proc "contextless" (bytes: int) -> rawptr {
	region, error := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	if error != .None {
		return nil
	}
	at, wrong := sys.region_map(region, {.Read, .Write})
	sys.handle_close(region) // the mapping keeps it
	return at if wrong == .None else nil
}

memory_drop :: proc "contextless" (at: rawptr, bytes: int) {
	ipc.memory_free(([^]u8)(at), bytes)
}

// Reads the file, or ends the program.
file_load :: proc "contextless" () {
	if error := ipc.fs_call(g_file, .Open); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	c := g_file.channel
	if c.is_directory {
		ipc.exit("That is a folder")
	}
	g_stamp = {c.size, c.modified}
	if c.size > u64(max(int) / 4) {
		ipc.exit("The file is too large")
	}
	old := len(g_cache)
	g_size, g_is_stale = int(c.size), false
	if wanted := cache_bytes(g_size); wanted > old {
		if old > 0 {
			ipc.memory_free(raw_data(g_cache), old)
		}
		g_cache = ipc.memory_new(wanted)[:wanted]
	}
	file_forget()
	g_patch_count, g_edits_done, g_edits_count, g_edit_open = 0, 0, 0, false
	if file_is_whole() { // so that it can be compared, and made anew if it goes away
		for at := 0; at < g_size; at += CHUNK_BYTES {
			if len(file_bytes(at)) < min(CHUNK_BYTES, g_size - at) {
				ipc.exit(ipc.fs_error_text(.Broken))
			}
		}
	}
}

// For g_read. Another program may have put a file in the place of the one that was open, so it is opened again once.
file_read :: proc "contextless" (at: int, into: []u8) -> (count: int) {
	again := false
	for count < len(into) && !g_is_stale {
		data, error := ipc.fs_read(g_file, u64(at + count), min(len(into) - count, ipc.FILE_BYTES))
		if error == .None && len(data) > 0 {
			count += copy(into[count:], data)
			continue
		}
		if again {
			break
		}
		again = true
		if !stamp_same() {
			g_is_stale = true
			status_set("Something else has changed the file: ':e' reads it again")
		}
	}
	return
}

@(private="file")
stamp_same :: proc "contextless" () -> bool {
	c := g_file.channel
	return ipc.fs_call(g_file, .Open) == .None && !c.is_directory && g_stamp == {c.size, c.modified}
}

@(private="file")
stamp_take :: proc "contextless" () {
	g_stamp = {}
	if ipc.fs_call(g_file, .Open) == .None {
		g_stamp = {g_file.channel.size, g_file.channel.modified}
	}
}

/*
Whether the file on the disk is still what was loaded. Its time alone does not tell, as that has steps of two seconds on
exFAT, so the bytes are compared too: all of them if all are in memory, or else those that are to be written over.
*/
file_same :: proc "contextless" () -> (same: bool, error: ipc.Fs_Error) {
	ipc.fs_call(g_file, .Open) or_return
	c := g_file.channel
	if c.is_directory || g_stamp != {c.size, c.modified} {
		return
	}
	if !file_is_whole() {
		for first := 0; first < g_patch_count; {
			from := g_patches[first].at
			data := ipc.fs_read(g_file, u64(from)) or_return
			if len(data) == 0 {
				return
			}
			for first < g_patch_count && g_patches[first].at - from < len(data) {
				if data[g_patches[first].at - from] != g_patches[first].old {
					return
				}
				first += 1
			}
		}
		return true, .None
	}
	for at := 0; at < g_size; {
		data := ipc.fs_read(g_file, u64(at)) or_return
		if len(data) == 0 || len(data) > g_size - at {
			return
		}
		for len(data) > 0 { // file_bytes does not read here, so `data` stays
			known := file_bytes(at)
			count := min(len(known), len(data))
			if count == 0 || string(known[:count]) != string(data[:count]) {
				return
			}
			data = data[count:]
			at += count
		}
	}
	return true, .None
}

// A file that somebody has changed or removed is written as a whole, and stays as it was until that is complete. One that
// is too large for that only gets the bytes that were changed here.
save :: proc "contextless" (force: bool) -> bool {
	if g_path == "" {
		status_set(NOTHING)
		return false
	}
	if !g_file.writable {
		status_set(READ_ONLY)
		return false
	}
	same, error := file_same()
	if !force && !same {
		switch {
		case error == .Not_Found && file_is_whole(): status_set("The file is gone from the disk: ':w!' makes it anew")
		case error != .None:                         status_set(ipc.fs_error_text(error))
		case file_is_whole():                        status_set("Something else has changed the file: ':w!' writes over it")
		case:                                        status_set("Something else has changed the file: ':w!' puts your bytes into that")
		}
		return false
	}
	reload := false
	switch {
	case same:
		error = changes_write(near = 512)
	case file_is_whole():
		error = file_write()
	case error != .None:
	case g_patch_count > 0 && u64(g_patches[g_patch_count - 1].at) >= g_file.channel.size:
		status_set("The file is shorter now than where your bytes are")
		return false
	case:
		reload = true
		error = changes_write(near = 1) // what lies between belongs to somebody else
	}
	if error != .None {
		status_set(ipc.fs_error_text(error))
		return false
	}
	if reload {
		file_load()
		file_changed()
	} else {
		stamp_take()
	}
	status_set("Saved", good = true)
	return true
}

@(private="file")
file_write :: proc "contextless" () -> ipc.Fs_Error {
	ipc.fs_call(g_file, .Create) or_return
	error := ipc.Fs_Error.None
	for at := 0; error == .None; {
		c := g_file.channel
		count := bytes_get(at, c.data.bytes[:]) // all of it is in memory, so this asks nobody
		if count < min(g_size - at, ipc.FILE_BYTES) {
			error = .Broken
			break
		}
		c.count = u32(count)
		error = ipc.fs_call(g_file, .Write)
		at += count
		if count < ipc.FILE_BYTES {
			break
		}
	}
	end := ipc.fs_call(g_file, .Keep if error == .None else .Forget)
	if error == .None && end == .None {
		patches_saved(0, g_patch_count)
	}
	return end if error == .None else error
}

// What lies closer together than `near` is one write.
@(private="file")
changes_write :: proc "contextless" (near: int) -> ipc.Fs_Error {
	@(static) buffer: [ipc.FILE_BYTES]u8
	for g_patch_count > 0 {
		at := g_patches[0].at
		end, count := at + 1, 1 // behind the last one
		for count < g_patch_count && g_patches[count].at - end < near && g_patches[count].at - at < len(buffer) {
			end = g_patches[count].at + 1
			count += 1
		}
		if near == 1 { // the rest of the file may be another one, and its chunks no longer readable
			for p, i in g_patches[:count] {
				buffer[i] = p.new
			}
		} else if bytes_get(at, buffer[:end - at]) < end - at {
			return .Broken
		}
		ipc.fs_write_at(g_file, "", u64(at), buffer[:end - at]) or_return
		patches_saved(0, count) // if the next one fails, this one is there
		stamp_take()
	}
	return .None
}

file_reload :: proc "contextless" (discard: bool) {
	if g_path == "" {
		status_set(NOTHING)
		return
	}
	if g_patch_count > 0 && !discard {
		status_set("Not saved: ':e!' drops the changes and reads the file again")
		return
	}
	file_load()
	file_changed()
	status_set("Read again", good = true)
}

file_show :: proc "contextless" () {
	file_load()
	file_changed()
	if !g_file.writable {
		status_set(READ_ONLY)
	}
}

// -- What the user chooses --

NOTHING :: "Nothing is open: O opens a file"

open_ask :: proc "contextless" () {
	if g_patch_count > 0 {
		status_set("Not saved: ':w' saves, and ':e!' drops the changes")
		return
	}
	app.choose_open(writes = true)
}

save_ask :: proc "contextless" () {
	switch {
	case g_path == "":     status_set(NOTHING)
	case !file_is_whole(): status_set("Only a file of up to 16 MiB can be saved as another one")
	case:
		start := len(g_path)
		for start > 0 && g_path[start - 1] != '/' {
			start -= 1
		}
		app.choose_save(g_path[start:])
	}
}

chosen_take :: proc "contextless" () {
	file, ok := app.chosen_take()
	if !ok {
		return
	}
	if app.g_choosing == .Save {
		old := app.g_folders[0]
		app.g_folders[0] = file
		if error := file_write(); error != .None {
			app.g_folders[0] = old
			ipc.files_leave(&file)
			status_set(ipc.fs_error_text(error))
			return
		}
		ipc.files_leave(&old)
		g_is_stale = false
		path_set()
		stamp_take()
		status_set("Saved", good = true)
		return
	}
	// The old one stays if the new one cannot be shown.
	wrong := ""
	if error := ipc.fs_call(&file, .Open); error != .None {
		wrong = ipc.fs_error_text(error)
	} else if file.channel.is_directory {
		wrong = "That is a folder"
	}
	if wrong != "" {
		ipc.files_leave(&file)
		status_set(wrong)
		return
	}
	if app.g_folder_count > 0 {
		ipc.files_leave(&app.g_folders[0])
	}
	app.g_folders[0], app.g_folder_count = file, 1
	path_set()
	g_mode, g_focus, g_column, g_marking, g_search = .Move, .Bytes, .Hex, false, {}
	g_at, g_mark_count, g_jump_count, g_half, g_full = 0, 0, 0, false, false
	file_show()
}

@(private="file")
path_set :: proc "contextless" () {
	@(static) bytes: [ipc.PATH_BYTES_MOST + 24]u8
	g_path = app.folder_path(&app.g_folders[0], bytes[:])
}

quit :: proc "contextless" (discard: bool) {
	if g_patch_count > 0 && !discard {
		g_mode, g_focus = .Move, .Bytes // so that these can be typed
		g_half, g_full = false, false
		status_set("Not saved: ':w' saves, ':q!' drops the changes")
		return
	}
	ipc.exit()
}

// Such as 1.5 MiB
size_write :: proc "contextless" (size: int, buffer: []u8) -> string {
	switch {
	case size < 100_000: return fmt.bprintf(buffer, "%i bytes", size)
	case size < 1 << 30: return fmt.bprintf(buffer, "%i.%i MiB", size >> 20, size * 10 >> 20 % 10)
	}
	return fmt.bprintf(buffer, "%i.%i GiB", size >> 30, size * 10 >> 30 % 10)
}
