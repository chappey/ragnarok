package build

import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"
import "../../userspace/lib/system/manual"
import "../host"

/*
Whether what cites our documents is right: every "Services 22.13" in the sources and the documents names a section that
is there, no two have one number, and every link in a document leads to a file, and to a heading of it. What other
specifications have is not looked at. Services 90.5

A document is docs/<name>.md, or a folder docs/<name>/ with a file for each section, such as 22-registry.md. The system has
it as one file either way.
*/

DOCS_FOLDERS :: []string{"docs", "kernel", "meta", "userspace"}
DOCS_ENDINGS :: []string{".md", ".odin", ".asm"}

@(private = "file")
Place :: struct {
	path: string,
	line: int,
}

// The text of one of manual.documents.
document_read :: proc(name: string) -> []byte {
	file := document_path(name)
	if !os.is_dir(file) {
		return host.read_file(file)
	}
	parts: [dynamic]string
	for path in document_files(file) {
		append(&parts, string(host.read_file(path)))
	}
	text, _ := strings.replace_all(strings.join(parts[:], "\n"), "](../", "](") // it lies one folder higher then
	return transmute([]byte)text
}

@(private = "file")
document_path :: proc(name: string) -> string {
	folder := fmt.tprintf("docs/%s", strings.to_lower(name))
	return folder if os.is_dir(folder) else fmt.tprintf("%s.md", folder)
}

// The introduction, and then the sections by their numbers.
@(private = "file")
document_files :: proc(folder: string) -> []string {
	paths: [dynamic]string
	files_below(folder, &paths)
	slice.sort_by(paths[:], proc(a, b: string) -> bool { return file_section(a) < file_section(b) })
	return paths[:]
}

// The number in the name of a file such as docs/services/22-registry.md, or 0.
@(private = "file")
file_section :: proc(path: string) -> int {
	number, _ := manual.number_read(strings.trim_left(slashpath.base(path, false), "0"))
	return number.section
}

// Prints each fault with its place, and returns how many there are.
docs_check :: proc() -> (faults: int) {
	fault :: proc(faults: ^int, path: string, line: int, format: string, args: ..any) {
		faults^ += 1
		fmt.eprintfln("%s:%d: %s", path, line, fmt.tprintf(format, ..args))
	}

	sections: map[string]map[manual.Number]Place // of each document
	anchors: map[string]map[string]bool // of the headings in each file, as GitHub makes them
	split: map[string]string // the document that a file is a part of
	paths: [dynamic]string
	append(&paths, "README.md", "CONTRIBUTING.md")
	for folder in DOCS_FOLDERS {
		files_below(folder, &paths)
	}
	slice.sort(paths[:])
	for name in manual.documents {
		path := document_path(name)
		if !os.exists(path) {
			host.fail("docs/ has no %s, which lib:system/manual names", name)
		}
		if os.is_dir(path) {
			for file in document_files(path) {
				split[file] = path
			}
		}
	}
	for path in paths {
		if !strings.has_suffix(path, ".md") {
			continue
		}
		document := split[path] or_else path
		if document not_in sections {
			sections[document] = {}
		}
		anchors[path] = {}
		known, titles := &sections[document], &anchors[path]
		fenced := false
		for line, i in strings.split_lines(string(host.read_file(path))) {
			fenced ~= strings.has_prefix(strings.trim_space(line), "```")
			m, is_mark := manual.mark_read(line)
			if !is_mark || fenced {
				continue
			}
			if m.level > 0 {
				titles[anchor_of(line[m.level + 1:])] = true
			}
			if m.number == {} {
				continue
			}
			if first, twice := known[m.number]; twice {
				fault(&faults, path, i + 1, "the number %s is taken by %s:%d", number_text(m.number), first.path, first.line)
			}
			if document != path && m.number.section != file_section(path) {
				fault(&faults, path, i + 1, "the number %s belongs into another file", number_text(m.number))
			}
			known[m.number] = {path, i + 1}
		}
	}
	for path in paths {
		is_document := strings.has_suffix(path, ".md")
		fenced := false
		for line, i in strings.split_lines(string(host.read_file(path))) {
			r := manual.Reader{text = line}
			for c in manual.next(&r) {
				if c.number not_in sections[document_path(manual.documents[c.document])] {
					fault(&faults, path, i + 1, "%s has no section %s", manual.documents[c.document], number_text(c.number))
				}
			}
			fenced ~= strings.has_prefix(strings.trim_space(line), "```")
			if !is_document || fenced {
				continue
			}
			for n in sections_named(line) {
				if n not_in sections[split[path] or_else path] {
					fault(&faults, path, i + 1, "there is no section %s here", number_text(n))
				}
			}
			rest := line
			for target in link_next(&rest) {
				if strings.contains(target, "://") {
					continue
				}
				name, _, anchor := strings.partition(target, "#")
				to := slashpath.join({slashpath.dir(path), name}) if name != "" else path
				if !os.exists(to) {
					fault(&faults, path, i + 1, "there is no %s", to)
				} else if titles, is_known := anchors[to]; anchor != "" && is_known && anchor not_in titles {
					fault(&faults, path, i + 1, "%s has no heading for #%s", to, anchor)
				}
			}
		}
	}
	return
}

