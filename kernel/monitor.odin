/*
The debug monitor: a prompt on the screen and COM1 for looking inside the
running kernel. Not a shell: no pipes, variables or programs.
*/
package kernel

import "arch"
import "base"
import "interrupt"
import "line"
import "thread"
import "acpi"
import "memory"
import "pci"
import "block"
import "screen"
import "../nuggets/keys"
import "../nuggets/window"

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
	{"irq",      "                     count the interrupts",                               monitor_irq},
	{"events",   "                  print input events until Escape",                       monitor_events},
	{"threads",  "                 list the threads",                                    monitor_threads},
	{"mem",      "                     print physical memory use",                          monitor_mem},
	{"pci",      "                     list PCI devices",                                   monitor_pci},
	{"disks",    "                   list block devices",                                   monitor_disks},
	{"parts",    "                   list partitions",                                     monitor_parts},
	{"ls",       " <partition> [path]   list a directory on FAT32 or exFAT",                monitor_ls},
	{"cat",      " <partition> <path>  print a file as text",                               monitor_cat},
	{"edit",     " <partition> <path>  edit a text file in a window",                      monitor_edit},
	{"net",      "                     describe the network",                               monitor_net},
	{"ping",     " <host>             ask a host for four echoes",                         monitor_ping},
	{"wget",     " <url> [<p> <path>] print a page, or save it to a partition",            monitor_wget},
	{"sector",   " <disk> <lba>     dump one sector",                                       monitor_sector},
	{"peek",     " <address> [n]      dump memory, address in hex",                         monitor_peek},
	{"tone",     "                    play a note for a second",                          monitor_tone},
	{"reboot",   "                  reset the machine",                                     monitor_reboot},
	{"halt",     "                    power off",                                           monitor_halt},
}

g_typing: keys.State
g_line: line.Editor

monitor_run :: proc "contextless" () -> ! {
	for {
		monitor_prompt()
		line.begin(&g_line)
		screen.con_flush()
		result := monitor_line()
		screen.con_set_color(screen.COL_LTGRAY, screen.COL_BLACK)
		screen.out_puts("\n" if result == .Done else "^C\n")
		if result == .Done {
			monitor_execute(line.text(&g_line))
		}
	}
}

monitor_prompt :: proc "contextless" () {
	screen.con_set_color(screen.COL_LTGREEN, screen.COL_BLACK)
	screen.out_puts("ragnarok> ")
	screen.con_set_color(screen.COL_WHITE, screen.COL_BLACK)
}

monitor_line :: proc "contextless" () -> line.Result {
	for {
		result := line.edit(&g_line, monitor_key())
		if result == .Clear {
			base.serial_puts("\x1B[2J\x1B[H") // ECMA-48, 8.3.39 and 8.3.21
			screen.con_clear()
			monitor_prompt()
			line.redraw(&g_line)
		}
		line.draw(&g_line, screen.out_putc)
		if result == .Done || result == .Cancelled {
			return result
		}
		screen.con_flush()
	}
}

monitor_key :: proc "contextless" () -> u8 {
	@(static) terminal: line.Terminal
	for {
		for {
			event := monitor_event() or_break
			if key := monitor_type(event); key != 0 {
				return key
			}
		}
		if key := keys.text_repeat(&g_typing, arch.tsc_us()); key != 0 {
			return key
		}
		for {
			byte := base.serial_poll_char() or_break
			if key := line.terminal_key(&terminal, byte); key != 0 {
				return key
			}
		}
		thread.wait(monitor_signal(), g_typing.repeat_us)
	}
}

monitor_type :: proc "contextless" (event: window.Event) -> u8 {
	if event.kind == .Blur {
		g_typing.modifiers, g_typing.held, g_typing.repeat_us = 0, 0, 0
	}
	return keys.text(&g_typing, event.code, event.down, arch.tsc_us()) if event.kind == .Key else 0
}

