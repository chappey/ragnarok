package git_tool

import "lib:diff"
import "lib:fmt"
import "lib:git"
import "lib:ipc"
import "lib:tool"

// Our choices
SIDE_BYTES_MOST :: 12 << 20 // of a file that is compared
LINES_MOST      :: 1 << 20
STEPS_MOST      :: 1 << 27 // for one file, about half a second
BINARY_BYTES    :: 8000 // of a file, without a zero in which it counts as text, as in git

// One version of a file
Side :: struct {
	mode:    u32, // 0: there is none
	id:      git.Id, // of a working file it is only known once that was read
	is_work: bool,
}

g_sides: [2][]u8
g_lines: [2][]diff.Line
g_work: []i32
g_tree_diff: git.Tree_Diff

// What differs between two trees, at the paths that were asked for.
trees_put :: proc "contextless" (old, new: ^git.Id, only_names, has_gap: bool) {
	check(git.tree_diff_begin(&g_tree_diff, &g_store, old, new, g_paths[:g_path_count]), "a folder")
	is_first := has_gap
	for {
		c, more, error := git.tree_diff_next(&g_tree_diff)
		check(error, "a folder")
		if !more {
			break
		}
		put("\n" if is_first else "")
		is_first = false
		change_put(c.path, {mode = c.old_mode, id = c.old_id}, {mode = c.mode, id = c.id}, only_names)
	}
}

change_put :: proc "contextless" (path: string, old, new: Side, only_names: bool) {
	is_other_kind := old.mode != 0 && new.mode != 0 && old.mode & 0o170000 != new.mode & 0o170000
	if only_names {
		letter := "A" if old.mode == 0 else "D" if new.mode == 0 else "T" if is_other_kind else "M"
		put(letter, "\t")
		path_put("", path)
		put("\n")
		return
	}
	if is_other_kind { // a link in place of a file, or the like
		patch_put(path, old, {})
		patch_put(path, {}, new)
		return
	}
	patch_put(path, old, new)
}

patch_put :: proc "contextless" (path: string, old, new: Side) {
	sides := [2]Side{old, new}
	bytes: [2][]u8
	is_large := false
	for &side, i in sides {
		error: git.Error
		bytes[i], error = side_read(path, &side, i, bytes[0])
		if error == .Too_Large {
			is_large = true
			continue
		}
		check(error, path)
	}
	if old.mode == new.mode && !is_large && sides[0].id == sides[1].id {
		return
	}
	put("diff --git ")
	path_put("a/", path)
	put(" ")
	path_put("b/", path)
	put("\n")
	switch {
	case old.mode == 0: mode_put("new file mode ", new.mode)
	case new.mode == 0: mode_put("deleted file mode ", old.mode)
	case old.mode != new.mode:
		mode_put("old mode ", old.mode)
		mode_put("new mode ", new.mode)
	}
	if !is_large {
		if sides[0].id == sides[1].id {
			return
		}
		put("index ")
		side_id_put(sides[0], sides[1])
		put("..")
		side_id_put(sides[1], sides[0])
		if old.mode == new.mode {
			mode_put(" ", old.mode)
		} else {
			put("\n")
		}
	}
	is_binary := false
	for b in bytes {
		for c in b[:min(len(b), BINARY_BYTES)] {
			is_binary |= c == 0
		}
	}
	texts: [2]diff.Text
	if !is_large && !is_binary {
		for &text, i in texts {
			lines_fit(i, bytes[i]) or_break
			text, _ = diff.text_split(bytes[i], g_lines[i])
		}
		is_large = texts[0].lines == nil || texts[1].lines == nil
	}
	if is_large || is_binary {
		put("Binary files " if is_binary else "Files ")
		for mode, i in ([2]u32{old.mode, new.mode}) {
			put(" and " if i == 1 else "")
			if mode == 0 {
				put("/dev/null")
			} else {
				path_put("a/" if i == 0 else "b/", path)
			}
		}
		put(" differ\n" if is_binary else " differ, and are too large to compare\n")
		return
	}
	count := diff.work_count(&texts[0], &texts[1])
	if len(g_work) < count {
		if g_work != nil {
			ipc.memory_free(([^]u8)(raw_data(g_work)), len(g_work) * size_of(i32))
		}
		g_work = ([^]i32)(ipc.memory_new(2 * count * size_of(i32)))[:2 * count]
	}
	diff.compare(&texts[0], &texts[1], g_work[:count], STEPS_MOST)
	diff.settle(&texts[0], &texts[1])
	names: [2][git.PATH_BYTES_MOST + 2]u8
	name :: proc "contextless" (buffer: []u8, before, path: string, mode: u32) -> string {
		if mode == 0 {
			return "/dev/null"
		}
		n := copy(buffer, before)
		n += copy(buffer[n:], path)
		for &c in buffer[:n] { // the lines above have such a name as it is
			c = '?' if c < ' ' else c
		}
		return string(buffer[:n])
	}
	g_patch = {at_start = true}
	diff.unified_write(&texts[0], &texts[1], name(names[0][:], "a/", path, old.mode), name(names[1][:], "b/", path, new.mode), patch_text_put, heads = true)
}

