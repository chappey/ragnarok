package exfat

import shared "../fat/shared"

// Changes to directories. As with files, a power cut never loses what was not to go. Nuggets 2.4

// Removes a file or an empty directory.
remove :: proc "contextless" (path: string) -> shared.Error {
	n := &g_new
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
		if d.failed {
			return .Broken
		}
	}
	return .None if change_begin() && set_remove(n.place) && old_free() && change_end() else .Broken
}

// Gives a file or directory another name in the same directory. For a moment it has both.
rename :: proc "contextless" (path, name: string) -> shared.Error {
	n := &g_new
	if error := change_find(path); error != .None {
		return error
	}
	if !n.exists {
		return .Not_Found
	}
	old, old_name := n.place, (n.length + NAME_ENTRY_UNITS - 1) / NAME_ENTRY_UNITS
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
	// Entries behind the name also belong to it, and move along.
	n.entries = name_entries() + old.entries - 2 - old_name
	if n.entries > SET_ENTRIES_MOST {
		return .Refused
	}
	if !change_begin() {
		return .Broken
	}
	if error := room_find(); error != .None {
		change_end()
		return error
	}
	old.parent = n.parent // it may have grown
	set, ok := set_read(old)
	if !ok || !caches_write() || !disk_flush() {
		return .Broken
	}
	from, to := (2 + old_name) * ENTRY_BYTES, name_entries() * ENTRY_BYTES
	copy(g_set[to:], set[from:])
	set = g_set[:n.entries * ENTRY_BYTES]
	set_name(set)
	return .None if set_write(n.place, set) && set_remove(old) && change_end() else .Broken
}

make_directory :: proc "contextless" (path: string) -> shared.Error {
	n := &g_new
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
	error := room_find()
	cluster := u32(0)
	if error == .None {
		cluster, error = cluster_take()
	}
	if error != .None {
		change_end()
		return error
	}
	if !cluster_clear(cluster) || !table_set(cluster, ENTRY_END) || !caches_write() || !disk_flush() {
		return .Broken
	}
	set := set_make(ATTR_DIRECTORY)
	stream := (^Stream_Entry)(&set[ENTRY_BYTES])
	stream.first = cluster
	stream.bytes = u64(g_volume.cluster_bytes)
	stream.valid_bytes = stream.bytes
	return .None if set_write(n.place, set) && change_end() else .Broken
}
