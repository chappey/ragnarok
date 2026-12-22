package exfat

import shared "../fat/shared"

/*
Writes one whole file at a time. Its contents go to free clusters first, then its directory entries
change to them, and only then are the clusters of an older file of that name freed. Whatever stops
us in between, the name has all of the old contents or all of the new. Nuggets 2.4
*/

BITMAP_AT :: shared.FILE_BYTES + 2 * shared.SECTOR_BYTES
SET_ENTRIES_MOST :: 256 // a file entry and as many as it can count

g_new: struct {
	open:         bool,
	parent:       File,
	index:        int, // in the parent, of the entry set that it replaces, or of the room for one
	entries:      int, // in that set
	replaces:     bool,
	old:          File,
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

// Begins a file at `path`, which replaces one that is there.
create :: proc "contextless" (path: string) -> shared.Error {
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
	n.parent = g_dir.file
	ok: bool
	if n.length, ok = name_new(path[slash:], &n.name); !ok {
		return .Refused
	}
	units: [NAME_UNITS_MOST]u16
	_, n.hash, _ = name_wanted(path[slash:], &units)
	for !n.replaces && dir_next(&g_dir, &g_entry) {
		n.replaces = name_matches(&g_entry, units[:n.length], n.hash)
	}
	if g_dir.failed {
		return .Broken
	}
	if n.replaces {
		if g_entry.file.is_directory || g_entry.attributes & ATTR_READ_ONLY != 0 {
			return .Refused
		}
		n.index, n.entries, n.old = g_entry.index, g_entry.entries, g_entry.file
	}
	if !bitmap_find() || !dirty_set(true) {
		return .Broken
	}
	if !n.replaces {
		n.entries = 2 + (n.length + NAME_ENTRY_UNITS - 1) / NAME_ENTRY_UNITS
		if error := room_find(); error != .None {
			dirty_set(false)
			return error
		}
	}
	n.open = true
	return .None
}

// Adds the first `count` bytes of the shared data. All but the last piece have FILE_BYTES.
append_piece :: proc "contextless" (count: int) -> shared.Error {
	n, v := &g_new, &g_volume
	if !n.open || count > shared.FILE_BYTES || n.size % shared.FILE_BYTES != 0 {
		return .Refused
	}
	sector := int(v.sector_size)
	for &byte in s.data.bytes[count:min((count + sector - 1) / sector * sector, shared.FILE_BYTES)] {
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
		set_write() or_return
		if n.replaces {
			clusters_free(n.old) or_return
		}
	} else if n.first != 0 {
		clusters_free({first = n.first, size = n.size}) or_return
	}
	caches_write() or_return
	return dirty_set(false)
}

// -- The disk --

// Asks for whole sectors to be written from `from` in the shared data.
sectors_write :: proc "contextless" (first: u64, count: u32, from: int) -> bool {
	s.disk_write = true
	ok := sectors_read(first, count, from)
	s.disk_write = false
	return ok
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

cluster_take :: proc "contextless" () -> (cluster: u32, error: shared.Error) {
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

// Finds unused entries in a row for a new set. Only the root directory grows, as it alone has no
// length of its own to change.
room_find :: proc "contextless" () -> shared.Error {
	n, v := &g_new, &g_volume
	run := 0
	ended := false
	for index := 0; ; index += 1 {
		offset := u64(index) * ENTRY_BYTES
		at := int(offset % u64(v.sector_size))
		if offset >= n.parent.size {
			return .Full
		}
		if at == 0 {
			count, ok := chain_read(&n.parent, offset, SECTOR_AT, int(v.sector_size))
			if !ok {
				return .Broken
			}
			if count == 0 {
				if error := root_grow(offset); error != .None {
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

// Adds a cluster of zeroes, and leaves the first sector of it at SECTOR_AT.
root_grow :: proc "contextless" (end: u64) -> shared.Error {
	n, v := &g_new, &g_volume
	last, ok := chain_cluster(&n.parent, u32(end / u64(v.cluster_bytes)) - 1)
	cluster, error := cluster_take()
	if !ok || error != .None {
		return .Broken if !ok else error
	}
	for &byte in s.data.bytes[SECTOR_AT:][:shared.SECTOR_BYTES] {
		byte = 0
	}
	first := v.heap_start + u64(cluster - 2) * u64(v.cluster_bytes / v.sector_size)
	for i in 0 ..< u64(v.cluster_bytes / v.sector_size) {
		if !sectors_write(first + i, 1, SECTOR_AT) {
			return .Broken
		}
	}
	if !table_set(cluster, ENTRY_END) || !caches_write() || !disk_flush() || !table_set(last, cluster) {
		return .Broken
	}
	return .None
}

// Writes the entry set of the new file.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry
set_write :: proc "contextless" () -> bool {
	@(static) set: [SET_ENTRIES_MOST * ENTRY_BYTES]u8
	n := &g_new
	bytes := set[:n.entries * ENTRY_BYTES]
	file := (^File_Entry)(&set[0])
	stream := (^Stream_Entry)(&set[ENTRY_BYTES])
	start := u64(n.index) * ENTRY_BYTES
	if n.replaces { // its name, and what else belongs to it, stay
		count := chain_read(&n.parent, start, 0, len(bytes)) or_return
		if count != len(bytes) || s.data.bytes[0] != TYPE_FILE || s.data.bytes[ENTRY_BYTES] != TYPE_STREAM {
			return false
		}
		copy(bytes, s.data.bytes[:count])
	} else {
		for &byte in bytes {
			byte = 0
		}
		file^ = {type = TYPE_FILE, secondary = u8(n.entries - 1), created = date(), created_10ms = 0, created_zone = UTC}
		stream^ = {type = TYPE_STREAM, name_length = u8(n.length), name_hash = n.hash}
		for i := 0; i * NAME_ENTRY_UNITS < n.length; i += 1 {
			name := (^Name_Entry)(&set[(2 + i) * ENTRY_BYTES])
			name.type = TYPE_NAME
			units := name.units
			copy(units[:], n.name[i * NAME_ENTRY_UNITS:n.length])
			name.units = units
		}
	}
	file.attributes |= ATTR_ARCHIVE
	file.modified, file.modified_10ms, file.modified_zone = date(), 0, UTC
	file.accessed, file.accessed_zone = file.modified, UTC
	stream.flags = FLAG_ALLOCATION
	stream.first, stream.bytes, stream.valid_bytes = n.first, n.size, n.size
	file.checksum = 0
	sum := u16(0)
	for byte, i in bytes {
		if i != 2 && i != 3 {
			sum = sum_16(sum, byte)
		}
	}
	file.checksum = sum

	// From the last sector to the first: the set is not there before its file entry is.
	size := u64(g_volume.sector_size)
	for end := start + u64(len(bytes)); end > start; {
		from := max(start, (end - 1) / size * size)
		sector := sector_find(&n.parent, from) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		copy(s.data.bytes[SECTOR_AT + int(from % size):], bytes[from - start:end - start])
		sectors_write(sector, 1, SECTOR_AT) or_return
		disk_flush() or_return
		end = from
	}
	return true
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
date :: proc "contextless" () -> u32 {
	d := s.date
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
