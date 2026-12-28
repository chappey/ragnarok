#+vet !unused-procedures
package git

import "lib:crypto/hash"
import "lib:dsa"
import "lib:strings"

/*
What differs between the commit that HEAD has, the index, and the working files. A file with the size and time
that the index has for it counts as the same, unless it could have changed right after the index was
written. All others are hashed.

A volume of FAT or exFAT has no links and no right to run a file, so those are never told as a change of the
working files.
*/

ENTRIES_MOST :: 1 << 20 // our choice: working files and folders that are looked at

State :: enum u8 {
	Gone, // no such file was met
	Same,
	Changed,
}

Untracked :: struct {
	path:      string,
	is_folder: bool, // with nothing in it that the index has
	is_there:  bool, // there is something in it that is not ignored
}

Status :: struct {
	store:           ^Store,
	index:           Index,
	states:          []State, // of each entry
	untracked:       []Untracked,
	untracked_count: int,
	folders:         []Folder, // to be gone through, all that there were
	folder_count:    int,
	ignores:         []Ignores,
	ignore_count:    int,
	names:           []Name, // in the folder that is being looked at
	text:            Text_Arena,
	entry_count:     int,
	lists_all:       bool, // set it before status_scan: each new file is in `untracked`, and folders only if they have a repository of their own
	buffer:          []u8, // of a working file
}

@(private)
Folder :: struct {
	path:      string,
	ignores:   int, // in `ignores`, or -1
	untracked: int, // the folder in `untracked` that this is in, or -1
	is_hidden: bool, // it is ignored, and only what the index has in there counts
}

@(private)
Name :: struct {
	using found: Found,
	is_shown:    bool, // the index has it, or it is new
}

@(private)
Text_Arena :: struct {
	block: []u8, // the current one, which begins with the one before it
	used:  int,
	total: int,
}

@(private)
TEXT_BLOCK_BYTES :: 256 * 1024
@(private)
TEXT_BYTES_MOST :: 64 << 20 // our choice: for all names that have to be kept

// Reads the index, which is enough for whoever only wants what it has different from a commit.
status_open :: proc "contextless" (st: ^Status, s: ^Store) -> Error {
	st.store = s
	st.index = index_open(s) or_return
	if n := len(st.index.entries); n > 0 {
		st.states = ([^]State)(raw_data(take(s, n) or_return))[:n]
	}
	st.buffer = take(s, CHUNK_BYTES + 1) or_return
	return .None
}

/*
Looks at the working files, behind status_open: only below these paths, if there are any, and for new ones only with `new_ones`. What
changed is then in `states` and `untracked`, which has some that do not count, see untracked_counts.
*/
status_scan :: proc "contextless" (st: ^Status, paths: []string, new_ones: bool) -> Error {
	above := ignores_load(st, DIR + "/info/exclude", "", -1) or_return
	folder_add(st, {path = "", ignores = above, untracked = -1}) or_return
	for at := 0; at < st.folder_count; at += 1 {
		f := st.folders[at]
		if f.untracked < 0 || !st.untracked[f.untracked].is_there {
			folder_scan(st, f, paths, new_ones) or_return
		}
	}
	dsa.sort(st.untracked[:st.untracked_count], untracked_before)
	return .None
}

status_end :: proc "contextless" (st: ^Status) {
	s := st.store
	if s == nil {
		return
	}
	index_close(s, &st.index)
	list_give(s, &st.states)
	list_give(s, &st.untracked)
	list_give(s, &st.folders)
	list_give(s, &st.ignores)
	list_give(s, &st.names)
	file_give(s, st.buffer)
	for block := st.text.block; block != nil; {
		before := (^[]u8)(raw_data(block))^
		s.host.give(block)
		block = before
	}
	st^ = {}
}

untracked_counts :: proc "contextless" (u: Untracked) -> bool {
	return !u.is_folder || u.is_there
}

