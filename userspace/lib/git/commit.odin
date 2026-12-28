#+vet !unused-procedures
package git

import "lib:strconv"
import "lib:strings"

/*
Makes a commit of what the index has. The objects are written first, and the branch last: until that is written nobody
sees any of it, and afterwards all of it is there. gitrepository-layout(5), git-commit-tree(1)
*/

Committing :: struct {
	who:        string, // see person_write
	time:       i64, // seconds since 1970
	offset_min: int, // of the clock there
	message:    string, // as message_clean leaves it
	// What came of it
	id:         Id,
	branch:     string, // the whole name of the ref that now has it, or HEAD
	path:       string, // what an error is about, if anything
	name:       [PATH_BYTES_MOST]u8, // for `branch`
}

// Refuses if there is nothing to commit, or if something only another git can finish is under way.
commit :: proc "contextless" (s: ^Store, c: ^Committing) -> Error {
	for name in ([?]string{"MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD"}) {
		path: [64]u8
		n := copy(path[:], DIR + "/")
		n += copy(path[n:], name)
		if _, wrong := s.host.find(string(path[:n])); wrong != .Missing {
			return .Unfinished if wrong == .None else wrong
		}
	}
	branch_find(s, c) or_return
	old, wrong := ref_read(s, c.branch)
	has_parent := wrong == .None
	if !has_parent && wrong != .Missing {
		return wrong
	}
	old_tree: Id
	if has_parent {
		data := object_expect(s, old, .Commit) or_return
		before := commit_read(data) or_return
		old_tree = before.tree
	}

	x := index_open(s) or_return
	defer index_close(s, &x)
	tree := tree_write(s, &x, &c.path) or_return
	if tree == old_tree || (!has_parent && len(x.entries) == 0) {
		return .Nothing
	}

	bytes := take(s, len(c.message) + 2 * len(c.who) + 512) or_return
	defer s.host.give(bytes)
	text: [ID_DIGITS]u8
	n := copy(bytes, "tree ")
	n += copy(bytes[n:], id_write(tree, &text))
	if has_parent {
		n += copy(bytes[n:], "\nparent ")
		n += copy(bytes[n:], id_write(old, &text))
	}
	for role in ([?]string{"\nauthor ", "\ncommitter "}) {
		n += copy(bytes[n:], role)
		n += copy(bytes[n:], c.who)
		n += copy(bytes[n:], " ")
		digits: [20]u8
		n += copy(bytes[n:], strconv.format_u64(&digits, u64(max(c.time, 0))))
		zone := abs(c.offset_min)
		n += copy(bytes[n:], []u8{' ', '-' if c.offset_min < 0 else '+', '0' + u8(zone / 600), '0' + u8(zone / 60 % 10), '0' + u8(zone % 60 / 10), '0' + u8(zone % 10)})
	}
	n += copy(bytes[n:], "\n\n")
	n += copy(bytes[n:], c.message)
	c.id = object_write(s, .Commit, bytes[:n]) or_return
	return ref_write(s, c.branch, c.id, &old if has_parent else nil)
}

// The ref that a commit moves: the branch that HEAD is on, or HEAD itself.
@(private)
branch_find :: proc "contextless" (s: ^Store, c: ^Committing) -> Error {
	c.branch = string(c.name[:copy(c.name[:], "HEAD")])
	for _ in 0 ..< REF_DEEP_MOST {
		buffer: [PATH_BYTES_MOST]u8
		target, error := ref_target(s, c.branch, &buffer)
		if error == .Missing && c.branch != "HEAD" { // a branch without a commit, or one in packed-refs
			return .None
		}
		if error != .None {
			return error
		}
		if target == "" {
			return .None
		}
		if !begins(target, "refs/") { // it would be another file of the repository, such as its index
			return .Damaged
		}
		c.branch = string(c.name[:copy(c.name[:], target)])
	}
	return .Too_Deep
}

// Gives a ref another commit, if it still has the one in `old`, or none if that is nil.
@(private)
ref_write :: proc "contextless" (s: ^Store, name: string, id: Id, old: ^Id) -> Error {
	path: [PATH_BYTES_MOST + 8]u8
	count := copy(path[:], DIR + "/")
	count += copy(path[count:], name)
	if count + len(".lock") > PATH_BYTES_MOST {
		return .Too_Large
	}
	copy(path[count:], ".lock")
	if _, wrong := s.host.find(string(path[:count + len(".lock")])); wrong != .Missing {
		return .Locked if wrong == .None else wrong
	}
	for end in len(DIR) + 1 ..< count {
		if path[end] == '/' {
			s.writer.folder(string(path[:end])) or_return
		}
	}
	s.writer.begin(string(path[:count])) or_return // nobody else can write it now
	now, wrong := ref_read(s, name)
	error := Error.None
	if wrong == .None {
		error = .None if old != nil && now == old^ else .Moved
	} else if wrong != .Missing || old != nil {
		error = .Moved if wrong == .Missing else wrong
	}
	if error == .None {
		line: [ID_DIGITS + 1]u8
		digits: [ID_DIGITS]u8
		copy(line[:], id_write(id, &digits))
		line[ID_DIGITS] = '\n'
		error = s.writer.put(line[:])
	}
	return file_end(s, error)
}

// -- Trees --

@(private)
Tree_Level :: struct {
	start: int, // in the bytes of all levels
	path:  int, // how much of a path leads to this folder, without the / behind it
}

@(private)
Tree_Writer :: struct {
	store:  ^Store,
	bytes:  []u8, // of all folders that are open, each behind the one it is in
	count:  int,
	levels: [FOLDERS_DEEP_MOST]Tree_Level,
	depth:  int,
}

