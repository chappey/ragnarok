package exfat

import "lib:proto"

/*
Writes one whole file at a time. Its contents go to free clusters first, then its directory entries
change to them, and only then are the clusters of an older file of that name freed. Whatever stops
us in between, the name has all of the old contents or all of the new. Services 3.4
*/

BITMAP_AT :: proto.FILE_BYTES + 2 * proto.SECTOR_BYTES_MOST
SET_ENTRIES_MOST :: 256 // a file entry and as many as it can count

g_new: struct {
	open:         bool,
	above:        Dir_Slot, // the entry set of the parent directory itself
	using slot:   Dir_Slot, // the entry set that the change is about, or the room for one
	exists:       bool, // it was there before
	old:          File,
	attributes:   u16,
	name:         [NAME_UNITS_MOST]u16,
	length:       int,
	hash:         u16,
	first, last:  u32, // clusters
	size:         u64,
	bitmap:       File,
	bitmap_kept:  u64, // the sector at BITMAP_AT; 0 means none
	bitmap_dirty: bool,
	next:         u32, // the cluster to try first
	was_dirty:    bool,
}

// Finds what a change is about: the directory, and what `path` names in it if that is there.
change_find :: proc "contextless" (path: string) -> proto.Fs_Error {
	n := &g_new
	n^ = {next = 2}
	slash := len(path)
	for slash > 0 && path[slash - 1] != '/' {
		slash -= 1
	}
	if error := open(path[:slash]); error != .None {
		return error
	}
	if !g_volume.writable || !g_dir.file.is_directory {
		return .Refused
	}
	n.parent, n.above = g_dir.file, g_above
	return change_name(path[slash:])
}

// Looks for a name in the directory of the change.
change_name :: proc "contextless" (name: string) -> proto.Fs_Error {
	n := &g_new
	n.exists = false
	ok: bool
	if n.length, ok = name_new(name, &n.name); !ok {
		return .Refused
	}
	units: [NAME_UNITS_MOST]u16
	_, n.hash, _ = name_wanted(name, &units)
	d := Dir{file = n.parent}
	for !n.exists && dir_next(&d, &g_entry) {
		n.exists = name_matches(&g_entry, units[:n.length], n.hash)
	}
	if d.failed {
		return .Broken
	}
	if n.exists {
		n.index, n.entries, n.old, n.attributes = g_entry.index, g_entry.entries, g_entry.file, g_entry.attributes
	}
	return .None
}

change_begin :: proc "contextless" () -> bool {
	return bitmap_find() && dirty_set(true)
}

change_end :: proc "contextless" () -> bool {
	return caches_write() && dirty_set(false)
}

// How many entries the name of the change takes, and the two before it.
name_entries :: proc "contextless" () -> int {
	return 2 + (g_new.length + NAME_ENTRY_UNITS - 1) / NAME_ENTRY_UNITS
}

// Begins a file at `path`, which replaces one that is there.
create :: proc "contextless" (path: string) -> proto.Fs_Error {
	n := &g_new
	if error := change_find(path); error != .None {
		return error
	}
	if n.exists && (n.old.is_directory || n.attributes & ATTR_READ_ONLY != 0) {
		return .Refused
	}
	if !change_begin() {
		return .Broken
	}
	if !n.exists {
		n.entries = name_entries()
		if error := room_find(); error != .None {
			change_end()
			return error
		}
	}
	n.open = true
	return .None
}

// Adds the first `count` bytes of that memory. All but the last chunk have FILE_BYTES.
append_chunk :: proc "contextless" (count: int) -> proto.Fs_Error {
	n, v := &g_new, &g_volume
	if !n.open || count > proto.FILE_BYTES || n.size % proto.FILE_BYTES != 0 {
		return .Refused
	}
	sector := int(v.sector_size)
	for &byte in s.data.bytes[count:min((count + sector - 1) / sector * sector, proto.FILE_BYTES)] {
		byte = 0
	}
	for done := 0; done < count; {
		within := n.size % u64(v.cluster_bytes)
		if within == 0 {
			cluster, error := cluster_take()
			if error != .None {
				return error
			}
			if !table_set(cluster, ENTRY_END) || (n.last != 0 && !table_set(n.last, cluster)) {
				return .Broken
			}
			n.first, n.last = n.first if n.first != 0 else cluster, cluster
		}
		part := min(count - done, int(u64(v.cluster_bytes) - within))
		at := v.heap_start + u64(n.last - 2) * u64(v.cluster_bytes / v.sector_size) + within / u64(sector)
		if !sectors_write(at, u32((part + sector - 1) / sector), done) {
			return .Broken
		}
		done += part
		n.size += u64(part)
	}
	return .None
}

