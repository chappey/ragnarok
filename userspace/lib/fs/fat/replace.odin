#+vet !unused-procedures
package lib_fat

import "../../strings" // not lib:strings, as meta/ also uses this package, and has no `lib` collection

/*
Replaces top-level folders of a FAT32 volume atomically, for updates of the system. All new files and folders are written to
free clusters. Then a single write of one sector, the root directory, exchanges the old folders for the new ones. A power cut
before that leaves the old state, and one after it the new state.

	fat.replace_open(&g_replacer, move, nil, sectors, table)
	fat.file_begin(&g_replacer, "EFI/BOOT/BOOTX64.EFI", size); fat.file_add(&g_replacer, data) ...
	fat.replace_commit(&g_replacer)

Clusters count as used if a file or folder refers to them, whatever the allocation table says. So clusters that a power cut
has left allocated are freed the next time. All disk access goes through `move`. Not supported: adding files to existing
folders, dates, names that are not ASCII, and volumes with FLAGS_ONE_FAT. Microsoft FAT 1.03. Services 73
*/
// [spec:fat32-1.03] [doc:services/73#73]

CLUSTERS_MOST :: 1 << 20 // our choice: 512 MiB with the smallest clusters
NODES_MOST    :: 512 // our choice: new files and folders. entry_make needs less than 1000
NAME_MOST     :: 48 // our choice: bytes in one name
FOLDERS_MOST  :: 256 // our choice: the size of the stack for walking all folders
SECTOR        :: 512 // the only sector size supported
ROOT_ENTRIES  :: SECTOR / size_of(Dir_Entry) // the whole root directory must fit into one sector, so that one write replaces it
RUN_BYTES     :: 64 * 1024 // the most bytes per call of `move`

// Reads or writes whole sectors of the volume. A write without data is a flush: it returns once all earlier writes are durable.
Move :: proc "contextless" (user_ptr: rawptr, write: bool, sector: u64, data: []u8) -> bool

Error :: enum u8 {
	None,
	Disk,
	No_Volume, // not FAT32, or not a supported kind of it
	Damaged,
	Full,
	Name, // invalid, or used twice
	Misuse, // the caller made calls in the wrong order, or with wrong sizes
}

// A new file or folder
Node :: struct {
	name:      [NAME_MOST]u8,
	name_count: int,
	parent:    int, // the index of its folder in `nodes`, or -1 for the root
	is_folder: bool,
	first:     u32, // cluster, or 0 for an empty file
	size:      u32, // of a file
	entries:   int, // of a folder: the number of directory entries that it needs
}

Replacer :: struct {
	move:     Move,
	user_ptr: rawptr,
	volume:   Volume,
	tables:   u32, // copies of the allocation table on the volume
	table_sectors: u32, // the size of each
	info:     u32, // the FSInfo sector, or 0 if there is none
	table:    []u32, // the whole allocation table, in memory of the caller
	changed:  [CLUSTERS_MOST * 4 / SECTOR + 1]bool, // the sectors of `table` that have to be written
	used:     [CLUSTERS_MOST / 64 + 1]u64, // one bit for each cluster that a file or folder refers to
	at:       u32, // where the search for the next free cluster begins
	nodes:    [NODES_MOST]Node,
	count:    int,
	// The current file
	last:     u32, // its last cluster so far, or 0
	left:     u32, // bytes still to be added
	buffer:   [RUN_BYTES]u8,
	stack:    [FOLDERS_MOST]u32, // the first clusters of folders that used_find still has to read
}

