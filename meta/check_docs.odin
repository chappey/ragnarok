package meta

import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"
import "../userspace/lib/cite"

/*
Whether what cites our documents is right: every "Services 22.13" in the sources and the documents names a section that
is there, no two have one number, and every link in a document leads to a file, and to a heading of it. What other
specifications have is not looked at. Services 90.5
*/

DOCS_FOLDERS :: []string{"docs", "kernel", "meta", "tests", "userspace"}
DOCS_ENDINGS :: []string{".md", ".odin", ".asm"}
// It tests what finds citations, with some that lead nowhere.
DOCS_EXCEPT :: "tests/cite.odin"

@(private = "file")
Document :: struct {
	sections: map[cite.Number]int, // and the line that each is in
	anchors:  map[string]bool, // of the headings, as GitHub makes them
}

// Prints each fault with its place, and returns how many there are.
docs_check :: proc() -> (faults: int) {
	fault :: proc(faults: ^int, path: string, line: int, format: string, args: ..any) {
		faults^ += 1
		fmt.eprintfln("%s:%d: %s", path, line, fmt.tprintf(format, ..args))
	}

	known: map[string]Document
	cited: [len(cite.documents)]Document
	paths: [dynamic]string
	append(&paths, "README.md")
	for folder in DOCS_FOLDERS {
		files_below(folder, &paths)
	}
	slice.sort(paths[:])
	for path in paths {
		if !strings.has_suffix(path, ".md") {
			continue
		}
		d: Document
		fenced := false
		for line, i in strings.split_lines(string(read_file(path))) {
			fenced ~= strings.has_prefix(strings.trim_space(line), "```")
			m, is_mark := cite.mark_read(line)
			if !is_mark || fenced {
				continue
			}
			if m.level > 0 {
				d.anchors[anchor_of(line[m.level + 1:])] = true
			}
			if m.number == {} {
				continue
			}
			if first, twice := d.sections[m.number]; twice {
				fault(&faults, path, i + 1, "the number %s is taken by line %d", number_text(m.number), first)
			}
			d.sections[m.number] = i + 1
		}
		known[path] = d
	}
	for name, i in cite.documents {
		d, there := known[fmt.tprintf("docs/%s.md", strings.to_lower(name))]
		if !there {
			fail("docs/ has no %s, which lib:cite names", name)
		}
		cited[i] = d
	}

	for path in paths {
		is_document := strings.has_suffix(path, ".md")
		fenced := false
		for line, i in strings.split_lines(string(read_file(path))) {
			r := cite.Reader{text = line if path != DOCS_EXCEPT else ""}
			for c in cite.next(&r) {
				if c.number not_in cited[c.document].sections {
					fault(&faults, path, i + 1, "%s has no section %s", cite.documents[c.document], number_text(c.number))
				}
			}
			fenced ~= strings.has_prefix(strings.trim_space(line), "```")
			if !is_document || fenced {
				continue
			}
			for n in sections_named(line) {
				if n not_in known[path].sections {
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
				} else if d, is_known := known[to]; anchor != "" && is_known && anchor not_in d.anchors {
					fault(&faults, path, i + 1, "%s has no heading for #%s", to, anchor)
				}
			}
		}
	}
	return
}

docs_fail :: proc(faults: int) {
	if faults > 0 {
		fail("%d citations or links in the documents and the sources lead nowhere", faults)
	}
}

@(private = "file")
number_text :: proc(n: cite.Number) -> string {
	return fmt.tprintf("%d.%d", n.section, n.point) if n.point > 0 else fmt.tprint(n.section)
}

// All files below a folder that can cite something.
@(private = "file")
files_below :: proc(folder: string, paths: ^[dynamic]string) {
	infos, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", folder, err)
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
sections_named :: proc(line: string) -> []cite.Number {
	found: [dynamic]cite.Number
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
			n, count := cite.number_read(part)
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
