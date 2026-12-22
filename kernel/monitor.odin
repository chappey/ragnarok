/*
The debug monitor: a prompt on the screen and COM1 for looking inside the
running kernel and working with files. | and > join its commands with the tools,
and that is all: no variables, conditions or scripts.
*/
package kernel

import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"
import "kernel:line"
import "kernel:thread"
import "kernel:acpi"
import "kernel:memory"
import "kernel:pci"
import "kernel:block"
import "kernel:display"
import "../nuggets/keys"
import tools "../nuggets/tools/shared"
import "../nuggets/window"

PEEK_BYTES_MOST :: 512

Monitor_Command :: struct {
	name:        string,
	args:        string,
	about:       string,
	least, most: int, // how many arguments
	files:       bool, // uses the nuggets that read volumes
	run:         proc "contextless" (args: []string),
}

monitor_commands := [?]Monitor_Command {
	{"help",    "",                 "list commands and tools",                0, 0, false, monitor_help},
	{"ls",      "[-r] [path...]",   "list folders, -r with all in them",      0, WORDS_MOST, true, monitor_ls},
	{"cd",      "[folder]",         "go to a folder, or tell the current one", 0, 1, true, monitor_cd},
	{"cat",     "<path...>",        "print files",                            1, WORDS_MOST, true, monitor_cat},
	{"cp",      "<path...> <to>",   "copy files",                             2, WORDS_MOST, true, monitor_cp},
	{"mv",      "<path...> <to>",   "rename or move files",                   2, WORDS_MOST, true, monitor_mv},
	{"rm",      "<path...>",        "remove files and empty folders",         1, WORDS_MOST, true, monitor_rm},
	{"mkdir",   "<path...>",        "make folders",                           1, WORDS_MOST, true, monitor_mkdir},
	{"edit",    "<path>",           "edit a text file in a window",           1, 1, true, monitor_edit},
	{"net",     "",                 "describe the network",                   0, 0, false, monitor_net},
	{"ping",    "<host>",           "ask a host for four echoes",             1, 1, false, monitor_ping},
	{"wget",    "<url>",            "get a page",                             1, 1, false, monitor_wget},
	{"tone",    "",                 "play a note for a second",               0, 0, false, monitor_tone},
	{"log",     "",                 "print the kernel log",                   0, 0, false, monitor_log},
	{"irq",     "",                 "count the interrupts",                   0, 0, false, monitor_irq},
	{"events",  "",                 "print input events until Escape",        0, 0, false, monitor_events},
	{"threads", "",                 "list the threads",                       0, 0, false, monitor_threads},
	{"mem",     "",                 "print physical memory use",              0, 0, false, monitor_mem},
	{"pci",     "",                 "list PCI devices",                       0, 0, false, monitor_pci},
	{"disks",   "",                 "list block devices",                     0, 0, false, monitor_disks},
	{"parts",   "",                 "list partitions",                        0, 0, false, monitor_parts},
	{"sector",  "<disk> <lba>",     "dump one sector",                        2, 2, false, monitor_sector},
	{"peek",    "<address> [n]",    "dump memory, address in hex, n to 512",  1, 2, false, monitor_peek},
	{"reboot",  "",                 "reset the machine",                      0, 0, false, monitor_reboot},
	{"halt",    "",                 "power off",                              0, 0, false, monitor_halt},
}

g_typing: keys.State
g_line: line.Editor

monitor_run :: proc "contextless" () -> ! {
	folder_start()
	for {
		monitor_prompt()
		line.begin(&g_line)
		display.con_flush()
		result := monitor_line()
		display.con_set_color(display.COL_LTGRAY, display.COL_BLACK)
		display.out_puts("\n" if result == .Done else "^C\n")
		if result == .Done {
			monitor_execute(line.text(&g_line))
		}
	}
}

monitor_prompt :: proc "contextless" () {
	display.con_set_color(display.COL_LTGREEN, display.COL_BLACK)
	display.out_puts("ragnarok> ")
	display.con_set_color(display.COL_WHITE, display.COL_BLACK)
}

monitor_line :: proc "contextless" () -> line.Result {
	for {
		result := line.edit(&g_line, monitor_key())
		if result == .Clear {
			klib.serial_puts("\x1B[2J\x1B[H") // ECMA-48, 8.3.39 and 8.3.21
			display.con_clear()
			monitor_prompt()
			line.redraw(&g_line)
		}
		line.draw(&g_line, display.out_putc)
		if result == .Done || result == .Cancelled {
			return result
		}
		display.con_flush()
	}
}