// Ends the file: gives it its name, or forgets it.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#81-recommended-write-ordering
finish :: proc "contextless" (keep: bool) -> bool {
	n := &g_new
	if !n.open {
		return false
	}
	n.open = false
	if keep {
		caches_write() or_return
		disk_flush() or_return
		file_name() or_return
		if n.exists {
			old_free() or_return
		}
	} else if n.first != 0 {
		clusters_free({first = n.first, size = n.size}) or_return
	}
	return change_end()
}

// -- The disk --

// Asks for whole sectors to be written from `from` in the memory it shares with the disk.
sectors_write :: proc "contextless" (first: u64, count: u32, from: int) -> bool {
	per := g_volume.sector_size / s.block_size
	return proto.block_move(.Write, first * u64(per), count * per, from)
}

// Returns once what was written so far would survive a power cut.
disk_flush :: proc "contextless" () -> bool {
	return sectors_write(0, 0, 0)
}

// Marks the volume as being changed, or not any more unless it was found that way.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31132-volumedirty-field
dirty_set :: proc "contextless" (dirty: bool) -> bool {
	disk_flush() or_return
	sectors_read(0, 1, SECTOR_AT) or_return
	b := (^Boot_Sector)(&s.data.bytes[SECTOR_AT])
	if dirty {
		g_new.was_dirty = b.flags & FLAGS_DIRTY != 0
		b.flags |= FLAGS_DIRTY
		b.percent_in_use = 0xFF // not known
	} else if !g_new.was_dirty {
		b.flags &~= FLAGS_DIRTY
	}
	sectors_write(0, 1, SECTOR_AT) or_return
	return disk_flush()
}

caches_write :: proc "contextless" () -> bool {
	table_write() or_return
	if g_new.bitmap_dirty {
		sectors_write(g_new.bitmap_kept, 1, BITMAP_AT) or_return
		g_new.bitmap_dirty = false
	}
	return true
}

// -- Clusters --

table_set :: proc "contextless" (cluster, next: u32) -> bool {
	entry := table_entry(cluster) or_return
	entry^ = next
	g_volume.kept_dirty = true
	return true
}