monitor_execute :: proc "contextless" (typed: string) {
	words: [MONITOR_ARGS_MOST]string
	count, start := 0, 0
	for i in 0 ..= len(typed) {
		if i < len(typed) && typed[i] != ' ' {continue}
		if i > start {
			if count == len(words) {
				screen.out_puts("Too many arguments\n")
				return
			}
			words[count] = typed[start:i]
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
	screen.out_puts("Unknown command: ")
	screen.out_puts(words[0])
	screen.out_puts(" (try 'help')\n")
}

monitor_help :: proc "contextless" (_: []string) {
	for command in monitor_commands {
		screen.out_puts("  ")
		screen.out_puts(command.name)
		screen.out_puts(command.usage)
		screen.out_putc('\n')
	}
}

monitor_log :: proc "contextless" (_: []string) {
	base.log_read(screen.out_putc)
}

monitor_irq :: proc "contextless" (_: []string) {
	for vector, number in interrupt.g_vectors {
		count := u64(0)
		for core in interrupt.g_counts {
			count += core[number]
		}
		if vector.name == "" && count == 0 {
			continue
		}
		screen.out_puts("  ")
		screen.out_put_digits(u64(number), 2)
		screen.out_puts("  ")
		screen.out_put_u64(count)
		screen.out_puts("  ")
		screen.out_puts(vector.name if vector.name != "" else "(nobody's)")
		screen.out_putc('\n')
	}
}

monitor_events :: proc "contextless" (_: []string) {
	for {
		for {
			e := monitor_event() or_break
			monitor_type(e) // so that it misses no release
			switch e.kind {
			case .Key:
				screen.out_puts("key ")
				screen.out_put_digits(u64(e.code), 2)
				screen.out_puts(" down\n" if e.down else " up\n")
				if e.code == 0x29 && !e.down {
					return
				}
			case .Button:
				screen.out_puts("button ")
				screen.out_put_u64(u64(e.code))
				screen.out_puts(" down\n" if e.down else " up\n")
			case .Motion:
				screen.out_puts("motion ")
				put_signed(e.x)
				screen.out_putc(' ')
				put_signed(e.y)
				screen.out_putc('\n')
			case .Wheel:
				screen.out_puts("wheel ")
				put_signed(e.y)
				screen.out_putc('\n')
			case .Blur:  screen.out_puts("blur\n")
			case .Close: screen.out_puts("close\n")
			case .None:
			}
			screen.con_flush()
		}
		if ch, ok := base.serial_poll_char(); ok && ch == 0x1B {
			return
		}
		thread.wait(monitor_signal())
	}
}

put_signed :: proc "contextless" (value: i16) {
	if value < 0 {
		screen.out_putc('-')
	}
	screen.out_put_u64(u64(abs(i32(value))))
}

monitor_threads :: proc "contextless" (_: []string) {
	for number := 1; ; number += 1 {
		t := thread.info(number) or_break
		screen.out_puts("  core ")
		screen.out_put_u64(u64(t.core))
		@(static, rodata) states := [thread.State]string{.None = "  off      ", .Ready = "  ready    ", .Running = "  running  ", .Waiting = "  waiting  ", .Ended = "  ended    "}
		screen.out_puts(states[t.state])
		screen.out_puts(t.name)
		screen.out_puts("  ")
		screen.out_put_u64(t.ran_us / 1000)
		screen.out_puts(" ms\n")
	}
}

monitor_mem :: proc "contextless" (_: []string) {
	screen.out_puts("boot arena: ")
	screen.out_put_u64(u64(memory.g_boot_arena.used) / 1024)
	screen.out_puts(" KiB used of ")
	screen.out_put_u64(u64(len(memory.g_boot_arena.memory)) / 1024)
	screen.out_puts(" KiB; machine: ")
	screen.out_put_u64(memory.g_bytes / (1024 * 1024))
	screen.out_puts(" MiB\n")
}

device_kind :: proc "contextless" (d: ^pci.Device) -> string {
	if d.class == 0x01 && d.subclass == 0x01 { return "IDE Storage" }
	if d.class == 0x01 && d.subclass == 0x06 && d.progif == 0x01 { return "AHCI SATA" }
	if d.class == 0x01 && d.subclass == 0x08 && d.progif == 0x02 { return "NVMe SSD" }
	if d.class == 0x02 && d.subclass == 0x00 { return "Ethernet" }
	if d.class == 0x03 && d.subclass == 0x00 { return "VGA Display" }
	if d.class == 0x04 && d.subclass == 0x03 { return "HD Audio" }
	if d.class == 0x06 && d.subclass == 0x00 { return "Host Bridge" }
	if d.class == 0x06 && d.subclass == 0x01 { return "ISA Bridge" }
	if d.class == 0x06 && d.subclass == 0x04 { return "PCI Bridge" }
	if d.class == 0x06 && d.subclass == 0x80 { return "Bridge" }
	if d.class == 0x0C && d.subclass == 0x03 && d.progif == 0x30 { return "xHCI USB3" }
	if d.class == 0x0C && d.subclass == 0x03 && d.progif == 0x20 { return "EHCI USB2" }
	if d.class == 0x0C && d.subclass == 0x03 && d.progif == 0x00 { return "UHCI USB1" }
	if d.class == 0x0C && d.subclass == 0x05 { return "SMBus" }
	return "Device"
}

monitor_pci :: proc "contextless" (_: []string) {
	screen.out_puts("PCI devices (")
	screen.out_put_u64(u64(pci.g_count))
	screen.out_puts(" found):\n")
	for i := 0; i < pci.g_count; i += 1 {
		d := &pci.g_devs[i]
		screen.out_puts("  ")
		screen.out_put_digits(u64(d.bus), 2)
		screen.out_putc(':')
		screen.out_put_digits(u64(d.slot), 2)
		screen.out_putc('.')
		screen.out_putc(u8('0' + d.func))
		screen.out_puts("  ")
		screen.out_put_digits(u64(d.vendor_id), 4)
		screen.out_putc(':')
		screen.out_put_digits(u64(d.device_id), 4)
		screen.out_puts("  cls=")
		screen.out_put_digits(u64(d.class), 2)
		screen.out_putc('/')
		screen.out_put_digits(u64(d.subclass), 2)
		screen.out_putc('/')
		screen.out_put_digits(u64(d.progif), 2)
		screen.out_puts("  ")
		screen.out_puts(device_kind(d))
		screen.out_puts("\n")
	}
}

monitor_disks :: proc "contextless" (_: []string) {
	for i in u64(0) ..< block.DISKS_MOST {
		_, d := block.disk_at(i) or_continue
		mib := (d.total_blocks * u64(d.block_size)) / (1024 * 1024)
		screen.out_puts("  [")
		screen.out_put_u64(i)
		screen.out_puts("] ")
		screen.out_puts(d.name)
		screen.out_puts("  ")
		screen.out_put_u64(d.total_blocks)
		screen.out_puts(" x ")
		screen.out_put_u64(u64(d.block_size))
		screen.out_puts("B  (")
		screen.out_put_u64(mib)
		screen.out_puts(" MiB)\n")
	}
}

monitor_parts :: proc "contextless" (_: []string) {
	for number in u64(0) ..< block.PARTITIONS_MOST {
		p := block.partition_at(number) or_continue
		screen.out_puts("  ["); screen.out_put_u64(number)
		screen.out_puts("] disk ")
		screen.out_put_u64(u64(p.disk.row))
		screen.out_puts("  block ")
		screen.out_put_u64(p.first_block)
		screen.out_puts("  ")
		screen.out_put_u64((p.last_block - p.first_block + 1) / u64((1 << 20) / p.block_size))
		screen.out_puts(" MiB  ")
		for c in p.name {
			if c == 0 {break}
			screen.out_putc(c)
		}
		screen.out_putc('\n')
	}
}

monitor_sector :: proc "contextless" (args: []string) {
	@(static) sector: [4096]u8
	if len(args) != 2 {
		screen.out_puts("Usage: sector <disk> <lba>\n")
		return
	}
	disk, disk_ok := parse_u64(args[0], 10)
	lba, lba_ok := parse_u64(args[1], 10)
	handle, dev, there := block.disk_at(disk)
	if !disk_ok || !lba_ok || !there || lba >= dev.total_blocks {
		screen.out_puts("No such sector\n")
		return
	}
	if !block.read(handle, lba, 1, &sector) {
		screen.out_puts("Read failed\n")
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
		screen.out_puts("Usage: peek <address> [n], n at most 512\n")
		return
	}
	if !memory.is_mapped(address, count) {
		screen.out_puts("Nothing is mapped there\n")
		return
	}
	print_hex_dump(([^]u8)(uintptr(address))[:count], address)
}

monitor_reboot :: proc "contextless" (_: []string) {
	arch.reboot()
}

monitor_halt :: proc "contextless" (_: []string) {
	screen.out_puts("Powering off\n")
	screen.con_flush()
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
		screen.out_put_hex(address + u64(off))
		screen.out_puts(": ")
		for i in 0 ..< 16 {
			if i < len(row) {
				screen.out_put_digits(u64(row[i]), 2)
				screen.out_putc(' ')
			} else {
				screen.out_puts("   ")
			}
		}
		screen.out_putc('|')
		for c in row {
			screen.out_putc(c if c >= 0x20 && c <= 0x7E else '.')
		}
		screen.out_puts("|\n")
	}
}
