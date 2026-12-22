/*
The GUID Partition Table of a disk, read when the disk is registered. Drivers 5
*/
package block

import "kernel:klib"
import "kernel:thread"
import "kernel:uefi"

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
	disk:        Disk, // the zero one while the row is free
	block_size:  u32, // of the disk
	type_guid:   uefi.GUID,
	unique_guid: uefi.GUID,
	first_block: u64,
	last_block:  u64, // inclusive
	name:        [GPT_NAME_UNITS]u8, // ASCII, ends early at a 0
}

PARTITIONS_MOST :: GPT_ENTRIES_MOST // our choice: any one disk fits

@(private)
g_partitions: [PARTITIONS_MOST]Partition

// One table is read at a time, into here.
@(private)
g_mutex: thread.Mutex
@(private)
g_found: [GPT_ENTRIES_MOST]Partition
@(private)
g_block: [4096]u8

// Partitions keep their number as long as their disk is there.
partition_at :: proc "contextless" (number: u64) -> (p: Partition, ok: bool) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	if number >= PARTITIONS_MOST || g_partitions[number].disk == {} {
		return
	}
	return g_partitions[number], true
}

// Drivers 5.2: the copy at the end of the disk stands in for a bad first one.
@(private)
partitions_add :: proc "contextless" (disk: Disk) {
	thread.mutex_lock(&g_mutex)
	defer thread.mutex_unlock(&g_mutex)
	_, dev, there := disk_at(u64(disk.row))
	if !there || dev.block_size < 512 || dev.block_size > len(g_block) || dev.total_blocks < 3 {
		return
	}
	found, skipped, ok := table_read(disk, dev, 1)
	if !ok {
		found, skipped, ok = table_read(disk, dev, dev.total_blocks - 1)
		klib.log_line("WARN" if ok else "INFO", "GPT: bad first table, using the backup" if ok else "GPT: a disk has no usable table")
	}
	if skipped > 0 {
		klib.log_line("WARN", "GPT: skipped a partition outside its usable range")
	}
	if !ok {
		return
	}
	interrupts := klib.lock(&g_lock)
	added := 0
	for &row in g_partitions {
		if added < found && row.disk == {} {
			row = g_found[added]
			added += 1
		}
	}
	klib.unlock(&g_lock, interrupts)
	if added < found {
		klib.log_line("WARN", "GPT: no room for all partitions")
	}
}

// Under g_lock.
@(private)
partitions_remove :: proc "contextless" (disk: Disk) {
	for &row in g_partitions {
		if row.disk == disk {
			row = {}
		}
	}
}

/*
Checks the table whose header is at `lba` and puts its partitions into g_found.
https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-header
*/
@(private)
table_read :: proc "contextless" (disk: Disk, dev: Device, lba: u64) -> (found, skipped: int, ok: bool) {
	block_size := u64(dev.block_size)
	if !read(disk, lba, 1, &g_block) {
		return
	}
	r := klib.Reader{data = g_block[:block_size]}
	signature := klib.reader_read(&r, u64)
	klib.reader_skip(&r, 4) // revision
	header_size := klib.reader_read(&r, u32)
	header_crc := klib.reader_read(&r, u32)
	klib.reader_skip(&r, 4)
	my_lba := klib.reader_read(&r, u64)
	klib.reader_skip(&r, 8) // the other header
	first_usable := klib.reader_read(&r, u64)
	last_usable := klib.reader_read(&r, u64)
	klib.reader_skip(&r, 16) // disk GUID
	entries_lba := klib.reader_read(&r, u64)
	entry_count := klib.reader_read(&r, u32)
	entry_size := klib.reader_read(&r, u32)
	entries_crc := klib.reader_read(&r, u32)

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
	crc := max(u32)
	for index in 0 ..< blocks {
		if !read(disk, entries_lba + index, 1, &g_block) {
			return 0, 0, false
		}
		used := min(bytes - index * block_size, block_size)
		crc = crc32_add(crc, g_block[:used])
		for at := u64(0); at < used; at += u64(entry_size) {
			e := klib.Reader{data = g_block[at:][:entry_size]}
			p := Partition{disk = disk, block_size = dev.block_size}
			p.type_guid = guid_read(&e)
			p.unique_guid = guid_read(&e)
			p.first_block = klib.reader_read(&e, u64)
			p.last_block = klib.reader_read(&e, u64)
			klib.reader_skip(&e, 8) // attributes
			if uefi.guid_eq(p.type_guid, {}) { // an unused entry
				continue
			}
			// Drivers 5.3
			if p.first_block < first_usable || p.last_block > last_usable || p.first_block > p.last_block {
				skipped += 1
				continue
			}
			for &c in p.name { // UTF-16
				unit := klib.reader_read(&e, u16)
				if unit == 0 {
					break
				}
				c = u8(unit) if unit >= 0x20 && unit <= 0x7E else '?'
			}
			g_found[found] = p // no more than entries, which are at most GPT_ENTRIES_MOST
			found += 1
		}
	}
	if ~crc != entries_crc {
		return 0, 0, false
	}
	return found, skipped, true
}

@(private)
guid_read :: proc "contextless" (r: ^klib.Reader) -> (guid: uefi.GUID) {
	guid.data1 = klib.reader_read(r, u32)
	guid.data2 = klib.reader_read(r, u16)
	guid.data3 = klib.reader_read(r, u16)
	for &b in guid.data4 {
		b = klib.reader_read(r, u8)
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
