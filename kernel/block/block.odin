/*
The table of disks. Any disk can be read, but only our own partitions can be written. Drivers call register and
unregister; everyone else holds a Disk, which becomes invalid when the disk is removed.
*/
package block

import "base:intrinsics"
import "kernel:arch"
import "kernel:thread"
import "kernel:uefi"

DISKS_MOST :: 16 // our choice

// A reference to a disk. The generation tells it from a later disk in the same row. [doc:foundations#4]
Disk :: struct {
	row, generation: u32,
}

@(private)
Read_Proc :: #type proc "contextless" (dev: ^Device, lba: u64, count: u32, buf: rawptr) -> bool

// A count of 0 flushes the write cache.
@(private)
Write_Proc :: Read_Proc

Device :: struct {
	name:         string,
	driver_data:  rawptr,
	block_size:   u32,
	total_blocks: u64,
	read:         Read_Proc,
	write:        Write_Proc, // or nil
	buffer_allow: proc "contextless" (dev: ^Device, start, bytes: u64), // or nil if it copies through its own buffers
}

@(private)
Row :: struct {
	using device: Device,
	generation:   u32, // odd while the disk is there
	readers:      u32, // reads and writes that have not returned
	is_unread:    bool, // its partition table could not be read
}

@(private)
g_rows: [DISKS_MOST]Row
g_changed: thread.Event // raised when a disk is added or removed
@(private)
g_lock := arch.Lock{rank = .Queue} // covers g_rows and g_partitions

// Adds a disk and its partitions. Not ok if the table is full. Reads the partition table, so a disk that does not
// respond blocks this until its driver gives up.
register :: proc "contextless" (device: Device, scan: ^Scan) -> (disk: Disk, ok: bool) {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		for &row, i in g_rows {
			if row.generation & 1 == 0 && row.readers == 0 && row.generation < max(u32) - 1 {
				row.device, row.is_unread = device, false
				row.generation += 1
				disk, ok = {u32(i), row.generation}, true
				break
			}
		}
	}
	if ok {
		partitions_add(scan, disk)
		thread.raise(&g_changed)
	}
	return
}

// Removes a disk, and returns once nobody uses it. Its driver must already refuse new requests.
unregister :: proc "contextless" (disk: Disk) {
	row := &g_rows[disk.row]
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		if row.generation != disk.generation {
			return
		}
		row.generation += 1
		partitions_remove(disk)
	}
	for intrinsics.atomic_load(&row.readers) != 0 {
		thread.sleep_ms(1)
	}
	thread.raise(&g_changed)
}

read :: proc "contextless" (disk: Disk, lba: u64, count: u32, buf: rawptr) -> bool {
	if count == 0 {
		return false
	}
	row := row_ref(disk) or_return
	defer intrinsics.atomic_sub(&row.readers, 1)
	return row.read(&row.device, lba, count, buf)
}

// Our partition type. Only these partitions are writable, and for init the one that we booted from, to update the
// system. A partition with any doubt is not. [doc:drivers#5] (5.6)
OUR_TYPE :: uefi.GUID{0x211EF76E, 0x3128, 0x47EE, {0x8C, 0x92, 0x6C, 0xD7, 0x2A, 0x22, 0x21, 0x31}}

// The GUID of the boot partition, or zeroes if unknown.
g_system: uefi.GUID

is_writable :: proc "contextless" (p: Partition, system := false) -> bool {
	_, dev, there := disk_at(u64(p.disk.row))
	return there && dev.write != nil && is_ours(p, system)
}

@(private)
is_ours :: proc "contextless" (p: Partition, system: bool) -> bool {
	return p.doubt == .None && (p.type_guid == OUR_TYPE || (system && g_system != {} && p.guid == g_system))
}

// Writes to partition `number` if it is still `p` and writable. `first` is relative to the partition.
// A count of 0 flushes the write cache. [doc:drivers#13]
write :: proc "contextless" (number: u64, p: Partition, first: u64, count: u32, buf: rawptr, system := false) -> bool {
	now := partition_at(number) or_return
	size := now.last_block - now.first_block + 1
	if now.disk != p.disk || !is_ours(now, system) || first > size || u64(count) > size - first {
		return false
	}
	row := row_ref(now.disk) or_return
	defer intrinsics.atomic_sub(&row.readers, 1)
	return row.write != nil && row.write(&row.device, now.first_block + first, count, buf)
}

// Takes a reference that keeps the disk from being removed. The caller decrements `readers` when done.
@(private)
row_ref :: proc "contextless" (disk: Disk) -> (row: ^Row, ok: bool) {
	if disk.row >= DISKS_MOST {
		return
	}
	row = &g_rows[disk.row]
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if disk.generation & 1 == 0 || row.generation != disk.generation {
		return
	}
	intrinsics.atomic_add(&row.readers, 1) // atomic, as the decrement does not take the lock
	return row, true
}

// Lets all present disks access these pages by DMA. Other buffers work too, through a copy. Only during boot.
buffer_allow :: proc "contextless" (start, bytes: u64) {
	for &row in g_rows {
		if row.generation & 1 != 0 && row.buffer_allow != nil {
			row.buffer_allow(&row.device, start, bytes)
		}
	}
}

// Whether the row has a disk whose partition table could not be read. [doc:drivers#5] (5.9)
is_unread :: proc "contextless" (row: u64) -> bool {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	return row < DISKS_MOST && g_rows[row].generation & 1 != 0 && g_rows[row].is_unread
}

// The disk now in a row, from 0 to DISKS_MOST - 1.
disk_at :: proc "contextless" (row: u64) -> (disk: Disk, device: Device, ok: bool) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if row >= DISKS_MOST || g_rows[row].generation & 1 == 0 {
		return
	}
	return {u32(row), g_rows[row].generation}, g_rows[row].device, true
}
