#+vet !unused-procedures
/*
Lists a folder and everything below it, breadth first. A folder is read completely before its entries are returned, so the
caller can use the same connection for other files between two calls of next. Services 56

After the walk, check `failed`, the number of folders that could not be read, and `is_cut`, which means that some entries
are missing for lack of memory. A folder that does not exist counts as empty, also the one to start from.
*/
// [doc:services/56#56]
package walk

import "lib:ipc"
import "lib:strings"

ENTRIES_MOST :: 1 << 20 // our choice: the most entries to read, as a damaged volume may have a loop
BYTES_LEAST  :: 64 * 1024 // our choice: the least memory to pass to begin, enough for some of the longest paths

Entry :: struct {
	path:      string, // begins with the folder passed to begin. Valid until the next call of next
	name:      string, // the last part of `path`
	size:      u64,
	modified:  i64,
	is_folder: bool,
}

Walk :: struct {
	files:   ^ipc.Files,
	hidden:  bool, // include names that begin with a dot
	// The folders still to read: a ring buffer of paths, each after its length in two bytes
	queue:   []u8,
	first, used: int,
	// The entries of the current folder, each a Held followed by its name
	list:    []u8,
	at, end: int,
	path:    [ipc.PATH_BYTES_MOST]u8, // the current folder, followed by the name of the last entry returned
	folder:  int, // the length of the folder's part of `path`, with the slash
	looked:  int, // entries read so far, up to ENTRIES_MOST
	is_cut:  bool, // some entries were left out, as there was no room for them
	failed:  int, // folders that could not be read
	error:   ipc.Fs_Error, // of the first of these
}

@(private)
Held :: struct #packed {
	size:      u64,
	modified:  i64,
	count:     u16,
	is_folder: bool,
}

// `from` is a folder of the volume, or "" for its root. The walk uses `memory` until its end: at least BYTES_LEAST.
begin :: proc "contextless" (w: ^Walk, files: ^ipc.Files, from: string, memory: []u8, hidden := false) {
	w^ = {files = files, hidden = hidden, queue = memory[:len(memory) / 3], list = memory[len(memory) / 3:]}
	push(w, from)
}

// Returns the next entry. Not ok at the end. Some calls read a whole folder, and wait for the volume.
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
			w.used = 0 // read no more folders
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
	if error != .Not_Found { // Next returns that at the end of a folder, and Open if it does not exist
		w.failed += 1
		w.error = error if w.error == .None else w.error
	}
}
