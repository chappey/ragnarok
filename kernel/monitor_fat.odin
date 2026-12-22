package kernel

import "base:intrinsics"
import "arch"
import "block"
import "memory"
import "nugget"
import "screen"
import "thread"
import fat_shared "../nuggets/fat/shared"

// Files, by way of the FAT32 nugget. Only the monitor's thread talks to it, and trusts nothing that
// it finds in the shared memory. Drivers 10

CAT_BYTES_MOST :: 64 * 1024
#assert(CAT_BYTES_MOST <= fat_shared.FILE_BYTES)
FAT_US :: u64(60_000_000) // our choice: for one question, however many disk reads that takes

g_fat: ^nugget.Nugget
g_fat_shared: ^fat_shared.Shared
g_fat_asked, g_fat_answered: thread.Signal
g_fat_partition: ^block.Partition // the only one it can read from now

fat_start :: proc "contextless" () {
	@(static, rodata) image := #load("../build/fat.exe")
	size := (size_of(fat_shared.Shared) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE * memory.PAGE_SIZE
	bytes := ([^]u8)(uintptr(memory.boot_push_pages(size / memory.PAGE_SIZE)))[:size]
	g_fat_shared = (^fat_shared.Shared)(raw_data(bytes))
	handles := [2]^thread.Signal{fat_shared.ASKED = &g_fat_asked, fat_shared.ANSWERED = &g_fat_answered}
	g_fat = nugget.start("fat", image, bytes, handles[:])
}

// Asks one question and reads the blocks it takes. False, and says why, without an answer.
fat_ask :: proc "contextless" (step: fat_shared.Step) -> bool {
	s := g_fat_shared
	s.step = step
	end := arch.tsc_us() + FAT_US
	asking: for !nugget.has_ended(g_fat) {
		thread.raise(&g_fat_asked)
		if !thread.wait(&g_fat_answered, end) || nugget.has_ended(g_fat) {
			break
		}
		#partial switch intrinsics.atomic_load(&s.step) {
		case .Done: return true
		case .Disk: s.disk_ok = b32(fat_disk_read(s.disk_first, s.disk_blocks, s.disk_into))
		case:       break asking
		}
	}
	// A new one, as the next answer of this one could be to an old question.
	nugget.stop(g_fat)
	g_fat_asked, g_fat_answered = {}, {}
	nugget.restart(g_fat)
	screen.out_puts("The FAT32 nugget failed and was started again\n")
	return false
}

fat_disk_read :: proc "contextless" (first: u64, blocks, into: u32) -> bool {
	p := g_fat_partition
	dev := &block.g_devs[p.disk]
	size := p.last_block - p.first_block + 1
	if first >= size || u64(blocks) > size - first || into % 512 != 0 ||
	   u64(into) + u64(blocks) * u64(dev.block_size) > fat_shared.DATA_BYTES {
		return false
	}
	return block.read(dev, p.first_block + first, blocks, &g_fat_shared.data.bytes[into])
}

// Opens what `<partition> [path]` names. A space would split the path, so '*', which no FAT name
// may hold, is typed for it.
path_open :: proc "contextless" (args: []string) -> bool {
	partition, number_ok := parse_u64(args[0], 10)
	if !number_ok || partition >= u64(len(block.g_partitions)) {
		screen.out_puts("No such partition\n")
		return false
	}
	g_fat_partition = &block.g_partitions[partition]
	s := g_fat_shared
	s.block_size = block.g_devs[g_fat_partition.disk].block_size
	s.blocks = g_fat_partition.last_block - g_fat_partition.first_block + 1
	length := copy(s.path[:], args[1]) if len(args) > 1 else 0
	s.path_count = u32(length)
	for &c in s.path[:length] {
		if c == '*' {
			c = ' '
		}
	}
	if !fat_ask(.Open) {
		return false
	}
	switch s.error {
	case .None:      return true
	case .No_Volume: screen.out_puts("No FAT32 volume there\n")
	case .Not_Found: screen.out_puts("Not found\n")
	case .Broken:    screen.out_puts("The volume is damaged or the disk failed\n")
	}
	return false
}

monitor_ls :: proc "contextless" (args: []string) {
	if len(args) < 1 || len(args) > 2 {
		screen.out_puts("Usage: ls <partition> [path], with * for a space\n")
		return
	}
	if !path_open(args) {
		return
	}
	s := g_fat_shared
	if !s.is_directory {
		screen.out_puts("Not a directory\n")
		return
	}
	for fat_ask(.Next) {
		if s.error != .None {
			if s.error != .Not_Found {
				screen.out_puts("The directory is damaged or the disk failed\n")
			}
			return
		}
		screen.out_puts("  ")
		if s.is_directory {
			screen.out_puts("dir")
		} else {
			screen.out_put_u64(u64(s.size))
		}
		screen.out_puts("  ")
		for c in s.name[:min(s.name_count, len(s.name))] {
			screen.out_putc(c if c >= 0x20 && c <= 0x7E else '?')
		}
		screen.out_putc('\n')
	}
}

monitor_cat :: proc "contextless" (args: []string) {
	if len(args) != 2 {
		screen.out_puts("Usage: cat <partition> <path>, with * for a space\n")
		return
	}
	if !path_open(args) {
		return
	}
	s := g_fat_shared
	if s.is_directory {
		screen.out_puts("That is a directory\n")
		return
	}
	size := s.size
	s.offset, s.count = 0, CAT_BYTES_MOST
	if !fat_ask(.Read) {
		return
	}
	last := u8('\n')
	for c in s.data.bytes[:min(s.count, CAT_BYTES_MOST)] {
		if c == '\r' { // of a CR LF
			continue
		}
		last = c if c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E) else '.'
		screen.out_putc(last)
	}
	if s.error != .None {
		screen.out_puts("\nRead failed: the file is damaged or the disk failed\n")
	} else if last != '\n' {
		screen.out_putc('\n')
	}
	if s.error == .None && size > CAT_BYTES_MOST {
		screen.out_puts("(stopped at 64 KiB)\n")
	}
}
