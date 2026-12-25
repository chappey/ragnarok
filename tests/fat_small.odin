package tests

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import fat "lib:fat"
import "../userspace/lib/ipc"
import fat_service "../userspace/programs/fat"

// Volumes with FAT12 and FAT16, made here by the rules of Microsoft FAT 1.03 and read by the service.

Fat_Size :: struct {
	clusters, sector, spc, root: int,
	spare: int, // sectors at the end that are no whole cluster
}

fat_small_bits :: proc(size: Fat_Size) -> int {
	return 12 if size.clusters < 4085 else 16
}

fat_small_boot :: proc(size: Fat_Size) -> fat.Boot_Sector {
	table := ((size.clusters + 2) * fat_small_bits(size) + 7) / 8
	b := fat.Boot_Sector {
		jump = {0xEB, 0x3C, 0x90}, bytes_per_sector = u16(size.sector), sectors_per_cluster = u8(size.spc), reserved_sectors = 1, fats = 2,
		root_entries = u16(size.root), media = 0xF8, fat_sectors_16 = u16((table + size.sector - 1) / size.sector), signature = fat.BOOT_SIGNATURE,
		// Here the others have a number, a serial number and a name, which must not matter.
		fat_sectors_32 = 0x0029_0080, flags = 0xFFFF, version = 0x4E20, root_cluster = 0x414E_204F, info_sector = 0x454D, backup_sector = 0x2020,
	}
	total := 1 + 2 * int(b.fat_sectors_16) + (size.root * 32 + size.sector - 1) / size.sector + size.clusters * size.spc + size.spare
	if total < 1 << 16 {
		b.total_sectors_16 = u16(total)
	} else {
		b.total_sectors_32 = u32(total)
	}
	return b
}

Fat_Small :: struct {
	size:  Fat_Size,
	bytes: []u8,
	table, root, data: int, // bytes
	next:  int, // clusters are taken from the last one down, so every chain goes back
	reads: int,
}

g_small: ^Fat_Small // that the service reads

fat_small_make :: proc(size: Fat_Size) -> ^Fat_Small {
	v := new(Fat_Small)
	b := fat_small_boot(size)
	v.size, v.next = size, size.clusters + 1
	v.table = size.sector
	v.root = v.table + 2 * int(b.fat_sectors_16) * size.sector
	v.data = v.root + (size.root * 32 + size.sector - 1) / size.sector * size.sector
	v.bytes = make([]u8, (int(b.total_sectors_16) + int(b.total_sectors_32)) * size.sector)
	copy(v.bytes, slice.bytes_from_ptr(&b, size_of(b)))
	fat_small_set(v, 0, 0xFFF8)
	fat_small_set(v, 1, 0xFFFF)
	return v
}

fat_small_delete :: proc(v: ^Fat_Small) {
	delete(v.bytes)
	free(v)
}

fat_small_set :: proc(v: ^Fat_Small, cluster, next: int) {
	if fat_small_bits(v.size) == 16 {
		(^u16le)(&v.bytes[v.table + 2 * cluster])^ = u16le(next)
		return
	}
	for bit in 0 ..< 12 { // one at a time, in the order of the numbers of all bits
		at := cluster * 12 + bit
		byte := &v.bytes[v.table + at / 8]
		byte^ = byte^ &~ (1 << uint(at % 8)) | u8(next >> uint(bit) & 1) << uint(at % 8)
	}
}

fat_small_cluster :: proc(v: ^Fat_Small, cluster: int) -> []u8 {
	bytes := v.size.sector * v.size.spc
	return v.bytes[v.data + (cluster - 2) * bytes:][:bytes]
}

// Puts bytes into clusters, and returns the first.
fat_small_put :: proc(v: ^Fat_Small, data: []u8) -> int {
	if len(data) == 0 {
		return 0
	}
	first := v.next
	bytes := v.size.sector * v.size.spc
	for done := 0; done < len(data); done += bytes {
		copy(fat_small_cluster(v, v.next), data[done:min(done + bytes, len(data))])
		fat_small_set(v, v.next, v.next - 1 if done + bytes < len(data) else 0xFFFF)
		v.next -= 1
	}
	return first
}

fat_small_entry :: proc(name: string, first, size: int, attributes := u8(0)) -> fat.Dir_Entry {
	return {name = short_of(name), attributes = attributes, cluster_low = u16(first), cluster_high = 0xBEEF, size = u32(size)}
}

