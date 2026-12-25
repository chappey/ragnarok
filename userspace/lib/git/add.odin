#+vet !unused-procedures
package git

import "lib:crypto/hash"
import "lib:fmt"

/*
Puts working files into the index: those that are new, those that have changed, and none in place of those that are
gone. All is looked at before anything is written, so whatever is refused leaves the repository as it was.
*/

Adding :: struct {
	status:     Status,
	attributes: Attributes,
	list:       []Index_Entry,
	works:      []Added, // of each of those
	count:      int,
	dropped:    []bool,
	// What `error` is about
	path:       string,
	why:        string, // in words, if the error alone does not say it
	size:       u64, // of the file, if that is too large
}

@(private)
Added :: struct {
	size: u64, // as an object
	cut:  bool, // with \n in place of \r\n
}

add_end :: proc "contextless" (a: ^Adding) {
	s := a.status.store
	if s == nil {
		return
	}
	attributes_end(s, &a.attributes)
	list_give(s, &a.list)
	list_give(s, &a.works)
	list_give(s, &a.dropped)
	status_end(&a.status)
}

// `a` is all zeros before that. A folder with a repository of its own is left out, and stays in `a.status.untracked`.
// `now` is the time, in seconds since 1970.
add :: proc "contextless" (a: ^Adding, s: ^Store, paths: []string, now: i64) -> Error {
	changes_begin(a, s) or_return
	st := &a.status
	st.lists_all = true
	status_scan(st, paths, new_ones = true) or_return
	x := &st.index
	for path in paths {
		if path != "" && !is_known(st, path) {
			a.path = path
			_, wrong := s.host.find(path)
			a.why = "there is nothing in it to add, or .gitignore leaves it out" if wrong == .None else ""
			return .Refused if wrong == .None else wrong
		}
	}
	for i := 0; i < len(x.entries); i += 1 {
		e := &x.entries[i]
		is_split := e.stage != 0
		if i > 0 && x.entries[i - 1].path == e.path || !paths_have(paths, e.path) || e.is_fixed || e.mode == MODE_MODULE {
			continue
		}
		if st.states[i] == .Gone {
			for at := i; at < len(x.entries) && x.entries[at].path == e.path; at += 1 {
				a.dropped[at] = true
			}
		} else if st.states[i] == .Changed || is_split || e.is_empty {
			old: ^Id = nil if is_split || e.is_empty else &e.id
			file_look(a, e.path, e.mode, old) or_return
		}
	}
	for u in st.untracked[:st.untracked_count] {
		if !u.is_folder {
			folders_match(x, u.path)
			file_look(a, u.path, MODE_FILE, nil) or_return
		}
	}
	for e, i in a.list[:a.count] {
		a.path = e.path
		blob_write(s, e.path, e.id, a.works[i].size, a.works[i].cut, st.buffer) or_return
	}
	a.path = ""
	return changes_end(a, now)
}

// Makes the entry of a working file, for which it is hashed, or says why it cannot be one. `old`: what the index has now.
@(private)
file_look :: proc "contextless" (a: ^Adding, path: string, mode: u32, old: ^Id) -> Error {
	s, buffer := a.status.store, a.status.buffer
	a.path = path
	if !path_is_safe(path) {
		a.why = "other systems could take that name for .git"
		return .Refused
	}
	rule := attributes_of(s, &a.attributes, path) or_return
	if rule.filter || rule.code || rule.ident || rule.macro {
		a.why = ".gitattributes asks for something that is not done here, such as a filter"
		return .Refused
	}
	found, wrong := s.host.find(path)
	if wrong != .None || found.is_folder {
		return .Moved if wrong == .None || wrong == .Missing else wrong
	}
	if found.size > OBJECT_BYTES_MOST {
		a.size = found.size
		return .Too_Large
	}

	id, ends, is_text := work_look(s, path, found.size, buffer) or_return
	cut := false
	if ends > 0 {
		switch {
		case rule.text == .Unset:
		case rule.text == .Set || (rule.text == .Unsaid && rule.eol): cut = true
		case rule.text == .Unsaid && (s.settings.line_ends == .Kept || (s.settings.line_ends == .Unsaid && old == nil)):
		case is_text:
			cut = old == nil || !blob_has_ends(s, old^) // or else git would change what it has as it is
		}
	}
	size := found.size
	if cut {
		size -= u64(ends)
		id = work_hash(s, path, size, buffer) or_return
	}
	if a.count == len(a.list) {
		grow(s, &a.list, 64, ENTRIES_MOST) or_return
		grow(s, &a.works, 64, ENTRIES_MOST) or_return
	}
	a.list[a.count] = {path = path, id = id, mode = mode, size = u32(found.size), modified = u32(clamp(found.modified, 0, i64(max(u32))))}
	a.works[a.count] = {size, cut}
	a.count += 1
	return .None
}