// Whether there is room for all lines of a text.
lines_fit :: proc "contextless" (number: int, bytes: []u8) -> bool {
	count := 1
	for c in bytes {
		count += 1 if c == '\n' else 0
	}
	if count > LINES_MOST {
		return false
	}
	lines := &g_lines[number]
	if len(lines) < count {
		if lines^ != nil {
			ipc.memory_free(([^]u8)(raw_data(lines^)), len(lines) * size_of(diff.Line))
		}
		count = min(max(2 * count, 1024), LINES_MOST)
		lines^ = ([^]diff.Line)(ipc.memory_new(count * size_of(diff.Line)))[:count]
	}
	return true
}

mode_put :: proc "contextless" (before: string, mode: u32) {
	digits: [6]u8
	for &d, i in digits {
		d = '0' + u8(mode >> uint(15 - 3 * i) & 7)
	}
	put(before, string(digits[:]), "\n")
}

// The start of a hash, or as many zeros as the other one has digits.
side_id_put :: proc "contextless" (side, other: Side) {
	if side.mode != 0 {
		short_put(side.id)
		return
	}
	text: [git.ID_DIGITS]u8
	short, error := git.id_short(&g_store, other.id, &text)
	check(error, "a pack")
	zeros := "0000000000000000000000000000000000000000"
	put(zeros[:len(short)])
}

// What a version has, in memory of its own. A working file has \n at the end of its lines if `old` has, unless the
// repository says that they stay as they are.
side_read :: proc "contextless" (path: string, side: ^Side, number: int, old: []u8) -> (bytes: []u8, error: git.Error) {
	if side.mode == 0 {
		return
	}
	if side.mode == git.MODE_MODULE {
		start := "Subproject commit "
		text: [18 + git.ID_DIGITS + 1]u8
		digits: [git.ID_DIGITS]u8
		copy(text[:], start)
		copy(text[len(start):], git.id_write(side.id, &digits))
		text[len(text) - 1] = '\n'
		return bytes_keep(&g_sides[number], text[:]), .None
	}
	if !side.is_work {
		_, data := git.object_read(&g_store, side.id) or_return
		if len(data) > SIDE_BYTES_MOST {
			return nil, .Too_Large
		}
		return bytes_keep(&g_sides[number], data), .None
	}
	data := git.file_load(&g_store, path) or_return
	defer git.file_give(&g_store, data)
	if len(data) > SIDE_BYTES_MOST {
		return nil, .Too_Large
	}
	bytes = bytes_keep(&g_sides[number], data)
	if g_store.settings.line_ends != .Kept && fmt.find_fold(string(old), "\r\n") < 0 {
		bytes = git.line_ends_cut(bytes)
	}
	side.id = git.object_hash(.Blob, bytes)
	return
}

// -- Colors for a patch --

g_patch: struct {
	at_start: bool, // of a line
	in_place: bool, // behind the first @@
}

patch_text_put :: proc "contextless" (bytes: []u8) {
	if len(bytes) == 0 {
		return
	}
	if g_patch.at_start && g_columns > 0 {
		g_patch.at_start = false
		g_patch.in_place |= bytes[0] == '@'
		if g_patch.in_place {
			color_put(.Place if bytes[0] == '@' else .New if bytes[0] == '+' else .Gone if bytes[0] == '-' else .None)
		}
	}
	if bytes[len(bytes) - 1] == '\n' {
		bytes_put(bytes[:len(bytes) - 1])
		color_put(.None)
		tool.put("\n")
		g_patch.at_start = true
	} else {
		bytes_put(bytes)
	}
}