// Reads the allocation table of a volume with that many sectors into `table`, which needs replace_table_bytes(sectors). Then
// finds out which clusters are in use.
replace_open :: proc "contextless" (r: ^Replacer, move: Move, user_ptr: rawptr, sectors: u64, table: []u32) -> Error {
	r.move, r.user_ptr, r.table = move, user_ptr, table
	r.count, r.last, r.left = 0, 0, 0
	b := (^Boot_Sector)(&r.buffer)
	if !move(user_ptr, false, 0, r.buffer[:SECTOR]) {
		return .Disk
	}
	if !volume_check(&r.volume, b, SECTOR, sectors) || b.flags & FLAGS_ONE_FAT != 0 || r.volume.kind != .Fat32 || r.volume.sector_size != SECTOR ||
	   r.volume.clusters > CLUSTERS_MOST - 2 || r.volume.cluster_bytes > RUN_BYTES {
		return .No_Volume
	}
	r.tables, r.table_sectors = u32(b.fats), b.fat_sectors_32
	r.info = u32(b.info_sector) if b.info_sector != 0xFFFF else 0
	count := table_entries(r)
	if len(table) < count {
		return .Misuse
	}
	r.changed = {}
	bytes := ([^]u8)(raw_data(table))[:count * 4]
	for done := 0; done < len(bytes); done += RUN_BYTES {
		if !move(user_ptr, false, u64(r.volume.table_start) + u64(done / SECTOR), bytes[done:min(done + RUN_BYTES, len(bytes))]) {
			return .Disk
		}
	}
	for copy_number in 1 ..< r.tables { // a power cut can leave the copies different, so rewrite where they are
		start := u64(r.volume.table_start) + u64(copy_number) * u64(r.table_sectors)
		for done := 0; done < len(bytes); done += RUN_BYTES {
			part := bytes[done:min(done + RUN_BYTES, len(bytes))]
			if !move(user_ptr, false, start + u64(done / SECTOR), r.buffer[:len(part)]) {
				return .Disk
			}
			for i := 0; i < len(part); i += SECTOR {
				r.changed[(done + i) / SECTOR] ||= string(part[i:][:SECTOR]) != string(r.buffer[i:][:SECTOR])
			}
		}
	}
	used_find(r) or_return
	r.at = 2
	return .None
}

// The most memory that the table of a volume with that many sectors can need
replace_table_bytes :: proc "contextless" (sectors: u64) -> int {
	return int(min(sectors, CLUSTERS_MOST) + SECTOR) * size_of(u32)
}

// Begins a new file, and creates its folders if necessary. All `size` bytes must be passed to file_add before the next file.
file_begin :: proc "contextless" (r: ^Replacer, path: string, size: u64) -> Error {
	if r.left != 0 || size > u64(max(u32)) {
		return .Misuse
	}
	parent, from := -1, 0
	for i in 0 ..= len(path) {
		if i < len(path) && path[i] != '/' {
			continue
		}
		is_file := i == len(path)
		name := path[from:i]
		if !name_is_good(name) || is_file && parent < 0 { // a file cannot be at the top level, as only folders are replaced
			return .Name
		}
		found := -1
		for &n, row in r.nodes[:r.count] {
			if n.parent == parent && strings.equal_fold(string(n.name[:n.name_count]), name) {
				found = row
			}
		}
		if found >= 0 && (is_file || !r.nodes[found].is_folder) {
			return .Name
		}
		if found < 0 {
			if r.count == NODES_MOST {
				return .Full
			}
			found = r.count
			r.count += 1
			n := &r.nodes[found]
			n^ = {parent = parent, is_folder = !is_file, size = u32(size) if is_file else 0}
			n.name_count = copy(n.name[:], name)
		}
		parent, from = found, i + 1
	}
	r.left, r.last = u32(size), 0
	return .None
}

