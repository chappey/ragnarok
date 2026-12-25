package tests

import "core:slice"
import "core:testing"
import fat "lib:fat"

// A FAT32 volume in memory. Microsoft FAT 1.03

FAT_CLUSTERS :: fat.CLUSTERS_LEAST + 100 // with less it would be FAT16
FAT_SECTORS  :: (FAT_CLUSTERS + 2) * 4 / fat.SECTOR + 1 // of one table
FAT_RESERVED :: 32
FAT_TOTAL    :: FAT_RESERVED + 2 * FAT_SECTORS + FAT_CLUSTERS

Disk :: struct {
	bytes:  []u8,
	writes: [4096]Disk_Write, // one for each sector
	count:  int,
	flushes: int,
	kept:   []u8, // what they wrote
}

Disk_Write :: struct {
	sector: u64,
	group:  int, // of those with no flush between them, which a disk can do in any order
}

disk_move :: proc "contextless" (user_ptr: rawptr, write: bool, sector: u64, data: []u8) -> bool {
	d := (^Disk)(user_ptr)
	if sector * fat.SECTOR + u64(len(data)) > u64(len(d.bytes)) || len(data) % fat.SECTOR != 0 {
		return false
	}
	if write && len(data) == 0 {
		d.flushes += 1
		return true
	}
	at := d.bytes[sector * fat.SECTOR:][:len(data)]
	if !write {
		copy(data, at)
		return true
	}
	copy(at, data)
	for i in 0 ..< len(data) / fat.SECTOR {
		if d.count == len(d.writes) {
			return false
		}
		d.writes[d.count] = {sector + u64(i), d.flushes}
		copy(d.kept[d.count * fat.SECTOR:], data[i * fat.SECTOR:][:fat.SECTOR])
		d.count += 1
	}
	return true
}

fat_boot_sector :: proc() -> fat.Boot_Sector {
	return {
		bytes_per_sector = fat.SECTOR, sectors_per_cluster = 1, reserved_sectors = FAT_RESERVED, fats = 2, media = 0xF8,
		total_sectors_32 = FAT_TOTAL, fat_sectors_32 = FAT_SECTORS, root_cluster = 2, info_sector = 0xFFFF, backup_sector = 0xFFFF,
		signature = fat.BOOT_SIGNATURE,
	}
}

disk_make :: proc() -> ^Disk {
	d := new(Disk)
	d.bytes = make([]u8, FAT_TOTAL * fat.SECTOR)
	d.kept = make([]u8, len(d.writes) * fat.SECTOR)
	boot := fat_boot_sector()
	copy(d.bytes, slice.bytes_from_ptr(&boot, size_of(boot)))
	table := [3]u32{0x0FFF_FFF8, fat.ENTRY_MASK, fat.ENTRY_MASK}
	for i in 0 ..< 2 {
		copy(d.bytes[(FAT_RESERVED + i * FAT_SECTORS) * fat.SECTOR:], slice.to_bytes(table[:]))
	}
	return d
}

disk_delete :: proc(d: ^Disk) {
	delete(d.bytes)
	delete(d.kept)
	free(d)
}

// Follows a chain, as any other system would.
fat_chain_read :: proc(disk: []u8, first: u32) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	table := slice.reinterpret([]u32, disk[FAT_RESERVED * fat.SECTOR:][:FAT_SECTORS * fat.SECTOR])
	for at, steps := first, 0; at >= 2 && at < FAT_CLUSTERS + 2 && steps < 1000; steps += 1 {
		append(&data, ..disk[(FAT_RESERVED + 2 * FAT_SECTORS + int(at) - 2) * fat.SECTOR:][:fat.SECTOR])
		at = table[at] & fat.ENTRY_MASK
	}
	return data[:]
}

// Short names only
fat_find :: proc(disk: []u8, folder: u32, name: string) -> (entry: fat.Dir_Entry, ok: bool) {
	for e in slice.reinterpret([]fat.Dir_Entry, fat_chain_read(disk, folder)) {
		short := e.name
		if short[0] == fat.NAME_END {
			break
		}
		if e.attributes & fat.ATTR_LONG_NAME_MASK != fat.ATTR_LONG_NAME && string(short[:]) == name {
			return e, true
		}
	}
	return
}

