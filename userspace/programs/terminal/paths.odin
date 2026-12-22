package terminal

import "lib:proto"

// Names of files as they are typed: "name", "folder/name", "/name" from the top of the current
// partition and "1:/name" from the top of another. * and ? in the last part stand for what is there.

FOLDERS_DEEP_MOST :: 32 // our choice
FILES_MOST :: 16 // connections: init gives no program more

// A connection, and what it leads to: a whole volume, or for a line without a window what that was given.
Reach :: struct {
	using files: proto.Files,
	single:      bool, // one file
	root_count:  int,
	root:        [proto.PATH_BYTES_MOST]u8,
}

Path :: struct {
	volume: u32, // the number of its partition
	bytes:  [proto.PATH_BYTES_MOST]u8, // from its top, without . and .. and empty parts
	count:  int,
}

g_folder: Path // the current one

// Begins at the top of the first partition that is ours, if there is one.
folder_start :: proc "contextless" () {
	found := false
	for f in g_files {
		if f.channel != nil && f.writable && (!found || f.volume < g_folder.volume) {
			g_folder.volume, found = f.volume, true
		}
	}
}

// The connection that leads there, or nil, and the path from where it begins.
files_of :: proc "contextless" (p: ^Path) -> (f: ^proto.Files, below: string) {
	for &r in g_files {
		if r.channel != nil && r.volume == p.volume {
			if path, ok := path_below(&r, path_text(p)); ok {
				return &r.files, path
			}
		}
	}
	if g_result_put == nil {
		error_write("No volume with that number, or none that can be read\n")
	} else {
		number: [20]u8
		error_write("That was not given: ", proto.format_u64(&number, u64(p.volume)), ":/", path_text(p), "\n")
	}
	return
}

// What is left of a path behind the root of a connection. Letters of ASCII match in either case, as names
// do. This is only to find the right one: the service holds each to its root. Security 3.3
path_below :: proc "contextless" (r: ^Reach, path: string) -> (below: string, ok: bool) {
	n := r.root_count
	if n == 0 {
		return path, true
	}
	if len(path) < n || (len(path) > n && (r.single || path[n] != '/')) {
		return
	}
	for c, i in r.root[:n] {
		if lower(c) != lower(path[i]) {
			return
		}
	}
	return path[min(n + 1, len(path)):], true
}

volume_find :: proc "contextless" (number: u32) -> ^proto.Files {
	for &f in g_files {
		if f.channel != nil && f.volume == number {
			return &f.files
		}
	}
	return nil
}

path_text :: proc "contextless" (p: ^Path) -> string {
	return string(p.bytes[:p.count])
}

path_find :: proc "contextless" (p: ^Path, text: string) -> bool {
	return path_read(p, text) || error_write("That path is too long\n")
}

path_read :: proc "contextless" (p: ^Path, text: string) -> bool {
	rest := text
	digits := 0
	for digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
		digits += 1
	}
	if digits > 0 && digits < len(text) && text[digits] == ':' {
		number, ok := parse_u64(text[:digits])
		p.volume = u32(min(number, u64(max(u32)))) if ok else max(u32) // which no volume has
		p.count = 0
		rest = text[digits + 1:]
	} else {
		p^ = g_folder
		if rest != "" && rest[0] == '/' {
			p.count = 0
		}
	}
	for rest != "" {
		part: string
		part, rest = cut_at(rest, '/')
		switch part {
		case "", ".":
		case "..":
			for p.count > 0 {
				p.count -= 1
				if p.bytes[p.count] == '/' {
					break
				}
			}
		case:
			path_add(p, part) or_return
		}
	}
	return true
}

path_add :: proc "contextless" (p: ^Path, part: string) -> bool {
	if p.count + 1 + len(part) > len(p.bytes) {
		return false
	}
	if p.count > 0 {
		p.bytes[p.count] = '/'
		p.count += 1
	}
	p.count += copy(p.bytes[p.count:], part)
	return true
}

// Where its last part begins.
path_last :: proc "contextless" (text: string) -> int {
	at := len(text)
	for at > 0 && text[at - 1] != '/' && text[at - 1] != ':' {
		at -= 1
	}
	return at
}

// The folder part of a path, without the / at its end.
path_above :: proc "contextless" (p: ^Path) -> string {
	return string(p.bytes[:max(path_last(path_text(p)) - 1, 0)])
}

// The last folders of a path that have room, or else the end of the last one.
path_shorten :: proc "contextless" (path: string, room: int) -> string {
	if len(path) <= room {
		return path
	}
	at := len(path) - room
	for i in at ..< len(path) {
		if path[i - 1] == '/' {
			return path[i:]
		}
	}
	for at < len(path) && path[at] & 0xC0 == 0x80 { // no half characters
		at += 1
	}
	return path[at:]
}

cut_at :: proc "contextless" (text: string, mark: u8) -> (before, after: string) {
	for i in 0 ..< len(text) {
		if text[i] == mark {
			return text[:i], text[i + 1:]
		}
	}
	return text, ""
}

lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

