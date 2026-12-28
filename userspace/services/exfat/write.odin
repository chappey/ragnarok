package exfat

import "lib:fmt"
import "lib:fs/fat"
import "lib:ipc"
import "lib:math"
import "lib:time"

/*
Writes whole files, several at once. The contents of each go to free clusters as they come. Only when it is
complete does its name change to them, in one step, and only then are the clusters of an older file of that name
freed. Whatever stops us in between, the name has all of the old contents or all of the new. Services 3.4
*/

BITMAP_AT :: ipc.FILE_BYTES + 2 * ipc.SECTOR_BYTES_MOST
SET_ENTRIES_MOST :: 256 // a file entry and as many as it can count
DRAFTS_MOST :: 4 // our choice: files that are being written

// A file that has no name yet.
Draft :: struct {
	open:       bool,
	client:     int,
	file:       File, // its clusters and size so far
	last:       u32, // cluster
	is_broken:  bool, // the disk failed while it was written, so nobody knows what it has
	path:       [ipc.PATH_BYTES_MOST]u8,
	path_count: int,
}

g_drafts: [DRAFTS_MOST]Draft
g_writes, g_failures: u64 // since the start, so that a check notices them

// Which clusters are taken, and what it means for the volume that some change is not complete.
g_alloc: struct {
	bitmap:    File,
	sector:    u64, // the one at BITMAP_AT; 0 means none
	dirty:     bool, // it is newer than the disk
	next:      u32, // the cluster to try first: behind the last one taken, so that what was freed stays as it was for long
	changes:   int, // begun and not ended, each draft among them
	stays_dirty: bool, // the volume was that before the first of those, or one of them went wrong
}

// The change to a directory that is going on. There is one at a time, from its first step to its last.
g_change: struct {
	above:      Dir_Slot, // the entry set of the parent directory itself
	using slot: Dir_Slot, // the entry set that the change is about, or the room for one
	exists:     bool, // it was there before
	old:        File,
	attributes: u16,
	name:       [NAME_UNITS_MOST]u16,
	length:     int,
	hash:       u16,
}
// Finds what a change is about: the directory, and what `path` names in it if that is there. Every
// change begins here.
change_find :: proc "contextless" (path: string) -> ipc.Fs_Error {
	n := &g_change
	n^ = {}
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
	if g_dir.file.size % u64(g_volume.cluster_bytes) != 0 { // a damaged folder, whose entries we would lose
		return .Broken
	}
	n.parent, n.above = g_dir.file, g_parent_slot
	return change_name(path[slash:])
}

// Looks for a name in the directory of the change.
change_name :: proc "contextless" (name: string) -> ipc.Fs_Error {
	n := &g_change
	n.exists = false
	ok: bool
	if n.length, ok = fmt.utf16_put(name, n.name[:]); !ok || !name_allowed(name) {
		return .Refused
	}
	units := n.name
	n.hash = name_upper(units[:n.length])
	d := Dir{file = n.parent}
	n.exists = dir_find(&d, units[:n.length], n.hash)
	if dir_is_broken(&d) {
		return .Broken
	}
	if n.exists {
		n.index, n.entries, n.old, n.attributes = g_entry.index, g_entry.entries, g_entry.file, g_entry.attributes
	}
	return .None
}

change_begin :: proc "contextless" () -> bool {
	if g_alloc.changes == 0 {
		g_alloc = {next = max(g_alloc.next, 2)}
		bitmap_find() or_return
		dirty_set(true) or_return
	}
	g_alloc.changes += 1
	return true
}

// Every change that began ends here, also one that failed. A broken one may be half on the disk, and then the volume
// says so for good.
change_end :: proc "contextless" (error: ipc.Fs_Error) -> ipc.Fs_Error {
	g_alloc.changes -= 1
	g_alloc.stays_dirty ||= error == .Broken
	good := caches_write() && (g_alloc.changes > 0 || dirty_set(false))
	return error if good else .Broken
}

