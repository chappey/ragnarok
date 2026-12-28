package build

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "../disk"
import "../host"

/*
The pages of `man`: README.md in the folder of a program is the page of that program, and man/<name>.md there is one of
another utility that it does. Services 90.7
*/

PAGE_SECTIONS :: []string{"Description", "Keys", "Examples", "Files", "See also"} // in this order

@(private = "file")
Page :: struct {
	name, path: string,
}

pages_nodes :: proc(o: Options) -> []disk.Node {
	pages := pages_of(programs_of(o))
	nodes := make([]disk.Node, len(pages))
	for page, i in pages {
		nodes[i] = {name = fmt.tprintf("%s.md", page.name), data = host.read_file(page.path)}
	}
	return nodes
}

// Whether each page has the form that all have. Prints each fault, and returns how many there are.
pages_check :: proc() -> (faults: int) {
	fault :: proc(faults: ^int, path: string, line: int, format: string, args: ..any) {
		faults^ += 1
		fmt.eprintfln("%s:%d: %s", path, line, fmt.tprintf(format, ..args))
	}

	for page in pages_of(host.concat(PROGRAMS, AWAY)) {
		last := -1
		is_described, fenced := false, false
		for line, i in strings.split_lines(string(host.read_file(page.path))) {
			fenced ~= strings.has_prefix(line, "```")
			if i == 0 && line != fmt.tprintf("# %s", page.name) {
				fault(&faults, page.path, 1, "it has to begin with '# %s'", page.name)
			}
			if fenced || !strings.has_prefix(line, "## ") {
				continue
			}
			section, known := slice.linear_search(PAGE_SECTIONS, line[3:])
			if !known {
				fault(&faults, page.path, i + 1, "a page has only the sections %s", strings.join(PAGE_SECTIONS, ", "))
			} else if section <= last {
				fault(&faults, page.path, i + 1, "the sections come in the order %s", strings.join(PAGE_SECTIONS, ", "))
			}
			is_described |= known && section == 0
			last = section
		}
		if !is_described {
			fault(&faults, page.path, 1, "it has no section Description")
		}
	}
	return
}

@(private = "file")
pages_of :: proc(programs: []string) -> []Page {
	pages: [dynamic]Page
	for program in programs {
		folder := fmt.tprintf("%s/%s", program_folder(program), program)
		if path := fmt.tprintf("%s/README.md", folder); os.exists(path) {
			append(&pages, Page{program, path})
		}
		more := fmt.tprintf("%s/man", folder)
		if !os.is_dir(more) {
			continue
		}
		infos, err := os.read_all_directory_by_path(more, context.allocator)
		if err != nil {
			host.fail("cannot read %s: %v", more, err)
		}
		for info in infos {
			append(&pages, Page{strings.trim_suffix(info.name, ".md"), fmt.tprintf("%s/%s", more, info.name)})
		}
	}
	slice.sort_by(pages[:], proc(a, b: Page) -> bool { return a.name < b.name }) // so that the same files give the same image
	return pages[:]
}