// Whether a name fits a pattern with * and ?. Letters of ASCII match in either case, as names do.
name_fits :: proc "contextless" (pattern, name: string) -> bool {
	p, n := 0, 0
	star, star_n := -1, 0
	for n < len(name) {
		switch {
		case p < len(pattern) && pattern[p] == '*':
			star, star_n = p, n
			p += 1
			continue
		case p < len(pattern) && pattern[p] == '?':
			for n + 1 < len(name) && name[n + 1] & 0xC0 == 0x80 {
				n += 1
			}
		case p < len(pattern) && lower(pattern[p]) == lower(name[n]):
		case star >= 0:
			star_n += 1
			p, n = star + 1, star_n
			continue
		case:
			return false
		}
		p += 1
		n += 1
	}
	for p < len(pattern) && pattern[p] == '*' {
		p += 1
	}
	return p == len(pattern)
}

has_pattern :: proc "contextless" (text: string) -> bool {
	return proto.has(text, '*') || proto.has(text, '?')
}

// Finds one file or folder after another that some words name.
Walk :: struct {
	words:        []string,
	within:       bool, // go into folders
	folders:      bool, // report them as well
	inside:       bool, // of a folder that is named, report what is in it instead
	// What was found: where it is, its name as typed, and what it is
	using path:   Path,
	shown:        [proto.PATH_BYTES_MOST + 32]u8,
	shown_count:  int,
	is_directory: bool,
	size:         u64,
	// The folders on the way
	levels:       [FOLDERS_DEEP_MOST]struct {
		count, shown_count: int,
		at:                 u64, // the next entry
	},
	depth:        int,
	pattern:      string, // for the first of them
	matched:      bool,
	is_open:      bool, // the reader still has that folder open; clear it when asking for another
}

walk_name :: proc "contextless" (w: ^Walk) -> string {
	return string(w.shown[:w.shown_count])
}

// False at the end, and after an error, which it tells.
walk_next :: proc "contextless" (w: ^Walk) -> bool {
	for !line_over() {
		found, ok: bool
		if w.depth == 0 {
			found, ok = walk_word(w)
		} else {
			found, ok = walk_entry(w)
		}
		if found || !ok {
			return ok
		}
	}
	return false
}

// Goes on to the next word. Not ok after the last one, and after an error.
@(private="file")
walk_word :: proc "contextless" (w: ^Walk) -> (found, ok: bool) {
	if len(w.words) == 0 {
		return
	}
	word := w.words[0]
	w.words = w.words[1:]
	w.pattern, w.matched, w.is_open = "", false, false
	if last := path_last(word); has_pattern(word[last:]) {
		w.pattern, word = word[last:], word[:last]
	}
	if len(word) > len(w.shown) {
		return false, error_write("That path is too long\n")
	}
	path_find(&w.path, word) or_return
	w.shown_count = copy(w.shown[:], word)
	c := path_open(&w.path) or_return
	w.is_directory, w.size = bool(c.is_directory), c.size
	if w.is_directory && (w.within || w.inside || w.pattern != "") {
		walk_into(w) or_return
		return w.folders && !w.inside && w.pattern == "", true
	}
	if w.pattern != "" {
		return false, error_write("Not a folder: ", word, "\n")
	}
	return true, true
}

// Goes on to the next entry of the deepest folder, or leaves that folder at its end.
@(private="file")
walk_entry :: proc "contextless" (w: ^Walk) -> (found, ok: bool) {
	level := &w.levels[w.depth - 1]
	w.count, w.shown_count = level.count, level.shown_count
	if !w.is_open {
		path_open(&w.path) or_return
		w.is_open = true
	}
	f, _ := files_of(&w.path)
	if f == nil {
		return
	}
	c := f.channel
	c.offset = level.at
	error := proto.fs_call(f, .Next)
	if error == .Not_Found {
		w.depth -= 1
		w.is_open = false
		if w.depth == 0 && w.pattern != "" && !w.matched {
			return false, error_write("Nothing is called ", w.pattern, "\n")
		}
		return false, true
	}
	check_status(error) or_return
	level.at = c.offset
	name := string(c.name[:min(c.name_count, len(c.name))])
	if w.depth == 1 && w.pattern != "" && !name_fits(w.pattern, name) {
		return false, true
	}
	w.is_directory, w.size = bool(c.is_directory), c.size
	w.matched = true
	if !path_add(&w.path, name) || w.shown_count + 1 + len(name) > len(w.shown) {
		return false, error_write("A path is too long\n")
	}
	if n := w.shown_count; n > 0 && w.shown[n - 1] != '/' && w.shown[n - 1] != ':' {
		w.shown[n] = '/'
		w.shown_count += 1
	}
	w.shown_count += copy(w.shown[w.shown_count:], name)
	if w.is_directory && w.within {
		walk_into(w) or_return
	}
	return !w.is_directory || w.folders, true
}

// Opens what was found, to read it.
walk_open :: proc "contextless" (w: ^Walk) -> bool {
	w.is_open = false
	if w.is_directory {
		return error_write("A folder: ", walk_name(w), "\n")
	}
	c := path_open(&w.path) or_return
	w.size = c.size
	return true
}

walk_into :: proc "contextless" (w: ^Walk) -> bool {
	if w.depth == len(w.levels) {
		return error_write("Folders are more than 32 deep\n")
	}
	w.levels[w.depth] = {w.count, w.shown_count, 0}
	w.depth += 1
	w.is_open = false
	return true
}

