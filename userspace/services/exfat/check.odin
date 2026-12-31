package exfat

import "base:intrinsics"
import "lib:ipc"
import "lib:math"
import "lib:sys"

/*
Checks the whole volume and changes nothing; repair.odin does. It follows every name to all of its clusters, and compares
those with the allocation bitmap. Each request does one short step, and other clients are served in between. A write by
anybody ends the check, as what it has seen is then out of date. [doc:services/03-file-systems#3] (3.11)

It needs a bit for each cluster. Without enough memory for that, the volume is walked several times, for a part of its
clusters each time.
*/

CHECK_BYTES :: 32 * 1024 * 1024 // our choice, and only as much as the volume needs: the bits for 1 TiB in clusters of 4 KiB
CHECK_BYTES_LEAST :: 64 * 1024 // our choice
CHECK_DEEP  :: 64 // our choice: folders in each other
CHECK_PATH  :: 16 * 1024 // our choice: of their names, which may be more than we can open
CHECK_PART  :: ipc.FILE_BYTES / 2 // the bitmap is read to the first half of what a file is read into, the table to the second
CHECK_MOVES :: 32 // our choice: reads in one step
CHECK_STEP  :: 1 << 18 // our choice: clusters in one step
CHECK_IDLE_US :: 2_000_000 // our choice: a check that nobody has gone on with for so long can be ended by another

FAT_BAD :: u32(0xFFFF_FFF7) // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#413-fatentry2--fatentryclustercount1-fields

Check_Phase :: enum {
	Walk, // over all names, noting the clusters
	Compare, // those with the bitmap
	Name, // over all names once more, for those that lead to clusters which are not right
	Link, // for lost clusters: which of them another one leads to
	Count, // the files that they make
	// Only for a repair, see repair.odin
	Cut, // over all names, ending chains where their file does
	Build, // the folder for lost clusters, which nothing leads to yet
	Chain, // the clusters of the files in it
	Enter, // gives it its name
	Done,
}

// A folder on the way down.
Check_Dir :: struct {
	file:       File,
	index:      int, // of the next entry
	is_over:    bool, // nothing may come from here on
	path_count: int, // its own path, with a slash behind it
}

// Clusters that are being followed.
Check_Chain :: struct {
	file:    File,
	cluster: u32,
	left:    u32,
	on:      bool,
	to_end:  bool, // the root, which has no length
	is_told: bool, // that something else led there before
}

g_check: struct {
	on:      bool,
	client:  int,
	last_us: u64,
	writes, failures: u64, // g_writes and g_failures when it began
	report:  ipc.Fs_Check,
	wanted:  [ipc.CHECK_PLACES]u32, // for the places without a name yet: a cluster that leads there
	phase:   Check_Phase,
	seen:    []u64, // a bit for each cluster from `base` on
	base:    u32, // clusters behind the first one
	at:      u32, // clusters from there on that have been compared
	free:    u32, // the last cluster that was marked as free and is not
	bitmap:  File,
	bitmaps: int,
	dirs:    [CHECK_DEEP]Check_Dir,
	level:   int,
	folders: u32, // entered in this walk: more than there are clusters cannot be
	path:    [CHECK_PATH]u8,
	entries: int, // of the set in g_set, which nobody else uses without writing
	entry:   int, // the next of them to look at
	enters:  bool, // the set is of a folder, to go into
	chain:   Check_Chain,
	repair:  Repair,
	// For one step
	table:   u32, // the cluster whose entry is the first in memory, and 1; 0: none
	sector:  int, // the entry of the current folder whose sector is in memory, and 1; 0: none
	moves:   int,
	steps:   int,
}

// Tests have memory of their own, and less of it.
g_check_bytes := CHECK_BYTES
g_check_memory := proc "contextless" (at: rawptr, bytes: int) -> rawptr {
	pages := u64(math.ceil_div(bytes, sys.PAGE_BYTES))
	if at != nil {
		sys.region_unmap(at, pages)
		return nil
	}
	region, error := sys.region_new(pages)
	if error != .None {
		return nil
	}
	new, _ := sys.region_map(region, {.Read, .Write})
	sys.handle_close(region) // the mapping keeps it
	return new
}

