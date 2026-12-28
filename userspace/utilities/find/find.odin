/*
Lists the files and folders below a folder, or only some: by their names, by what is in them, by their size, or by what
they are. Services 56

  find.odin   the words, and which entries fit
  order.odin  -sort
*/
package find

import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/utility"
import "lib:text/regex"

// Our choices
MEMORY     :: 4 << 20 // for the names of one folder, and the folders that wait
LINE_BYTES :: 64 * 1024 // of a file that are looked at together: a longer line is cut there

g_walk: walk.Walk
g_pattern: regex.Pattern
g_machine: regex.Machine
g_window: [LINE_BYTES]u8
g_above: string // the folder as it was typed
g_colors: bool // the output is a screen that shows them

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := utility.open(start)
	name, by_name := utility.option("name")
	text, by_text := utility.option("grep")
	type, by_type := utility.option("type")
	if by_type && type.text != "f" && type.text != "d" {
		utility.fail("-type f for files, or -type d for folders")
	}
	if by_text {
		if error := regex.compile(&g_pattern, text.text); error != .None {
			utility.fail(regex.error_text(error), " in ", text.text)
		}
	}
	size, by_size := utility.option("size")
	wanted: Size
	if by_size {
		ok: bool
		if wanted, ok = size_read(size.text); !ok {
			utility.fail("-size needs a number, such as +100k for more, -2M for less, or 512 for just that, and not ", size.text)
		}
	}
	depth, by_depth := utility.option("maxdepth")
	deepest := u64(max(int))
	if by_depth {
		ok: bool
		if deepest, ok = strconv.parse_u64(depth.text); !ok || deepest == 0 {
			utility.fail("-maxdepth needs a number from 1 on, not ", depth.text)
		}
	}
	order, sorts := utility.option("sort")
	if sorts {
		order_begin(order.text)
	}
	if len(words) == 0 {
		utility.fail("it needs a folder")
	}
	g_above = words[0].text
	columns, _ := utility.screen_size()
	g_colors = columns > 0
	walk.begin(&g_walk, words[0].files, "", ipc.memory_new(MEMORY)[:MEMORY], hidden = true)
	found, unread := false, 0
	for entry in walk.next(&g_walk) {
		if by_depth {
			level := depth_of(entry.path)
			if entry.is_folder && level == deepest && !g_walk.is_cut {
				g_walk.used -= 2 + len(entry.path) // the last that was put there: nobody wants to see what is in it
			}
			if level > deepest {
				continue
			}
		}
		if by_type && entry.is_folder != (type.text == "d") || by_name && !name_fits(name.text, entry.name) {
			continue
		}
		if by_size && (entry.is_folder || !size_fits(wanted, entry.size)) {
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
		if sorts {
			order_add(entry)
		} else {
			path_put(entry.path, entry.is_folder)
		}
	}
	if sorts {
		order_show()
	}
	if g_walk.failed + unread > 0 {
		buffer: [96]u8
		utility.fail(fmt.bprintf(buffer[:], "%i folders and %i files could not be read", g_walk.failed, unread))
	}
	if g_walk.is_cut {
		utility.fail("there is more than it can go through, so some are missing")
	}
	if g_order.is_full {
		utility.fail("there is more than it can sort, so some are missing")
	}
	utility.finish(0 if found else 1)
}

path_put :: proc "contextless" (path: string, is_folder: bool) {
	if g_colors && is_folder {
		utility.put("\x1B[34m") // blue: ECMA-48, 8.3.117
	}
	if g_above != "" && g_above != "." {
		utility.put(g_above)
		utility.put("/" if g_above[len(g_above) - 1] != '/' else "")
	}
	utility.put(path)
	if g_colors && is_folder {
		utility.put("\x1B[0m")
	}
	utility.put("\n")
}

// 1 for what is in the folder itself
depth_of :: proc "contextless" (path: string) -> (depth: u64) {
	depth = 1
	for c in transmute([]u8)path {
		depth += 1 if c == '/' else 0
	}
	return
}

Size :: struct {
	sign:  u8, // '+' for more than that, '-' for less, or 0
	bytes: u64,
}

// To the byte, and not in blocks that are rounded up as elsewhere, where -1M finds only empty files.
size_read :: proc "contextless" (text: string) -> (size: Size, ok: bool) {
	rest := text
	if rest != "" && (rest[0] == '+' || rest[0] == '-') {
		size.sign = rest[0]
		rest = rest[1:]
	}
	shift := uint(0)
	if rest != "" {
		switch rest[len(rest) - 1] {
		case 'k', 'K': shift = 10
		case 'm', 'M': shift = 20
		case 'g', 'G': shift = 30
		}
	}
	number := strconv.parse_u64(rest[:len(rest) - 1] if shift > 0 else rest) or_return
	size.bytes = number << shift
	return size, number <= max(u64) >> shift
}

size_fits :: proc "contextless" (wanted: Size, bytes: u64) -> bool {
	switch wanted.sign {
	case '+': return bytes > wanted.bytes
	case '-': return bytes < wanted.bytes
	}
	return bytes == wanted.bytes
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
		case g < len(glob) && strings.lower(glob[g]) == strings.lower(name[n]):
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
				if _, found := regex.find(&g_pattern, &g_machine, g_window[from:i]); found {
					return true, .None
				}
				from = i + 1
			}
		}
		if count == 0 || (from == 0 && end == len(g_window)) {
			if end > from {
				if _, found := regex.find(&g_pattern, &g_machine, g_window[from:end]); found {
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