fat_file :: proc(disk: []u8, name: string) -> (data: []u8, ok: bool) {
	folder := fat_find(disk, 2, "SYS        ") or_return
	file := fat_find(disk, u32(folder.cluster_high) << 16 | u32(folder.cluster_low), name) or_return
	data = fat_chain_read(disk, u32(file.cluster_high) << 16 | u32(file.cluster_low))
	return data[:min(int(file.size), len(data))], len(data) >= int(file.size)
}

// Puts two files of that letter into SYS/.
fat_install :: proc(t: ^testing.T, d: ^Disk, letter: u8, sizes: [2]int) {
	r := new(fat.Replacer)
	table := make([]u32, fat.replace_table_bytes(FAT_TOTAL) / size_of(u32))
	defer {
		free(r)
		delete(table)
	}
	testing.expect_value(t, fat.replace_open(r, disk_move, d, FAT_TOTAL, table), fat.Error.None)
	for path, i in ([]string{"SYS/A.TXT", "SYS/B.TXT"}) {
		data := make([]u8, sizes[i], context.temp_allocator)
		slice.fill(data, letter)
		testing.expect_value(t, fat.file_begin(r, path, u64(len(data))), fat.Error.None)
		testing.expect_value(t, fat.file_add(r, data), fat.Error.None)
	}
	testing.expect_value(t, fat.replace_commit(r), fat.Error.None)
}

fat_has :: proc(disk: []u8, letter: u8, sizes: [2]int) -> bool {
	for name, i in ([]string{"A       TXT", "B       TXT"}) {
		data, ok := fat_file(disk, name)
		if !ok || len(data) != sizes[i] {
			return false
		}
		for b in data {
			if b != letter {
				return false
			}
		}
	}
	return true
}

// The power can go after any sector: there is always the whole old system or the whole new one.
@(test)
fat_replaces_all_at_once :: proc(t: ^testing.T) {
	OLD, NEW :: [2]int{1000, 20_000}, [2]int{3000, 511}
	d := disk_make()
	defer disk_delete(d)
	fat_install(t, d, 'o', OLD)
	testing.expect(t, fat_has(d.bytes, 'o', OLD))

	disk := slice.clone(d.bytes)
	defer delete(disk)
	d.count = 0
	fat_install(t, d, 'n', NEW)
	testing.expect(t, fat_has(d.bytes, 'n', NEW))
	is_new, changes, group := false, 0, 0
	for write, i in d.writes[:d.count] {
		copy(disk[write.sector * fat.SECTOR:], d.kept[i * fat.SECTOR:][:fat.SECTOR])
		now := fat_has(disk, 'n', NEW)
		testing.expectf(t, now || fat_has(disk, 'o', OLD), "after %d of %d sectors there is neither", i + 1, d.count)
		if now != is_new {
			changes += 1
			group = write.group
		}
		is_new = now
		free_all(context.temp_allocator)
	}
	testing.expect(t, is_new && changes == 1)
	with := 0
	for write in d.writes[:d.count] {
		with += 1 if write.group == group else 0
	}
	testing.expect(t, with == 1, "the sector that changes everything has to wait for the others, and they for it")
	testing.expect(t, slice.equal(disk, d.bytes))
	first := FAT_RESERVED * fat.SECTOR
	testing.expect(t, slice.equal(disk[first:][:FAT_SECTORS * fat.SECTOR], disk[first + FAT_SECTORS * fat.SECTOR:][:FAT_SECTORS * fat.SECTOR]))
}