// How many entries the name of the change takes, and the two before it.
name_entries :: proc "contextless" () -> int {
	return 2 + math.ceil_div(g_change.length, NAME_ENTRY_UNITS)
}

draft_of :: proc "contextless" (client: int) -> ^Draft {
	for &d in g_drafts {
		if d.open && d.client == client {
			return &d
		}
	}
	return nil
}

// Whether somebody writes a file of that name, which nobody else may change then: whoever has one open can look at
// the old one and be sure that it stays the same until the new one takes its place.
draft_is_open :: proc "contextless" (path: string) -> bool {
	for &d in g_drafts {
		if d.open {
			if there, below := path_leads(path, string(d.path[:d.path_count])); there && !below {
				return true
			}
		}
	}
	return false
}

// The same, or below it: a file that is being written gets its name by its whole path, so no folder on the way may
// lose its own until then.
draft_within :: proc "contextless" (path: string) -> bool {
	for &d in g_drafts {
		if d.open && path_leads(path, string(d.path[:d.path_count])) {
			return true
		}
	}
	return false
}

// Whether a path is that of `to`, or of something below it.
path_leads :: proc "contextless" (to, path: string) -> (there, below: bool) #optional_ok {
	to, path := to, path
	for {
		x, more := ipc.path_next(&to)
		y, deeper := ipc.path_next(&path)
		if !more {
			return true, deeper
		}
		if !deeper {
			return
		}
		one, other: [NAME_UNITS_MOST]u16
		count, _ := fmt.utf16_put(x, one[:])
		length, _ := fmt.utf16_put(y, other[:])
		if count != length || name_upper(one[:count]) != name_upper(other[:length]) || one != other {
			return
		}
	}
}

// Whether there can be a file of that name, new or in place of one. Leaves what is there in g_change.
file_find :: proc "contextless" (path: string) -> ipc.Fs_Error {
	if error := change_find(path); error != .None {
		return error
	}
	return .Refused if g_change.exists && (g_change.old.is_directory || g_change.attributes & ATTR_READ_ONLY != 0) else .None
}

// Begins a file for a client, which has no other one open.
draft_create :: proc "contextless" (client: int, path: string) -> ipc.Fs_Error {
	if draft_of(client) != nil || draft_is_open(path) {
		return .Busy
	}
	for &d in g_drafts {
		if d.open {
			continue
		}
		if error := file_find(path); error != .None {
			return error
		}
		if !change_begin() {
			return .Broken
		}
		d = {open = true, client = client}
		d.path_count = copy(d.path[:], path)
		return .None
	}
	return .Busy
}

// Adds the first `count` bytes of that memory. All but the last chunk have FILE_BYTES.
draft_append :: proc "contextless" (d: ^Draft, count: int) -> (error: ipc.Fs_Error) {
	v, f := &g_volume, &d.file
	if d.is_broken {
		return .Broken
	}
	defer d.is_broken = error == .Broken
	if count > ipc.FILE_BYTES || f.size % ipc.FILE_BYTES != 0 {
		return .Refused
	}
	sector := int(v.sector_size)
	bytes_clear(g_disk.data.bytes[count:min(math.ceil_div(count, sector) * sector, ipc.FILE_BYTES)])
	for done := 0; done < count; {
		within := f.size % u64(v.cluster_bytes)
		if within == 0 {
			cluster := cluster_alloc() or_return
			if !table_set(cluster, ENTRY_END) || (d.last != 0 && !table_set(d.last, cluster)) {
				return .Broken
			}
			if f.first == 0 {
				f.first = cluster
			}
			d.last = cluster
		}
		part := min(count - done, int(u64(v.cluster_bytes) - within))
		at := fat.cluster_sector(&g_volume, d.last) + within / u64(sector)
		if !sectors_write(at, u32(math.ceil_div(part, sector)), done) {
			return .Broken
		}
		done += part
		f.size += u64(part)
	}
	return .None
}

