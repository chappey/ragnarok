#+vet !unused-procedures
package git

import "lib:strings"

/*
What .gitattributes say about a file on its way into the repository: whether its lines are to end with \n, and whether it
has to go through something first that only the git of another system has, such as a filter. gitattributes(5)
*/

Attributes :: struct {
	levels: [FOLDERS_DEEP_MOST]Attributes_File, // from the top down to the folder that the last file was in
	count:  int,
	own:    []u8, // .git/info/attributes, which counts before all others
	is_own: bool, // that was read
}

@(private)
Attributes_File :: struct {
	folder: string,
	bytes:  []u8,
}

@(private)
Attribute_Text :: enum u8 {
	Unsaid,
	Set,
	Unset,
	Auto,
}

@(private)
Attribute_Rule :: struct {
	text:   Attribute_Text,
	eol:    bool, // it is said how lines end, so it is a text
	filter: bool,
	code:   bool, // it is in another encoding among the working files
	ident:  bool,
	macro:  bool, // names are given a meaning, which is not read here
}

attributes_end :: proc "contextless" (s: ^Store, a: ^Attributes) {
	for level in a.levels[:a.count] {
		file_give(s, level.bytes)
	}
	file_give(s, a.own)
	a^ = {}
}

// What is said about a path. It is cheap if that is in or near the same folder as the one before. The path has to stay.
// Of several lines the last one counts, and a file further down before one above.
@(private)
attributes_of :: proc "contextless" (s: ^Store, a: ^Attributes, path: string) -> (r: Attribute_Rule, error: Error) {
	if !a.is_own {
		a.own = file_load(s, DIR + "/info/attributes", missing = true) or_return
		a.is_own = true
	}
	for a.count > 0 && !holds(a.levels[a.count - 1].folder, path) {
		a.count -= 1
		file_give(s, a.levels[a.count].bytes)
	}
	start := 0
	if a.count > 0 {
		folder := a.levels[a.count - 1].folder
		start = len(folder) + 1 if folder != "" else 0
	} else {
		attributes_load(s, a, "") or_return
	}
	for i in start ..< len(path) {
		if path[i] == '/' {
			attributes_load(s, a, path[:i]) or_return
		}
	}
	for level in a.levels[:a.count] {
		below := path if level.folder == "" else path[len(level.folder) + 1:]
		attributes_read(&r, string(level.bytes), below, s.settings.ignore_case)
	}
	attributes_read(&r, string(a.own), path, s.settings.ignore_case)
	return

	holds :: proc "contextless" (folder, path: string) -> bool {
		return folder == "" || (len(path) > len(folder) && path[len(folder)] == '/' && path[:len(folder)] == folder)
	}
}

@(private)
attributes_load :: proc "contextless" (s: ^Store, a: ^Attributes, folder: string) -> Error {
	if a.count == len(a.levels) {
		return .Too_Deep
	}
	path: [PATH_BYTES_MOST + 16]u8
	n := copy(path[:], folder)
	if n > 0 {
		path[n] = '/'
		n += 1
	}
	n += copy(path[n:], ".gitattributes")
	bytes := file_load(s, string(path[:n]), missing = true) or_return
	a.levels[a.count] = {folder, bytes}
	a.count += 1
	return .None
}

@(private)
attributes_read :: proc "contextless" (r: ^Attribute_Rule, text, path: string, ignore_case: bool) {
	word_next :: proc "contextless" (rest: ^string) -> string {
		for rest^ != "" && (rest[0] == ' ' || rest[0] == '\t') {
			rest^ = rest[1:]
		}
		word := rest^
		for i in 0 ..< len(word) {
			if word[i] == ' ' || word[i] == '\t' {
				word = word[:i]
				break
			}
		}
		rest^ = rest[len(word):]
		return word
	}
	lines := text[len("\uFEFF"):] if begins(text, "\uFEFF") else text
	for whole in line_next(&lines) {
		line := strings.trim_controls(whole)
		pattern := word_next(&line)
		if pattern == "" || pattern[0] == '#' {
			continue
		}
		if begins(pattern, "[attr]") || pattern[0] == '"' { // a name for others, or a path that is written with \
			r.macro = true
			continue
		}
		if pattern[0] == '!' {
			continue
		}
		if fits, _ := ignore_fits(pattern, path, false, ignore_case); !fits {
			continue
		}
		for {
			word := word_next(&line)
			if word == "" {
				break
			}
			sign := word[0]
			name := to_first(word[1:] if sign == '-' || sign == '!' else word, '=')
			value := word[len(name) + 1:] if len(name) < len(word) && sign != '-' && sign != '!' else ""
			is_set := sign != '-' && sign != '!'
			switch name {
			case "text", "crlf":
				switch {
				case sign == '!':     r.text = .Unsaid
				case sign == '-':     r.text = .Unset
				case value == "auto": r.text = .Auto
				case:                 r.text = .Set
				}
			case "binary":                r.text = .Unset if sign != '-' && sign != '!' else .Unsaid
			case "eol":                   r.eol = is_set
			case "filter":                r.filter = is_set
			case "working-tree-encoding": r.code = is_set && !strings.equal_fold(value, "UTF-8")
			case "ident":                 r.ident = is_set
			}
		}
	}
}
