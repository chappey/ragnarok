#+vet !unused-procedures
package git

import "lib:crypto/hash"
import "lib:strings"

/*
The index: every file that the next commit would have, with the size and time that it had among the working
files. gitformat-index(5), versions 2 to 4
*/

Index :: struct {
	bytes:    []u8,
	entries:  []Index_Entry, // sorted by path, and then by stage
	names:    []u8, // the paths of version 4, which are not whole in the file
	table:    []u32, // where a path is in `entries` and 1 more, by a hash that takes A and a for the same
	modified: i64, // when it was written
	tree:     Id, // the one that has exactly what is in here
	has_tree: bool,
}

Index_Entry :: struct {
	path:     string,
	id:       Id,
	mode:     u32,
	size:     u32, // of the working file, without the bits above that
	modified: u32,
	stage:    u8, // 0, or in a conflict 1 for what both began with, 2 for ours and 3 for theirs
	is_fixed: bool, // the user says that it does not change, or did not want it among the working files
	is_empty: bool, // only the name was added, with "git add -N"
	raw:      [^]u8, // it is in the file like that, or nil: it is new
}

@(private)
ENTRY_BYTES :: 62 // before the path

// One that is not there is empty.
index_open :: proc "contextless" (s: ^Store) -> (x: Index, error: Error) {
	path :: DIR + "/index"
	found, wrong := s.host.find(path)
	if wrong == .Missing {
		return
	}
	if wrong != .None {
		return x, wrong
	}
	x.modified = found.modified
	x.bytes = file_load(s, path) or_return
	error = index_read_all(s, &x)
	if error != .None {
		index_close(s, &x)
	}
	return
}

index_close :: proc "contextless" (s: ^Store, x: ^Index) {
	list_give(s, &x.entries)
	list_give(s, &x.table)
	file_give(s, x.names)
	file_give(s, x.bytes)
	x^ = {}
}

@(private)
index_read_all :: proc "contextless" (s: ^Store, x: ^Index) -> Error {
	if len(x.bytes) < 12 + ID_BYTES || string(x.bytes[:4]) != "DIRC" {
		return .Damaged
	}
	version := big_u32(x.bytes[4:])
	if version < 2 || version > 4 {
		return .Unknown_Format
	}
	bytes := x.bytes[:len(x.bytes) - ID_BYTES]
	sum: hash.Sha1
	hash.sha1_begin(&sum)
	hash.sha1_add(&sum, bytes)
	stored: Id
	copy(stored[:], x.bytes[len(bytes):])
	if stored != {} && stored != hash.sha1_end(&sum) { // zeros if the user did not want one, git-config(1), index.skipHash
		return .Damaged
	}
	count := int(big_u32(bytes[8:]))
	if count > (len(bytes) - 12) / ENTRY_BYTES {
		return .Damaged
	}
	if count > 0 {
		memory := take(s, count * size_of(Index_Entry)) or_return
		x.entries = ([^]Index_Entry)(raw_data(memory))[:count]
	}
	if version == 4 {
		_, names := index_entries(x, bytes, version) or_return
		if names > FILE_BYTES_MOST {
			return .Too_Large
		}
		if names > 0 {
			x.names = take(s, names) or_return
		}
	}
	at, _ := index_entries(x, bytes, version) or_return
	for len(bytes) - at >= 8 { // extensions, of which those with a small letter have to be understood
		name, size := string(bytes[at:at + 4]), int(big_u32(bytes[at + 4:]))
		at += 8
		if name[0] < 'A' || name[0] > 'Z' {
			return .Unknown_Format
		}
		if size > len(bytes) - at {
			return .Damaged
		}
		if name == "TREE" {
			x.tree, x.has_tree = whole_tree(string(bytes[at:at + size]), count)
		}
		at += size
	}
	if at != len(bytes) {
		return .Damaged
	}
	return table_make(s, x)
}