// Hashes a file as it is, counts its \r\n, and tells whether it is a text by the rules of git: no 0, no \r alone, and
// hardly any other control characters.
@(private)
work_look :: proc "contextless" (s: ^Store, path: string, size: u64, buffer: []u8) -> (id: Id, ends: int, is_text: bool, error: Error) {
	header: [32]u8
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, header_write(&header, .Blob, size))
	f := Work_File{path = path}
	returns, strange, plain, zeros := 0, 0, 0, 0
	for !f.is_over {
		bytes := work_next(s, &f, buffer) or_return
		hash.sha1_add(&h, bytes)
		for c in bytes {
			switch c {
			case 0:                              zeros += 1
			case '\r':                           returns += 1
			case '\n':
			case '\b', '\t', '\e', '\f':       plain += 1
			case 1 ..= 7, '\v', 14 ..= 26, 28 ..= 31, 0x7F: strange += 1
			case:                                plain += 1
			}
		}
	}
	if f.offset != size {
		return {}, 0, false, .Moved
	}
	return hash.sha1_end(&h), f.ends, zeros == 0 && returns == f.ends && strange <= plain >> 7, .None
}

// Hashes a file with \n in place of \r\n.
@(private)
work_hash :: proc "contextless" (s: ^Store, path: string, size: u64, buffer: []u8) -> (id: Id, error: Error) {
	header: [32]u8
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, header_write(&header, .Blob, size))
	f := Work_File{path = path, cut = true}
	for !f.is_over {
		hash.sha1_add(&h, work_next(s, &f, buffer) or_return)
	}
	return hash.sha1_end(&h), .None
}

@(private)
blob_has_ends :: proc "contextless" (s: ^Store, id: Id) -> bool {
	_, data, error := object_read(s, id)
	if error != .None {
		return false
	}
	for i in 1 ..< len(data) {
		if data[i] == '\n' && data[i - 1] == '\r' {
			return true
		}
	}
	return false
}

// Gives the folders of a new file the names that the index has for them, as Src and src are one folder on our volumes and
// two on others. The path is ours to change.
@(private)
folders_match :: proc "contextless" (x: ^Index, path: string) {
	for end in 1 ..< len(path) {
		if path[end] != '/' {
			continue
		}
		at := index_below(x, path[:end])
		if at < len(x.entries) && len(x.entries[at].path) > end && x.entries[at].path[:end + 1] == path[:end + 1] {
			continue
		}
		for e in x.entries {
			if len(e.path) > end && e.path[end] == '/' && fmt.equal_fold(e.path[:end], path[:end]) {
				copy(([^]u8)(raw_data(path))[:end], e.path[:end])
				break
			}
		}
	}
}

@(private)
changes_begin :: proc "contextless" (a: ^Adding, s: ^Store) -> Error {
	status_open(&a.status, s) or_return
	if n := len(a.status.index.entries); n > 0 {
		a.dropped = ([^]bool)(raw_data(take(s, n) or_return))[:n]
	}
	return .None
}

// Writes the index, if anything is different.
@(private)
changes_end :: proc "contextless" (a: ^Adding, now: i64) -> Error {
	has_dropped := false
	for d in a.dropped {
		has_dropped |= d
	}
	if a.count == 0 && !has_dropped {
		return .None
	}
	return index_write(a.status.store, &a.status.index, a.dropped, a.list[:a.count], now)
}

@(private)
is_known :: proc "contextless" (st: ^Status, path: string) -> bool {
	one := [1]string{path}
	for e in st.index.entries {
		if paths_have(one[:], e.path) {
			return true
		}
	}
	for u in st.untracked[:st.untracked_count] {
		if paths_have(one[:], u.path) {
			return true
		}
	}
	return false
}

// -- Back to the last commit --

// Makes the index have what a commit has at these paths, and leaves the working files alone. `tree` is nil before the first
// commit. `d` is for the comparison, as large as it is.
unstage :: proc "contextless" (a: ^Adding, s: ^Store, d: ^Tree_Diff, tree: ^Id, paths: []string, now: i64) -> Error {
	changes_begin(a, s) or_return
	st := &a.status
	tree_diff_begin(d, s, nil, tree, paths) or_return
	defer tree_diff_end(d)
	found: [64]bool
	if len(paths) > len(found) {
		return .Too_Many
	}
	note :: proc "contextless" (paths: []string, found: []bool, path: string) {
		one: [1]string
		for p, i in paths {
			one[0] = p
			found[i] |= paths_have(one[:], path)
		}
	}
	for e in st.index.entries {
		note(paths, found[:], e.path)
	}
	lines := Status_Lines{status = st, head = d, paths = paths}
	for {
		line := status_next(&lines) or_return or_break
		note(paths, found[:], line.path)
		if line.index == ' ' && (line.entry < 0 || !st.index.entries[line.entry].is_empty) {
			continue
		}
		path := line.path
		if line.entry >= 0 {
			for at := line.entry; at < len(st.index.entries) && st.index.entries[at].path == path; at += 1 {
				a.dropped[at] = true
			}
		} else {
			path = text_keep(st, "", path) or_return
		}
		if line.head.mode == 0 {
			continue
		}
		if a.count == len(a.list) {
			grow(s, &a.list, 64, ENTRIES_MOST) or_return
		}
		// Without a size and a time, whoever looks at the file next has to read it.
		a.list[a.count] = {path = path, id = line.head.id, mode = line.head.mode}
		a.count += 1
	}
	for path, i in paths {
		if !found[i] && path != "" {
			a.path = path
			return .Missing
		}
	}
	return changes_end(a, now)
}