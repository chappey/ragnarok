/*
Lists the files and folders below a folder, or only some: by their names, by what is in them, or by what they are.
Services 56
*/
package find

import "lib:fmt"
import "lib:ipc"
import "lib:pattern"
import "lib:tool"
import "lib:walk"

// Our choices
MEMORY     :: 4 << 20 // for the names of one folder, and the folders that wait
LINE_BYTES :: 64 * 1024 // of a file that are looked at together: a longer line is cut there

g_walk: walk.Walk
g_pattern: pattern.Pattern
g_machine: pattern.Machine
g_window: [LINE_BYTES]u8

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := tool.open(start)
	name, by_name := tool.option("name")
	text, by_text := tool.option("grep")
	type, by_type := tool.option("type")
	if by_type && type.text != "f" && type.text != "d" {
		tool.fail("-type f for files, or -type d for folders")
	}
	if by_text {
		if error := pattern.compile(&g_pattern, text.text); error != .None {
			tool.fail(pattern.error_text(error), " in ", text.text)
		}
	}
	if len(words) == 0 {
		tool.fail("it needs a folder")
	}
	above := words[0].text
	walk.begin(&g_walk, words[0].files, "", ipc.memory_new(MEMORY)[:MEMORY], hidden = true)
	found, unread := false, 0
	for entry in walk.next(&g_walk) {
		if by_type && entry.is_folder != (type.text == "d") || by_name && !name_fits(name.text, entry.name) {
			continue
		}
		if by_text {
			if entry.is_folder {
				continue
			}
			fits, error := file_has(words[0].files, entry.path)
			unread += int(error != .None)
			if !fits {
				continue
			}
		}
		found = true
		if above != "" && above != "." {
			tool.put(above)
			tool.put("/" if above[len(above) - 1] != '/' else "")
		}
		tool.put(entry.path)
		tool.put("\n")
	}
	if g_walk.failed + unread > 0 {
		buffer: [96]u8
		tool.fail(fmt.bprintf(buffer[:], "%i folders and %i files could not be read", g_walk.failed, unread))
	}
	if g_walk.is_cut {
		tool.fail("there is more than it can go through, so some are missing")
	}
	tool.finish(0 if found else 1)
}

// `*` is any characters, `?` one, and letters match in either case, as on the disk.
name_fits :: proc "contextless" (glob, name: string) -> bool {
	g, n := 0, 0
	star, from := -1, 0 // the last `*`, and what it has taken so far
	for n < len(name) {
		switch {
		case g < len(glob) && glob[g] == '*':
			star, from = g, n
			g += 1
		case g < len(glob) && glob[g] == '?':
			g += 1
			n += 1
			for n < len(name) && name[n] & 0xC0 == 0x80 { // all of the character
				n += 1
			}
		case g < len(glob) && fmt.lower(glob[g]) == fmt.lower(name[n]):
			g += 1
			n += 1
		case star >= 0:
			from += 1
			g, n = star + 1, from
		case:
			return false
		}
	}
	for g < len(glob) && glob[g] == '*' {
		g += 1
	}
	return g == len(glob)
}

// Whether a line of a file matches.
file_has :: proc "contextless" (files: ^ipc.Files, path: string) -> (has: bool, error: ipc.Fs_Error) {
	ipc.fs_call(files, .Open, path) or_return
	offset, kept := u64(0), 0
	for {
		data := ipc.fs_read(files, offset, min(ipc.FILE_BYTES, len(g_window) - kept)) or_return
		count := copy(g_window[kept:], data)
		offset += u64(count)
		end := kept + count
		from := 0
		for i in kept ..< end {
			if g_window[i] == '\n' {
				if _, found := pattern.find(&g_pattern, &g_machine, g_window[from:i]); found {
					return true, .None
				}
				from = i + 1
			}
		}
		if count == 0 || (from == 0 && end == len(g_window)) {
			if end > from {
				if _, found := pattern.find(&g_pattern, &g_machine, g_window[from:end]); found {
					return true, .None
				}
			}
			if count == 0 {
				return false, .None
			}
			from = end
		}
		kept = copy(g_window[:], g_window[from:end])
	}
}
