#+vet !unused-procedures
/*
Goes through a folder and all below it, those that are near before those that are deep. Each folder is read as a
whole before its names are handed out, so the connection is free for the files meanwhile. A folder that cannot be
read is passed over and counted, and what has no room is said to be missing. Services 56
*/
package walk

import "lib:ipc"
import "lib:strings"

ENTRIES_MOST :: 1 << 20 // our choice: looked at in all, as a damaged volume may have no end
BYTES_LEAST  :: 64 * 1024 // of memory: some of the longest paths

Entry :: struct {
	path:      string, // from where the walk began. It is valid until the next one
	name:      string, // the end of that
	size:      u64,
	modified:  i64,
	is_folder: bool,
}

Walk :: struct {
	files:   ^ipc.Files,
	hidden:  bool, // also what begins with a point
	// Folders that were not read yet: a ring of paths, each with two bytes in front for its length
	queue:   []u8,
	first, used: int,
	// What is in the last one that was read, as Held and a name behind it
	list:    []u8,
	at, end: int,
	path:    [ipc.PATH_BYTES_MOST]u8, // of that folder, and then of the entry
	folder:  int, // bytes of it, with the slash
	looked:  int,
	is_cut:  bool, // there was more than there was room for
	failed:  int, // folders that could not be read
	error:   ipc.Fs_Error, // the first of these
}

@(private)
Held :: struct #packed {
	size:      u64,
	modified:  i64,
	count:     u16,
	is_folder: bool,
}

// `from` is a folder of the connection, "" for all of it. The memory is for the walk until it ends.
begin :: proc "contextless" (w: ^Walk, files: ^ipc.Files, from: string, memory: []u8, hidden := false) {
	w^ = {files = files, hidden = hidden, queue = memory[:len(memory) / 3], list = memory[len(memory) / 3:]}
	push(w, from)
}

// Hands out the next one. Not ok at the end. Reading a folder takes as long as it does; ready() tells if the next
// call will do that.
next :: proc "contextless" (w: ^Walk) -> (e: Entry, ok: bool) {
	for w.at == w.end {
		pop(w) or_return
		folder_read(w)
	}
	held := (^Held)(raw_data(w.list[w.at:]))^
	w.at += size_of(Held)
	count := int(held.count)
	copy(w.path[w.folder:], w.list[w.at:][:count])
	w.at += count
	path := string(w.path[:w.folder + count])
	if held.is_folder {
		push(w, path)
	}
	return {path, path[w.folder:], held.size, held.modified, held.is_folder}, true
}

ready :: proc "contextless" (w: ^Walk) -> bool {
	return w.at < w.end
}

@(private)
push :: proc "contextless" (w: ^Walk, path: string) {
	if w.used + 2 + len(path) > len(w.queue) {
		w.is_cut = true
		return
	}
	put :: proc "contextless" (w: ^Walk, byte: u8) {
		w.queue[(w.first + w.used) % len(w.queue)] = byte
		w.used += 1
	}
	put(w, u8(len(path)))
	put(w, u8(len(path) >> 8))
	for i in 0 ..< len(path) {
		put(w, path[i])
	}
}

@(private)
pop :: proc "contextless" (w: ^Walk) -> bool {
	if w.used == 0 {
		return false
	}
	take :: proc "contextless" (w: ^Walk) -> int {
		byte := w.queue[w.first]
		w.first = (w.first + 1) % len(w.queue)
		w.used -= 1
		return int(byte)
	}
	w.folder = take(w)
	w.folder += take(w) << 8
	for i in 0 ..< w.folder {
		w.path[i] = u8(take(w))
	}
	return true
}

@(private)
folder_read :: proc "contextless" (w: ^Walk) {
	w.at, w.end = 0, 0
	error := ipc.fs_call(w.files, .Open, string(w.path[:w.folder]))
	if error == .None && !w.files.channel.is_directory {
		error = .Not_Found
	}
	if w.folder > 0 {
		if w.folder == len(w.path) {
			w.is_cut = true
			return
		}
		w.path[w.folder] = '/'
		w.folder += 1
	}
	for error == .None {
		if error = ipc.fs_call(w.files, .Next); error != .None {
			break
		}
		if w.looked == ENTRIES_MOST {
			w.is_cut = true
			w.used = 0 // it ends here
			return
		}
		w.looked += 1
		c := w.files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if name == "" || name == "." || name == ".." || strings.contains_byte(name, '/') || (name[0] == '.' && !w.hidden) {
			continue
		}
		if w.end + size_of(Held) + len(name) > len(w.list) || w.folder + len(name) > len(w.path) {
			w.is_cut = true
			continue
		}
		held := (^Held)(raw_data(w.list[w.end:]))
		held^ = {c.size, i64(c.modified), u16(len(name)), bool(c.is_directory)}
		w.end += size_of(Held)
		w.end += copy(w.list[w.end:], name)
	}
	if error != .Not_Found { // that is its end
		w.failed += 1
		w.error = error if w.error == .None else w.error
	}
}
