/*
What a repository of git has: its history, what a commit changed, and what has changed since. It only reads, as the
terminal gives it the folder of the repository to read and nothing else. Services 94
Try: git log --oneline -5

  git.odin    what was asked for, files and memory for lib:git, and text
  log.odin    commits, tags and the names of both
  patch.odin  how two files differ
  status.odin the working files
*/
package git_tool

import "lib:fmt"
import "lib:git"
import "lib:ipc"
import "lib:tool"

g_store: git.Store
g_near: ^ipc.Files // the folder that has .git in it
g_below: string // the way from there to the folder that the user is in
g_columns: int // of the screen, or 0

Revision :: struct {
	id:     git.Id,
	is_out: bool, // what leads to it is ruled out
}

g_revisions: [2 * tool.OPERANDS_MOST]Revision
g_revision_count: int
g_paths: [tool.OPERANDS_MOST]string // from the top of the repository
g_path_count: int
g_path_text: [32 << 10]u8
g_path_used: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, verb, words := tool.open(start)
	g_near, g_below = tool.g_near, tool.g_below
	if g_near == nil {
		tool.fail("it was given no repository")
	}
	g_columns, _ = tool.screen_size()
	if error := git.open(&g_store, {find, load, list, take, give}); error != .None {
		tool.fail("the repository cannot be read: ", git.error_text(error))
	}
	switch verb {
	case "status":
		words_read(words, only_paths = true)
		status_put()
	case "log":
		words_read(words)
		log_put()
	case "show":
		show_put(words)
	case "diff":
		words_read(words)
		diff_put()
	case "branch":
		names_put("refs/heads/")
	case "tag":
		names_put("refs/tags/")
	}
	tool.finish()
}

check :: proc "contextless" (error: git.Error, about: ..string) {
	if error == .None {
		return
	}
	text: [512]u8
	count := 0
	for part in about {
		count += copy(text[count:], part)
	}
	tool.fail(string(text[:count]), ": ", git.error_text(error), ", as one of its packs has an index of the first version" if error == .Missing && g_store.pack_skipped else "")
}

// -- The words --

// First revisions, among them those with .. between two, and then paths. A -- before the paths says that no more
// revisions come.
words_read :: proc "contextless" (words: []tool.Word, only_paths := false) {
	paths_at := 0 if only_paths else len(words)
	for i in 0 ..< len(words) - plain_count() {
		if i >= paths_at {
			break
		}
		if !revision_add(words[i].text) {
			paths_at = i
			if _, error := find(path_of(words[i].text)); error != .None {
				tool.fail(words[i].text, " is no revision and no path here. Behind a -- it is a path in any case")
			}
			g_path_used = 0
		}
	}
	if !only_paths {
		paths_at = min(paths_at, len(words) - plain_count())
	}
	for word in words[paths_at:] {
		g_paths[g_path_count] = path_of(word.text)
		g_path_count += 1
	}
}

// How many words come behind a --.
plain_count :: proc "contextless" () -> (count: int) {
	at, plain := 0, false
	for text in ipc.arg_next(&at) {
		if plain {
			count += 1
		}
		plain |= text == "--"
	}
	return
}

revision_add :: proc "contextless" (text: string) -> bool {
	add :: proc "contextless" (text: string, is_out: bool) -> bool {
		id, error := git.revision_read(&g_store, text if text != "" else "HEAD")
		if error == .Missing {
			return false
		}
		check(error, text)
		g_revisions[g_revision_count] = {id, is_out}
		g_revision_count += 1
		return true
	}
	if at := fmt.find_fold(text, ".."); at >= 0 && text != ".." && !git.begins(text, "../") {
		if git.begins(text[at:], "...") {
			tool.fail("it does not know what is between three points, only between two: ", text)
		}
		if !add(text[:at], true) {
			return false
		}
		if !add(text[at + 2:], false) {
			g_revision_count -= 1
			return false
		}
		return true
	}
	if len(text) > 1 && text[0] == '^' {
		return add(text[1:], true)
	}
	return add(text, false)
}

// A path as the user has it, from the top of the repository.
path_of :: proc "contextless" (text: string) -> string {
	start := g_path_used
	room := g_path_text[start:]
	count := 0
	rest := [2]string{g_below, text}
	if len(text) > 0 && text[0] == '/' {
		rest[0] = ""
	}
	for &part in rest {
		for name in ipc.path_next(&part) {
			switch name {
			case "", ".":
			case "..":
				if count == 0 {
					tool.fail("outside of the repository: ", text)
				}
				for count > 0 {
					count -= 1
					if room[count] == '/' {
						break
					}
				}
			case:
				if count + 1 + len(name) > len(room) || count + 1 + len(name) > git.PATH_BYTES_MOST {
					tool.fail("too long: ", text)
				}
				if count > 0 {
					room[count] = '/'
					count += 1
				}
				count += copy(room[count:], name)
			}
		}
	}
	g_path_used += count
	return string(room[:count])
}

// -- Files and memory, for lib:git --