fat_small_begin :: proc(v: ^Fat_Small) -> bool {
	g_small = v
	fat_service.g_move = proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
		g_small.reads += 1
		if op != .Read || int(first + u64(count)) * 512 > len(g_small.bytes) || at + int(count) * 512 > size_of(fat_service.s.data) {
			g_small.reads = 1 << 40 // it was never to ask for that
			return false
		}
		copy(fat_service.s.data.bytes[at:][:count * 512], g_small.bytes[first * 512:])
		return true
	}
	mem.zero_item(fat_service.s)
	fat_service.s.block_size, fat_service.s.blocks = 512, u64(len(v.bytes) / 512)
	fat_service.g_table_kept = 0
	return fat_service.volume_open()
}

fat_small_same :: proc(path: string, data: []u8) -> bool {
	if fat_service.open(path) != .None || int(fat_service.g_dir.file.size) != len(data) {
		return false
	}
	f := &fat_service.g_dir.file
	for step in ([]int{ipc.FILE_BYTES, 1000}) {
		for offset := 0; offset < len(data); offset += step {
			count, ok := fat_service.read(f, u64(offset), step)
			if want := data[offset:min(offset + step, len(data))]; !ok || !slice.equal(fat_service.s.data.bytes[:count], want) {
				return false
			}
		}
	}
	return true
}

