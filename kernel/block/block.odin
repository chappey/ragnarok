/*
Disks, read only: nothing in the kernel can write to one. Drivers call register
and unregister. Everyone else holds a Disk, which does no harm once its disk has left.
*/
package block

import "base:intrinsics"
import "../base"
import "../thread"

DISKS_MOST :: 16 // our choice

// One disk, and never the next one in its row. Foundations 4
Disk :: struct {
	row, generation: u32,
}

Read_Proc :: #type proc "contextless" (dev: ^Device, lba: u64, count: u32, buf: rawptr) -> bool

Device :: struct {
	name:         string,
	driver_data:  rawptr,
	block_size:   u32,
	total_blocks: u64,
	read:         Read_Proc,
	buffer_allow: proc "contextless" (dev: ^Device, start, bytes: u64), // or nil if it copies
}

@(private)
Row :: struct {
	using device: Device,
	generation:   u32, // odd while the disk is there
	readers:      u32, // reads that have not returned
}

@(private)
g_rows: [DISKS_MOST]Row
@(private)
g_lock := base.Lock{rank = .Queue} // for the rows and the partitions

// Adds a disk and its partitions. Not ok when there is no room. It reads from the disk.
register :: proc "contextless" (device: Device) -> (disk: Disk, ok: bool) {
	{
		interrupts := base.lock(&g_lock)
		defer base.unlock(&g_lock, interrupts)
		for &row, i in g_rows {
			if row.generation & 1 == 0 && row.readers == 0 && row.generation < max(u32) - 1 {
				row.device = device
				row.generation += 1
				disk, ok = {u32(i), row.generation}, true
				break
			}
		}
	}
	if ok {
		partitions_add(disk)
	}
	return
}

// Takes a disk away, and returns once nobody reads from it. Its driver must already refuse reads.
unregister :: proc "contextless" (disk: Disk) {
	row := &g_rows[disk.row]
	{
		interrupts := base.lock(&g_lock)
		defer base.unlock(&g_lock, interrupts)
		if row.generation != disk.generation {
			return
		}
		row.generation += 1
		partitions_remove(disk)
	}
	for intrinsics.atomic_load(&row.readers) != 0 {
		thread.sleep_ms(1)
	}
}

read :: proc "contextless" (disk: Disk, lba: u64, count: u32, buf: rawptr) -> bool {
	if count == 0 || disk.row >= DISKS_MOST {
		return false
	}
	row := &g_rows[disk.row]
	{
		interrupts := base.lock(&g_lock)
		defer base.unlock(&g_lock, interrupts)
		if disk.generation & 1 == 0 || row.generation != disk.generation {
			return false
		}
		row.readers += 1
	}
	defer intrinsics.atomic_sub(&row.readers, 1)
	return row.read(&row.device, lba, count, buf)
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

// The disk that is in a row now. Rows are numbered from 0 to DISKS_MOST - 1.
disk_at :: proc "contextless" (row: u64) -> (disk: Disk, device: Device, ok: bool) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if row >= DISKS_MOST || g_rows[row].generation & 1 == 0 {
		return
	}
	return {u32(row), g_rows[row].generation}, g_rows[row].device, true
}