// Adds the next part of the file. All parts but the last must be whole clusters, which RUN_BYTES always is.
file_add :: proc "contextless" (r: ^Replacer, data: []u8) -> Error {
	cluster_bytes := int(r.volume.cluster_bytes)
	if len(data) > int(r.left) || len(data) != int(r.left) && len(data) % cluster_bytes != 0 {
		return .Misuse
	}
	r.left -= u32(len(data))
	n := &r.nodes[r.count - 1]
	for done := 0; done < len(data); {
		// Take as many consecutive clusters as possible, to write them with one call
		first, count := u32(0), 0
		for done + count * cluster_bytes < len(data) && (count + 1) * cluster_bytes <= RUN_BYTES {
			next := cluster_free(r)
			if next == 0 {
				return .Full
			}
			if count > 0 && next != first + u32(count) {
				break
			}
			first = next if count == 0 else first
			cluster_take(r, next, r.last)
			n.first = next if r.last == 0 else n.first
			r.last = next
			count += 1
		}
		size := copy(r.buffer[:count * cluster_bytes], data[done:])
		for &b in r.buffer[size:count * cluster_bytes] {
			b = 0
		}
		if !r.move(r.user_ptr, true, cluster_sector(&r.volume, first), r.buffer[:count * cluster_bytes]) {
			return .Disk
		}
		done += size
	}
	return .None
}

// Replaces the top-level folders that have the same names as new ones, and adds the others.
replace_commit :: proc "contextless" (r: ^Replacer) -> Error {
	if r.left != 0 || r.count == 0 {
		return .Misuse
	}
	root: [ROOT_ENTRIES]Dir_Entry
	root_make(r, &root) or_return
	folders_write(r) or_return
	for &entry in root { // folders_write has assigned the clusters of the new folders, see root_make
		if entry.unused[0] != 0 {
			n := &r.nodes[int(entry.unused[1]) | int(entry.unused[2]) << 8]
			entry.unused = {}
			entry.cluster_high, entry.cluster_low = u16(n.first >> 16), u16(n.first)
		}
	}
	info_forget(r) or_return
	table_write(r) or_return
	flush(r) or_return

	copy(r.buffer[:SECTOR], ([^]u8)(&root)[:SECTOR])
	if !r.move(r.user_ptr, true, cluster_sector(&r.volume, r.volume.root), r.buffer[:SECTOR]) {
		return .Disk
	}
	flush(r) or_return

	// The new state is durable. Free the clusters of the old folders. An error does not matter here, as the next replace_open
	// also frees them.
	if used_find(r) == .None && table_write(r) == .None {
		flush(r)
	}
	return .None
}

// -- The root --

// Makes the new root directory: the entries to keep, followed by those of the new folders. Their clusters are not known yet, so
// their field `unused` temporarily has a 1, and then the index of the node.
@(private)
root_make :: proc "contextless" (r: ^Replacer, root: ^[ROOT_ENTRIES]Dir_Entry) -> Error {
	if !r.move(r.user_ptr, false, cluster_sector(&r.volume, r.volume.root), r.buffer[:SECTOR]) {
		return .Disk
	}
	old := (^[ROOT_ENTRIES]Dir_Entry)(&r.buffer)^
	count, set := 0, 0 // `set`: the number of long name entries before the current entry
	long: Long_Name
	ended := false
	for entry, i in old {
		if entry.name[0] == NAME_END {
			ended = true
			break
		}
		if entry.name[0] == NAME_DELETED {
			set = 0
			long_forget(&long)
			continue
		}
		if entry.attributes & ATTR_LONG_NAME_MASK == ATTR_LONG_NAME {
			set += 1
			long_add(&long, (^Long_Entry)(&old[i]))
			continue
		}
		text: [NAME_UNITS_MOST]u8
		name := name_ascii(&long, entry.name, &text)
		replaced := false
		for &n in r.nodes[:r.count] {
			replaced ||= entry.attributes & ATTR_VOLUME_ID == 0 && n.parent < 0 && strings.equal_fold(string(n.name[:n.name_count]), name)
		}
		if !replaced {
			count += copy(root[count:], old[i - set:i + 1])
		}
		set = 0
	}
	if !ended && (r.volume.cluster_bytes > SECTOR || r.table[r.volume.root] & ENTRY_MASK < ENTRY_END) {
		return .Full
	}
	for i in 0 ..< count { // clear `unused` in the old entries. It only has optional things, such as the time of creation
		if root[i].attributes & ATTR_LONG_NAME_MASK != ATTR_LONG_NAME {
			root[i].unused = {}
		}
	}
	for &n, row in r.nodes[:r.count] {
		if n.parent >= 0 {
			continue
		}
		set: [NAME_MOST / LONG_UNITS + 2]Dir_Entry
		length := entry_make(&n, row, set[:])
		if count + length > len(root) {
			return .Full
		}
		set[length - 1].unused = {0 = 1, 1 = u8(row), 2 = u8(row >> 8)}
		count += copy(root[count:], set[:length])
	}
	return .None
}