@(test)
fat_small_ones_are_read :: proc(t: ^testing.T) {
	fat_service.s = new(ipc.Block_Channel)
	defer {
		free(fat_service.s)
		fat_service.s, fat_service.g_move, g_small = nil, ipc.block_move, nil
	}
	dice: Dice
	for size in ([]Fat_Size {
		{clusters = 2847, sector = 512, spc = 1, root = 224}, // a floppy disk
		{clusters = 4084, sector = 512, spc = 1, root = 512}, // the largest and the smallest of its kind
		{clusters = 4085, sector = 512, spc = 1, root = 512},
		{clusters = 65524, sector = 512, spc = 1, root = 512},
		{clusters = 4084, sector = 512, spc = 8, root = 512, spare = 7},
		{clusters = 3000, sector = 2048, spc = 2, root = 100}, // whose last sector has room for more
		{clusters = 9000, sector = 4096, spc = 1, root = 128},
	}) {
		v := fat_small_make(size)
		defer fat_small_delete(v)
		root := slice.reinterpret([]fat.Dir_Entry, v.bytes[v.root:v.data])
		big := make([]u8, min(size.clusters * size.spc * size.sector * 3 / 4, 3_000_000), context.temp_allocator)
		for &b in big {
			b = u8(roll(&dice, 256))
		}
		root[0] = fat_small_entry("CARD       ", 0, 0, fat.ATTR_VOLUME_ID)
		root[1] = fat_small_entry("BIG     BIN", fat_small_put(v, big), len(big))
		root[2] = fat_small_entry("EMPTY      ", 0, 0)

		// A folder of more than one cluster, which begins with the way up
		folder := make([]fat.Dir_Entry, size.spc * size.sector / 32 + 5, context.temp_allocator)
		small := big[:700]
		folder[0], folder[1] = fat_small_entry(".          ", 0, 0, fat.ATTR_DIRECTORY), fat_small_entry("..         ", 0, 0, fat.ATTR_DIRECTORY)
		for &e, i in folder[2:len(folder) - 1] {
			name := [11]u8{0 ..= 10 = ' '}
			name[0], name[1], name[2] = 'F', u8('A' + i / 26), u8('A' + i % 26)
			e = fat_small_entry(string(name[:]), 0, 0)
		}
		folder[len(folder) - 2] = fat_small_entry("LAST       ", fat_small_put(v, small), len(small))
		root[3] = fat_small_entry("DIR        ", fat_small_put(v, slice.to_bytes(folder)), 0, fat.ATTR_DIRECTORY)
		root[4] = fat_small_entry("LOOP       ", 0, 0, fat.ATTR_DIRECTORY) // must not be the root again
		for &e, i in root[5:] { // full, with some that count no more
			name := [11]u8{0 ..= 10 = ' '}
			name[0], name[1], name[2] = 'R', u8('A' + i / 26), u8('A' + i % 26)
			e = fat_small_entry(string(name[:]), 0, 0)
		}

		if !testing.expect(t, fat_small_begin(v)) {
			continue
		}
		kind := fat.Kind.Fat12 if size.clusters < 4085 else fat.Kind.Fat16
		testing.expect_value(t, fat_service.g_volume.kind, kind)
		testing.expect_value(t, int(fat_service.g_volume.clusters), size.clusters)
		testing.expectf(t, fat_small_same("big.bin", big), "%v: another file", size)
		testing.expectf(t, fat_small_same("dir/last", small), "%v: another file in the folder", size)
		testing.expect(t, fat_small_same("empty", nil))

		list :: proc(path: string) -> (count: int, failed: bool) {
			if fat_service.open(path) != .None {
				return -1, true
			}
			d := fat_service.g_dir
			for fat_service.dir_next(&d, &fat_service.g_entry) {
				count += 1
			}
			return count, d.failed
		}
		count, failed := list("")
		testing.expect_value(t, count, size.root - 1) // all but the label
		testing.expect(t, !failed)
		count, failed = list("dir")
		testing.expect_value(t, count, len(folder) - 3)
		testing.expect(t, !failed)
		_, failed = list("loop")
		testing.expect(t, failed)

		// From anywhere on, and with no more requests than there are clusters, but for the ends and the table
		testing.expect_value(t, fat_service.open("big.bin"), ipc.Fs_Error.None)
		f := &fat_service.g_dir.file
		fat_service.read(f, u64(len(big) - 1), 1)
		for round in 0 ..< 400 {
			offset := roll(&dice, len(big))
			length := ipc.FILE_BYTES if round % 2 == 0 else roll(&dice, ipc.FILE_BYTES)
			want := big[offset:min(offset + length, len(big))]
			fat_service.read(f, 0, 1) // so that it walks to there anew
			fat_service.read(f, u64(offset), 1)
			v.reads = 0
			got, ok := fat_service.read(f, u64(offset), length)
			testing.expectf(t, ok && slice.equal(fat_service.s.data.bytes[:got], want), "%v: another part of %d from %d on", size, length, offset)
			bytes := size.spc * size.sector
			clusters := (offset % bytes + len(want) + bytes - 1) / bytes
			table := clusters * 2 / (size.sector * 8 / fat_small_bits(size)) + 3
			table += clusters / 100 if kind == .Fat12 else 0 // an entry over the end of a sector reads both, and the next one the first again
			testing.expectf(t, v.reads <= clusters + 3 + table, "%v: %d requests for %d bytes from %d on", size, v.reads, len(want), offset)
		}

		// To go on in the middle of the root, as after another client
		testing.expect_value(t, fat_service.open(""), ipc.Fs_Error.None)
		d := fat_service.g_dir
		d.index = -1
		testing.expect(t, fat_service.dir_seek(&d, 20) && fat_service.dir_next(&d, &fat_service.g_entry))
		testing.expect_value(t, fat_service.entry_name(&fat_service.g_entry), "RAP")

		// Who replaces the system needs FAT32.
		testing.expect(t, fat_service.g_volume.root == 0)
		v.bytes[40], v.bytes[41] = 0, 0 // the flags of FAT32, which it refuses as well
		replacer := new(fat.Replacer, context.temp_allocator)
		error := fat.replace_open(replacer, proc "contextless" (user_ptr: rawptr, write: bool, sector: u64, data: []u8) -> bool {
			copy(data, g_small.bytes[sector * 512:])
			return !write
		}, nil, u64(len(v.bytes) / 512), make([]u32, 1 << 20, context.temp_allocator))
		testing.expect_value(t, error, fat.Error.No_Volume)
		free_all(context.temp_allocator)
	}
}