monitor_key :: proc "contextless" () -> u8 {
	if g_ahead_count > 0 {
		key := g_ahead[0]
		g_ahead_count -= 1
		copy(g_ahead[:], g_ahead[1:])
		return key
	}
	for {
		if key := key_poll(); key != 0 {
			return key
		}
		thread.wait(monitor_signal(), g_typing.repeat_us)
	}
}

// The next key that was typed, or 0.
key_poll :: proc "contextless" () -> u8 {
	@(static) terminal: line.Terminal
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
		byte := klib.serial_poll_char() or_break
		if key := line.terminal_key(&terminal, byte); key != 0 {
			return key
		}
	}
	return 0
}

monitor_type :: proc "contextless" (event: window.Event) -> u8 {
	if event.kind == .Blur {
		g_typing.modifiers, g_typing.held, g_typing.repeat_us = 0, 0, 0
	}
	return keys.text(&g_typing, event.code, event.down, arch.tsc_us()) if event.kind == .Key else 0
}

monitor_help :: proc "contextless" (_: []string) {
	row :: proc "contextless" (name, args, about: string) {
		display.out_puts("  ")
		display.out_puts(name)
		display.out_putc(' ')
		display.out_puts(args)
		for _ in len(name) + len(args) ..< 28 {
			display.out_putc(' ')
		}
		display.out_puts("  ")
		display.out_puts(about)
		display.out_putc('\n')
	}
	for command in monitor_commands {
		row(command.name, command.args, command.about)
	}
	display.out_puts("Tools, for files or behind a command and |. With > and a path, a line saves what it prints:\n")
	for tool in tools.tools {
		row(tool.name, tool.args, tool.about)
	}
}

monitor_log :: proc "contextless" (_: []string) {
	klib.log_read(display.out_putc)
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
		display.out_puts("  ")
		display.out_put_digits(u64(number), 2)
		display.out_puts("  ")
		display.out_put_u64(count)
		display.out_puts("  ")
		display.out_puts(vector.name if vector.name != "" else "(nobody's)")
		display.out_putc('\n')
	}
}

monitor_events :: proc "contextless" (_: []string) {
	for {
		for {
			e := monitor_event() or_break
			monitor_type(e) // so that it misses no release
			switch e.kind {
			case .Key:
				display.out_puts("key ")
				display.out_put_digits(u64(e.code), 2)
				display.out_puts(" down\n" if e.down else " up\n")
				if e.code == 0x29 && !e.down {
					return
				}
			case .Button:
				display.out_puts("button ")
				display.out_put_u64(u64(e.code))
				display.out_puts(" down\n" if e.down else " up\n")
			case .Motion:
				display.out_puts("motion ")
				put_signed(e.x)
				display.out_putc(' ')
				put_signed(e.y)
				display.out_putc('\n')
			case .Wheel:
				display.out_puts("wheel ")
				put_signed(e.y)
				display.out_putc('\n')
			case .Blur:  display.out_puts("blur\n")
			case .Close: display.out_puts("close\n")
			case .None:
			}
			display.con_flush()
		}
		if ch, ok := klib.serial_poll_char(); ok && ch == 0x1B {
			return
		}
		thread.wait(monitor_signal())
	}
}

put_signed :: proc "contextless" (value: i16) {
	if value < 0 {
		display.out_putc('-')
	}
	display.out_put_u64(u64(abs(i32(value))))
}

monitor_threads :: proc "contextless" (_: []string) {
	for number := 1; ; number += 1 {
		t := thread.info(number) or_break
		if t.state == .None {
			continue
		}
		display.out_puts("  core ")
		display.out_put_u64(u64(t.core))
		@(static, rodata) states := [thread.State]string{.None = "  off      ", .Ready = "  ready    ", .Running = "  running  ", .Waiting = "  waiting  "}
		display.out_puts(states[t.state])
		display.out_puts(t.name)
		display.out_puts("  ")
		display.out_put_u64(t.ran_us / 1000)
		display.out_puts(" ms\n")
	}
}