// A long name counts only for the entry that it was written for (Microsoft FAT 1.03, "FAT Long Directory Entries"). One that
// a system without them has left behind must not get a folder of the user replaced.
@(test)
fat_replaces_only_what_has_the_name :: proc(t: ^testing.T) {
	long_entry :: proc(name: string, sum: u8) -> fat.Dir_Entry { // of up to 5 letters
		l := fat.Long_Entry{order = 1 | fat.ORDER_LAST, attributes = fat.ATTR_LONG_NAME, checksum = sum}
		name1: [5]u16 = 0xFFFF
		for i in 0 ..= min(len(name), 4) {
			name1[i] = u16(name[i]) if i < len(name) else 0
		}
		l.name1, l.name2, l.name3 = name1, 0xFFFF, 0xFFFF
		return transmute(fat.Dir_Entry)l
	}
	sum_of :: proc(name: string) -> (sum: u8) { // as the specification has it: a shift by one bit around, and the next letter
		for c in transmute([]u8)name {
			sum = ((sum & 1) << 7) + (sum >> 1) + c
		}
		return
	}
	KEEP, OTHER :: "KEEP       ", "OTHER~1    "
	for is_right in ([]bool{false, true}) {
		d := disk_make()
		defer disk_delete(d)
		root := slice.reinterpret([]fat.Dir_Entry, d.bytes[(FAT_RESERVED + 2 * FAT_SECTORS) * fat.SECTOR:][:fat.SECTOR])
		root[0] = long_entry("sys", sum_of(KEEP) if is_right else sum_of(KEEP) + 1)
		root[1] = {attributes = fat.ATTR_DIRECTORY}
		copy(root[1].name[:], KEEP)
		root[2] = long_entry("Oth r", sum_of(OTHER))
		root[3] = {attributes = fat.ATTR_DIRECTORY}
		copy(root[3].name[:], OTHER)
		before := slice.clone(root[:4], context.temp_allocator)

		fat_install(t, d, 'n', {10, 20})
		testing.expect(t, fat_has(d.bytes, 'n', {10, 20}))
		_, kept := fat_find(d.bytes, 2, KEEP)
		testing.expect_value(t, kept, !is_right)
		first := 2 if is_right else 0
		testing.expect(t, slice.equal(slice.to_bytes(root[:4 - first]), slice.to_bytes(before[first:])), "what stays is as it was")
	}
}

@(test)
fat_refuses_paths :: proc(t: ^testing.T) {
	d := disk_make()
	r := new(fat.Replacer)
	table := make([]u32, fat.replace_table_bytes(FAT_TOTAL) / size_of(u32))
	defer {
		disk_delete(d)
		free(r)
		delete(table)
	}
	testing.expect_value(t, fat.replace_open(r, disk_move, d, FAT_TOTAL, table), fat.Error.None)
	for path in ([]string{"", "TOP.TXT", "/A", "A//B", "A/../B", "A/.", "A/B/", "A/B:C", "A/B\\C", "A/\xFF", "A/B ", "A/0123456789012345678901234567890123456789012345678"}) {
		testing.expectf(t, fat.file_begin(r, path, 0) == .Name, "%q", path)
	}
	testing.expect_value(t, fat.file_begin(r, "OTHER/A.TXT", 0), fat.Error.None)
	testing.expect_value(t, fat.file_begin(r, "other/a.txt", 0), fat.Error.Name) // the same to FAT
	testing.expect_value(t, d.count, 0)
}

// A boot sector that is taken describes a volume that is within its disk.
@(test)
fat_checks_the_boot_sector :: proc(t: ^testing.T) {
	good := fat_boot_sector()
	v: fat.Volume
	testing.expect(t, fat.volume_check(&v, &good, 512, FAT_TOTAL))
	testing.expect_value(t, v.clusters, FAT_CLUSTERS)
	testing.expect(t, !fat.volume_check(&v, &good, 512, FAT_TOTAL - 1))
	testing.expect(t, !fat.volume_check(&v, &good, 4096, FAT_TOTAL))
	dice: Dice
	for _ in 0 ..< 200_000 {
		b := good
		bytes := slice.bytes_from_ptr(&b, 64)
		damage(&dice, bytes[11:])
		if fat.volume_check(&v, &b, 512, FAT_TOTAL) {
			end := v.heap_start * u64(v.sector_size) + u64(v.clusters) * u64(v.cluster_bytes)
			is_good := end <= FAT_TOTAL * 512 && u64(v.table_start) < v.heap_start
			if v.kind == .Fat32 {
				is_good &&= v.root >= 2 && v.root <= v.clusters + 1 && v.root_entries == 0
			} else {
				is_good &&= v.root_start > v.table_start && v.root_entries > 0 && u64(v.root_start + (v.root_entries + 15) / 16) <= v.heap_start
			}
			testing.expectf(t, is_good, "%v from %v", v, b)
		}
	}
}