// Writes over `bytes` of a draft from `offset` on, which must all be there already.
draft_patch :: proc "contextless" (d: ^Draft, offset: u64, bytes: []u8) -> (error: ipc.Fs_Error) {
	if d.is_broken {
		return .Broken
	}
	defer d.is_broken = error == .Broken
	if offset > d.file.size || u64(len(bytes)) > d.file.size - offset {
		return .Refused
	}
	size := u64(g_volume.sector_size)
	for done := 0; done < len(bytes); {
		at := offset + u64(done)
		sector, ok := sector_find(&d.file, at)
		if !ok || !sectors_read(sector, 1, SECTOR_AT) {
			return .Broken
		}
		done += copy(g_disk.data.bytes[SECTOR_AT:][at % size:size], bytes[done:])
		if !sectors_write(sector, 1, SECTOR_AT) {
			return .Broken
		}
	}
	return .None
}

// Ends a file: gives it its name, or forgets it.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#81-recommended-write-ordering
draft_finish :: proc "contextless" (d: ^Draft, keep: bool, modified: i64 = 0) -> ipc.Fs_Error {
	d.open = false
	error := ipc.Fs_Error.Broken if keep else .None
	may_have_name := false
	if keep && !d.is_broken {
		error = draft_commit(d, modified)
		may_have_name = error == .None || error == .Broken // if the disk failed then, its clusters stay taken
	}
	if !may_have_name && d.file.first != 0 && !clusters_free(d.file) {
		error = .Broken
	}
	return change_end(error)
}

// The directory is looked at anew, as other changes may have come between.
draft_commit :: proc "contextless" (d: ^Draft, modified: i64) -> ipc.Fs_Error {
	n := &g_change
	if error := file_find(string(d.path[:d.path_count])); error != .None {
		return error
	}
	if !n.exists {
		n.entries = name_entries()
		if error := slots_find(); error != .None {
			return error
		}
	}
	// What the name leads to must be there before it, and so must the room for it.
	return .None if caches_flush() && file_commit(d.file, modified) && (!n.exists || old_clusters_free()) else .Broken
}

// -- The disk --

// Asks for whole sectors to be written from `from` in the memory it shares with the disk.
sectors_write :: proc "contextless" (first: u64, count: u32, from: int) -> bool {
	per := g_volume.sector_size / g_disk.block_size
	return disk_move(.Write, first * u64(per), count * per, from)
}

// While something changes, whatever fails can leave the change half done.
disk_move :: proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
	good := g_move(op, first, count, at)
	g_writes += 1 if op == .Write else 0
	if !good {
		g_failures += 1
		g_alloc.stays_dirty = true
		g_free.is_known = false // what is in memory of the bitmap may never get to the disk
	}
	return good
}

// Returns once what was written so far would survive a power cut.
disk_flush :: proc "contextless" () -> bool {
	return sectors_write(0, 0, 0)
}

// Marks the volume as being changed, or not any more unless it was found that way or something failed.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31132-volumedirty-field
dirty_set :: proc "contextless" (dirty: bool) -> bool {
	disk_flush() or_return
	sectors_read(0, 1, SECTOR_AT) or_return
	b := (^Boot_Sector)(&g_disk.data.bytes[SECTOR_AT])
	if dirty {
		g_alloc.stays_dirty = b.flags & FLAGS_DIRTY != 0
		b.flags |= FLAGS_DIRTY
		b.percent_in_use = 0xFF // not known
	} else if !g_alloc.stays_dirty {
		b.flags &~= FLAGS_DIRTY
	}
	sectors_write(0, 1, SECTOR_AT) or_return
	return disk_flush()
}

caches_write :: proc "contextless" () -> bool {
	table_write() or_return
	if g_alloc.dirty {
		sectors_write(g_alloc.sector, 1, BITMAP_AT) or_return
		g_alloc.dirty = false
	}
	return true
}

// Returns once every change so far would survive a power cut.
caches_flush :: proc "contextless" () -> bool {
	return caches_write() && disk_flush()
}

