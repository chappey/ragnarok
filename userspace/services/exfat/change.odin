package exfat

import "lib:ipc"

// Changes to directories. As with files, a power cut never loses what was not to go.
// [doc:services/03-file-systems#3] (3.4)

// Removes a file or an empty directory.
remove :: proc "contextless" (path: string) -> ipc.Fs_Error {
	n := &g_change
	if draft_within(path) { // a folder may look empty, and have a file that is not complete yet
		return .Busy
	}
	if error := change_find(path); error != .None {
		return error
	}
	switch {
	case !n.exists:                              return .Not_Found
	case n.attributes & ATTR_READ_ONLY != 0:     return .Refused
	case n.old.is_directory:
		d := Dir{file = n.old}
		if dir_next(&d, &g_entry) {
			return .Not_Empty
		}
		if dir_is_broken(&d) {
			return .Broken
		}
	}
	if !change_begin() {
		return .Broken
	}
	readers_close(n.old, n.slot) // also if the disk fails: something else may get the place
	return change_end(.None if set_remove(n.slot) && old_clusters_free() else .Broken)
}

// Gives a file or directory another name in the same directory. For a moment it has both.
rename :: proc "contextless" (path, name: string) -> ipc.Fs_Error {
	n := &g_change
	@(static) target: [ipc.PATH_BYTES_MOST + ipc.NAME_BYTES_MOST]u8
	above := len(path)
	for above > 0 && path[above - 1] != '/' {
		above -= 1
	}
	count := copy(target[:], path[:above])
	count += copy(target[count:], name)
	if count > ipc.PATH_BYTES_MOST { // nobody could say its path to give it another one
		return .Refused
	}
	if draft_within(path) || draft_is_open(string(target[:count])) {
		return .Busy
	}
	if error := change_find(path); error != .None {
		return error
	}
	if !n.exists {
		return .Not_Found
	}
	old, old_name_end := n.slot, name_entries()
	if n.attributes & ATTR_READ_ONLY != 0 {
		return .Refused
	}
	if error := change_name(name); error != .None {
		return error
	}
	if n.exists && n.index != old.index {
		return .Exists
	}
	if n.exists { // the case of letters may still change
		same := g_entry.length == n.length
		for i in 0 ..< n.length {
			same &&= g_entry.units[i] == n.name[i]
		}
		if same {
			return .None
		}
	}
	return entry_move(old, old_name_end)
}

// Puts a file or directory, with all in it, below another one of the volume. For a moment it is in both. If the power
// goes just then it stays in both, and the same move again takes the old name away.
move :: proc "contextless" (path, target: string) -> ipc.Fs_Error {
	n := &g_change
	if draft_within(path) || draft_is_open(target) {
		return .Busy
	}
	if _, below := path_leads(path, target); below { // into itself, where nobody would find it again
		return .Refused
	}
	if error := change_find(path); error != .None {
		return error
	}
	if !n.exists {
		return .Not_Found
	}
	old, old_name_end := n.slot, name_entries()
	from := n.old
	if n.attributes & ATTR_READ_ONLY != 0 {
		return .Refused
	}
	if error := change_find(target); error != .None {
		return error
	}
	if n.exists {
		same := from.first != 0 && from.first == n.old.first && from.size == n.old.size && from.is_directory == n.old.is_directory
		if !same || place_of(old) == place_of(n.slot) {
			return .Exists
		}
		if !change_begin() {
			return .Broken
		}
		readers_move(old, n.slot)
		return change_end(.None if set_remove(old) else .Broken) // and frees nothing, as the other name leads there
	}
	return entry_move(old, old_name_end)
}

// Writes the set of a file again for the place and name in g_change, and then takes the old one away.
entry_move :: proc "contextless" (old: Dir_Slot, old_name_end: int) -> ipc.Fs_Error {
	n, old := &g_change, old
	// Entries behind the name also belong to it, and move along.
	n.entries = name_entries() + old.entries - old_name_end
	if n.entries > SET_ENTRIES_MOST {
		return .Refused
	}
	if !change_begin() {
		return .Broken
	}
	if error := slots_find(); error != .None {
		return change_end(error)
	}
	if old.parent.first == n.parent.first {
		old.parent = n.parent // it may have grown
	}
	set, ok := set_read(old)
	if !ok || !caches_flush() {
		return change_end(.Broken)
	}
	copy(g_set[name_entries() * ENTRY_BYTES:], set[old_name_end * ENTRY_BYTES:])
	set = g_set[:n.entries * ENTRY_BYTES]
	set_name(set)
	if !set_write(n.slot, set) {
		return change_end(.Broken)
	}
	readers_move(old, n.slot)
	return change_end(.None if set_remove(old) else .Broken)
}

make_directory :: proc "contextless" (path: string, modified: i64) -> ipc.Fs_Error {
	n := &g_change
	if draft_is_open(path) {
		return .Busy
	}
	if error := change_find(path); error != .None {
		return error
	}
	if n.exists {
		return .Exists
	}
	if !change_begin() {
		return .Broken
	}
	n.entries = name_entries()
	error := slots_find()
	cluster := u32(0)
	if error == .None {
		cluster, error = cluster_alloc()
	}
	if error != .None {
		return change_end(error)
	}
	if !cluster_clear(cluster) || !table_set(cluster, ENTRY_END) || !caches_flush() {
		return change_end(.Broken)
	}
	set := set_make(ATTR_DIRECTORY, modified)
	set_contents(set, cluster, u64(g_volume.cluster_bytes))
	return change_end(.None if set_write(n.slot, set) else .Broken)
}