// -- Folders --

// Allocates the clusters of all new folders, and then writes them. This takes two passes, as a folder and its subfolders refer
// to each other's first cluster.
@(private)
folders_write :: proc "contextless" (r: ^Replacer) -> Error {
	cluster_bytes := int(r.volume.cluster_bytes)
	for &n in r.nodes[:r.count] {
		n.entries = 2 // "." and ".."
	}
	set: [NAME_MOST / LONG_UNITS + 2]Dir_Entry
	for &n, row in r.nodes[:r.count] {
		if n.parent >= 0 {
			r.nodes[n.parent].entries += entry_make(&n, row, set[:])
		}
	}
	for &n in r.nodes[:r.count] {
		if !n.is_folder {
			continue
		}
		if n.entries * size_of(Dir_Entry) > RUN_BYTES {
			return .Full
		}
		last := u32(0)
		for done := 0; done < n.entries * size_of(Dir_Entry); done += cluster_bytes {
			next := cluster_free(r)
			if next == 0 {
				return .Full
			}
			cluster_take(r, next, last)
			n.first = next if last == 0 else n.first
			last = next
		}
	}
	for &n, row in r.nodes[:r.count] {
		if !n.is_folder {
			continue
		}
		for &b in r.buffer {
			b = 0
		}
		entries := ([^]Dir_Entry)(&r.buffer)
		above := r.nodes[n.parent].first if n.parent >= 0 else 0 // in "..", 0 stands for the root
		entries[0] = entry_new({}, ATTR_DIRECTORY, n.first, 0)
		entries[1] = entry_new({}, ATTR_DIRECTORY, above, 0)
		dots := [2]string{".          ", "..         "}
		copy(entries[0].name[:], dots[0])
		copy(entries[1].name[:], dots[1])
		count := 2
		for &child, i in r.nodes[:r.count] {
			if child.parent == row {
				length := entry_make(&child, i, set[:])
				copy(entries[count:n.entries], set[:length])
				count += length
			}
		}
		at := n.first
		for done := 0; done < n.entries * size_of(Dir_Entry); done += cluster_bytes {
			if !r.move(r.user_ptr, true, cluster_sector(&r.volume, at), r.buffer[done:][:cluster_bytes]) {
				return .Disk
			}
			at = r.table[at] & ENTRY_MASK
		}
	}
	return .None
}

