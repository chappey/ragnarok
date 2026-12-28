package storage

import "lib:ipc"

// The folders that were found, and what is in each of them, all in tables that grow up to a fixed size. It knows nothing
// of a window or a disk: whoever lists a folder tells it what is there. A disk may be damaged, so no number from it is
// trusted.

FOLDERS_MOST :: 32768 // our choice
NAMES_BYTES  :: 1 << 20 // our choice: 32 for each folder
NONE         :: -1

Folder :: struct {
	size:       u64, // of all files in it, at any depth
	own_size:   u64, // of those that are not in a folder of it
	files:      int, // at any depth
	own_files:  int,
	missed:     int, // folders at any depth, and maybe itself, that could not be looked into, or not to their end
	parent:     i32, // or NONE. It always comes earlier in the table
	first:      i32, // its folders are next to each other, as one folder is listed at a time
	count:      i32,
	name_at:    u32, // in g_names
	path_count: u16, // bytes of its path, below the folder that was given
	name_count: u16,
	given:      u8, // which of the folders that were given it is in
	is_listed:  bool, // or it was tried
	is_removed: bool,
}

g_folders: []Folder // see table_fit
g_folder_count: int
g_names: []u8
g_names_used: int
g_next: int // all before it are listed

TABLE_LEAST :: 1024 // our choice

// Makes room behind the first `count` entries. A full table moves to memory of twice the size or more, so a small disk
// needs little. No pointer into the table outlives this.
table_fit :: proc "contextless" (table: ^[]$T, count: int) {
	if count < len(table) {
		return
	}
	old, most := table^, max(2 * len(table), TABLE_LEAST)
	for most <= count {
		most *= 2
	}
	table^ = ([^]T)(ipc.memory_new(most * size_of(T)))[:most]
	copy(table^, old)
	if old != nil {
		ipc.memory_free(([^]u8)(raw_data(old)), len(old) * size_of(T))
	}
}

tree_clear :: proc "contextless" (given: int) {
	table_fit(&g_folders, given)
	table_fit(&g_kinds, given)
	g_folder_count, g_names_used, g_next = given, 0, 0
	for i in 0 ..< given {
		g_folders[i], g_kinds[i] = {parent = NONE, given = u8(i)}, {}
	}
}

// The next folder to list, or NONE. They come in the order in which they were found, so the table is the queue.
tree_next :: proc "contextless" () -> int {
	for g_next < g_folder_count && g_folders[g_next].is_listed {
		g_next += 1
	}
	return g_next if g_next < g_folder_count else NONE
}

folder_name :: proc "contextless" (at: int) -> string {
	f := &g_folders[at]
	return string(g_names[f.name_at:][:f.name_count])
}

folders_in :: proc "contextless" (at: int) -> (first, end: int) {
	f := &g_folders[at]
	return int(f.first), int(f.first + f.count)
}

// Adds a folder that was found in the one being listed. If there is no room for it, that is counted.
folder_add :: proc "contextless" (parent: int, name: string) {
	before := int(g_folders[parent].path_count)
	path_count := before + (1 if before > 0 else 0) + len(name)
	fits := len(name) <= min(NAMES_BYTES - g_names_used, int(max(u16))) && path_count <= PATH_MOST
	if !fits || g_folder_count == FOLDERS_MOST {
		missed_add(parent)
		return
	}
	table_fit(&g_folders, g_folder_count)
	table_fit(&g_kinds, g_folder_count)
	table_fit(&g_names, g_names_used + len(name))
	p := &g_folders[parent]
	if p.count == 0 {
		p.first = i32(g_folder_count)
	}
	p.count += 1
	g_folders[g_folder_count] = {
		parent     = i32(parent),
		name_at    = u32(g_names_used),
		name_count = u16(len(name)),
		path_count = u16(path_count),
		given      = p.given,
	}
	g_kinds[g_folder_count] = {}
	g_folder_count += 1
	g_names_used += copy(g_names[g_names_used:], name)
}

missed_add :: proc "contextless" (folder: int) {
	for at := folder; at != NONE; at = int(g_folders[at].parent) {
		g_folders[at].missed += 1
	}
}

// Says what the files in a folder are now, without those in its folders, and corrects all folders above it.
files_set :: proc "contextless" (folder: int, files: int, size: u64) {
	f := &g_folders[folder]
	more_files, old, new := files - f.own_files, f.own_size, min(size, SIZE_MOST)
	f.own_files, f.own_size = files, new
	for at := folder; at != NONE; at = int(g_folders[at].parent) {
		g_folders[at].files += more_files
		g_folders[at].size += new - old // it may wrap around, and then does so back
	}
}

// The same for all that is in a folder, or goes there, with one more or less of each.
sums_change :: proc "contextless" (folder, files: int, size: u64, missed, sign: int) {
	for at := folder; at != NONE; at = int(g_folders[at].parent) {
		f := &g_folders[at]
		f.files += sign * files
		f.missed += sign * missed
		f.size += size if sign > 0 else -size // as above
	}
}

// What one folder can have, so that all of them together fit in 64 bits.
SIZE_MOST :: max(u64) / FOLDERS_MOST

size_add :: proc "contextless" (a, b: u64) -> u64 {
	return a + b if a <= max(u64) - b else max(u64)
}

// True if nothing is in it, as far as is known.
folder_is_empty :: proc "contextless" (at: int) -> bool {
	f := &g_folders[at]
	first, end := folders_in(at)
	for child in first ..< end {
		if !g_folders[child].is_removed {
			return false
		}
	}
	return f.is_listed && f.missed == 0 && f.own_files == 0
}

// The path below the folder that was given, "" for that one itself.
folder_path :: proc "contextless" (folder: int, into: ^[PATH_MOST]u8) -> string {
	count := int(g_folders[folder].path_count)
	end := count
	for at := folder; g_folders[at].parent != NONE; at = int(g_folders[at].parent) {
		name := folder_name(at)
		end -= len(name)
		copy(into[end:], name)
		if end > 0 {
			end -= 1
			into[end] = '/'
		}
	}
	return string(into[:count])
}

// -- Numbers --

// In tenths of the largest unit in which it is at least one, rounded; bytes stay as they are.
size_scale :: proc "contextless" (size: u64) -> (tenths: u64, unit: int) {
	if size < 1024 {
		return size * 10, 0
	}
	for unit = 1; unit < 6; unit += 1 {
		if tenths = tenths_of(size, uint(10 * unit)); tenths < 10240 {
			return
		}
	}
	return tenths_of(size, 60), 6
}

@(private)
tenths_of :: proc "contextless" (size: u64, shift: uint) -> u64 {
	return (size >> shift) * 10 + ((size & (1 << shift - 1)) * 10 + 1 << (shift - 1)) >> shift
}

// How much `part` is of `whole`, in thousandths, rounded.
share_of :: proc "contextless" (part, whole: u64) -> u64 {
	part, whole := part, whole
	for whole > max(u64) / 2048 {
		part, whole = part >> 1, whole >> 1
	}
	return (min(part, whole) * 1000 + whole / 2) / whole if whole > 0 else 0
}