check :: proc "contextless" (client: int, c: ^ipc.Fs_Channel, repairs: bool) -> ipc.Fs_Error {
	k := &g_check
	if k.on && k.client != client {
		if ipc.now_us() < k.last_us + CHECK_IDLE_US {
			return .Busy
		}
		check_end()
	}
	if !repairs && c.count == 1 {
		check_end()
		return .None
	}
	if repairs && !g_volume.writable {
		return .Refused
	}
	if k.on && k.repair.on != repairs {
		check_end()
	}
	if k.on && k.writes != g_writes {
		k.report.state = .Changed
	} else {
		if !k.on {
			if g_alloc.changes > 0 {
				return .Busy
			}
			check_begin(client) or_return
			k.repair.on = repairs
		}
		if !check_step() {
			check_end()
			return .Broken
		}
	}
	if repairs { // nobody else can write
		k.writes = g_writes
	}
	k.last_us = ipc.now_us()
	(^ipc.Fs_Check)(&c.data)^ = k.report
	if k.report.state != .Going {
		check_end()
	}
	return .None
}

check_cancel :: proc "contextless" (client: int) {
	if g_check.on && g_check.client == client {
		check_end()
	}
}

check_end :: proc "contextless" () {
	if k := &g_check; k.on {
		repair_end()
		lost_free()
		g_check_memory(raw_data(k.seen), len(k.seen) * 8)
		k.on = false
	}
}

@(private="file")
check_begin :: proc "contextless" (client: int) -> ipc.Fs_Error {
	k, v := &g_check, &g_volume
	failures, taken := g_failures, v.clusters
	if g_free.is_known || free_count() {
		taken -= g_free.clusters
	}
	if g_failures != failures || !sectors_read(0, 1, SECTOR_AT) {
		return .Broken
	}
	marked := (^Boot_Sector)(&g_disk.data.bytes[SECTOR_AT]).flags & FLAGS_DIRTY != 0
	words := min(math.ceil_div(int(v.clusters), 64), g_check_bytes / 8)
	seen := g_check_memory(nil, words * 8)
	for seen == nil && words > CHECK_BYTES_LEAST / 8 {
		words /= 2
		seen = g_check_memory(nil, words * 8)
	}
	if seen == nil {
		return .No_Memory
	}
	intrinsics.mem_zero(k, size_of(k^))
	k.on, k.client, k.writes, k.failures = true, client, g_writes, g_failures
	k.seen = ([^]u64)(seen)[:words]
	k.report.is_marked, k.report.unit = b32(marked), u64(v.cluster_bytes)
	k.repair.all = u64(taken) * u64(math.ceil_div(int(v.clusters), words * 64))
	k.report.all = k.repair.all
	walk_begin()
	return .None
}

walk_begin :: proc "contextless" () {
	k := &g_check
	k.dirs[0] = {file = root_file()}
	k.level, k.folders, k.entries, k.enters = 0, 0, 0, false
	k.chain = {file = root_file(), cluster = g_volume.root, left = g_volume.clusters, on = true, to_end = true}
}

// Has the check begin again, with what a repair has done so far.
check_restart :: proc "contextless" () {
	k := &g_check
	lost_free()
	intrinsics.mem_zero(raw_data(k.seen), len(k.seen) * 8)
	r := k.report
	k.report = {
		all = k.repair.all, unit = r.unit, is_marked = r.is_marked,
		made = r.made, made_in = r.made_in, removed_count = r.removed_count, removed = r.removed,
	}
	k.wanted, k.phase, k.base, k.at, k.free, k.bitmaps = {}, .Walk, 0, 0, 0, 0
	k.table, k.sector = 0, 0
	walk_begin()
}

