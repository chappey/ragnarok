package build

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"
import "../host"

/*
What is made from what, so that only what has changed is built again. The files of a target are found by going from its
package through every import and #load. A stamp beside what came out has a hash of all their bytes, of the commands, and of
the compiler: if that is the same now, building again would make the same. Too much counts rather than too little.
*/

Digest :: [32]u8

Source :: struct {
	digest:  Digest, // zero: there is no such file
	name:    string, // of the package, if it is Odin
	folders: []string, // that it imports
	files:   []string, // that it loads
}

// What was read so far. Each file is read once, but for those in build/, which change while we work.
Sources :: struct {
	files:   map[string]Source,
	folders: map[string][]string, // the files of a package
}

source_of :: proc(s: ^Sources, path: string) -> Source {
	is_made := strings.has_prefix(path, "build/")
	if source, ok := s.files[path]; ok && !is_made {
		return source
	}
	source: Source
	if data, err := os.read_entire_file(path, context.allocator); err == nil {
		source.digest = digest_of(data)
		if strings.has_suffix(path, ".odin") {
			source.name = package_name(string(data), path)
			source_scan(&source, string(data), path)
		}
	} else if err != .Not_Exist {
		host.fail("cannot read %s: %v", path, err)
	}
	s.files[path] = source
	return source
}

// All .odin files of a folder, also those for another system or for tests: whether they count is up to the compiler.
package_files :: proc(s: ^Sources, folder: string) -> []string {
	if files, ok := s.folders[folder]; ok {
		return files
	}
	found, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		host.fail("cannot read %s: %v", folder, err)
	}
	files: [dynamic]string
	for file in found {
		if file.type != .Directory && strings.has_suffix(file.name, ".odin") {
			append(&files, fmt.tprintf("%s/%s", folder, file.name))
		}
	}
	slice.sort(files[:])
	s.folders[folder] = files[:]
	return files[:]
}

// These files, and all that they lead to, sorted.
files_behind :: proc(s: ^Sources, from: []string) -> []string {
	seen: map[string]bool
	waiting: [dynamic]string
	append(&waiting, ..from)
	for len(waiting) > 0 {
		path := pop(&waiting)
		if seen[path] {
			continue
		}
		seen[path] = true
		source := source_of(s, path)
		append(&waiting, ..source.files)
		for folder in source.folders {
			append(&waiting, ..package_files(s, folder))
		}
	}
	files, _ := slice.map_keys(seen)
	slice.sort(files)
	return files
}

// Of all files behind some, by their names and contents, and of `more`, such as commands.
digest_behind :: proc(s: ^Sources, from: []string, more: ..string) -> Digest {
	parts: [dynamic]string
	for path in files_behind(s, from) {
		digest := source_of(s, path).digest
		append(&parts, path, string(hex.encode(digest[:])))
	}
	append(&parts, ..more)
	return digest_of(transmute([]u8)strings.join(parts[:], "\x00"))
}

digest_of :: proc(data: []u8) -> (digest: Digest) {
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, data)
	sha2.final(&h, digest[:])
	return
}

// -- What a file asks for --

/*
Finds each import and each #load in the text of a file. A `when` around it does not matter: then it counts for nothing
that is worse than building once too often. What it does not understand ends the build, as guessing could leave out a file.
*/
source_scan :: proc(source: ^Source, text, path: string) {
	folders, files: [dynamic]string
	for at := 0; at < len(text); {
		c := text[at]
		switch {
		case strings.has_prefix(text[at:], "//"):
			for at < len(text) && text[at] != '\n' {
				at += 1
			}
		case strings.has_prefix(text[at:], "/*"):
			depth := 0 // they nest
			for at < len(text) {
				if strings.has_prefix(text[at:], "/*") {
					depth += 1
					at += 2
				} else if strings.has_prefix(text[at:], "*/") {
					depth -= 1
					at += 2
					if depth == 0 {
						break
					}
				} else {
					at += 1
				}
			}
		case c == '"' || c == '\'' || c == '`':
			at = literal_end(text, at)
		case c == '#' || is_word(c):
			start := at
			at += 1
			for at < len(text) && is_word(text[at]) {
				at += 1
			}
			word := text[start:at]
			switch {
			case word == "import":
				at = blanks_skip(text, at)
				for at < len(text) && is_word(text[at]) { // another name for it
					at += 1
				}
				at = blanks_skip(text, at)
				name := literal_take(text, &at, path, word)
				if folder := import_folder(name, path); os.is_dir(folder) {
					append(&folders, folder)
				} else if folder != "" { // foreign, or not there, which the compiler will say
					append(&files, folder)
				}
			case strings.has_prefix(word, "#load"), word == "#exists":
				at = blanks_skip(text, at)
				if at == len(text) || text[at] != '(' {
					host.fail("%s: what does this %s load?", path, word)
				}
				at = blanks_skip(text, at + 1)
				if word == "#load_directory" { // nobody needs it yet
					host.fail("%s: meta/build/deps.odin does not know #load_directory", path)
				}
				name := literal_take(text, &at, path, word)
				append(&files, slashpath.clean(name if is_absolute(name) else slashpath.join({slashpath.dir(path), name})))
			}
		case:
			at += 1
		}
	}
	source.folders, source.files = folders[:], files[:]
}

