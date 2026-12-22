/*
The GUID Partition Table of every disk. main calls partitions_find once after the
drivers have started, then reads g_partitions. Drivers 5
*/
package block

import "../base"
import "../memory"
import "../uefi"

@(private)
GPT_SIGNATURE :: u64(0x5452415020494645) // "EFI PART"
@(private)
GPT_HEADER_BYTES :: 92
@(private)
GPT_ENTRY_BYTES :: 128 // the smallest entry
@(private)
GPT_ENTRIES_MOST :: 1024 // our choice; partitioning tools make 128
@(private)
GPT_NAME_UNITS :: 36

Partition :: struct {
	disk:        int, // index into g_devs
	type_guid:   uefi.GUID,
	unique_guid: uefi.GUID,
	first_block: u64,
	last_block:  u64, // inclusive
	name:        [GPT_NAME_UNITS]u8, // ASCII, ends early at a 0
}

g_partitions: []Partition // as many as the first pass counts

@(private)
g_found: int
@(private)
g_block: [4096]u8 // the one block being looked at

// Counts the partitions, takes their storage from the boot arena, then reads them again.
partitions_find :: proc "contextless" () {
	gpt_scan()
	if g_found == 0 {
		return
	}
	g_partitions = memory.boot_push(Partition, g_found)
	g_found = 0
	gpt_scan()
	g_partitions = g_partitions[:min(g_found, len(g_partitions))]
}

// Drivers 5.2: the copy at the end of the disk stands in for a bad first one.
@(private)
gpt_scan :: proc "contextless" () {
	report := g_partitions == nil // say what is wrong once, not on both passes
	for disk in 0 ..< g_count {
		dev := &g_devs[disk]
		if dev.block_size < 512 || dev.block_size > len(g_block) || dev.total_blocks < 3 {
			continue
		}
		skipped, ok := table_read(disk, 1)
		if !ok {
			skipped, ok = table_read(disk, dev.total_blocks - 1)
			if report {
				base.log_line("WARN" if ok else "INFO", "GPT: bad first table, using the backup" if ok else "GPT: a disk has no usable table")
			}
		}
		if report && skipped > 0 {
			base.log_line("WARN", "GPT: skipped a partition outside its usable range")
		}
	}
}

/*
Checks the table whose header is at `lba` and takes its partitions, or none of them.
https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-header
*/
@(private)
table_read :: proc "contextless" (disk: int, lba: u64) -> (skipped: int, ok: bool) {
	dev := &g_devs[disk]
	block_size := u64(dev.block_size)
	if !read(dev, lba, 1, &g_block) {
		return
	}
	r := base.Reader{data = g_block[:block_size]}
	signature := base.reader_read(&r, u64)
	base.reader_skip(&r, 4) // revision
	header_size := base.reader_read(&r, u32)
	header_crc := base.reader_read(&r, u32)
	base.reader_skip(&r, 4)
	my_lba := base.reader_read(&r, u64)
	base.reader_skip(&r, 8) // the other header
	first_usable := base.reader_read(&r, u64)
	last_usable := base.reader_read(&r, u64)
	base.reader_skip(&r, 16) // disk GUID
	entries_lba := base.reader_read(&r, u64)
	entry_count := base.reader_read(&r, u32)
	entry_size := base.reader_read(&r, u32)
	entries_crc := base.reader_read(&r, u32)

	if signature != GPT_SIGNATURE || my_lba != lba ||
	   header_size < GPT_HEADER_BYTES || u64(header_size) > block_size {
		return
	}
	(^u32)(&g_block[16])^ = 0 // the checksum is taken with its own field as zero
	if ~crc32_add(max(u32), g_block[:header_size]) != header_crc {
		return
	}
	// A power of two no larger than a block, so no entry straddles two.
	if entry_size < GPT_ENTRY_BYTES || u64(entry_size) > block_size ||
	   entry_size & (entry_size - 1) != 0 || entry_count > GPT_ENTRIES_MOST {
		return
	}
	// The last block holds the backup header, so nothing usable reaches it.
	if first_usable < 2 || first_usable > last_usable || last_usable > dev.total_blocks - 2 {
		return
	}
	// The array lies between its header and the usable range: after the first, before the backup.
	bytes := u64(entry_count) * u64(entry_size)
	blocks := (bytes + block_size - 1) / block_size
	low, high := u64(2), first_usable
	if lba != 1 {
		low, high = last_usable + 1, lba
	}
	if entries_lba < low || entries_lba > high || blocks > high - entries_lba {
		return
	}

	// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-partition-entry-array
	found_before := g_found
	crc := max(u32)
	for index in 0 ..< blocks {
		if !read(dev, entries_lba + index, 1, &g_block) {
			g_found = found_before
			return 0, false
		}
		used := min(bytes - index * block_size, block_size)
		crc = crc32_add(crc, g_block[:used])
		for at := u64(0); at < used; at += u64(entry_size) {
			e := base.Reader{data = g_block[at:][:entry_size]}
			p := Partition{disk = disk}
			p.type_guid = guid_read(&e)
			p.unique_guid = guid_read(&e)
			p.first_block = base.reader_read(&e, u64)
			p.last_block = base.reader_read(&e, u64)
			base.reader_skip(&e, 8) // attributes
			if uefi.guid_eq(p.type_guid, {}) { // an unused entry
				continue
			}
			// Drivers 5.3
			if p.first_block < first_usable || p.last_block > last_usable || p.first_block > p.last_block {
				skipped += 1
				continue
			}
			for &c in p.name { // UTF-16
				unit := base.reader_read(&e, u16)
				if unit == 0 {
					break
				}
				c = u8(unit) if unit >= 0x20 && unit <= 0x7E else '?'
			}
			if g_found < len(g_partitions) {
				g_partitions[g_found] = p
			}
			g_found += 1
		}
	}
	if ~crc != entries_crc {
		g_found = found_before
		return 0, false
	}
	return skipped, true
}

@(private)
guid_read :: proc "contextless" (r: ^base.Reader) -> (guid: uefi.GUID) {
	guid.data1 = base.reader_read(r, u32)
	guid.data2 = base.reader_read(r, u16)
	guid.data3 = base.reader_read(r, u16)
	for &b in guid.data4 {
		b = base.reader_read(r, u8)
	}
	return
}

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-table-header
// UEFI's CRC32 is the CCITT one, polynomial 0x04C11DB7, taken here bit by bit from the low end.
@(private)
crc32_add :: proc "contextless" (crc: u32, bytes: []u8) -> u32 {
	crc := crc
	for b in bytes {
		crc ~= u32(b)
		for _ in 0 ..< 8 {
			crc = crc >> 1 ~ (0xEDB8_8320 & -(crc & 1))
		}
	}
	return crc
}