// -- Clusters --

table_set :: proc "contextless" (cluster, next: u32) -> bool {
	entry := table_entry(cluster) or_return
	entry^ = next
	g_volume.table_dirty = true
	return true
}

table_write :: proc "contextless" () -> bool {
	if g_volume.table_dirty {
		sectors_write(g_volume.table_sector, 1, TABLE_AT) or_return
		g_volume.table_dirty = false
	}
	return true
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#71-allocation-bitmap-directory-entry
bitmap_find :: proc "contextless" () -> bool {
	entry := root_entry_find(TYPE_BITMAP)
	if entry == nil || entry.bytes < (u64(g_volume.clusters) + 7) / 8 {
		return false
	}
	g_alloc.bitmap = {first = entry.first, size = entry.bytes}
	return true
}

// The byte that has the bit of a cluster.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#715-allocation-bitmap
bitmap_byte :: proc "contextless" (cluster: u32) -> (byte: ^u8, ok: bool) {
	offset := u64(cluster - 2) / 8
	sector := sector_find(&g_alloc.bitmap, offset) or_return
	if sector != g_alloc.sector {
		caches_write() or_return
		g_alloc.sector = 0
		sectors_read(sector, 1, BITMAP_AT) or_return
		g_alloc.sector = sector
	}
	return &g_disk.data.bytes[BITMAP_AT + int(offset % u64(g_volume.sector_size))], true
}

cluster_alloc :: proc "contextless" () -> (cluster: u32, error: ipc.Fs_Error) {
	n, v := &g_alloc, &g_volume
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
			n.dirty = true
			g_free.clusters -= 1 if g_free.clusters > 0 else 0
			return cluster, .None
		}
		tried += step
	}
	return 0, .Full
}

// Frees the clusters of a file, all or those behind the first `kept`. What the table says of a free one means nothing, so it stays.
clusters_free :: proc "contextless" (file: File, kept: u64 = 0) -> bool {
	file := file
	bytes := u64(g_volume.cluster_bytes)
	if file.contiguous && file.size > 0 { // one with a damaged length would free those of others, up to the end of the volume
		chain_cluster(&file, (file.size - 1) / bytes) or_return
	}
	for i := kept; i * bytes < file.size; i += 1 {
		cluster := chain_cluster(&file, i) or_return
		if cluster == 0 {
			return false
		}
		byte, bit := bitmap_byte(cluster) or_return, u8(1) << ((cluster - 2) % 8)
		g_free.clusters += 1 if byte^ & bit != 0 else 0
		byte^ &~= bit
		g_alloc.dirty = true
	}
	return true
}

// Frees the clusters of what the change took away, unless another name in the directory has them too:
// a power cut in the middle of a change of name leaves both.
old_clusters_free :: proc "contextless" () -> bool {
	readers_close(g_change.old, g_change.slot)
	shared := old_shared() or_return
	return shared || clusters_free(g_change.old)
}

old_shared :: proc "contextless" () -> (shared, ok: bool) {
	n := &g_change
	d := Dir{file = n.parent}
	for dir_next(&d, &g_entry) {
		if g_entry.file.first == n.old.first && g_entry.index != n.index {
			return true, true
		}
	}
	return false, !dir_is_broken(&d)
}

// -- The directory --

// Where a byte of a file or directory is on the disk.
sector_find :: proc "contextless" (f: ^File, offset: u64) -> (sector: u64, ok: bool) {
	v := &g_volume
	cluster := chain_cluster(f, offset / u64(v.cluster_bytes)) or_return
	if cluster == 0 {
		return
	}
	return fat.cluster_sector(&g_volume, cluster) + offset % u64(v.cluster_bytes) / u64(v.sector_size), true
}