@(private="file")
check_step :: proc "contextless" () -> bool {
	k := &g_check
	k.table, k.sector, k.moves, k.steps = 0, 0, 0, 0
	for k.phase != .Done && k.moves < CHECK_MOVES && k.steps < CHECK_STEP {
		switch k.phase {
		case .Walk, .Name, .Cut:
			if walk_on() or_return {
				continue
			}
			#partial switch k.phase {
			case .Walk: k.phase, k.at = .Compare, 0
			case .Name:
				pairs_find() or_return
				check_conclude() or_return
			case .Cut:
				repair_end() or_return
				check_restart()
			}
		case .Compare:
			if part_compare() or_return {
				continue
			}
			if k.base += u32(len(k.seen)) * 64; k.base < g_volume.clusters {
				intrinsics.mem_zero(raw_data(k.seen), len(k.seen) * 8)
				k.phase = .Walk
				walk_begin()
				continue
			}
			names := false
			for cluster in k.wanted {
				names ||= cluster != 0
			}
			if names {
				k.phase = .Name
				walk_begin()
			} else {
				check_conclude() or_return
			}
		case .Link:  lost_link() or_return
		case .Count:
			if !(lost_count() or_return) {
				k.phase = .Done
				repair_plan() or_return
			}
		case .Build: folder_build() or_return
		case .Chain: pieces_chain() or_return
		case .Enter: folder_name() or_return
		case .Done:
		}
	}
	if k.phase == .Done {
		k.report.done = k.report.all
		k.report.state = check_state()
	}
	return true
}

check_state :: proc "contextless" () -> ipc.Fs_Check_State {
	r := &g_check.report
	return .Damaged if r.free + r.shared + r.damaged > 0 else .Lost if r.lost > 0 else .Sound
}

// All is known but what the lost clusters are.
@(private="file")
check_conclude :: proc "contextless" () -> bool {
	k := &g_check
	k.phase = .Done
	if check_state() != .Lost {
		return repair_plan()
	}
	if len(k.seen) * 64 < int(g_volume.clusters) || !lost_begin() {
		k.report.problem = .No_Memory
	}
	return true
}

// -- What is found --

@(private="file")
place_add :: proc "contextless" (kind: ipc.Fs_Place_Kind, cluster: u32 = 0) {
	k := &g_check
	r := &k.report
	if r.place_count == len(r.places) {
		return
	}
	p := &r.places[r.place_count]
	p^ = {kind = kind}
	k.wanted[r.place_count] = cluster
	r.place_count += 1
	if cluster == 0 {
		place_name(p, 0)
	}
}

// Only the first walk tells of damage, as all see the same.
@(private="file")
damage_add :: proc "contextless" (kind: ipc.Fs_Place_Kind) {
	if g_check.phase == .Walk && g_check.base == 0 {
		g_check.report.damaged += 1
		place_add(kind)
	}
}

// Gives a place the path of what is being looked at: the set in g_set, or else the folder.
@(private="file")
place_name :: proc "contextless" (p: ^ipc.Fs_Place, which: int) {
	k := &g_check
	@(static) path: [CHECK_PATH + ipc.NAME_BYTES_MOST]u8
	count := copy(path[:], k.path[:k.dirs[k.level].path_count])
	if k.entries > 0 && p.kind != .Entry {
		if g_set[0] == TYPE_FILE {
			count += set_name_read(path[count:])
		} else {
			count = copy(path[:], "(what the volume itself needs)")
		}
	}
	from := max(count - ipc.CHECK_PATH_BYTES, 0)
	for from > 0 && from < count && path[from] & 0xC0 == 0x80 {
		from += 1
	}
	p.count[which] = u32(copy(p.path[which][:], path[from:count]))
}

set_name_read :: proc "contextless" (into: []u8) -> int {
	e := &g_entry
	e.length = int((^Stream_Entry)(&g_set[ENTRY_BYTES]).name_length)
	for i := 0; i < e.length; i += NAME_ENTRY_UNITS {
		units := (^Name_Entry)(&g_set[(2 + i / NAME_ENTRY_UNITS) * ENTRY_BYTES]).units
		copy(e.units[i:e.length], units[:])
	}
	return name_utf8(e, into)
}

