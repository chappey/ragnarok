#+vet !unused-procedures
package lib_fat

import "base:intrinsics"

/*
Replaces whole folders at the top of a FAT32 volume, all of them at once, after Microsoft FAT 1.03. Everything new goes
into clusters that nothing uses. Then one sector of the root directory is written, and with that the volume has the new
folders in place of the old ones. If the power goes before that it is as it was, and after that it is as it should be.

What is in use is found by going through all folders, not from the table. So clusters that belong to nothing, as after a
power cut, are free again by the next time. Works without input or output of its own, through `move`. Left out: folders
that grow, times, names that are not ASCII, and volumes that keep only one of their tables up to date.
Services 73
*/

CLUSTERS_MOST :: 1 << 20 // our choice: 512 MiB with the smallest clusters
NODES_MOST    :: 512 // our choice: files and folders that are new
NAME_MOST     :: 48 // our choice
FOLDERS_MOST  :: 256 // our choice: that wait to be looked through
SECTOR        :: 512 // the only size of one that this takes
ROOT_ENTRIES  :: SECTOR / size_of(Dir_Entry) // all of the root has to be in its first sector, which is what changes at once
RUN_BYTES     :: 64 * 1024 // the most that is moved in one step

// Moves whole sectors of the volume to or from memory. With no bytes to write: until all that was written stays.
Move :: proc "contextless" (user_ptr: rawptr, write: bool, sector: u64, data: []u8) -> bool

Error :: enum u8 {
	None,
	Disk,
	No_Volume, // or one that is not as this wants it
	Damaged,
	Full,
	Name, // one that cannot be, or is there twice
	Misuse,
}

Node :: struct {
	name:      [NAME_MOST]u8,
	name_count: int,
	parent:    int, // -1: the root
	is_folder: bool,
	first:     u32,
	size:      u32,
	entries:   int, // of a folder, in units of 32 bytes
}

Replacer :: struct {
	move:     Move,
	user_ptr: rawptr,
	volume:   Volume,
	tables:   u32,
	table_sectors: u32,
	info:     u32, // the sector with hints about free clusters, or 0
	table:    []u32, // all of it, in memory of the caller
	changed:  [CLUSTERS_MOST * 4 / SECTOR + 1]bool, // sectors of it
	used:     [CLUSTERS_MOST / 64 + 1]u64, // clusters that something leads to
	at:       u32, // where to look for the next free one
	nodes:    [NODES_MOST]Node,
	count:    int,
	// The file that is being written
	last:     u32, // its last cluster so far, or 0
	left:     u32, // bytes to come
	buffer:   [RUN_BYTES]u8,
	stack:    [FOLDERS_MOST]u32,
}

