/*
Block devices, read only: nothing in the kernel can write to a disk. Drivers
call register; everyone else calls read, and main partitions_find.
*/
package block

@(private)
MAX_DEVS :: 16

Read_Proc :: #type proc "contextless" (dev: ^Device, lba: u64, count: u32, buf: rawptr) -> bool

Device :: struct {
	name:         string,
	driver_data:  rawptr,
	block_size:   u32,
	total_blocks: u64,
	read:         Read_Proc,
}

g_devs:  [MAX_DEVS]Device
g_count: int

register :: proc "contextless" (
	name: string,
	driver_data: rawptr,
	block_size: u32,
	total_blocks: u64,
	read_fn: Read_Proc,
) -> ^Device {
	if g_count >= MAX_DEVS {
		return nil
	}
	idx := g_count
	g_count += 1
	g_devs[idx] = Device{
		name         = name,
		driver_data  = driver_data,
		block_size   = block_size,
		total_blocks = total_blocks,
		read         = read_fn,
	}
	return &g_devs[idx]
}

read :: proc "contextless" (dev: ^Device, lba: u64, count: u32, buf: rawptr) -> bool {
	if dev == nil || dev.read == nil || count == 0 {
		return false
	}
	return dev.read(dev, lba, count, buf)
}