// Notes that something leads to a cluster.
@(private="file")
cluster_mark :: proc "contextless" (cluster: u32) {
	k := &g_check
	r := &k.report
	k.steps += 1
	if k.phase == .Cut {
		return
	}
	if k.phase == .Name {
		for &p, i in r.places[:r.place_count] {
			if k.wanted[i] == cluster && (p.count[0] == 0 || p.kind == .Shared && p.count[1] == 0) {
				which := 0 if p.count[0] == 0 else 1
				place_name(&p, which)
				k.repair.pairs[i][which] = pair_slot(cluster)
			}
		}
		return
	}
	r.done = min(r.done + 1, r.all)
	n := cluster - 2
	if n < k.base || n - k.base >= u32(len(k.seen)) * 64 {
		return
	}
	n -= k.base
	word, bit := &k.seen[n / 64], u64(1) << (n % 64)
	if word^ & bit != 0 {
		r.shared += 1
		if !k.chain.is_told {
			place_add(.Shared, cluster)
			k.chain.is_told = true
		}
	}
	word^ |= bit
}

// -- Names --

// Goes on with the next thing there is. False at the end of the walk.
@(private="file")
walk_on :: proc "contextless" () -> (more, ok: bool) {
	k := &g_check
	if k.chain.on {
		return true, chain_follow()
	}
	if k.entry < k.entries {
		entry_follow()
		return true, true
	}
	if k.enters {
		k.enters = false
		folder_enter()
		k.entries = 0
		return true, true
	}
	k.entries = 0
	d := &k.dirs[k.level]
	raw := entry_read(d.index) or_return
	if raw == nil {
		k.level -= 1
		k.sector = 0
		return k.level >= 0, true
	}
	return true, set_parse(d, raw)
}

// An entry of the current folder, or nil behind its end.
@(private="file")
entry_read :: proc "contextless" (index: int) -> (raw: []u8, ok: bool) {
	k := &g_check
	d, size := &k.dirs[k.level], int(g_volume.sector_size)
	offset := index * ENTRY_BYTES
	if u64(offset) >= d.file.size {
		return nil, true
	}
	first := offset / size * size / ENTRY_BYTES
	if k.sector != first + 1 {
		k.sector = 0
		k.moves += 1
		count, good := chain_read(&d.file, u64(first * ENTRY_BYTES), SECTOR_AT, size)
		if !good && g_failures != k.failures {
			return
		}
		if !good || count == 0 {
			if !good || !d.file.is_root { // its chain is that of a loop, or shorter than when it was followed
				damage_add(.Chain)
			}
			return nil, true
		}
		k.sector = first + 1
	}
	return g_disk.data.bytes[SECTOR_AT + offset % size:][:ENTRY_BYTES], true
}

// Takes in what begins at that entry. Only what is whole is followed.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#6-directory-structure
@(private="file")
set_parse :: proc "contextless" (d: ^Check_Dir, raw: []u8) -> bool {
	k := &g_check
	type := raw[0]
	d.index += 1
	if type == TYPE_END {
		d.is_over = true
		return true
	}
	if d.is_over {
		damage_add(.Entry)
		d.index = int(DIR_BYTES_MOST / ENTRY_BYTES) // so much for this folder
		d.file.size = min(d.file.size, DIR_BYTES_MOST)
		return true
	}
	// Secondary ones on their own are what is left of a set that was taken away, or was never complete.
	if type & TYPE_IN_USE == 0 || type & TYPE_SECONDARY != 0 {
		return true
	}
	is_special := type == TYPE_BITMAP || type == TYPE_UPCASE || type == TYPE_LABEL
	if type != TYPE_FILE && type & TYPE_BENIGN == 0 && !(is_special && d.file.is_root) {
		damage_add(.Entry)
		return true
	}
	entries := 1 if is_special else 1 + int(raw[1])
	copy(g_set[:], raw)
	for i in 1 ..< entries {
		more := entry_read(d.index + i - 1) or_return
		if more == nil || more[0] & (TYPE_IN_USE | TYPE_SECONDARY) != TYPE_IN_USE | TYPE_SECONDARY {
			damage_add(.Entry)
			return true
		}
		copy(g_set[i * ENTRY_BYTES:], more)
	}
	if !is_special && set_sum(g_set[:entries * ENTRY_BYTES]) != (^File_Entry)(&g_set[0]).checksum || type == TYPE_FILE && !file_is_whole(entries) {
		damage_add(.Entry)
		return true
	}
	d.index += entries - 1
	k.entries, k.entry = entries, 0
	if type == TYPE_FILE {
		k.enters = (^File_Entry)(&g_set[0]).attributes & ATTR_DIRECTORY != 0
		if k.phase == .Walk && k.base == 0 {
			k.report.folders += 1 if k.enters else 0
			k.report.files += 0 if k.enters else 1
		}
	}
	return true
}

