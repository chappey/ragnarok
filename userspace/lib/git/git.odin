#+vet !unused-procedures
/*
Reads repositories of git: objects, packs, refs, the history, the index and what differs. Nothing that a
repository says is ever run: no hook, filter or alias. A repository is input from
strangers, so sizes, depths and steps have limits, and an object counts only if it has the hash that is its
name. Files and memory come through a Host, and
only who gives a Writer as well can change anything. Services 94

The formats are those that git's own manual has: gitformat-pack(5), gitformat-loose(5), gitformat-index(5),
gitrepository-layout(5), gitrevisions(7) and gitignore(5).
*/
package git

import "lib:crypto/hash"
import "lib:fmt"

DIR :: ".git"

ID_BYTES :: hash.SHA1_BYTES
ID_DIGITS :: 2 * ID_BYTES
Id :: [ID_BYTES]u8

PATH_BYTES_MOST   :: 1024 // our choice: as of a path on our volumes
OBJECT_BYTES_MOST :: 40 << 20 // our choice: two of these are needed at a time, and a program has 128 MiB
FILE_BYTES_MOST   :: 24 << 20 // our choice: of the index, packed-refs and the like, which are read as a whole

Error :: enum u8 {
	None,
	Missing, // there is no such file, object or name
	Damaged,
	Too_Large,
	Too_Deep,
	Too_Many,
	Ambiguous, // more than one object begins like that
	Disk,
	No_Memory,
	Elsewhere, // .git is not a folder, but says that the repository is somewhere else
	Unknown_Format,
	Wrong_Kind, // it is there, but is no commit or folder
	Busy, // another program is writing it
	Locked, // another git has left a file that says so
	Moved, // it is not what it was a moment ago
	Refused, // nothing can be written there, or have that name
	Full,
	Unmerged, // the index has it from both sides of a merge
	Unfinished, // another git has begun something
	Nothing, // is different
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None           = "",
		.Missing        = "not found",
		.Damaged        = "damaged",
		.Too_Large      = "too large",
		.Too_Deep       = "folders or references are nested too deep",
		.Too_Many       = "there are too many entries",
		.Ambiguous      = "more than one object begins like that",
		.Disk           = "the disk failed",
		.No_Memory      = "not enough memory",
		.Elsewhere      = "its .git folder is somewhere else",
		.Unknown_Format = "this format is not supported",
		.Wrong_Kind     = "this is another kind of object",
		.Busy           = "another program is writing it",
		.Locked         = "another git has locked it",
		.Moved          = "another program changed it at the same time",
		.Refused        = "cannot write there, or the name is not allowed",
		.Full           = "the disk is full",
		.Unmerged       = "it has a merge conflict. Resolve it, then git add it",
		.Unfinished     = "a merge, cherry-pick or revert is in progress",
		.Nothing        = "there is nothing to commit",
	}
	return texts[error]
}

// A file or folder, as the disk has it
Found :: struct {
	name:      string, // only from `list`, until its next call
	size:      u64,
	modified:  i64, // seconds since 1970 in UTC, or 0
	is_folder: bool,
}

// What the caller does for this package. All paths begin at the folder that has .git in it, with / between names, and
// were checked to lead only down from there.
Host :: struct {
	find: proc "contextless" (path: string) -> (found: Found, error: Error),
	load: proc "contextless" (path: string, offset: u64, into: []u8) -> (count: int, error: Error), // fewer than asked for only at the end
	list: proc "contextless" (folder: string, at: ^u64) -> (found: Found, more: bool, error: Error), // from 0 on
	take: proc "contextless" (bytes: int) -> []u8, // memory of zeros, at an address for any type, or nil
	give: proc "contextless" (memory: []u8), // back, all that one `take` returned
}

// What the caller does besides that for whoever changes a repository. One file is written at a time, and others are read
// meanwhile. Whoever only reads has none of it.
Writer :: struct {
	folder: proc "contextless" (path: string) -> Error, // makes one. It is fine if it is there
	// A file in place of the one that is there, if any. That one stays, and can be read, until `keep`, and nobody else can
	// write it from here on. After an error of `put` only `forget` can follow.
	begin:  proc "contextless" (path: string) -> Error,
	put:    proc "contextless" (bytes: []u8) -> Error,
	keep:   proc "contextless" () -> Error, // now it is there as a whole, also after a power cut
	forget: proc "contextless" (),
}