// Finds unused entries in a row for a new set. The directory grows if it has to.
slots_find :: proc "contextless" () -> ipc.Fs_Error {
	n, v := &g_change, &g_volume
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
		type := &g_disk.data.bytes[SECTOR_AT + at]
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
			if type^ == TYPE_END && !end_move(offset) {
				return .Broken
			}
			// One sector has all that changes when a file is replaced: the first two entries.
			run = 0 if run == 1 else run
		}
	}
}

// Has the directory end in the next sector and not in this one, before anything of the set is there.
// `offset` is that of the last entry of the sector, which lies at SECTOR_AT.
end_move :: proc "contextless" (offset: u64) -> bool {
	entries := g_disk.data.bytes[SECTOR_AT:][:g_volume.sector_size]
	for i := len(entries) - ENTRY_BYTES; i >= 0 && entries[i] == TYPE_END; i -= ENTRY_BYTES {
		entries[i] = TYPE_FILE &~ TYPE_IN_USE
	}
	sector := sector_find(&g_change.parent, offset) or_return
	return sectors_write(sector, 1, SECTOR_AT) && disk_flush()
}

// Adds a cluster of zeroes to the directory, `end` bytes long until now, and leaves the first sector
// of it at SECTOR_AT. All but the root have their length in their own entry set, which changes last.
parent_grow :: proc "contextless" (end: u64) -> ipc.Fs_Error {
	n, v := &g_change, &g_volume
	p := &n.parent
	if end >= DIR_BYTES_MOST {
		return .Full
	}
	count := u32(end / u64(v.cluster_bytes))
	last := u32(0)
	if count > 0 {
		ok: bool
		if last, ok = chain_cluster(p, u64(count) - 1); !ok || last == 0 {
			return .Broken
		}
	}
	cluster, error := cluster_alloc()
	if error != .None {
		return error
	}
	if p.contiguous && !chain_make(p, count) {
		return .Broken
	}
	if !cluster_clear(cluster) || !table_set(cluster, ENTRY_END) || !caches_flush() {
		return .Broken
	}
	if last != 0 && !table_set(last, cluster) {
		return .Broken
	}
	if !p.is_root {
		set, ok := set_read(n.above)
		if !ok || !caches_flush() {
			return .Broken
		}
		p.first = p.first if last != 0 else cluster
		p.size = end + u64(v.cluster_bytes)
		p.valid = p.size
		set_contents(set, p.first, p.size)
		if !set_write(n.above, set) {
			return .Broken
		}
		bytes_clear(g_disk.data.bytes[SECTOR_AT:][:ipc.SECTOR_BYTES_MOST])
	}
	return .None
}

// Puts the clusters of a contiguous file into the table, which said nothing of them until now.
chain_make :: proc "contextless" (f: ^File, clusters: u32) -> bool {
	for i in 1 ..< clusters {
		table_set(f.first + i - 1, f.first + i) or_return
	}
	f.contiguous, f.at_cluster = false, 0
	return true
}

cluster_clear :: proc "contextless" (cluster: u32) -> bool {
	bytes_clear(g_disk.data.bytes[SECTOR_AT:][:ipc.SECTOR_BYTES_MOST])
	for i in 0 ..< u64(g_volume.cluster_bytes / g_volume.sector_size) {
		sectors_write(fat.cluster_sector(&g_volume, cluster) + i, 1, SECTOR_AT) or_return
	}
	return true
}

// -- Entry sets --
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry

g_set: [SET_ENTRIES_MOST * ENTRY_BYTES]u8

// Its bytes stay until the next one is read or made.
set_read :: proc "contextless" (p: Dir_Slot) -> (set: []u8, ok: bool) {
	p := p
	size := u64(g_volume.sector_size)
	set = g_set[:p.entries * ENTRY_BYTES]
	for done := 0; done < len(set); { // by way of what set_write also uses, as the start may hold a file
		offset := u64(p.index) * ENTRY_BYTES + u64(done)
		sector := sector_find(&p.parent, offset) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		done += copy(set[done:], g_disk.data.bytes[SECTOR_AT:][offset % size:size])
	}
	return set, len(set) >= 3 * ENTRY_BYTES && set[0] == TYPE_FILE && set[ENTRY_BYTES] == TYPE_STREAM
}