// Whether the entries behind that of a file are what they have to be.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry
@(private="file")
file_is_whole :: proc "contextless" (entries: int) -> bool {
	x := (^Stream_Entry)(&g_set[ENTRY_BYTES])
	names := math.ceil_div(int(x.name_length), NAME_ENTRY_UNITS)
	if entries < 3 || x.type != TYPE_STREAM || names == 0 || 2 + names > entries || x.valid_bytes > x.bytes {
		return false
	}
	for i in 2 ..< entries {
		type := g_set[i * ENTRY_BYTES]
		if i < 2 + names && type != TYPE_NAME || i >= 2 + names && type & TYPE_BENIGN == 0 {
			return false // or one that we would have to know
		}
	}
	return true
}

// Begins with the clusters of the next entry of the set, if it has some. They are at the same place in all kinds.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#634-generalprimaryflags-field
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#642-generalsecondaryflags-field
@(private="file")
entry_follow :: proc "contextless" () {
	k, v := &g_check, &g_volume
	raw := g_set[k.entry * ENTRY_BYTES:][:ENTRY_BYTES]
	x := (^Stream_Entry)(raw_data(raw))
	k.entry += 1
	flags := FLAG_ALLOCATION
	switch raw[0] {
	case TYPE_LABEL, TYPE_FILE, TYPE_NAME: return
	case TYPE_BITMAP:
		k.bitmap = {first = x.first, size = x.bytes}
		if k.phase == .Walk && k.base == 0 {
			k.bitmaps += 1
			if k.bitmaps > 1 || raw[1] & 1 != 0 || x.bytes < (u64(v.clusters) + 7) / 8 { // a second one is for a second table
				damage_add(.Chain)
			}
		}
	case TYPE_UPCASE:
	case:
		flags = raw[4] if k.entry == 1 else raw[1]
		if flags & FLAG_ALLOCATION == 0 {
			if raw[0] == TYPE_STREAM && (x.first != 0 || x.bytes != 0) {
				k.enters = false
				damage_add(.Chain)
			}
			return
		}
	}
	bytes := u64(v.cluster_bytes)
	if x.first == 0 && x.bytes == 0 {
		return
	}
	f := File{first = x.first, size = x.bytes, contiguous = flags & FLAG_NO_FAT_CHAIN != 0, is_directory = k.enters}
	clusters := math.ceil_div(x.bytes, bytes)
	last := u64(v.clusters) + 1
	if x.bytes == 0 || clusters > u64(v.clusters) || f.first < 2 || u64(f.first) > last || f.contiguous && u64(f.first) + clusters - 1 > last ||
	   k.enters && raw[0] == TYPE_STREAM && (x.bytes % bytes != 0 || x.bytes > DIR_BYTES_MOST) {
		k.enters = false
		damage_add(.Chain)
		return
	}
	k.chain = {file = f, cluster = f.first, left = u32(clusters), on = true}
}

// Goes into the folder of the set, once its clusters are known to be there.
@(private="file")
folder_enter :: proc "contextless" () {
	k := &g_check
	x := (^Stream_Entry)(&g_set[ENTRY_BYTES])
	if x.bytes == 0 {
		return
	}
	// If something else has led there, what is in it has been seen.
	if k.chain.is_told {
		return
	}
	if k.phase == .Name {
		for p, i in k.report.places[:k.report.place_count] {
			if p.kind == .Shared && k.wanted[i] == x.first && p.count[1] > 0 {
				return
			}
		}
	}
	name: [ipc.NAME_BYTES_MOST]u8
	count := set_name_read(name[:])
	from := k.dirs[k.level].path_count
	if k.level + 1 == len(k.dirs) || from + count + 1 > len(k.path) || k.folders >= g_volume.clusters {
		damage_add(.Deep)
		return
	}
	k.folders += 1
	k.level += 1
	at := from + copy(k.path[from:], name[:count])
	k.path[at] = '/'
	k.dirs[k.level] = {
		file       = {first = x.first, size = x.bytes, contiguous = x.flags & FLAG_NO_FAT_CHAIN != 0, is_directory = true},
		path_count = at + 1,
	}
	k.sector = 0
}