CHUNK_BYTES :: 64 * 1024 // of packs and their indexes, as many as our volumes read at a time
CHUNKS      :: 48 // our choice
PACKS_MOST  :: 256 // our choice
DEEP_MOST   :: 4095 // deltas on deltas: as many as git itself writes at most

// All that is needed to read objects. Some 500 KiB: a global, or memory of its own.
Store :: struct {
	host:         Host,
	writer:       Writer,
	packing:      ^Packing, // for writing objects, once there was one
	chunks:       [CHUNKS]Chunk,
	chunk_memory: []u8, // for all of them
	clock:        u64, // rises with each use of a chunk
	packs:        [PACKS_MOST]Pack,
	pack_count:   int,
	pack_last:    int, // where the last object was
	object_count: u64, // in all packs that were looked at
	pack_skipped: bool, // one of them has an index that is not read here
	chain:        [DEEP_MOST]Step, // the deltas to one object
	rooms:        [2][]u8, // an object and what it is made from, by turns
	inflater:     Inflater,
	packed_refs:  []u8,
	shallow:      []u8, // the file with commits whose parents are left out
	settings:     Settings,
}

@(private)
Chunk :: struct {
	bytes: []u8, // that are there
	file:  u32, // the number of its pack twice, and 1 more for the index of that
	block: u64,
	used:  u64, // when, or 0: there is nothing in it
}

// What the repository says about itself, as far as it matters for reading
Settings :: struct {
	file_mode:   bool, // whether the right to run a file means anything in the working files
	ignore_case: bool,
	line_ends:   enum u8 {Unsaid, Kept, Changed}, // core.autocrlf
}

// Looks over a repository. `s` is all zeros before that.
open :: proc "contextless" (s: ^Store, host: Host) -> Error {
	s.host = host
	dir := host.find(DIR) or_return
	if !dir.is_folder {
		return .Elsewhere
	}
	if _, error := host.find(DIR + "/commondir"); error != .Missing {
		return .Elsewhere if error == .None else error
	}
	settings_read(s) or_return
	s.packed_refs = file_load(s, DIR + "/packed-refs", missing = true) or_return
	s.shallow = file_load(s, DIR + "/shallow", missing = true) or_return
	return packs_open(s)
}

// A whole file, in memory of its own. With `missing` one that is not there is empty.
file_load :: proc "contextless" (s: ^Store, path: string, missing := false) -> (bytes: []u8, error: Error) {
	found, wrong := s.host.find(path)
	if wrong == .Missing && missing {
		return nil, .None
	}
	if wrong != .None {
		return nil, wrong
	}
	if found.is_folder {
		return nil, .Wrong_Kind
	}
	if found.size > FILE_BYTES_MOST {
		return nil, .Too_Large
	}
	if found.size == 0 {
		return nil, .None
	}
	bytes = take(s, int(found.size)) or_return
	count: int
	if count, error = s.host.load(path, 0, bytes); error == .None && count < len(bytes) {
		error = .Disk // it became shorter meanwhile
	}
	if error != .None {
		s.host.give(bytes)
		bytes = nil
	}
	return
}

// Gives back what file_load returned.
file_give :: proc "contextless" (s: ^Store, bytes: []u8) {
	if bytes != nil {
		s.host.give(bytes)
	}
}

take :: proc "contextless" (s: ^Store, bytes: int) -> (memory: []u8, error: Error) {
	memory = s.host.take(bytes)
	return memory, .None if memory != nil else .No_Memory
}

// Twice the memory, with what was in it. For lists that grow.
@(private)
grow :: proc "contextless" (s: ^Store, list: ^[]$T, least, most: int) -> Error {
	if len(list) >= most {
		return .Too_Many
	}
	count := min(max(2 * len(list), least), most)
	memory := take(s, count * size_of(T)) or_return
	bigger := ([^]T)(raw_data(memory))[:count]
	copy(bigger, list^)
	list_give(s, list)
	list^ = bigger
	return .None
}

@(private)
list_give :: proc "contextless" (s: ^Store, list: ^[]$T) {
	if list^ != nil {
		s.host.give(([^]u8)(raw_data(list^))[:len(list) * size_of(T)])
	}
	list^ = nil
}

// -- Names of objects --

id_read :: proc "contextless" (text: string) -> (id: Id, ok: bool) {
	if len(text) < ID_DIGITS {
		return
	}
	for i in 0 ..< ID_DIGITS {
		digit := fmt.hex_digit(text[i])
		if digit > 15 {
			return {}, false
		}
		id[i / 2] = id[i / 2] << 4 | u8(digit)
	}
	return id, true
}

