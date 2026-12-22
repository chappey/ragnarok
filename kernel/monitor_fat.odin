package kernel

import "block"
import "fat"
import "line"
import "screen"

CAT_BYTES_MOST :: 64 * 1024

// Opens what `<partition> [path]` names. A space would split the path, so '*', which no FAT name
// may hold, is typed for it.
path_open :: proc "contextless" (args: []string) -> (file: fat.File, ok: bool) {
	partition, number_ok := parse_u64(args[0], 10)
	if !number_ok || partition >= u64(len(block.g_partitions)) {
		screen.out_puts("No such partition\n")
		return
	}
	path: [line.BYTES_MOST]u8
	length := copy(path[:], args[1]) if len(args) > 1 else 0
	for &c in path[:length] {
		if c == '*' {
			c = ' '
		}
	}
	error: fat.Open_Error
	file, error = fat.open(int(partition), string(path[:length]))
	switch error {
	case .None:      return file, true
	case .No_Volume: screen.out_puts("No FAT32 volume there\n")
	case .Not_Found: screen.out_puts("Not found\n")
	case .Broken:    screen.out_puts("The volume is damaged or the disk failed\n")
	}
	return
}

monitor_ls :: proc "contextless" (args: []string) {
	if len(args) < 1 || len(args) > 2 {
		screen.out_puts("Usage: ls <partition> [path], with * for a space\n")
		return
	}
	file, ok := path_open(args)
	if !ok {
		return
	}
	d: fat.Dir
	e: fat.Entry
	if !fat.dir_open(&d, file) {
		screen.out_puts("Not a directory\n")
		return
	}
	for fat.dir_next(&d, &e) {
		screen.out_puts("  ")
		if e.file.is_directory {
			screen.out_puts("dir")
		} else {
			screen.out_put_u64(u64(e.file.size))
		}
		screen.out_puts("  ")
		screen.out_puts(fat.entry_name(&e))
		screen.out_putc('\n')
	}
	if d.failed {
		screen.out_puts("The directory is damaged or the disk failed\n")
	}
}

monitor_cat :: proc "contextless" (args: []string) {
	if len(args) != 2 {
		screen.out_puts("Usage: cat <partition> <path>, with * for a space\n")
		return
	}
	file, found := path_open(args)
	if !found {
		return
	}
	if file.is_directory {
		screen.out_puts("That is a directory\n")
		return
	}
	@(static) buffer: [4096]u8
	offset := u64(0)
	last := u8('\n')
	for offset < CAT_BYTES_MOST {
		count, ok := fat.read(&file, offset, buffer[:])
		for c in buffer[:count] {
			if c == '\r' { // of a CR LF
				continue
			}
			last = c if c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E) else '.'
			screen.out_putc(last)
		}
		offset += u64(count)
		if !ok {
			screen.out_puts("\nRead failed: the file is damaged or the disk failed")
			last = 0
		}
		if !ok || count == 0 {
			break
		}
	}
	if last != '\n' {
		screen.out_putc('\n')
	}
	if u64(file.size) > CAT_BYTES_MOST && offset == CAT_BYTES_MOST {
		screen.out_puts("(stopped at 64 KiB)\n")
	}
}
