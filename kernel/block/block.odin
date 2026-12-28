/*
Disks. Anyone may read them, but write only reaches partitions of our own type. Drivers call register
and unregister. Everyone else holds a Disk, which does no harm once its disk has left.
*/
package block

import "base:intrinsics"
import "kernel:arch"
import "kernel:thread"
import "kernel:uefi"

DISKS_MOST :: 16 // our choice

// One disk, and never the next one in its row. Foundations 4
Disk :: struct {
	row, generation: u32,
}

@(private)
Read_Proc :: #type proc "contextless" (dev: ^Device, lba: u64, count: u32, buf: rawptr) -> bool

// No blocks at all mean: make what was written permanent.
@(private)
Write_Proc :: Read_Proc

Device :: struct {
	name:         string,
	driver_data:  rawptr,
	block_size:   u32,
	total_blocks: u64,
	read:         Read_Proc,
	write:        Write_Proc, // or nil
	buffer_allow: proc "contextless" (dev: ^Device, start, bytes: u64), // or nil if it copies
}

@(private)
Row :: struct {
	using device: Device,
	generation:   u32, // odd while the disk is there
	readers:      u32, // reads and writes that have not returned
	is_unread:    bool, // where its partitions are could not be read
}

@(private)
g_rows: [DISKS_MOST]Row
g_changed: thread.Event // raised when a disk has come or gone
@(private)
g_lock := arch.Lock{rank = .Queue} // for the rows and the partitions

// Adds a disk and its partitions. Not ok when there is no room. It reads from the disk, and with one that does not answer
// it takes as long as its driver tries.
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

// Takes a disk away, and returns once nobody reads from it. Its driver must already refuse reads.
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

// The type of partition that is ours. This decides what may be written to, but for the one that we started from,
// where init can ask to put a new system. Where the table leaves a doubt, nothing is. Drivers 5.6
OUR_TYPE :: uefi.GUID{0x211EF76E, 0x3128, 0x47EE, {0x8C, 0x92, 0x6C, 0xD7, 0x2A, 0x22, 0x21, 0x31}}

// The partition that the machine started from, or zeroes if it is not known.
g_system: uefi.GUID

is_writable :: proc "contextless" (p: Partition, system := false) -> bool {
	_, dev, there := disk_at(u64(p.disk.row))
	return there && dev.write != nil && is_ours(p, system)
}

@(private)
is_ours :: proc "contextless" (p: Partition, system: bool) -> bool {
	return p.doubt == .None && (p.type_guid == OUR_TYPE || (system && g_system != {} && p.guid == g_system))
}

// Writes to the partition with that number, if it is still `p` and ours; `first` counts from its start.
// No blocks at all mean: make what was written permanent. Drivers 13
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

// Keeps a disk from leaving until its readers are one fewer again.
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
	intrinsics.atomic_add(&row.readers, 1) // the lock does not keep out those that leave
	return row, true
}

// Lets the disks there are write straight into whole pages. Any other buffer works too, by way of the
// driver's own. Only during boot.
buffer_allow :: proc "contextless" (start, bytes: u64) {
	for &row in g_rows {
		if row.generation & 1 != 0 && row.buffer_allow != nil {
			row.buffer_allow(&row.device, start, bytes)
		}
	}
}

// Whether a disk is there whose partitions nobody knows, as it could not be read. Drivers 5.9
is_unread :: proc "contextless" (row: u64) -> bool {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	return row < DISKS_MOST && g_rows[row].generation & 1 != 0 && g_rows[row].is_unread
}

// The disk that is in a row now. Rows are numbered from 0 to DISKS_MOST - 1.
disk_at :: proc "contextless" (row: u64) -> (disk: Disk, device: Device, ok: bool) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if row >= DISKS_MOST || g_rows[row].generation & 1 == 0 {
		return
	}
	return {u32(row), g_rows[row].generation}, g_rows[row].device, true
}