id_write :: proc "contextless" (id: Id, text: ^[ID_DIGITS]u8) -> string {
	digits := "0123456789abcdef"
	for b, i in id {
		text[2 * i], text[2 * i + 1] = digits[b >> 4], digits[b & 15]
	}
	return string(text[:])
}

// As their bytes are sorted
@(private)
compare_bytes :: proc "contextless" (a, b: string) -> int {
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] != b[i] {
			return int(a[i]) - int(b[i])
		}
	}
	return len(a) - len(b)
}

// -- Sorting --

// A heap sort, as nobody knows how many there are.
@(private)
sort :: proc "contextless" (list: []$T, before: proc "contextless" (a, b: ^T) -> bool) {
	down :: proc "contextless" (list: []T, from: int, before: proc "contextless" (a, b: ^T) -> bool) {
		i := from
		for {
			last := i
			for child in 2 * i + 1 ..= 2 * i + 2 {
				if child < len(list) && before(&list[last], &list[child]) {
					last = child
				}
			}
			if last == i {
				return
			}
			list[i], list[last] = list[last], list[i]
			i = last
		}
	}
	for i := len(list) / 2 - 1; i >= 0; i -= 1 {
		down(list, i, before)
	}
	for end := len(list) - 1; end > 0; end -= 1 {
		list[0], list[end] = list[end], list[0]
		down(list[:end], 0, before)
	}
}

// -- Text --

// Takes a line off, without its end.
@(private)
line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
	if rest^ == "" {
		return
	}
	line = to_first(rest^, '\n')
	rest^ = rest[min(len(line) + 1, len(rest)):]
	return line, true
}

// What is before a character, or all of it.
@(private)
to_first :: proc "contextless" (text: string, c: u8) -> string {
	for i in 0 ..< len(text) {
		if text[i] == c {
			return text[:i]
		}
	}
	return text
}

@(private)
trim :: proc "contextless" (text: string) -> string {
	is_space :: proc "contextless" (c: u8) -> bool {
		return c == ' ' || c == '\t' || c == '\r' || c == '\n'
	}
	start, end := 0, len(text)
	for start < end && is_space(text[start]) {
		start += 1
	}
	for end > start && is_space(text[end - 1]) {
		end -= 1
	}
	return text[start:end]
}

begins :: proc "contextless" (text, start: string) -> bool {
	return len(text) >= len(start) && text[:len(start)] == start
}

@(private)
number_read :: proc "contextless" (text: string) -> (value: u64, ok: bool) {
	if len(text) == 0 || len(text) > 18 {
		return
	}
	for i in 0 ..< len(text) {
		if text[i] < '0' || text[i] > '9' {
			return
		}
		value = value * 10 + u64(text[i] - '0')
	}
	return value, true
}

@(private)
big_u32 :: proc "contextless" (b: []u8) -> u32 {
	return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
}

// Whether a path of a repository can only lead down, and not into .git: neither the names of a tree nor those in the
// index can be ., .., .git or empty. On our volumes .GIT is the same folder.
is_path :: proc "contextless" (path: string) -> bool {
	start := 0
	for end in 0 ..= len(path) {
		if end < len(path) && path[end] != '/' {
			if path[end] == 0 {
				return false
			}
			continue
		}
		name := path[start:end]
		if name == "" || name == "." || name == ".." || fmt.equal_fold(name, DIR) {
			return false
		}
		start = end + 1
	}
	return len(path) <= PATH_BYTES_MOST
}