monitor_mem :: proc "contextless" (_: []string) {
	display.out_puts("boot arena: ")
	display.out_put_u64(u64(memory.g_boot_arena.used) / 1024)
	display.out_puts(" KiB; free: ")
	display.out_put_u64(memory.g_pages_free * memory.PAGE_SIZE / 1024)
	display.out_puts(" KiB of ")
	display.out_put_u64(memory.g_pages_all * memory.PAGE_SIZE / (1024 * 1024))
	display.out_puts(" MiB\n")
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
	display.out_puts("PCI devices (")
	display.out_put_u64(u64(pci.g_count))
	display.out_puts(" found):\n")
	for i := 0; i < pci.g_count; i += 1 {
		d := &pci.g_devs[i]
		display.out_puts("  ")
		display.out_put_digits(u64(d.bus), 2)
		display.out_putc(':')
		display.out_put_digits(u64(d.slot), 2)
		display.out_putc('.')
		display.out_putc(u8('0' + d.func))
		display.out_puts("  ")
		display.out_put_digits(u64(d.vendor_id), 4)
		display.out_putc(':')
		display.out_put_digits(u64(d.device_id), 4)
		display.out_puts("  cls=")
		display.out_put_digits(u64(d.class), 2)
		display.out_putc('/')
		display.out_put_digits(u64(d.subclass), 2)
		display.out_putc('/')
		display.out_put_digits(u64(d.progif), 2)
		display.out_puts("  ")
		display.out_puts(device_kind(d))
		display.out_puts("\n")
	}
}

monitor_disks :: proc "contextless" (_: []string) {
	for i in u64(0) ..< block.DISKS_MOST {
		_, d := block.disk_at(i) or_continue
		mib := (d.total_blocks * u64(d.block_size)) / (1024 * 1024)
		display.out_puts("  [")
		display.out_put_u64(i)
		display.out_puts("] ")
		display.out_puts(d.name)
		display.out_puts("  ")
		display.out_put_u64(d.total_blocks)
		display.out_puts(" x ")
		display.out_put_u64(u64(d.block_size))
		display.out_puts("B  (")
		display.out_put_u64(mib)
		display.out_puts(" MiB)\n")
	}
}

monitor_parts :: proc "contextless" (_: []string) {
	for number in u64(0) ..< block.PARTITIONS_MOST {
		p := block.partition_at(number) or_continue
		display.out_puts("  ["); display.out_put_u64(number)
		display.out_puts("] disk ")
		display.out_put_u64(u64(p.disk.row))
		display.out_puts("  block ")
		display.out_put_u64(p.first_block)
		display.out_puts("  ")
		display.out_put_u64((p.last_block - p.first_block + 1) / u64((1 << 20) / p.block_size))
		display.out_puts(" MiB  ")
		for c in p.name {
			if c == 0 {break}
			display.out_putc(c)
		}
		display.out_putc('\n')
	}
}

monitor_sector :: proc "contextless" (args: []string) {
	@(static) sector: [4096]u8
	disk, disk_ok := parse_u64(args[0], 10)
	lba, lba_ok := parse_u64(args[1], 10)
	handle, dev, there := block.disk_at(disk)
	if !disk_ok || !lba_ok || !there || lba >= dev.total_blocks {
		complain("No such sector\n")
		return
	}
	if !block.read(handle, lba, 1, &sector) {
		complain("Read failed\n")
		return
	}
	print_hex_dump(sector[:dev.block_size], 0)
}

monitor_peek :: proc "contextless" (args: []string) {
	address, count := u64(0), u64(64)
	ok: bool
	address, ok = parse_u64(args[0], 16)
	if ok && len(args) == 2 {count, ok = parse_u64(args[1], 10)}
	if !ok || address == 0 || count > PEEK_BYTES_MOST {
		complain("No such address, or more than 512 bytes\n")
		return
	}
	if !memory.is_mapped(address, count) {
		complain("Nothing is mapped there\n")
		return
	}
	print_hex_dump(([^]u8)(uintptr(address))[:count], address)
}

monitor_reboot :: proc "contextless" (_: []string) {
	arch.reboot()
}

monitor_halt :: proc "contextless" (_: []string) {
	display.out_puts("Powering off\n")
	display.con_flush()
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
		display.out_put_hex(address + u64(off))
		display.out_puts(": ")
		for i in 0 ..< 16 {
			if i < len(row) {
				display.out_put_digits(u64(row[i]), 2)
				display.out_putc(' ')
			} else {
				display.out_puts("   ")
			}
		}
		display.out_putc('|')
		for c in row {
			display.out_putc(c if c >= 0x20 && c <= 0x7E else '.')
		}
		display.out_puts("|\n")
	}
}