g_open_path: [git.PATH_BYTES_MOST]u8
g_open_count := -1 // of that, or -1: nothing is open

open_path :: proc "contextless" (path: string) -> git.Error {
	if g_open_count >= 0 && string(g_open_path[:g_open_count]) == path {
		return .None
	}
	g_open_count = -1
	switch ipc.fs_call(g_near, .Open, path) {
	case .None:
	case .Not_Found, .Refused: // no file here can have such a name
		return .Missing
	case .No_Volume, .Broken, .Exists, .Not_Empty, .Full, .Busy, .No_Memory, .Not_Open:
		return .Disk
	}
	g_open_count = copy(g_open_path[:], path)
	return .None
}

find :: proc "contextless" (path: string) -> (found: git.Found, error: git.Error) {
	g_open_count = -1 // as only Open tells what a file is
	open_path(path) or_return
	c := g_near.channel
	return {size = c.size, modified = c.modified, is_folder = bool(c.is_directory)}, .None
}

load :: proc "contextless" (path: string, offset: u64, into: []u8) -> (count: int, error: git.Error) {
	open_path(path) or_return
	for count < len(into) {
		data, wrong := ipc.fs_read(g_near, offset + u64(count), min(len(into) - count, ipc.FILE_BYTES))
		if wrong != .None {
			g_open_count = -1
			return count, .Disk
		}
		if len(data) == 0 {
			break
		}
		count += copy(into[count:], data)
	}
	return
}

list :: proc "contextless" (folder: string, at: ^u64) -> (found: git.Found, more: bool, error: git.Error) {
	open_path(folder) or_return
	c := g_near.channel
	c.offset = at^
	#partial switch ipc.fs_call(g_near, .Next) {
	case .None:
	case .Not_Found:
		return
	case:
		g_open_count = -1
		return {}, false, .Disk
	}
	at^ = c.offset
	name := string(c.name[:min(c.name_count, len(c.name))])
	return {name, c.size, c.modified, bool(c.is_directory)}, true, .None
}

take :: proc "contextless" (bytes: int) -> []u8 {
	at, error := ipc.memory_try(bytes)
	return at[:bytes] if error == .None else nil
}

give :: proc "contextless" (memory: []u8) {
	ipc.memory_free(raw_data(memory), len(memory))
}

// -- Text --

Color :: enum u8 {
	None,
	Name, // of a commit
	Place,
	Gone,
	New,
}

color_put :: proc "contextless" (color: Color) {
	@(static, rodata) codes := [Color]string{.None = "\e[0m", .Name = "\e[33m", .Place = "\e[36m", .Gone = "\e[31m", .New = "\e[32m"} // ECMA-48, 8.3.117
	if g_columns > 0 {
		tool.put(codes[color])
	}
}

put :: proc "contextless" (parts: ..string) {
	for part in parts {
		tool.put(part)
	}
}

// Text from the repository. On a screen nothing in it can be a command to that, such as one for colors.
text_put :: proc "contextless" (text: string) {
	if g_columns == 0 {
		tool.put(text)
		return
	}
	from := 0
	for i := 0; i < len(text); i += 1 {
		c := text[i]
		count := 0
		if (c < ' ' && c != '\n' && c != '\t') || c == 0x7F {
			count = 1
		} else if c == 0xC2 && i + 1 < len(text) && text[i + 1] >= 0x80 && text[i + 1] < 0xA0 {
			count = 2
		}
		if count > 0 {
			tool.put(text[from:i])
			tool.put("?" if c != '\r' else "")
			from = i + count
			i = from - 1
		}
	}
	tool.put(text[from:])
}

bytes_put :: proc "contextless" (bytes: []u8) {
	text_put(string(bytes))
}

// A path as git writes one: with " around it if it has something that would end it too early, which for some places is a
// blank as well.
path_put :: proc "contextless" (before, path: string, with_blanks := false) {
	is_plain := true
	for i in 0 ..< len(path) {
		is_plain &= path[i] >= (' ' + 1 if with_blanks else ' ') && path[i] != '"' && path[i] != '\\' && path[i] != 0x7F
	}
	if is_plain {
		put(before)
		text_put(path)
		return
	}
	put("\"", before)
	for c in transmute([]u8)path {
		switch c {
		case '"':  put("\\\"")
		case '\\': put("\\\\")
		case '\t': put("\\t")
		case '\n': put("\\n")
		case '\r': put("\\r")
		case 0 ..< ' ', 0x7F:
			tool.put_bytes({'\\', '0' + c >> 6, '0' + c >> 3 & 7, '0' + c & 7})
		case:
			tool.put_bytes({c})
		}
	}
	put("\"")
}

id_put :: proc "contextless" (id: git.Id) {
	text: [git.ID_DIGITS]u8
	put(git.id_write(id, &text))
}

short_put :: proc "contextless" (id: git.Id) {
	text: [git.ID_DIGITS]u8
	short, error := git.id_short(&g_store, id, &text)
	check(error, "a pack")
	put(short)
}