// Whether a path is one that no system takes for something else: on some of them a name is .git also with blanks or points
// behind it, with : and more, as git~1, or with characters between that nobody sees. git-config(1), core.protectNTFS and
// core.protectHFS
path_is_safe :: proc "contextless" (path: string) -> bool {
	if !is_path(path) {
		return false
	}
	rest := path
	for rest != "" {
		name := to_first(rest, '/')
		rest = rest[min(len(name) + 1, len(rest)):]
		for bad in ([2]string{DIR, "git~1"}) {
			if is_like(name, bad) {
				return false
			}
		}
	}
	return true

	is_like :: proc "contextless" (name, bad: string) -> bool {
		count := 0 // of `bad` that were there
		for i := 0; i < len(name); {
			if skip := unseen(name[i:]); skip > 0 {
				i += skip
				continue
			}
			c := name[i]
			if c == ':' || c == '\\' {
				break
			}
			if count < len(bad) ? fmt.lower(c) != bad[count] : c != ' ' && c != '.' {
				return false
			}
			count = min(count + 1, len(bad))
			i += 1
		}
		return count == len(bad)
	}

	// Those that the file system of macOS leaves out of a comparison, all of three bytes: U+200C to U+200F, U+202A to U+202E,
	// U+206A to U+206F and U+FEFF
	unseen :: proc "contextless" (text: string) -> int {
		if len(text) < 3 {
			return 0
		}
		if text[0] == 0xE2 && text[1] == 0x80 && ((text[2] >= 0x8C && text[2] <= 0x8F) || (text[2] >= 0xAA && text[2] <= 0xAE)) {
			return 3
		}
		return 3 if (text[0] == 0xE2 && text[1] == 0x81 && text[2] >= 0xAA && text[2] <= 0xAF) || begins(text, "\uFEFF") else 0
	}
}

// -- What the repository says about itself --

// Only a few lines of its config matter, and only in this file: what it includes is not read. git-config(1)
@(private)
settings_read :: proc "contextless" (s: ^Store) -> Error {
	s.settings = {file_mode = true}
	bytes := file_load(s, DIR + "/config", missing = true) or_return
	defer file_give(s, bytes)
	r := Config{rest = string(bytes)}
	version := u64(0)
	strange := false
	buffer: [256]u8
	for key, value in config_next(&r, buffer[:]) {
		yes := fmt.equal_fold(value, "true") || fmt.equal_fold(value, "yes") || fmt.equal_fold(value, "on") || value == "1"
		if fmt.equal_fold(r.section, "core") {
			switch {
			case fmt.equal_fold(key, "filemode"):   s.settings.file_mode = yes
			case fmt.equal_fold(key, "ignorecase"): s.settings.ignore_case = yes
			case fmt.equal_fold(key, "autocrlf"):   s.settings.line_ends = .Changed if yes || fmt.equal_fold(value, "input") else .Kept
			case fmt.equal_fold(key, "repositoryformatversion"):
				ok: bool
				version, ok = number_read(value)
				strange |= !ok
			}
		} else if fmt.equal_fold(r.section, "extensions") {
			// Those that change nothing for whoever only reads what we read
			known := false
			for name in ([?]string{"noop", "preciousobjects", "partialclone", "worktreeconfig", "relativeworktrees"}) {
				known |= fmt.equal_fold(key, name)
			}
			known |= fmt.equal_fold(key, "objectformat") && fmt.equal_fold(value, "sha1")
			known |= fmt.equal_fold(key, "refstorage") && fmt.equal_fold(value, "files")
			strange |= !known
		}
	}
	return .Unknown_Format if version > 1 || strange else .None
}

// Goes through a configuration file of git. git-config(1), "Syntax"
Config :: struct {
	rest:    string,
	section: string, // of the last key, with the name in quotes behind it, if it has one
}

// The next key, and its value as it is meant: without quotes, comments and escapes, and "true" if there is only the key. What
// does not fit into `buffer` is cut off. A value that goes on in the next line ends with this one.
config_next :: proc "contextless" (r: ^Config, buffer: []u8) -> (key, value: string, ok: bool) {
	for line in line_next(&r.rest) {
		text := trim(line)
		if text == "" || text[0] == '#' || text[0] == ';' {
			continue
		}
		if text[0] == '[' {
			r.section = trim(to_first(text[1:], ']'))
			continue
		}
		key = to_first(text, '=')
		if len(key) == len(text) {
			return text, "true", true
		}
		rest := trim(text[len(key) + 1:])
		count, end := 0, 0 // `end`: without the blanks that nothing follows
		is_quoted := false
		for i := 0; i < len(rest) && count < len(buffer); i += 1 {
			c := rest[i]
			switch {
			case c == '"':
				is_quoted = !is_quoted
				end = count
				continue
			case (c == '#' || c == ';') && !is_quoted:
				return trim(key), string(buffer[:end]), true
			case c == '\\' && i + 1 < len(rest):
				i += 1
				switch rest[i] {
				case 'n': c = '\n'
				case 't': c = '\t'
				case 'b': c = '\b'
				case:     c = rest[i]
				}
			}
			buffer[count] = c
			count += 1
			end = count if is_quoted || (c != ' ' && c != '\t') else end
		}
		return trim(key), string(buffer[:end]), true
	}
	return
}