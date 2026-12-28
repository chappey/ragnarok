package build

import "core:fmt"
import "core:strings"
import "../host"

// Rules for the sources in userspace/ that can be checked line by line: one owner for each table, and the form of `Later`.

@(private = "file")
Owner :: struct {
	text:   string, // what only the owner may have in a line
	folder: string,
}

@(private = "file", rodata)
OWNERS := []Owner {
	{`"0123456789abcdef"`, "userspace/lib/encoding/hex"},
	{`"0123456789ABCDEF"`, "userspace/lib/encoding/hex"},
	{"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "userspace/lib/encoding/base64"},
	{"0xEDB88320", "userspace/lib/checksum"},
	{"0x811C9DC5", "userspace/lib/checksum"},
	{"0xCBF29CE484222325", "userspace/lib/checksum"},
	{"is_digit :: proc", "userspace/lib/strings"},
}

@(private = "file")
LATER :: "// Later: "

// Prints each fault with its place, and returns how many there are.
library_check :: proc() -> (faults: int) {
	for path in userspace_sources() {
		for line, i in strings.split_lines(string(host.read_file(path))) {
			for owner in OWNERS {
				if strings.contains(line, owner.text) && !strings.has_prefix(path, fmt.tprintf("%s/", owner.folder)) {
					fmt.eprintfln("%s:%d: %s belongs into %s", path, i + 1, owner.text, owner.folder)
					faults += 1
				}
			}
			if strings.has_prefix(line, LATER) && !strings.contains(line, ". When: ") {
				fmt.eprintfln("%s:%d: 'Later' without 'When'", path, i + 1)
				faults += 1
			}
		}
	}
	return
}

// Prints what the packages leave out for now.
later_list :: proc() {
	count := 0
	for path in userspace_sources() {
		for line, i in strings.split_lines(string(host.read_file(path))) {
			if strings.has_prefix(line, LATER) {
				fmt.printfln("%s:%d: %s", path, i + 1, line[len(LATER):])
				count += 1
			}
		}
	}
	fmt.printfln("%d left for later", count)
}

@(private = "file")
userspace_sources :: proc() -> []string {
	paths, sources: [dynamic]string
	files_below("userspace", &paths)
	for path in paths {
		if strings.has_suffix(path, ".odin") {
			append(&sources, path)
		}
	}
	return sources[:]
}