docs_fail :: proc(faults: int) {
	if faults > 0 {
		host.fail("%d citations or links in the documents and the sources lead nowhere", faults)
	}
}

@(private = "file")
number_text :: proc(n: manual.Number) -> string {
	return fmt.tprintf("%d.%d", n.section, n.point) if n.point > 0 else fmt.tprint(n.section)
}

// All files below a folder that can cite something.
@(private = "file")
files_below :: proc(folder: string, paths: ^[dynamic]string) {
	infos, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		host.fail("cannot read %s: %v", folder, err)
	}
	for info in infos {
		path := fmt.aprintf("%s/%s", folder, info.name)
		if info.type == .Directory {
			files_below(path, paths)
			continue
		}
		for ending in DOCS_ENDINGS {
			if strings.has_suffix(path, ending) {
				append(paths, path)
			}
		}
	}
}

// The sections of the same document that a line names in parentheses, as in (22.13) or (3, 24.12).
@(private = "file")
sections_named :: proc(line: string) -> []manual.Number {
	found: [dynamic]manual.Number
	is_code := false
	for i in 0 ..< len(line) {
		if line[i] == '`' {
			is_code = !is_code
		}
		if is_code || line[i] != '(' {
			continue
		}
		inside := line[i + 1:]
		inside = inside[:max(strings.index_byte(inside, ')'), 0)]
		for part in strings.split(inside, ", ") {
			n, count := manual.number_read(part)
			if n.point == 0 || count < len(part) {
				break
			}
			append(&found, n)
		}
	}
	return found[:]
}

// Where the next link of a line of Markdown leads, but none in code.
@(private = "file")
link_next :: proc(rest: ^string) -> (target: string, ok: bool) {
	is_code := false
	for i in 0 ..< len(rest^) {
		if rest[i] == '`' {
			is_code = !is_code
		}
		if is_code || !strings.has_prefix(rest[i:], "](") {
			continue
		}
		from := i + 2
		length := strings.index_byte(rest[from:], ')')
		if length < 0 {
			break
		}
		target = rest[from:][:length]
		rest^ = rest[from + length:]
		return target, true
	}
	rest^ = ""
	return
}

// What a heading is called in an address: in small letters, without punctuation, and with - for each blank.
@(private = "file")
anchor_of :: proc(title: string) -> string {
	b := strings.builder_make()
	for c in strings.to_lower(title) {
		switch c {
		case ' ', '-': strings.write_byte(&b, '-')
		case 'a' ..= 'z', '0' ..= '9', '_', 0x80 ..= max(rune): strings.write_rune(&b, c)
		}
	}
	return strings.to_string(b)
}