@(private)
folder_scan :: proc "contextless" (st: ^Status, folder: Folder, paths: []string, new_ones: bool) -> Error {
	s := st.store
	count := 0
	is_other := false // it has a repository of its own
	has_ignores := false
	at: u64
	for {
		found, more, error := s.host.list(folder.path, &at)
		if error == .Missing || (error == .None && !more) { // it can be gone by now
			break
		}
		if error != .None {
			return error
		}
		if st.entry_count += 1; st.entry_count > ENTRIES_MOST {
			return .Too_Many
		}
		if strings.equal_fold(found.name, DIR) {
			is_other = folder.path != ""
			continue
		}
		if !is_path(found.name) || len(folder.path) + 1 + len(found.name) > PATH_BYTES_MOST {
			continue
		}
		has_ignores |= found.name == ".gitignore" && !found.is_folder
		if count == len(st.names) {
			grow(s, &st.names, 1024, ENTRIES_MOST) or_return
		}
		found.name = text_keep(st, folder.path, found.name) or_return
		st.names[count] = {found = found}
		count += 1
	}
	if is_other && st.lists_all {
		return untracked_add(st, {path = folder.path, is_folder = true, is_there = true})
	}
	if is_other && folder.untracked >= 0 {
		st.untracked[folder.untracked].is_there = true
		return .None
	}
	ignores := folder.ignores
	if has_ignores {
		path := text_keep(st, folder.path, ".gitignore") or_return
		ignores = ignores_load(st, path, folder.path, folder.ignores) or_return
	}
	for name in st.names[:count] {
		path := name.name
		if len(paths) > 0 && !paths_have(paths, path) && !(name.is_folder && paths_below(paths, path)) {
			continue
		}
		at := index_at(&st.index, path) if folder.untracked < 0 else -1
		if at >= 0 && !name.is_folder {
			file_check(st, at, name.found) or_return
			continue
		}
		if at >= 0 && st.index.entries[at].mode == MODE_MODULE {
			st.states[at] = .Same // what is in there is up to that other repository
			continue
		}
		has_known := name.is_folder && folder.untracked < 0 && index_has_below(&st.index, path)
		if !has_known && !new_ones {
			continue
		}
		is_hidden := folder.is_hidden || is_ignored(st.ignores[:st.ignore_count], ignores, path, name.is_folder, s.settings.ignore_case)
		if is_hidden && !has_known {
			continue
		}
		untracked := folder.untracked
		if !has_known {
			if untracked >= 0 && !name.is_folder {
				st.untracked[untracked].is_there = true
				return .None // which is all that is told of that folder
			}
			is_whole := len(paths) == 0 || paths_have(paths, path) // or else only something in it is wanted
			if untracked < 0 && is_whole && !(st.lists_all && name.is_folder) {
				untracked = st.untracked_count
				untracked_add(st, {path = path, is_folder = name.is_folder}) or_return
			}
		}
		if name.is_folder {
			folder_add(st, {path, ignores, untracked, is_hidden}) or_return
		}
	}
	return .None
}

@(private)
untracked_add :: proc "contextless" (st: ^Status, u: Untracked) -> Error {
	if st.untracked_count == len(st.untracked) {
		grow(st.store, &st.untracked, 256, ENTRIES_MOST) or_return
	}
	st.untracked[st.untracked_count] = u
	st.untracked_count += 1
	return .None
}

@(private)
folder_add :: proc "contextless" (st: ^Status, f: Folder) -> Error {
	if st.folder_count == len(st.folders) {
		grow(st.store, &st.folders, 256, ENTRIES_MOST) or_return
	}
	st.folders[st.folder_count] = f
	st.folder_count += 1
	return .None
}

@(private)
ignores_load :: proc "contextless" (st: ^Status, path, folder: string, above: int) -> (at: int, error: Error) {
	bytes := file_load(st.store, path, missing = true) or_return
	if len(bytes) == 0 {
		return above, .None
	}
	defer file_give(st.store, bytes)
	if st.ignore_count == len(st.ignores) {
		grow(st.store, &st.ignores, 64, ENTRIES_MOST) or_return
	}
	text := string(bytes)
	if begins(text, "\uFEFF") {
		text = text[len("\uFEFF"):]
	}
	st.ignores[st.ignore_count] = {folder, text_keep(st, "", text) or_return, above}
	st.ignore_count += 1
	return st.ignore_count - 1, .None
}

