/*
The debug monitor: a prompt on the screen and COM1 for looking inside the
running kernel. Not a shell: no pipes, variables or programs.
*/
package kernel

import "arch"
import "base"
import "acpi"
import "memory"

MONITOR_LINE_MOST :: 64 // with the prompt, one screen row
MONITOR_ARGS_MOST :: 4
PEEK_BYTES_MOST   :: 512

Monitor_Command :: struct {
	name:  string,
	usage: string,
	run:   proc "contextless" (args: []string),
}

monitor_commands := [?]Monitor_Command{
	{"help",     "                    list the commands",                                   monitor_help},
	{"log",      "                     print the kernel log",                               monitor_log},
	{"mem",      "                     print physical memory use",                          monitor_mem},
	{"pci",      "                     list PCI devices",                                   monitor_pci},
	{"disks",    "                   list block devices",                                   monitor_disks},
	{"sector",   " <disk> <lba>     dump one sector",                                       monitor_sector},
	{"peek",     " <address> [n]      dump memory, address in hex",                         monitor_peek},
	{"reboot",   "                  reset the machine",                                     monitor_reboot},
	{"halt",     "                    power off",                                           monitor_halt},
}

monitor_run :: proc "contextless" () -> ! {
	line: [MONITOR_LINE_MOST]u8
	for {
		con_set_color(COL_LTGREEN, COL_BLACK)
		out_puts("ragnarok> ")
		con_set_color(COL_WHITE, COL_BLACK)
		con_flush()
		n := monitor_read_line(line[:])
		con_set_color(COL_LTGRAY, COL_BLACK)
		monitor_execute(string(line[:n]))
	}
}

monitor_read_line :: proc "contextless" (line: []u8) -> (n: int) {
	for {
		switch c := input_getc(); c {
		case '\r', '\n':
			out_putc('\n')
			return
		case 0x08, 0x7F:
			if n == 0 {continue}
			n -= 1
			out_puts("\b \b")
		case 0x20 ..= 0x7E:
			if n == len(line) {continue}
			line[n] = c
			n += 1
			out_putc(c)
		}
		con_flush()
	}
}

monitor_execute :: proc "contextless" (line: string) {
	words: [MONITOR_ARGS_MOST]string
	count, start := 0, 0
	for i in 0 ..= len(line) {
		if i < len(line) && line[i] != ' ' {continue}
		if i > start {
			if count == len(words) {
				out_puts("Too many arguments\n")
				return
			}
			words[count] = line[start:i]
			count += 1
		}
		start = i + 1
	}
	if count == 0 {return}
	for command in monitor_commands {
		if command.name == words[0] {
			command.run(words[1:count])
			return
		}
	}
	out_puts("Unknown command: ")
	out_puts(words[0])
	out_puts(" (try 'help')\n")
}

monitor_help :: proc "contextless" (_: []string) {
	for command in monitor_commands {
		out_puts("  ")
		out_puts(command.name)
		out_puts(command.usage)
		out_putc('\n')
	}
}

monitor_log :: proc "contextless" (_: []string) {
	base.log_read(out_putc)
}

monitor_mem :: proc "contextless" (_: []string) {
	out_puts("boot arena: ")
	out_put_u64(u64(memory.g_boot_arena.used) / 1024)
	out_puts(" KiB used of ")
	out_put_u64(u64(len(memory.g_boot_arena.memory)) / 1024)
	out_puts(" KiB; machine: ")
	out_put_u64(memory.g_bytes / (1024 * 1024))
	out_puts(" MiB\n")
}

monitor_pci :: proc "contextless" (_: []string) {
	pci_print_devices()
}

monitor_disks :: proc "contextless" (_: []string) {
	block_print_devices()
}

monitor_sector :: proc "contextless" (args: []string) {
	@(static) sector: [4096]u8
	if len(args) != 2 {
		out_puts("Usage: sector <disk> <lba>\n")
		return
	}
	disk, disk_ok := parse_u64(args[0], 10)
	lba, lba_ok := parse_u64(args[1], 10)
	if !disk_ok || !lba_ok || disk >= u64(g_block_count) || lba >= g_block_devs[disk].total_blocks {
		out_puts("No such sector\n")
		return
	}
	dev := &g_block_devs[disk]
	if !block_read(dev, lba, 1, &sector) {
		out_puts("Read failed\n")
		return
	}
	print_hex_dump(sector[:dev.block_size], 0)
}

monitor_peek :: proc "contextless" (args: []string) {
	address, count := u64(0), u64(64)
	ok := len(args) == 1 || len(args) == 2
	if ok {address, ok = parse_u64(args[0], 16)}
	if ok && len(args) == 2 {count, ok = parse_u64(args[1], 10)}
	if !ok || address == 0 || count > PEEK_BYTES_MOST {
		out_puts("Usage: peek <address> [n], n at most 512\n")
		return
	}
	print_hex_dump(([^]u8)(uintptr(address))[:count], address)
}

monitor_reboot :: proc "contextless" (_: []string) {
	arch.reboot()
}

monitor_halt :: proc "contextless" (_: []string) {
	out_puts("Powering off\n")
	con_flush()
	acpi.poweroff()
}

parse_u64 :: proc "contextless" (s: string, base: u64) -> (value: u64, ok: bool) {
	digits := s
	if base == 16 && len(s) > 2 && s[:2] == "0x" {
		digits = s[2:]
	}
	if len(digits) == 0 || len(digits) > 16 {return}
	for i in 0 ..< len(digits) {
		digit: u64
		switch c := digits[i]; c {
		case '0' ..= '9': digit = u64(c - '0')
		case 'a' ..= 'f': digit = u64(c - 'a') + 10
		case 'A' ..= 'F': digit = u64(c - 'A') + 10
		case: return
		}
		if digit >= base {return}
		value = value * base + digit
	}
	return value, true
}

print_hex_dump :: proc "contextless" (data: []u8, address: u64) {
	for off := 0; off < len(data); off += 16 {
		row := data[off:min(off + 16, len(data))]
		out_put_hex(address + u64(off))
		out_puts(": ")
		for i in 0 ..< 16 {
			if i < len(row) {
				out_put_digits(u64(row[i]), 2)
				out_putc(' ')
			} else {
				out_puts("   ")
			}
		}
		out_putc('|')
		for c in row {
			out_putc(c if c >= 0x20 && c <= 0x7E else '.')
		}
		out_puts("|\n")
	}
}