// Looks at the volume, which is of `sectors`. `table` has room for the table: replace_table_bytes says how much.
replace_open :: proc "contextless" (r: ^Replacer, move: Move, user_ptr: rawptr, sectors: u64, table: []u32) -> Error {
	r.move, r.user_ptr, r.table = move, user_ptr, table
	r.count, r.last, r.left = 0, 0, 0
	b := (^Boot_Sector)(&r.buffer)
	if !move(user_ptr, false, 0, r.buffer[:SECTOR]) {
		return .Disk
	}
	if !volume_check(&r.volume, b, SECTOR, sectors) || b.flags & FLAGS_ONE_FAT != 0 || r.volume.kind != .Fat32 || r.volume.sector_size != SECTOR ||
	   r.volume.clusters > CLUSTERS_MOST - 2 || r.volume.cluster_sectors * SECTOR > RUN_BYTES {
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
	for copy_number in 1 ..< r.tables { // after a power cut they may not be the same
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

// What `table` needs at most, for a volume of so many sectors
replace_table_bytes :: proc "contextless" (sectors: u64) -> int {
	return int(min(sectors, CLUSTERS_MOST) + SECTOR) * size_of(u32)
}

// Begins a file of `size` bytes, which file_add has to bring. Its folders are made on the way.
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
		if !name_is_good(name) || is_file && parent < 0 { // a file at the top would not be a folder that is replaced
			return .Name
		}
		found := -1
		for &n, row in r.nodes[:r.count] {
			if n.parent == parent && name_same(string(n.name[:n.name_count]), name) {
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

// The next part: whole clusters, but for the last one. RUN_BYTES always is.
file_add :: proc "contextless" (r: ^Replacer, data: []u8) -> Error {
	cluster_bytes := int(r.volume.cluster_sectors) * SECTOR
	if len(data) > int(r.left) || len(data) != int(r.left) && len(data) % cluster_bytes != 0 {
		return .Misuse
	}
	r.left -= u32(len(data))
	n := &r.nodes[r.count - 1]
	for done := 0; done < len(data); {
		// As many clusters behind each other as there are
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
		if !r.move(r.user_ptr, true, cluster_sector(r, first), r.buffer[:count * cluster_bytes]) {
			return .Disk
		}
		done += size
	}
	return .None
}

// Puts all that is new in place of what has the same names at the top.
replace_commit :: proc "contextless" (r: ^Replacer) -> Error {
	if r.left != 0 || r.count == 0 {
		return .Misuse
	}
	root: [ROOT_ENTRIES]Dir_Entry
	root_make(r, &root) or_return
	folders_write(r) or_return
	for &entry in root { // where they are is known only now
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
	if !r.move(r.user_ptr, true, cluster_sector(r, r.volume.root), r.buffer[:SECTOR]) {
		return .Disk
	}
	flush(r) or_return

	// It is done. What was there before is only in the way now, and the next time would find that out too.
	if used_find(r) == .None && table_write(r) == .None {
		flush(r)
	}
	return .None
}

// -- The root --

// The first sector of the root as it will be: what stays, and behind it what is new. `unused` marks the new ones, and
// says which node it is.
@(private)
root_make :: proc "contextless" (r: ^Replacer, root: ^[ROOT_ENTRIES]Dir_Entry) -> Error {
	if !r.move(r.user_ptr, false, cluster_sector(r, r.volume.root), r.buffer[:SECTOR]) {
		return .Disk
	}
	old := (^[ROOT_ENTRIES]Dir_Entry)(&r.buffer)^
	count, set := 0, 0 // entries of a long name in front of the next one
	ended := false
	for entry, i in old {
		if entry.name[0] == NAME_END {
			ended = true
			break
		}
		if entry.name[0] == NAME_DELETED {
			set = 0
			continue
		}
		if entry.attributes & ATTR_LONG_NAME_MASK == ATTR_LONG_NAME {
			set += 1
			continue
		}
		name: [ROOT_ENTRIES * LONG_UNITS]u8
		length := name_read(old[i - set:i], entry, name[:])
		replaced := false
		for &n in r.nodes[:r.count] {
			replaced ||= entry.attributes & ATTR_VOLUME_ID == 0 && n.parent < 0 && name_same(string(n.name[:n.name_count]), string(name[:length]))
		}
		if !replaced {
			count += copy(root[count:], old[i - set:i + 1])
		}
		set = 0
	}
	if !ended && (r.volume.cluster_sectors > 1 || r.table[r.volume.root] & ENTRY_MASK < ENTRY_END) {
		return .Full
	}
	for i in 0 ..< count { // nobody needs them, and here they mean something else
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

// The name of an entry, the long one if there is one.
@(private)
name_read :: proc "contextless" (long: []Dir_Entry, short: Dir_Entry, into: []u8) -> (length: int) {
	if len(long) > 0 {
		for i := len(long) - 1; i >= 0; i -= 1 { // the start of the name comes last
			l := transmute(Long_Entry)long[i]
			units: [LONG_UNITS]u16
			name1, name2, name3 := l.name1, l.name2, l.name3
			copy(units[0:5], name1[:])
			copy(units[5:11], name2[:])
			copy(units[11:13], name3[:])
			for unit in units {
				if unit == 0 || length == len(into) {
					return
				}
				into[length] = u8(unit) if unit < 0x80 else '?'
				length += 1
			}
		}
		return
	}
	name := short.name
	for part, i in ([2][]u8{name[:8], name[8:]}) {
		size := len(part)
		for size > 0 && part[size - 1] == ' ' {
			size -= 1
		}
		if i == 1 && size > 0 {
			into[length] = '.'
			length += 1
		}
		length += copy(into[length:], part[:size])
	}
	return
}

// -- Folders --

// Gives each folder its clusters, and then writes them, as those above and below name each other.
@(private)
folders_write :: proc "contextless" (r: ^Replacer) -> Error {
	cluster_bytes := int(r.volume.cluster_sectors) * SECTOR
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
		above := r.nodes[n.parent].first if n.parent >= 0 else 0 // 0 is the root here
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
			if !r.move(r.user_ptr, true, cluster_sector(r, at), r.buffer[done:][:cluster_bytes]) {
				return .Disk
			}
			at = r.table[at] & ENTRY_MASK
		}
	}
	return .None
}

// The entries of one name, in the order that they have on the disk.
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
	} else { // nobody else in the folder has that number
		for c, i in transmute([]u8)stem[:min(len(stem), 4)] {
			short[i] = upper(c)
		}
		for i in 0 ..< 4 {
			short[i] = '_' if short[i] == ' ' || short[i] == '.' || short[i] == '+' else short[i]
		}
		short[4] = '~'
		short[5], short[6], short[7] = '0' + u8(row / 100), '0' + u8(row / 10 % 10), '0' + u8(row % 10)
		for c, i in transmute([]u8)ext[:min(len(ext), 3)] {
			short[8 + i] = upper(c)
		}
		sum := u8(0)
		for c in short {
			sum = (sum >> 1 | sum << 7) + c
		}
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
	DATE :: 0x21 // 1980-01-01, the first there is: the signed list says what these are, not a date
	return {name = name, attributes = attributes, cluster_high = u16(first >> 16), cluster_low = u16(first), written_date = DATE, size = size}
}

// What both a long name and a path of ours can have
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

@(private)
name_same :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if upper(a[i]) != upper(b[i]) {
			return false
		}
	}
	return true
}

@(private)
upper :: proc "contextless" (c: u8) -> u8 {
	return c - 32 if c >= 'a' && c <= 'z' else c
}

// -- Clusters --

@(private)
table_entries :: proc "contextless" (r: ^Replacer) -> int {
	return (int(r.volume.clusters) + 2 + SECTOR / 4 - 1) / (SECTOR / 4) * (SECTOR / 4) // whole sectors
}

@(private)
cluster_sector :: proc "contextless" (r: ^Replacer, cluster: u32) -> u64 {
	return u64(r.volume.data_start) + u64(cluster - 2) * u64(r.volume.cluster_sectors)
}

// The next one that nothing uses, or 0. It stays free until it is taken.
@(private)
cluster_free :: proc "contextless" (r: ^Replacer) -> u32 {
	for ; r.at <= r.volume.clusters + 1; r.at += 1 {
		if r.used[r.at / 64] >> (r.at % 64) & 1 == 0 && r.table[r.at] & ENTRY_MASK != ENTRY_BAD {
			return r.at
		}
	}
	return 0
}

// Takes one, as the end of a chain and behind `last`.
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

// Marks all clusters that something leads to, and makes all others free in the table.
@(private)
used_find :: proc "contextless" (r: ^Replacer) -> Error {
	r.used = {}
	depth := 1
	chain_mark(r, r.volume.root) or_return
	r.stack[0] = r.volume.root
	cluster_bytes := int(r.volume.cluster_sectors) * SECTOR
	for depth > 0 {
		depth -= 1
		at := r.stack[depth]
		folder: for at < ENTRY_BAD { // chain_mark has seen that it ends
			if !r.move(r.user_ptr, false, cluster_sector(r, at), r.buffer[:cluster_bytes]) {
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

// Each cluster belongs to one chain, so this ends, whatever the table says.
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

// Writes what has changed to each of the tables.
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

// Microsoft FAT 1.03, "FAT32 FSInfo Sector Structure": 0xFFFFFFFF says that nobody knows.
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