// Copies a name, with its folder before it, to where it stays.
@(private)
text_keep :: proc "contextless" (st: ^Status, folder, name: string) -> (kept: string, error: Error) {
	a := &st.text
	count := len(name) + (len(folder) + 1 if folder != "" else 0)
	if a.block == nil || count > len(a.block) - a.used {
		bytes := max(TEXT_BLOCK_BYTES, a.total, count + size_of([]u8)) // twice as much in all, as a program can only have so many
		if a.total += bytes; a.total > TEXT_BYTES_MOST {
			return "", .Too_Many
		}
		block := take(st.store, bytes) or_return
		(^[]u8)(raw_data(block))^ = a.block
		a.block, a.used = block, size_of([]u8)
	}
	room := a.block[a.used:][:count]
	a.used += count
	n := copy(room, folder)
	if n > 0 {
		room[n] = '/'
		n += 1
	}
	copy(room[n:], name)
	return string(room), .None
}

// By their bytes, a folder as if its name had a / at the end.
@(private)
untracked_before :: proc "contextless" (a, b: ^Untracked) -> bool {
	n := min(len(a.path), len(b.path))
	if order := compare_bytes(a.path[:n], b.path[:n]); order != 0 {
		return order < 0
	}
	next :: proc "contextless" (u: ^Untracked, at: int) -> u8 {
		return u.path[at] if at < len(u.path) else '/' if u.is_folder else 0
	}
	return next(a, n) < next(b, n)
}

// -- One working file --

@(private)
file_check :: proc "contextless" (st: ^Status, at: int, found: Found) -> Error {
	e := &st.index.entries[at]
	if e.stage != 0 || e.is_fixed || e.is_empty {
		st.states[at] = .Same
		return .None
	}
	if found.size == u64(e.size) && found.modified == i64(e.modified) && found.modified != 0 && found.modified < st.index.modified {
		st.states[at] = .Same
		return .None
	}
	same := file_is(st, e.path, found.size, e.id) or_return
	st.states[at] = .Same if same else .Changed
	return .None
}

// Whether a working file has what a blob has. Where nobody said how lines should end, a file from a system where they
// end with \r\n is the same as one with \n.
@(private)
file_is :: proc "contextless" (st: ^Status, path: string, size: u64, id: Id) -> (same: bool, error: Error) {
	ends := 0
	same, ends = file_hash_is(st, path, size, id, false) or_return
	if !same && ends > 0 && st.store.settings.line_ends != .Kept {
		same, _ = file_hash_is(st, path, size - u64(ends), id, true) or_return
	}
	return
}

// The same for a working file that is in memory: with \n at the end of all lines, unless the index has it as it is.
line_ends_cut :: proc "contextless" (bytes: []u8) -> []u8 {
	count := 0
	for c, i in bytes {
		if c == '\r' && i + 1 < len(bytes) && bytes[i + 1] == '\n' {
			continue
		}
		bytes[count] = c
		count += 1
	}
	return bytes[:count]
}

// `ends`: how many lines end with \r\n.
@(private)
file_hash_is :: proc "contextless" (st: ^Status, path: string, size: u64, id: Id, cut: bool) -> (same: bool, ends: int, error: Error) {
	header: [32]u8
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, header_write(&header, .Blob, size))
	f := Work_File{path = path, cut = cut}
	for !f.is_over {
		hash.sha1_add(&h, work_next(st.store, &f, st.buffer) or_return)
	}
	return hash.sha1_end(&h) == id, f.ends, .None
}

// A working file that is read piece by piece
@(private)
Work_File :: struct {
	path:    string,
	cut:     bool, // \n in place of \r\n
	offset:  u64,
	ends:    int, // how many \r\n there were
	last:    u8,
	is_over: bool,
}