// Whatever such a volume has, reading stays on it and ends, and what is listed has a name.
@(test)
fat_small_ones_take_no_harm :: proc(t: ^testing.T) {
	fat_service.s = new(ipc.Block_Channel)
	defer {
		free(fat_service.s)
		fat_service.s, fat_service.g_move, g_small = nil, ipc.block_move, nil
	}
	dice: Dice
	for size in ([]Fat_Size{{clusters = 300, sector = 512, spc = 1, root = 16}, {clusters = 4100, sector = 512, spc = 1, root = 16}}) {
		v := fat_small_make(size)
		defer fat_small_delete(v)
		root := slice.reinterpret([]fat.Dir_Entry, v.bytes[v.root:v.data])
		text := make([]u8, 20_000, context.temp_allocator)
		slice.fill(text, 'x')
		for name, i in ([]string{"A          ", "B          ", "C          "}) {
			root[i] = fat_small_entry(name, fat_small_put(v, text[:5000 * (i + 1)]), 5000 * (i + 1))
		}
		inner := []fat.Dir_Entry{fat_small_entry("D          ", fat_small_put(v, text[:900]), 900)}
		root[3] = fat_small_entry("DIR        ", fat_small_put(v, slice.to_bytes(inner)), 0, fat.ATTR_DIRECTORY)
		good := slice.clone(v.bytes)
		defer delete(good)
		opened, listed := 0, 0
		for round in 0 ..< 6000 {
			copy(v.bytes, good)
			switch round % 3 {
			case 0: damage(&dice, v.bytes[11:62])
			case 1: damage(&dice, v.bytes[v.root:][:4 * 32])
			case 2:
				for _ in 0 ..= roll(&dice, 6) { // chains into each other, back, out of the volume and to free ones
					fat_small_set(v, size.clusters + 1 - roll(&dice, 60), roll(&dice, size.clusters + 20) if roll(&dice, 4) > 0 else roll(&dice, 0x1000))
				}
			}
			v.reads = 0
			if !fat_small_begin(v) {
				testing.expectf(t, v.reads < 100, "round %d: it reads outside", round)
				continue
			}
			opened += 1
			for folder in ([]string{"", "dir"}) {
				if fat_service.open(folder) != .None {
					continue
				}
				names := make([dynamic]string, context.temp_allocator)
				d := fat_service.g_dir
				for fat_service.dir_next(&d, &fat_service.g_entry) && len(names) < 200 {
					name := fat_service.entry_name(&fat_service.g_entry)
					testing.expect(t, name != "" && !strings.contains(name, "/"))
					append(&names, strings.concatenate({folder, "/" if folder != "" else "", name}, context.temp_allocator))
				}
				for name in names {
					if fat_service.open(name) != .None {
						continue
					}
					f := fat_service.g_dir.file
					for offset := u64(0); offset < 1 << 20; offset += ipc.FILE_BYTES {
						count, ok := fat_service.read(&f, offset, ipc.FILE_BYTES)
						if !ok || count == 0 {
							break
						}
					}
					listed += 1
				}
			}
			testing.expectf(t, v.reads < 200_000, "round %d: %d reads", round, v.reads)
			free_all(context.temp_allocator)
		}
		testing.expectf(t, opened > 3000 && listed > 10_000, "%d volumes, %d files", opened, listed)
	}
}

// Only a count of clusters that fits the numbers is taken.
@(test)
fat_kinds_are_told_by_clusters :: proc(t: ^testing.T) {
	v: fat.Volume
	for clusters in ([]int{1, 300, 4084, 4085, 65524}) {
		size := Fat_Size{clusters = clusters, sector = 512, spc = 1, root = 512}
		b := fat_small_boot(size)
		blocks := u64(b.total_sectors_16) + u64(b.total_sectors_32)
		testing.expectf(t, fat.volume_check(&v, &b, 512, blocks), "%d clusters", clusters)
		testing.expect_value(t, int(v.clusters), clusters)
		testing.expect(t, !fat.volume_check(&v, &b, 512, blocks - 1))
		testing.expect(t, !fat.volume_check(&v, &b, 4096, blocks))
		short := b
		short.fat_sectors_16 -= 1 // more clusters, and no entries for them
		testing.expect(t, short.fat_sectors_16 == 0 || !fat.volume_check(&v, &short, 512, blocks))
		rootless := b
		rootless.root_entries = 0
		testing.expect(t, !fat.volume_check(&v, &rootless, 512, blocks))
	}
	// One more, and it would be FAT32 with a table of FAT16
	b := fat_small_boot({clusters = 65525, sector = 512, spc = 1, root = 512})
	testing.expect(t, !fat.volume_check(&v, &b, 512, 1 << 32))
	// FAT32 with fewer would be FAT16 with a table of FAT32.
	b = fat_boot_sector()
	b.total_sectors_32 -= 101
	testing.expect(t, !fat.volume_check(&v, &b, 512, FAT_TOTAL))
}