// Reads the entries, and returns where they end and how many bytes the paths of version 4 have. Without `names` those
// paths are only counted.
@(private)
index_entries :: proc "contextless" (x: ^Index, bytes: []u8, version: u32) -> (at, names: int, error: Error) {
	at = 12
	last_count := 0
	for &e, i in x.entries {
		start := at
		if len(bytes) - at < ENTRY_BYTES {
			return at, names, .Damaged
		}
		b := bytes[at:]
		flags := u32(b[60]) << 8 | u32(b[61])
		e = {modified = big_u32(b[8:]), mode = big_u32(b[24:]), size = big_u32(b[36:]), stage = u8(flags >> 12 & 3), is_fixed = flags & 0x8000 != 0, raw = raw_data(b)}
		copy(e.id[:], b[40:])
		at += ENTRY_BYTES
		if flags & 0x4000 != 0 {
			if version < 3 || len(bytes) - at < 2 {
				return at, names, .Damaged
			}
			more := u32(bytes[at]) << 8 | u32(bytes[at + 1])
			e.is_fixed |= more & 0x4000 != 0
			e.is_empty = more & 0x2000 != 0
			at += 2
		}
		cut := 0 // of the path before it
		if version == 4 {
			for {
				if at == len(bytes) || cut > PATH_BYTES_MOST {
					return at, names, .Damaged
				}
				c := bytes[at]
				at += 1
				cut |= int(c & 0x7F)
				if c & 0x80 == 0 {
					break
				}
				cut = (cut + 1) << 7
			}
		}
		rest := string(bytes[at:])
		text := to_first(rest[:min(PATH_BYTES_MOST + 1, len(rest))], 0)
		if len(text) > PATH_BYTES_MOST {
			return at, names, .Too_Large
		}
		if len(text) == len(rest) {
			return at, names, .Damaged
		}
		e.path = text
		if version < 4 {
			at = start + (at - start + len(text) + 8) &~ 7
			if at > len(bytes) {
				return at, names, .Damaged
			}
		} else {
			at += len(text) + 1
			keep := last_count - cut
			if keep < 0 {
				return at, names, .Damaged
			}
			last_count = keep + len(text)
			if last_count > PATH_BYTES_MOST {
				return at, names, .Too_Large
			}
			if last_count == 0 { // and without any names nobody would look at them again
				return at, names, .Damaged
			}
			if x.names != nil {
				room := x.names[names:][:last_count]
				if keep > 0 {
					copy(room, x.entries[i - 1].path[:keep])
				}
				copy(room[keep:], text)
				e.path = string(room)
			}
			names += last_count
			if x.names == nil {
				continue
			}
		}
		if e.mode == MODE_FOLDER {
			return at, names, .Unknown_Format // it stands for a folder that is not among the working files
		}
		if !is_path(e.path) {
			return at, names, .Damaged
		}
		if i > 0 {
			before := &x.entries[i - 1]
			if order := compare_bytes(before.path, e.path); order > 0 || (order == 0 && before.stage >= e.stage) {
				return at, names, .Damaged
			}
		}
	}
	return at, names, .None
}

// The first entry of the extension TREE: "", how many files are in the whole, how many folders, and the hash.
@(private)
whole_tree :: proc "contextless" (text: string, count: int) -> (id: Id, ok: bool) {
	if len(text) == 0 || text[0] != 0 {
		return
	}
	line := to_first(text[1:], '\n')
	files, is_number := number_read(to_first(line, ' '))
	rest := text[1 + len(line):]
	if !is_number || int(files) != count || len(rest) < 1 + ID_BYTES {
		return
	}
	copy(id[:], rest[1:])
	return id, true
}

// -- Finding a path --

@(private)
path_hash :: proc "contextless" (path: string) -> (h: u32) {
	h = 0x811C9DC5 // FNV-1a
	for i in 0 ..< len(path) {
		h = (h ~ u32(strings.lower(path[i]))) * 0x01000193
	}
	return h ~ h >> 15
}

@(private)
table_make :: proc "contextless" (s: ^Store, x: ^Index) -> Error {
	size := 16
	for size < 2 * len(x.entries) {
		size *= 2
	}
	memory := take(s, size * size_of(u32)) or_return
	x.table = ([^]u32)(raw_data(memory))[:size]
	steps := 0
	for e, i in x.entries {
		if i > 0 && x.entries[i - 1].path == e.path {
			continue // the first of its stages is enough
		}
		place := int(path_hash(e.path)) & (size - 1)
		for x.table[place] != 0 {
			place = (place + 1) & (size - 1)
			if steps += 1; steps > 64 * size { // names that were made to have one hash
				return .Too_Many
			}
		}
		x.table[place] = u32(i) + 1
	}
	return .None
}

// The entry of a path, the first of them in a conflict, or -1. A name that differs only in the case of its letters is
// the same file on our volumes, so it is taken if there is no other.
index_at :: proc "contextless" (x: ^Index, path: string) -> int {
	if len(x.table) == 0 {
		return -1
	}
	found := -1
	mask := len(x.table) - 1
	for place := int(path_hash(path)) & mask; x.table[place] != 0; place = (place + 1) & mask {
		at := int(x.table[place]) - 1
		if x.entries[at].path == path {
			return at
		}
		if found < 0 && strings.equal_fold(x.entries[at].path, path) {
			found = at
		}
	}
	return found
}

// Whether there is anything in a folder. `ignore_case`: also if it is written otherwise, which looks at all of them.
index_has_below :: proc "contextless" (x: ^Index, folder: string) -> bool {
	low := index_below(x, folder)
	if low < len(x.entries) && is_below(x.entries[low].path, folder) {
		return true
	}
	for e in x.entries {
		if is_below(e.path, folder) {
			return true
		}
	}
	return false

	is_below :: proc "contextless" (path, folder: string) -> bool {
		return len(path) > len(folder) && path[len(folder)] == '/' && strings.equal_fold(path[:len(folder)], folder)
	}
}

// Where the files in a folder begin, or would.
@(private)
index_below :: proc "contextless" (x: ^Index, folder: string) -> int {
	low, high := 0, len(x.entries)
	for low < high {
		middle := (low + high) / 2
		path := x.entries[middle].path
		n := min(len(path), len(folder))
		order := compare_bytes(path[:n], folder[:n])
		if order == 0 {
			order = -1 if len(path) <= len(folder) else int(path[len(folder)]) - '/'
		}
		if order < 0 {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}
