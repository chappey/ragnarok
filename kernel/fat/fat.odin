/*
FAT32, read only, after Microsoft FAT 1.02 (long names 1.03). Drivers 10
Owns the volumes on the partitions of block. main calls volumes_find once; anyone
may then call open, read, dir_open and dir_next, from any thread.
*/
package fat

import "../base"
import "../block"
import "../memory"
import "../thread"

@(private)
VOLUMES_MOST :: 16 // our choice
@(private)
SECTOR_BYTES_MOST :: 4096 // Microsoft FAT 1.02, "Boot Sector and BPB Structure"
@(private)
CLUSTER_BYTES_MOST :: 64 * 1024 // the most that same section has any system allow

// Sector numbers count from the start of the volume, in the volume's sectors.
@(private)
Volume :: struct {
	partition:       int, // index into block.g_partitions
	dev:             ^block.Device,
	first_block:     u64,
	sector_size:     u32,
	cluster_sectors: u32,
	table_start:     u32, // of the allocation table in use
	data_start:      u32, // of cluster 2
	clusters:        u32, // numbered 2 to clusters + 1
	root:            u32,

	mutex:  thread.Mutex, // for the two buffers, which every reader shares
	table:  []u8, // one sector of the allocation table
	kept:   u32, // which one; 0, the boot sector, means none
	bounce: []u8, // one sector of which only a part is wanted
}

// A file or directory, as a value: copy it freely, but one thread at a time reads through a copy.
File :: struct {
	volume:       ^Volume,
	first:        u32, // cluster
	size:         u32, // bytes; 0 for a directory
	is_directory: bool,
	// The cluster last found, so that reading on does not walk the chain from the start.
	at_index:     u32,
	at_cluster:   u32, // 0: none
}

@(private)
g_volumes: [VOLUMES_MOST]Volume
@(private)
g_count: int
@(private)
g_boot: [SECTOR_BYTES_MOST]u8

// Opens every partition that holds a FAT32 volume. Boot thread, after block.partitions_find.
volumes_find :: proc "contextless" () {
	for &p, number in block.g_partitions {
		if g_count == len(g_volumes) {
			base.log_line("WARN", "FAT: no room for the volumes of the remaining partitions")
			break
		}
		dev := &block.g_devs[p.disk]
		if !block.read(dev, p.first_block, 1, &g_boot) {
			continue
		}
		v := &g_volumes[g_count]
		if !volume_check(v, (^Boot_Sector)(&g_boot), dev.block_size, p.last_block - p.first_block + 1) {
			continue
		}
		v.partition, v.dev, v.first_block = number, dev, p.first_block
		v.table = ([^]u8)(uintptr(memory.boot_push_pages(1)))[:SECTOR_BYTES_MOST]
		v.bounce = ([^]u8)(uintptr(memory.boot_push_pages(1)))[:SECTOR_BYTES_MOST]
		g_count += 1
	}
	base.log_prefix("INFO")
	base.log_puts("FAT32 volumes=")
	base.log_put_u64(u64(g_count))
	base.log_putc('\n')
}

// Fills in the layout of `v` if every number of the boot sector makes sense.
@(private)
volume_check :: proc "contextless" (v: ^Volume, b: ^Boot_Sector, block_size: u32, blocks: u64) -> bool {
	// What tells FAT32 apart from other things with this signature, NTFS among them.
	if b.signature != BOOT_SIGNATURE || b.root_entries != 0 || b.fat_sectors_16 != 0 || b.fats == 0 {
		return false
	}
	sector := u32(b.bytes_per_sector)
	spc := u32(b.sectors_per_cluster)
	total := u64(b.total_sectors_32)
	fat_sectors := u64(b.fat_sectors_32)
	data_start := u64(b.reserved_sectors) + u64(b.fats) * fat_sectors
	ok := sector >= 512 && sector <= SECTOR_BYTES_MOST && sector & (sector - 1) == 0 &&
	      sector >= block_size && sector % block_size == 0 &&
	      spc != 0 && spc & (spc - 1) == 0 && spc <= CLUSTER_BYTES_MOST / sector &&
	      b.reserved_sectors != 0 && b.total_sectors_16 == 0 &&
	      (b.media == 0xF0 || b.media >= 0xF8) && b.version == 0 &&
	      (b.flags & FLAGS_ONE_FAT == 0 || b.flags & 0x0F < u16(b.fats)) &&
	      (b.info_sector < b.reserved_sectors || b.info_sector == 0xFFFF) &&
	      (b.backup_sector < b.reserved_sectors || b.backup_sector == 0xFFFF) &&
	      data_start < total && total * u64(sector / block_size) <= blocks
	if ok {
		clusters := (total - data_start) / u64(spc)
		// The last cluster's number stays below the bad mark, and the table has an entry for it.
		ok = clusters >= CLUSTERS_LEAST && clusters + 1 < u64(ENTRY_BAD) &&
		     clusters + 2 <= fat_sectors * u64(sector / 4) &&
		     b.root_cluster >= 2 && u64(b.root_cluster) <= clusters + 1
		v.clusters = u32(clusters)
	}
	if !ok {
		base.log_line("WARN", "FAT: a volume is too small for FAT32 or its boot sector is wrong")
		return false
	}
	v.sector_size, v.cluster_sectors, v.root = sector, spc, b.root_cluster
	v.table_start = u32(b.reserved_sectors)
	if b.flags & FLAGS_ONE_FAT != 0 {
		v.table_start += u32(b.flags & 0x0F) * b.fat_sectors_32
	}
	v.data_start = u32(data_start)
	return true
}