// The next piece, in `buffer`, which can be empty. Its first byte is for a \r that was kept back until it is known what
// follows.
@(private)
work_next :: proc "contextless" (s: ^Store, f: ^Work_File, buffer: []u8) -> (bytes: []u8, error: Error) {
	count := s.host.load(f.path, f.offset, buffer[1:]) or_return
	f.is_over = count < len(buffer) - 1
	f.offset += u64(count)
	bytes = buffer[1:][:count]
	last := f.last
	for c in bytes {
		f.ends += 1 if c == '\n' && last == '\r' else 0
		last = c
	}
	if f.cut {
		if f.last == '\r' {
			buffer[0] = '\r'
			bytes = buffer[:count + 1]
		}
		kept := 0
		for c, i in bytes {
			is_end := bytes[i + 1] == '\n' if i + 1 < len(bytes) else !f.is_over // which the next piece tells
			if c == '\r' && is_end {
				continue
			}
			bytes[kept] = c
			kept += 1
		}
		bytes = bytes[:kept]
	}
	f.last = last
	return
}

// -- What to tell --

// Two letters as in "git status --short": what the index has different from HEAD, and the working files from the index.
Line :: struct {
	index, work: u8,
	path:        string,
	head:        Change, // what HEAD has there, without its path
	entry:       int, // in the index, or -1
}

// Goes through all of it but what is untracked, in the order of the paths. `head` is HEAD, or another commit, compared
// with nothing. A path stays until the next one.
Status_Lines :: struct {
	status:   ^Status,
	paths:    []string,
	head:     ^Tree_Diff,
	is_same:  bool, // the index is known to have just what HEAD has, so `head` is not needed
	pending:  Change,
	is_begun: bool,
	at:       int, // in the index
}

/*
	tree_diff_begin(&d, s, nil, &tree, paths)
	lines := Status_Lines{status = &st, head = &d, paths = paths}
	for { line, more, error := status_next(&lines) }
*/
status_next :: proc "contextless" (l: ^Status_Lines) -> (line: Line, more: bool, error: Error) {
	x := &l.status.index
	if !l.is_begun && !l.is_same {
		l.pending, _ = tree_diff_next(l.head) or_return
	}
	l.is_begun = true
	for {
		for l.at < len(x.entries) && len(l.paths) > 0 && !paths_have(l.paths, x.entries[l.at].path) {
			l.at += 1
		}
		has_head := l.pending.mode != 0
		if l.at == len(x.entries) && !has_head {
			return {}, false, .None
		}
		order := -1
		if has_head {
			order = 1 if l.at == len(x.entries) else compare_bytes(x.entries[l.at].path, l.pending.path)
		}
		if order > 0 { // only HEAD has it
			gone := l.pending
			path := l.status.buffer[:copy(l.status.buffer, gone.path)] // as the next one takes its place
			line = {index = 'D', work = ' ', path = string(path), head = gone, entry = -1}
			l.pending, _ = tree_diff_next(l.head) or_return
			return line, true, .None
		}
		e := &x.entries[l.at]
		state := l.status.states[l.at]
		head := l.pending if order == 0 else {}
		line = {index = ' ', work = ' ', path = e.path, head = head, entry = l.at}
		if order == 0 {
			l.pending, _ = tree_diff_next(l.head) or_return
		}
		if e.stage != 0 {
			stages := 0
			for l.at < len(x.entries) && x.entries[l.at].path == e.path {
				stages |= 1 << x.entries[l.at].stage
				l.at += 1
			}
			codes := "  DDAUUDUADUAAUU" // by which of the three there are: gitformat-index(5), git-status(1), "Short Format"
			line.index, line.work = codes[stages], codes[stages + 1]
			return line, true, .None
		}
		l.at += 1
		if !l.is_same && !e.is_empty {
			if head.mode == 0 {
				line.index = 'A'
			} else if head.mode & 0o170000 != e.mode & 0o170000 {
				line.index = 'T'
			} else if head.mode != e.mode || head.id != e.id {
				line.index = 'M'
			}
		}
		if e.is_empty {
			line.work = 'A'
		} else if !e.is_fixed && e.mode != MODE_MODULE {
			line.work = 'D' if state == .Gone else 'M' if state == .Changed else ' '
		}
		if line.index != ' ' || line.work != ' ' {
			return line, true, .None
		}
	}
}