// Makes the directory entries of a file or folder: its long name if it needs one, and then the short entry. `row` is its index
// in `nodes`, which makes the short name unique.
@(private)
entry_make :: proc "contextless" (n: ^Node, row: int, into: []Dir_Entry) -> (count: int) {
	name := string(n.name[:n.name_count])
	stem, ext := name, ""
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			stem, ext = name[:i], name[i + 1:]
			break
		}
	}
	fits := len(stem) <= 8 && len(ext) <= 3
	for c in transmute([]u8)name {
		fits &&= !(c >= 'a' && c <= 'z') && c != ' ' && c != '+'
	}
	for c in transmute([]u8)stem {
		fits &&= c != '.'
	}
	short: [11]u8 = ' '
	if fits {
		copy(short[:8], stem)
		copy(short[8:], ext)
	} else {
		short_letter :: proc "contextless" (c: u8) -> u8 {
			switch c {
			case ' ', '.', '+': return '_' // these are not allowed in short names, or not everywhere
			case 'a' ..= 'z':   return c - 32
			}
			return c
		}
		for i in 0 ..< 4 {
			short[i] = short_letter(stem[i]) if i < len(stem) else '_'
		}
		short[4] = '~'
		short[5], short[6], short[7] = '0' + u8(row / 100), '0' + u8(row / 10 % 10), '0' + u8(row % 10)
		for i in 0 ..< min(len(ext), 3) {
			short[8 + i] = short_letter(ext[i])
		}
		sum := short_sum(short)
		most := (len(name) + LONG_UNITS - 1) / LONG_UNITS
		for order := most; order > 0; order -= 1 {
			units: [LONG_UNITS]u16
			for &unit, i in units {
				at := (order - 1) * LONG_UNITS + i
				unit = u16(name[at]) if at < len(name) else 0 if at == len(name) else 0xFFFF
			}
			l := Long_Entry{order = u8(order) | (ORDER_LAST if order == most else 0), attributes = ATTR_LONG_NAME, checksum = sum}
			name1: [5]u16
			name2: [6]u16
			name3: [2]u16
			copy(name1[:], units[0:5])
			copy(name2[:], units[5:11])
			copy(name3[:], units[11:13])
			l.name1, l.name2, l.name3 = name1, name2, name3
			into[count] = transmute(Dir_Entry)l
			count += 1
		}
	}
	into[count] = entry_new(short, ATTR_DIRECTORY if n.is_folder else 0x20, n.first, n.size) // 0x20: the archive bit
	return count + 1
}

@(private)
entry_new :: proc "contextless" (name: [11]u8, attributes: u8, first, size: u32) -> Dir_Entry {
	DATE :: 0x21 // 1980-01-01, the earliest possible, as we have no date for these files
	return {name = name, attributes = attributes, cluster_high = u16(first >> 16), cluster_low = u16(first), written_date = DATE, size = size}
}

// Only accepts characters that are allowed both in long names and in our paths.
@(private)
name_is_good :: proc "contextless" (name: string) -> bool {
	if name == "" || len(name) > NAME_MOST || name[0] == '.' || name[len(name) - 1] == '.' || name[len(name) - 1] == ' ' {
		return false
	}
	for c in transmute([]u8)name {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '-', '_', ' ', '+':
		case: return false
		}
	}
	return true
}

// -- Clusters --

// The number of entries in the table, rounded up to whole sectors
@(private)
table_entries :: proc "contextless" (r: ^Replacer) -> int {
	return (int(r.volume.clusters) + 2 + SECTOR / 4 - 1) / (SECTOR / 4) * (SECTOR / 4)
}

// Finds the next free cluster, or returns 0. The same one is returned again until cluster_take.
@(private)
cluster_free :: proc "contextless" (r: ^Replacer) -> u32 {
	for ; r.at <= r.volume.clusters + 1; r.at += 1 {
		if r.used[r.at / 64] >> (r.at % 64) & 1 == 0 && r.table[r.at] & ENTRY_MASK != ENTRY_BAD {
			return r.at
		}
	}
	return 0
}

// Allocates a cluster as the new end of a chain, after its previous end `last`, or 0 to begin a chain.
@(private)
cluster_take :: proc "contextless" (r: ^Replacer, cluster, last: u32) {
	r.used[cluster / 64] |= 1 << (cluster % 64)
	table_set(r, cluster, ENTRY_MASK)
	if last != 0 {
		table_set(r, last, cluster)
	}
}

@(private)
table_set :: proc "contextless" (r: ^Replacer, cluster, value: u32) {
	new := r.table[cluster] &~ ENTRY_MASK | value
	if r.table[cluster] != new {
		r.table[cluster] = new
		r.changed[cluster / (SECTOR / 4)] = true
	}
}