@(private)
volume_find :: proc "contextless" (partition: int) -> ^Volume {
	for &v in g_volumes[:g_count] {
		if v.partition == partition {
			return &v
		}
	}
	return nil
}

@(private)
sectors_read :: proc "contextless" (v: ^Volume, sector: u32, count: u32, buf: rawptr) -> bool {
	per := v.sector_size / v.dev.block_size
	return block.read(v.dev, v.first_block + u64(sector) * u64(per), count * per, buf)
}

// The table's entry for `cluster`: the next cluster of its chain, or ENTRY_END and above.
// False for anything else: free, bad or outside the volume.
@(private)
table_next :: proc "contextless" (v: ^Volume, cluster: u32) -> (next: u32, ok: bool) {
	thread.mutex_lock(&v.mutex)
	defer thread.mutex_unlock(&v.mutex)
	per := v.sector_size / 4
	sector := v.table_start + cluster / per
	if v.kept != sector {
		v.kept = 0
		if !sectors_read(v, sector, 1, raw_data(v.table)) {
			return
		}
		v.kept = sector
	}
	next = ([^]u32)(raw_data(v.table))[cluster % per] & ENTRY_MASK
	return next, next >= ENTRY_END || (next >= 2 && next <= v.clusters + 1)
}

// The cluster that is number `index` of the chain; 0 if the chain ends before it.
// Drivers 10.2: a chain longer than the volume has clusters is a loop.
@(private)
chain_cluster :: proc "contextless" (f: ^File, index: u32) -> (cluster: u32, ok: bool) {
	v := f.volume
	if f.at_cluster == 0 || index < f.at_index {
		if f.first < 2 || f.first > v.clusters + 1 {
			return
		}
		f.at_index, f.at_cluster = 0, f.first
	}
	for f.at_index < index {
		next := table_next(v, f.at_cluster) or_return
		if next >= ENTRY_END {
			return 0, true
		}
		if f.at_index + 1 >= v.clusters {
			return
		}
		f.at_index += 1
		f.at_cluster = next
	}
	return f.at_cluster, true
}

// Fills `buf` from the chain, stopping short only where the chain ends or on an error.
@(private)
chain_read :: proc "contextless" (f: ^File, offset: u64, buf: []u8) -> (count: int, ok: bool) {
	v := f.volume
	sector_size := int(v.sector_size)
	cluster_size := u64(v.cluster_sectors) * u64(v.sector_size)
	for count < len(buf) {
		at := offset + u64(count)
		cluster := chain_cluster(f, u32(at / cluster_size)) or_return
		if cluster == 0 {
			break
		}
		within := int(at % cluster_size)
		sector := v.data_start + (cluster - 2) * v.cluster_sectors + u32(within / sector_size)
		skip := within % sector_size
		if skip == 0 && len(buf) - count >= sector_size { // whole sectors go where they belong
			whole := min(len(buf) - count, int(cluster_size) - within) / sector_size
			sectors_read(v, sector, u32(whole), &buf[count]) or_return
			count += whole * sector_size
		} else {
			thread.mutex_lock(&v.mutex)
			defer thread.mutex_unlock(&v.mutex)
			sectors_read(v, sector, 1, raw_data(v.bounce)) or_return
			count += copy(buf[count:], v.bounce[skip:sector_size])
		}
	}
	return count, true
}

// Reads the file from `offset` into `buffer`: up to its end, so 0 there and beyond. Drivers 10.4
// False if the disk fails or the chain is broken or shorter than the file; `count` bytes are good.
read :: proc "contextless" (file: ^File, offset: u64, buffer: []u8) -> (count: int, ok: bool) {
	if file.volume == nil || file.is_directory {
		return
	}
	if offset >= u64(file.size) {
		return 0, true
	}
	want := int(min(u64(len(buffer)), u64(file.size) - offset))
	count, ok = chain_read(file, offset, buffer[:want])
	return count, ok && count == want
}