// Makes the first entries of a set with the name of the change.
set_make :: proc "contextless" (attributes: u16, modified: i64 = 0) -> []u8 {
	set := g_set[:name_entries() * ENTRY_BYTES]
	bytes_clear(set)
	now, now_10ms := date()
	then, then_10ms := date(modified)
	(^File_Entry)(&set[0])^ = {
		type = TYPE_FILE, attributes = attributes,
		created = now, modified = then, accessed = now, created_10ms = now_10ms, modified_10ms = then_10ms,
		created_zone = UTC, modified_zone = UTC, accessed_zone = UTC,
	}
	set[ENTRY_BYTES] = TYPE_STREAM
	set_name(set)
	return set
}

// Says where the contents are: all of them written, and chained by the table.
set_contents :: proc "contextless" (set: []u8, first: u32, bytes: u64) {
	stream := (^Stream_Entry)(&set[ENTRY_BYTES])
	stream.flags = FLAG_ALLOCATION
	stream.first, stream.bytes, stream.valid_bytes = first, bytes, bytes
}

set_name :: proc "contextless" (set: []u8) {
	n := &g_change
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
	file.checksum = set_sum(set)
	start, size := u64(p.index) * ENTRY_BYTES, u64(g_volume.sector_size)
	for end := start + u64(len(set)); end > start; {
		from := max(start, (end - 1) / size * size)
		sector := sector_find(&p.parent, from) or_return
		sectors_read(sector, 1, SECTOR_AT) or_return
		copy(g_disk.data.bytes[SECTOR_AT + int(from % size):], set[from - start:end - start])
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
			g_disk.data.bytes[SECTOR_AT + at] &~= TYPE_IN_USE
			i += 1
		}
		sectors_write(sector, 1, SECTOR_AT) or_return
		disk_flush() or_return
	}
	return true
}

// Gives the new file its name.
file_commit :: proc "contextless" (contents: File, modified: i64) -> bool {
	n := &g_change
	set: []u8
	if n.exists { // its name, and what else belongs to it, stay
		set = set_read(n.slot) or_return
	} else {
		set = set_make(0)
	}
	set_changed(set, modified)
	set_contents(set, contents.first, contents.size)
	return set_write(n.slot, set)
}

set_changed :: proc "contextless" (set: []u8, modified: i64 = 0) {
	file := (^File_Entry)(&set[0])
	file.attributes |= ATTR_ARCHIVE
	file.modified, file.modified_10ms = date(modified)
	file.modified_zone = UTC
	file.accessed, _ = date()
	file.accessed_zone = UTC
}

// The time in steps of two seconds, and the steps of 10 ms since then. Without one, or one that has no place there, now.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#749-10msincrement-fields
date :: proc "contextless" (unix: i64 = 0) -> (two_seconds: u32, tens: u8) {
	is_now := unix < DATE_LEAST || unix > DATE_MOST
	d := time.date(ipc.now_unix() if is_now else unix)
	two_seconds = (d[0] - 1980) << 25 | d[1] << 21 | d[2] << 16 | d[3] << 11 | d[4] << 5 | d[5] / 2
	return two_seconds, u8(d[5] % 2 * 100) + (u8(ipc.now_us() % 1_000_000 / 10_000) if is_now else 0)
}

DATE_LEAST :: i64(315_532_800) // 1980-01-01 00:00:00
DATE_MOST  :: i64(4_354_819_199) // 2107-12-31 23:59:59

// False if no file may have that name.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#773-filename-field
name_allowed :: proc "contextless" (name: string) -> bool {
	for r in name {
		switch r {
		case 0 ..< ' ', '"', '*', '/', ':', '<', '>', '?', '\\', '|', 0xFFFD: // the last for broken UTF-8
			return false
		}
	}
	return name != "" && name != "." && name != ".."
}