// Walks through all folders to mark the clusters in use, and then frees all others in `table`.
@(private)
used_find :: proc "contextless" (r: ^Replacer) -> Error {
	r.used = {}
	depth := 1
	chain_mark(r, r.volume.root) or_return
	r.stack[0] = r.volume.root
	cluster_bytes := int(r.volume.cluster_bytes)
	for depth > 0 {
		depth -= 1
		at := r.stack[depth]
		folder: for at < ENTRY_BAD { // chain_mark has checked that the chain is valid and ends
			if !r.move(r.user_ptr, false, cluster_sector(&r.volume, at), r.buffer[:cluster_bytes]) {
				return .Disk
			}
			for entry in ([^]Dir_Entry)(&r.buffer)[:cluster_bytes / size_of(Dir_Entry)] {
				if entry.name[0] == NAME_END {
					break folder
				}
				first := u32(entry.cluster_high) << 16 | u32(entry.cluster_low)
				if entry.name[0] == NAME_DELETED || entry.name[0] == '.' || entry.attributes & ATTR_LONG_NAME_MASK == ATTR_LONG_NAME ||
				   entry.attributes & ATTR_VOLUME_ID != 0 || first == 0 {
					continue
				}
				chain_mark(r, first) or_return
				if entry.attributes & ATTR_DIRECTORY != 0 {
					if depth == len(r.stack) {
						return .Full
					}
					r.stack[depth] = first
					depth += 1
				}
			}
			at = r.table[at] & ENTRY_MASK
		}
	}
	for cluster in 2 ..= r.volume.clusters + 1 {
		if r.used[cluster / 64] >> (cluster % 64) & 1 == 0 && r.table[cluster] & ENTRY_MASK != ENTRY_BAD {
			table_set(r, cluster, 0)
		}
	}
	return .None
}

// Marks the clusters of one chain as used. A cluster that is already marked is an error, so a loop in the table cannot make this
// run forever.
@(private)
chain_mark :: proc "contextless" (r: ^Replacer, first: u32) -> Error {
	for at := first; at < ENTRY_END; {
		if at < 2 || at > r.volume.clusters + 1 || r.used[at / 64] >> (at % 64) & 1 != 0 {
			return .Damaged
		}
		r.used[at / 64] |= 1 << (at % 64)
		at = r.table[at] & ENTRY_MASK
	}
	return .None
}

// Writes the changed sectors to all copies of the table.
@(private)
table_write :: proc "contextless" (r: ^Replacer) -> Error {
	bytes := ([^]u8)(raw_data(r.table))[:table_entries(r) * 4]
	sectors := len(bytes) / SECTOR
	for copy_number in 0 ..< r.tables {
		start := u64(r.volume.table_start) + u64(copy_number) * u64(r.table_sectors)
		for at := 0; at < sectors; {
			end := at
			for end < sectors && r.changed[end] && (end - at) * SECTOR < RUN_BYTES {
				end += 1
			}
			if end == at {
				at += 1
				continue
			}
			if !r.move(r.user_ptr, true, start + u64(at), bytes[at * SECTOR:end * SECTOR]) {
				return .Disk
			}
			at = end
		}
	}
	r.changed = {}
	return .None
}

// Sets the count of free clusters and the hint for the next one to 0xFFFFFFFF, unknown, as they are about to become wrong.
// [spec:fat32-1.03], "FAT32 FSInfo Sector Structure"
@(private)
info_forget :: proc "contextless" (r: ^Replacer) -> Error {
	if r.info == 0 {
		return .None
	}
	if !r.move(r.user_ptr, false, u64(r.info), r.buffer[:SECTOR]) {
		return .Disk
	}
	words := (^[SECTOR / 4]u32)(&r.buffer)
	if words[0] != 0x4161_5252 || words[484 / 4] != 0x6141_7272 {
		return .None
	}
	words[488 / 4], words[492 / 4] = 0xFFFF_FFFF, 0xFFFF_FFFF
	return .None if r.move(r.user_ptr, true, u64(r.info), r.buffer[:SECTOR]) else .Disk
}

@(private)
flush :: proc "contextless" (r: ^Replacer) -> Error {
	return .None if r.move(r.user_ptr, true, 0, nil) else .Disk
}