// -- Clusters --

@(private="file")
chain_follow :: proc "contextless" () -> bool {
	k, v := &g_check, &g_volume
	c := &k.chain
	for k.moves < CHECK_MOVES && k.steps < CHECK_STEP {
		cluster_mark(c.cluster)
		c.left -= 1
		if c.left == 0 {
			c.on = false
			if c.to_end {
				damage_add(.Chain) // more clusters than there are: a loop
			} else if !c.file.contiguous {
				if next := check_table(c.cluster) or_return; next != ENTRY_END {
					if k.phase == .Cut {
						k.moves += 1
						return table_set(c.cluster, ENTRY_END)
					}
					k.report.tails += 1 if k.phase == .Walk && k.base == 0 else 0
				}
			}
			return true
		}
		if c.file.contiguous {
			c.cluster += 1
			continue
		}
		next := check_table(c.cluster) or_return
		if c.to_end && next == ENTRY_END {
			c.on = false
			return true
		}
		if next < 2 || u64(next) > u64(v.clusters) + 1 {
			c.on, k.enters = false, false
			damage_add(.Chain)
			return true
		}
		c.cluster = next
	}
	return true
}

// What the table says of a cluster. Many of its sectors are read at once.
check_table :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	k, v := &g_check, &g_volume
	first := cluster / (CHECK_PART / 4) * (CHECK_PART / 4)
	if k.table != first + 1 {
		k.table = 0
		k.moves += 1
		bytes := min(u64(CHECK_PART), (u64(v.clusters) + 2 - u64(first)) * 4)
		sector := v.table_start + u64(first) * 4 / u64(v.sector_size)
		sectors_read(sector, u32(math.ceil_div(bytes, u64(v.sector_size))), CHECK_PART) or_return
		k.table = first + 1
	}
	return ([^]u32)(&g_disk.data.bytes[CHECK_PART])[cluster - first], true
}

// Compares the next part of the bitmap with what was seen. False once there is none.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#715-allocation-bitmap
@(private="file")
part_compare :: proc "contextless" () -> (more, ok: bool) {
	k, v := &g_check, &g_volume
	r := &k.report
	end := min(u32(len(k.seen)) * 64, v.clusters - k.base)
	if k.at >= end || k.bitmaps == 0 {
		if k.bitmaps == 0 {
			damage_add(.Entry)
			r.damaged = max(r.damaged, 1)
		}
		return false, true
	}
	bits := min(end - k.at, CHECK_PART * 8)
	bytes := int(math.ceil_div(bits, 8))
	bytes_clear(g_disk.data.bytes[:math.ceil_div(bytes, 8) * 8])
	k.moves += 1
	if count, good := chain_read(&k.bitmap, u64(k.base + k.at) / 8, 0, bytes); !good || count != bytes {
		r.damaged = max(r.damaged, 1) // the walk has told of it
		return false, g_failures == k.failures
	}
	for word, i in ([^]u64)(&g_disk.data.bytes[0])[:math.ceil_div(bytes, 8)] {
		at := k.at + u32(i) * 64
		mask := ~u64(0) if end - at >= 64 else 1 << (end - at) - 1
		seen := k.seen[at / 64]
		kept := word &~ seen & mask
		for lost := kept; lost != 0; lost &= lost - 1 {
			cluster := k.base + at + u32(intrinsics.count_trailing_zeros(lost)) + 2
			if next := check_table(cluster) or_return; next == FAT_BAD {
				r.bad += 1
				kept &~= lost & -lost
			} else {
				r.lost += 1
			}
		}
		for free := seen &~ word & mask; free != 0; free &= free - 1 {
			cluster := k.base + at + u32(intrinsics.count_trailing_zeros(free)) + 2
			if cluster != k.free + 1 { // one place for clusters in a row
				place_add(.Free, cluster)
			}
			k.free = cluster
			r.free += 1
		}
		k.seen[at / 64] = kept // what was seen is not needed any more, and this may be
	}
	k.at += bits
	return true, true
}