table_write :: proc "contextless" () -> bool {
	if g_volume.kept_dirty {
		sectors_write(g_volume.kept, 1, TABLE_AT) or_return
		g_volume.kept_dirty = false
	}
	return true
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#71-allocation-bitmap-directory-entry
bitmap_find :: proc "contextless" () -> bool {
	root := root_file()
	for offset := u64(0); ; offset += ENTRY_BYTES {
		count := chain_read(&root, offset, 0, ENTRY_BYTES) or_return
		type := s.data.bytes[0]
		if count == 0 || type == TYPE_END {
			return false
		}
		if type == TYPE_BITMAP {
			entry := (^Upcase_Entry)(&s.data.bytes[0]) // both have these fields at the same place
			g_new.bitmap = {first = entry.first, size = entry.bytes}
			return entry.bytes >= (u64(g_volume.clusters) + 7) / 8
		}
	}
}

// The byte that has the bit of a cluster.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#715-allocation-bitmap
bitmap_byte :: proc "contextless" (cluster: u32) -> (byte: ^u8, ok: bool) {
	offset := u64(cluster - 2) / 8
	sector := sector_find(&g_new.bitmap, offset) or_return
	if sector != g_new.bitmap_kept {
		caches_write() or_return
		g_new.bitmap_kept = 0
		sectors_read(sector, 1, BITMAP_AT) or_return
		g_new.bitmap_kept = sector
	}
	return &s.data.bytes[BITMAP_AT + int(offset % u64(g_volume.sector_size))], true
}

cluster_take :: proc "contextless" () -> (cluster: u32, error: proto.Fs_Error) {
	n, v := &g_new, &g_volume
	for tried := u32(0); tried < v.clusters; {
		cluster = n.next
		byte, ok := bitmap_byte(cluster)
		if !ok {
			return 0, .Broken
		}
		bit := (cluster - 2) % 8
		free := byte^ & (1 << bit) == 0
		step := min(8 - bit if byte^ == 0xFF else 1, v.clusters + 2 - cluster)
		n.next = cluster + step if cluster + step < v.clusters + 2 else 2
		if free {
			byte^ |= 1 << bit
			n.bitmap_dirty = true
			return cluster, .None
		}
		tried += step
	}
	return 0, .Full
}

// Frees all clusters of a file. What the table says of a free one means nothing, so it stays.
clusters_free :: proc "contextless" (file: File) -> bool {
	file := file
	for i := u64(0); i * u64(g_volume.cluster_bytes) < file.size; i += 1 {
		cluster := chain_cluster(&file, u32(i)) or_return
		if cluster == 0 {
			return false
		}
		byte := bitmap_byte(cluster) or_return
		byte^ &~= 1 << ((cluster - 2) % 8)
		g_new.bitmap_dirty = true
	}
	return true
}

// Frees the clusters of what the change took away, unless another name in the directory has them too:
// a power cut in the middle of a change of name leaves both.
old_free :: proc "contextless" () -> bool {
	n := &g_new
	d := Dir{file = n.parent}
	for dir_next(&d, &g_entry) {
		if g_entry.file.first == n.old.first && g_entry.index != n.index {
			return true
		}
	}
	return clusters_free(n.old) if !d.failed else false
}

// -- The directory --

// Where a byte of a file or directory is on the disk.
sector_find :: proc "contextless" (f: ^File, offset: u64) -> (sector: u64, ok: bool) {
	v := &g_volume
	cluster := chain_cluster(f, u32(offset / u64(v.cluster_bytes))) or_return
	if cluster == 0 {
		return
	}
	return v.heap_start + u64(cluster - 2) * u64(v.cluster_bytes / v.sector_size) + offset % u64(v.cluster_bytes) / u64(v.sector_size), true
}

// Finds unused entries in a row for a new set. The directory grows if it has to.
room_find :: proc "contextless" () -> proto.Fs_Error {
	n, v := &g_new, &g_volume
	run := 0
	ended := false
	for index := 0; ; index += 1 {
		offset := u64(index) * ENTRY_BYTES
		at := int(offset % u64(v.sector_size))
		if at == 0 {
			count := 0
			if offset < n.parent.size {
				ok: bool
				if count, ok = chain_read(&n.parent, offset, SECTOR_AT, int(v.sector_size)); !ok || (count == 0 && !n.parent.is_root) {
					return .Broken
				}
			}
			if count == 0 {
				if error := parent_grow(offset); error != .None {
					return error
				}
			}
		}
		type := &s.data.bytes[SECTOR_AT + at]
		if ended && type^ != TYPE_END { // would come back to life behind the new set
			return .Broken
		}
		ended |= type^ == TYPE_END
		run = run + 1 if ended || type^ & TYPE_IN_USE == 0 else 0
		if run == n.entries {
			n.index = index + 1 - run
			return .None
		}
		if at == int(v.sector_size) - ENTRY_BYTES {
			// The directory now ends in the next sector, before anything of the set is there.
			if type^ == TYPE_END {
				for i := at; i >= 0 && s.data.bytes[SECTOR_AT + i] == TYPE_END; i -= ENTRY_BYTES {
					s.data.bytes[SECTOR_AT + i] = TYPE_FILE &~ TYPE_IN_USE
				}
				sector, ok := sector_find(&n.parent, offset)
				if !ok || !sectors_write(sector, 1, SECTOR_AT) || !disk_flush() {
					return .Broken
				}
			}
			// One sector has all that changes when a file is replaced: the first two entries.
			run = 0 if run == 1 else run
		}
	}
}

// Adds a cluster of zeroes to the directory, `end` bytes long until now, and leaves the first sector
// of it at SECTOR_AT. All but the root have their length in their own entry set, which changes last.
parent_grow :: proc "contextless" (end: u64) -> proto.Fs_Error {
	n, v := &g_new, &g_volume
	p := &n.parent
	if end >= DIR_BYTES_MOST {
		return .Full
	}
	count := u32(end / u64(v.cluster_bytes))
	last := u32(0)
	if count > 0 {
		ok: bool
		if last, ok = chain_cluster(p, count - 1); !ok || last == 0 {
			return .Broken
		}
	}
	cluster, error := cluster_take()
	if error != .None {
		return error
	}
	if p.contiguous { // until now the table said nothing of its clusters
		for i in 1 ..< count {
			if !table_set(p.first + i - 1, p.first + i) {
				return .Broken
			}
		}
		p.contiguous, p.at_cluster = false, 0
	}
	if !cluster_clear(cluster) || !table_set(cluster, ENTRY_END) || !caches_write() || !disk_flush() || (last != 0 && !table_set(last, cluster)) {
		return .Broken
	}
	if !p.is_root {
		set, ok := set_read(n.above)
		if !ok || !caches_write() || !disk_flush() {
			return .Broken
		}
		p.first = p.first if last != 0 else cluster
		p.size = end + u64(v.cluster_bytes)
		p.valid = p.size
		stream := (^Stream_Entry)(&set[ENTRY_BYTES])
		stream.flags = FLAG_ALLOCATION
		stream.first, stream.bytes, stream.valid_bytes = p.first, p.size, p.size
		if !set_write(n.above, set) {
			return .Broken
		}
		for &byte in s.data.bytes[SECTOR_AT:][:proto.SECTOR_BYTES_MOST] {
			byte = 0
		}
	}
	return .None
}

cluster_clear :: proc "contextless" (cluster: u32) -> bool {
	v := &g_volume
	for &byte in s.data.bytes[SECTOR_AT:][:proto.SECTOR_BYTES_MOST] {
		byte = 0
	}
	sectors := u64(v.cluster_bytes / v.sector_size)
	for i in 0 ..< sectors {
		sectors_write(v.heap_start + u64(cluster - 2) * sectors + i, 1, SECTOR_AT) or_return
	}
	return true
}

// -- Entry sets --
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry

g_set: [SET_ENTRIES_MOST * ENTRY_BYTES]u8

// Its bytes stay until the next one is read or made.
set_read :: proc "contextless" (p: Dir_Slot) -> (set: []u8, ok: bool) {
	p := p
	set = g_set[:p.entries * ENTRY_BYTES]
	for done := 0; done < len(set); { // by way of what set_write also uses, as the start may hold a file
		offset := u64(p.index) * ENTRY_BYTES + u64(done)
		sector := sector_find(&p.parent, offset) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		done += copy(set[done:], s.data.bytes[SECTOR_AT + int(offset % u64(g_volume.sector_size)):][:g_volume.sector_size - u32(offset % u64(g_volume.sector_size))])
	}
	return set, len(set) >= 3 * ENTRY_BYTES && set[0] == TYPE_FILE && set[ENTRY_BYTES] == TYPE_STREAM
}

// Makes the first entries of a set with the name of the change.
set_make :: proc "contextless" (attributes: u16) -> []u8 {
	set := g_set[:name_entries() * ENTRY_BYTES]
	for &byte in set {
		byte = 0
	}
	(^File_Entry)(&set[0])^ = {
		type = TYPE_FILE, attributes = attributes,
		created = date(), modified = date(), accessed = date(),
		created_zone = UTC, modified_zone = UTC, accessed_zone = UTC,
	}
	(^Stream_Entry)(&set[ENTRY_BYTES])^ = {type = TYPE_STREAM, flags = FLAG_ALLOCATION}
	set_name(set)
	return set
}

set_name :: proc "contextless" (set: []u8) {
	n := &g_new
	stream := (^Stream_Entry)(&set[ENTRY_BYTES])
	stream.name_length, stream.name_hash = u8(n.length), n.hash
	for i := 0; i * NAME_ENTRY_UNITS < n.length; i += 1 {
		entry := Name_Entry{type = TYPE_NAME}
		copy(entry.units[:], n.name[i * NAME_ENTRY_UNITS:n.length])
		(^Name_Entry)(&set[(2 + i) * ENTRY_BYTES])^ = entry
	}
}

// Puts a set in its place, from the last sector to the first: it is not there before its file entry is.
set_write :: proc "contextless" (p: Dir_Slot, set: []u8) -> bool {
	p := p
	file := (^File_Entry)(&set[0])
	file.secondary = u8(len(set) / ENTRY_BYTES - 1)
	file.checksum = 0
	sum := u16(0)
	for byte, i in set {
		if i != 2 && i != 3 {
			sum = sum_16(sum, byte)
		}
	}
	file.checksum = sum
	start, size := u64(p.index) * ENTRY_BYTES, u64(g_volume.sector_size)
	for end := start + u64(len(set)); end > start; {
		from := max(start, (end - 1) / size * size)
		sector := sector_find(&p.parent, from) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		copy(s.data.bytes[SECTOR_AT + int(from % size):], set[from - start:end - start])
		sectors_write(sector, 1, SECTOR_AT) or_return
		disk_flush() or_return
		end = from
	}
	return true
}

// Marks the entries of a set as unused, from the first sector to the last: without its file entry
// the rest means nothing.
set_remove :: proc "contextless" (p: Dir_Slot) -> bool {
	p := p
	size := int(g_volume.sector_size)
	for i := 0; i < p.entries; {
		offset := u64(p.index + i) * ENTRY_BYTES
		sector := sector_find(&p.parent, offset) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		for at := int(offset % u64(size)); at < size && i < p.entries; at += ENTRY_BYTES {
			s.data.bytes[SECTOR_AT + at] &~= TYPE_IN_USE
			i += 1
		}
		sectors_write(sector, 1, SECTOR_AT) or_return
		disk_flush() or_return
	}
	return true
}

// Gives the new file its name.
file_name :: proc "contextless" () -> bool {
	n := &g_new
	set: []u8
	if n.exists { // its name, and what else belongs to it, stay
		set = set_read(n.slot) or_return
	} else {
		set = set_make(0)
	}
	file, stream := (^File_Entry)(&set[0]), (^Stream_Entry)(&set[ENTRY_BYTES])
	file.attributes |= ATTR_ARCHIVE
	file.modified, file.modified_10ms, file.modified_zone = date(), 0, UTC
	file.accessed, file.accessed_zone = file.modified, UTC
	stream.flags = FLAG_ALLOCATION
	stream.first, stream.bytes, stream.valid_bytes = n.first, n.size, n.size
	return set_write(n.slot, set)
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
date :: proc "contextless" () -> u32 {
	d := proto.date(proto.now_unix())
	return (d[0] - 1980) << 25 | d[1] << 21 | d[2] << 16 | d[3] << 11 | d[4] << 5 | d[5] / 2
}

// The name as UTF-16. False if no file may have it.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#773-filename-field
name_new :: proc "contextless" (name: string, units: ^[NAME_UNITS_MOST]u16) -> (length: int, ok: bool) {
	if name == "" || name == "." || name == ".." {
		return
	}
	for r in name {
		c := u32(r)
		switch r {
		case 0 ..< ' ', '"', '*', '/', ':', '<', '>', '?', '\\', '|', 0xFFFD: // the last for broken UTF-8
			return
		}
		count := 2 if c >= 0x10000 else 1
		if length + count > NAME_UNITS_MOST {
			return
		}
		if count == 2 {
			units[length] = u16(0xD800 + (c - 0x10000) >> 10)
			units[length + 1] = u16(0xDC00 + (c - 0x10000) & 0x3FF)
		} else {
			units[length] = u16(c)
		}
		length += count
	}
	return length, true
}