// "" for what the compiler brings along, as its version stands for that. base: is read all the same: it is in each
// program, and small.
import_folder :: proc(name, path: string) -> string {
	colon := strings.index_byte(name, ':')
	if colon < 0 || is_absolute(name) {
		return slashpath.clean(name if is_absolute(name) else slashpath.join({slashpath.dir(path), name}))
	}
	collection, rest := name[:colon], name[colon + 1:]
	switch collection {
	case "kernel":         return slashpath.join({"kernel", rest})
	case "lib":            return slashpath.join({"userspace/lib", rest})
	case "base":           return slashpath.join({base_folder(), rest})
	case "core", "vendor", "system": return ""
	}
	host.fail("%s imports '%s', from a collection that meta/build/deps.odin does not know", path, name)
}

base_folder :: proc() -> string {
	root, _ := strings.replace_all(ODIN_ROOT, "\\", "/")
	return slashpath.join({root, "base"})
}

is_absolute :: proc(path: string) -> bool {
	return strings.has_prefix(path, "/") || len(path) > 2 && path[1] == ':' && (path[2] == '/' || path[2] == '\\')
}

is_word :: proc(c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c >= 0x80
}

blanks_skip :: proc(text: string, at: int) -> int {
	at := at
	for at < len(text) && (text[at] == ' ' || text[at] == '\t' || text[at] == '\r' || text[at] == '\n') {
		at += 1
	}
	return at
}

// Behind the literal that begins at `at`. Only one between ` has no escapes.
literal_end :: proc(text: string, at: int) -> int {
	quote := text[at]
	for i := at + 1; i < len(text); i += 1 {
		if text[i] == quote {
			return i + 1
		}
		if text[i] == '\\' && quote != '`' {
			i += 1
		}
	}
	return len(text)
}

literal_take :: proc(text: string, at: ^int, path, word: string) -> string {
	start := at^
	if start == len(text) || (text[start] != '"' && text[start] != '`') {
		host.fail("%s: %s needs its path as a plain text, so that meta/build/deps.odin can find the file", path, word)
	}
	at^ = literal_end(text, start)
	name := text[start + 1:max(at^ - 1, start + 1)]
	if strings.contains_rune(name, '\\') {
		host.fail("%s: write the path '%s' with /", path, name)
	}
	return name
}

// The name in the first line that is no comment and no #+ tag.
package_name :: proc(text, path: string) -> string {
	text := text
	within := false // a comment of several lines, which has its marks at the start and the end of lines here
	for line in strings.split_lines_iterator(&text) {
		if within || strings.has_prefix(line, "/*") {
			within = !strings.contains(line, "*/")
		} else if strings.has_prefix(line, "package ") {
			return strings.fields(line)[1]
		} else if line != "" && !strings.has_prefix(line, "//") && !strings.has_prefix(line, "#+") {
			break
		}
	}
	host.fail("%s does not begin with the name of its package", path)
}

// Says which packages -vet looks at: all in kernel/ and userspace/, as their files name them, so that none
// is left out because nobody thought of it.
vet_packages :: proc(s: ^Sources) -> string {
	names: [dynamic]string
	packages_find(s, "kernel", &names)
	packages_find(s, "userspace", &names)
	slice.sort(names[:])
	return strings.concatenate({"-vet-packages:", strings.join(slice.unique(names[:]), ",")})
}

packages_find :: proc(s: ^Sources, folder: string, names: ^[dynamic]string) {
	files, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		host.fail("cannot read %s: %v", folder, err)
	}
	for file in files {
		path := fmt.tprintf("%s/%s", folder, file.name)
		if file.type == .Directory {
			packages_find(s, path, names)
		} else if strings.has_suffix(file.name, ".odin") {
			append(names, source_of(s, path).name)
		}
	}
}

// -- Stamps --

// What a stamp says: what went in, and which files came out. One that somebody has written to since is not ours.
stamp_text :: proc(inputs: Digest, outputs: []string) -> (text: string, ok: bool) {
	inputs := inputs
	lines: [dynamic]string
	append(&lines, string(hex.encode(inputs[:])))
	for path in outputs {
		append(&lines, file_mark(path) or_return)
	}
	return strings.join(lines[:], "\n"), true
}

stamp_fits :: proc(stamp: string, inputs: Digest, outputs: []string) -> bool {
	there, err := os.read_entire_file(stamp, context.allocator)
	text := stamp_text(inputs, outputs) or_return
	return err == nil && string(there) == text
}

stamp_write :: proc(stamp: string, inputs: Digest, outputs: []string) {
	if text, ok := stamp_text(inputs, outputs); ok {
		host.write_file(stamp, transmute([]u8)text)
	}
}

// Tells one state of a file from another, without reading it.
file_mark :: proc(path: string) -> (mark: string, ok: bool) {
	info, err := os.stat(path, context.allocator)
	return fmt.tprintf("%s %d %d", path, info.size, info.modification_time._nsec), err == nil
}

// The tools that all targets are made with, for their stamps.
tools_mark :: proc() -> string {
	state, version, _, err := os.process_exec({command = {"odin", "version"}}, context.allocator)
	if err != nil || state.exit_code != 0 {
		host.fail("cannot run 'odin version': %v", err)
	}
	marks: [dynamic]string
	append(&marks, string(version))
	for tool in ([]string{"odin", host.NASM, host.LLD_LINK}) {
		path := host.find_tool(tool)
		append(&marks, file_mark(path) or_else path)
	}
	return strings.join(marks[:], "\n")
}