/*
Writes a tree for each folder of the index, and returns the one of the whole. The order of the index is also that of
trees, which sort a folder as if its name ended in /. `about` is the path that an error is about.
*/
@(private)
tree_write :: proc "contextless" (s: ^Store, x: ^Index, about: ^string) -> (id: Id, error: Error) {
	w := Tree_Writer{store = s, depth = 1}
	defer list_give(s, &w.bytes)
	last := "" // the path before
	for e in x.entries {
		if e.stage != 0 {
			about^ = e.path
			return {}, .Unmerged
		}
		if e.is_empty { // only its name was added
			continue
		}
		about^ = e.path
		for w.depth > 1 && !is_below(e.path, last[:w.levels[w.depth - 1].path]) {
			level_end(&w, last) or_return
		}
		from := w.levels[w.depth - 1].path
		from += 1 if from > 0 else 0
		for i in from ..< len(e.path) {
			if e.path[i] != '/' {
				continue
			}
			if w.depth == len(w.levels) {
				return {}, .Too_Deep
			}
			if at := index_from(x, e.path[:i]); at < len(x.entries) && x.entries[at].path == e.path[:i] {
				return {}, .Damaged // it is a file as well
			}
			w.levels[w.depth] = {start = w.count, path = i}
			w.depth += 1
			from = i + 1
		}
		switch e.mode {
		case MODE_FILE, MODE_RUN, MODE_LINK: object_is_there(s, e.id) or_return
		case MODE_MODULE: // the commit is in another repository
		case:             return {}, .Damaged
		}
		item_put(&w, e.mode, e.path[from:], e.id) or_return
		last = e.path
	}
	for w.depth > 1 {
		level_end(&w, last) or_return
	}
	id = object_write(s, .Tree, w.bytes[:w.count]) or_return
	about^ = ""
	return

	is_below :: proc "contextless" (path, folder: string) -> bool {
		return len(path) > len(folder) && path[len(folder)] == '/' && path[:len(folder)] == folder
	}

	// Writes the innermost folder, and puts it into the one it is in.
	level_end :: proc "contextless" (w: ^Tree_Writer, path: string) -> Error {
		w.depth -= 1
		level := w.levels[w.depth]
		id := object_write(w.store, .Tree, w.bytes[level.start:w.count]) or_return
		w.count = level.start
		above := w.levels[w.depth - 1].path
		return item_put(w, MODE_FOLDER, path[above + (1 if above > 0 else 0):level.path], id)
	}

	item_put :: proc "contextless" (w: ^Tree_Writer, mode: u32, name: string, id: Id) -> Error {
		for w.count + len(name) + 8 + ID_BYTES > len(w.bytes) {
			grow(w.store, &w.bytes, CHUNK_BYTES, OBJECT_BYTES_MOST) or_return
		}
		is_begun := false
		for shift := u32(15); ; shift -= 3 { // in octal
			digit := u8(mode >> shift & 7)
			is_begun |= digit != 0
			if is_begun {
				w.bytes[w.count] = '0' + digit
				w.count += 1
			}
			if shift == 0 {
				break
			}
		}
		id := id
		w.count += copy(w.bytes[w.count:], " ")
		w.count += copy(w.bytes[w.count:], name)
		w.bytes[w.count] = 0
		w.count += 1
		w.count += copy(w.bytes[w.count:], id[:])
		return .None
	}
}

// Whether a pack or a file has that object. What is in it is not looked at.
@(private)
object_is_there :: proc "contextless" (s: ^Store, id: Id) -> Error {
	name := id
	for i in 0 ..< s.pack_count {
		if _, found := pack_find(s, i, &name) or_return; found {
			return .None
		}
	}
	path: [80]u8
	_, error := s.host.find(string(path[:loose_path(id, &path)]))
	return error
}

// -- Who and why --

// "Name <address>" of `user` in a configuration file of git, or why it has none that a commit can have.
person_write :: proc "contextless" (config: string, buffer: []u8) -> (who: string, ok: bool) {
	name, address: [256]u8
	name_count, address_count := 0, 0
	r := Config{rest = config}
	value: [256]u8
	for key, text in config_next(&r, value[:]) {
		if !strings.equal_fold(r.section, "user") {
			continue
		}
		switch {
		case strings.equal_fold(key, "name"):  name_count = copy(name[:], text)
		case strings.equal_fold(key, "email"): address_count = copy(address[:], text)
		}
	}
	for part in ([?]string{string(name[:name_count]), string(address[:address_count])}) {
		if part == "" {
			return "", false
		}
		for i in 0 ..< len(part) {
			if part[i] < ' ' || part[i] == 0x7F || part[i] == '<' || part[i] == '>' {
				return "", false
			}
		}
	}
	n := 0
	for part in ([?]string{string(name[:name_count]), " <", string(address[:address_count]), ">"}) {
		n += copy(buffer[n:], part)
	}
	return string(buffer[:n]), n < len(buffer)
}

// Takes blanks off the ends of lines, empty lines off both ends, and all but one between two others, as git does. A
// message that is not empty ends in a \n, for which `buffer` needs a byte more than `text`. git-commit(1), --cleanup=whitespace
message_clean :: proc "contextless" (text: string, buffer: []u8) -> string {
	rest := text
	count := 0
	is_gap := false
	for line in line_next(&rest) {
		end := len(line)
		for end > 0 && (line[end - 1] == ' ' || line[end - 1] == '\t' || line[end - 1] == '\r') {
			end -= 1
		}
		if end == 0 {
			is_gap = count > 0
			continue
		}
		if is_gap {
			count += copy(buffer[count:], "\n")
			is_gap = false
		}
		count += copy(buffer[count:], line[:end])
		count += copy(buffer[count:], "\n")
	}
	return string(buffer[:count])
}
