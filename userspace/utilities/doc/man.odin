package doc

import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:system/registry"
import "lib:system/utility"

/*
The manual page of a utility or an app. How it is used comes from the registry, and the rest from its page in the folder
`man`, so neither has to repeat the other. Both are Markdown here, which is written like a section. Services 90.7
*/

@(private = "file")
g_page: []u8
@(private = "file")
g_page_count: int

page_write :: proc "contextless" (name: string) {
	entry, grants := registry.entry_find(name)
	if entry == nil {
		utility.fail("nothing is called ", name)
	}
	page_file := g_memory[:len(g_memory) / 2]
	g_page = g_memory[len(page_file):]

	page_put("# ", name, "\n\n")
	plain_put(entry.about)
	page_put("\n\n## Usage\n\n```\n")
	usage_put(entry)
	for &verb in entry.verbs {
		usage_put(&verb, name)
	}
	page_put("```\n")
	if len(entry.flags) > 0 {
		page_put("\n## Options\n\n")
		flags_put(entry)
	}
	for &verb in entry.verbs {
		page_put("\n## ", name, " ", verb.name, "\n\n")
		plain_put(verb.about)
		page_put("\n\n")
		flags_put(&verb)
	}
	separator := "\n## Needs\n\n"
	for text, grant in registry.grant_names {
		if grant in grants {
			page_put(separator, text)
			separator = ", "
		}
	}
	page_put("\n\n")
	page_read(name, page_file)
	section_write(string(g_page[:g_page_count]))
}

// Adds the sections of the page, or why there are none. What is in front of them is for whoever reads it without the
// registry.
@(private = "file")
page_read :: proc "contextless" (name: string, memory: []u8) {
	buffer: [64]u8
	error := ipc.fs_call(g_files, .Open, fmt.bprintf(buffer[:], "%s.md", name)) if g_files != nil else ipc.Fs_Error.Refused
	count: int
	if error == .None {
		count, error = ipc.fs_load(g_files, memory)
	}
	#partial switch error {
	case .None:
	case .Not_Found:
		page_put("There is no page about it yet.\n")
		return
	case .Refused: // whoever started this has not got the volume of the system
		page_put("There is more in the folder `man` of the system, which was not given.\n")
		return
	case: utility.fail(name, ".md: ", ipc.fs_error_text(error))
	}
	rest := string(memory[:count])
	for text := rest; text != ""; text = rest {
		if strings.starts_fold(text, "## ") {
			page_put(text)
			return
		}
		line_next(&rest)
	}
}

@(private = "file")
usage_put :: proc "contextless" (entry: ^registry.Entry, before := "") {
	buffer: [128]u8
	if len(entry.verbs) > 0 && !entry.bare { // each of them has a line of its own
		return
	}
	page_put(before, " " if before != "" else "", entry.name, " ", registry.usage(entry, buffer[:]), "\n")
}

@(private = "file")
flags_put :: proc "contextless" (entry: ^registry.Entry) {
	for flag in entry.flags {
		page_put("- `", "-" if len(flag.name) == 1 else "--", flag.name)
		if flag.value != "" {
			page_put(" <", flag.value, ">")
		}
		page_put("`: ")
		plain_put(flag.about)
		page_put("\n")
	}
}

// Text in which nothing is a sign of Markdown. CommonMark 0.31.2, 2.4
@(private = "file")
plain_put :: proc "contextless" (text: string) {
	for i in 0 ..< len(text) {
		switch text[i] {
		case '*', '_', '`', '[', ']', '<', '>', '#', '\\', '&', '|', '~': page_put("\\")
		}
		page_put(text[i:i + 1])
	}
}

@(private = "file")
page_put :: proc "contextless" (parts: ..string) {
	for part in parts {
		g_page_count += copy(g_page[g_page_count:], part)
	}
}