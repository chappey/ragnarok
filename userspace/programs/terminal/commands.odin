package terminal

import "base:intrinsics"
import "lib:proto"
import "lib:sys"

Command :: struct {
	name:        string,
	args:        string,
	about:       string,
	least, most: int, // how many arguments
	run:         proc "contextless" (args: []string),
}

g_commands := [?]Command {
	{"help",    "",                 "list commands and tools",                 0, 0, command_help},
	{"ls",      "[-r] [path...]",   "list folders, -r with all in them",       0, WORDS_MOST, command_ls},
	{"cd",      "[folder]",         "go to a folder, or tell the current one", 0, 1, command_cd},
	{"cat",     "<path...>",        "print files",                             1, WORDS_MOST, command_cat},
	{"cp",      "<path...> <to>",   "copy files",                              2, WORDS_MOST, command_cp},
	{"mv",      "<path...> <to>",   "rename or move files",                    2, WORDS_MOST, command_mv},
	{"rm",      "<path...>",        "remove files and empty folders",          1, WORDS_MOST, command_rm},
	{"mkdir",   "<path...>",        "make folders",                            1, WORDS_MOST, command_mkdir},
	{"edit",    "<path>",           "edit a text file in a window",            1, 1, command_edit},
	{"run",     "[options] <program> [args...]", "start a program in a window: --file <path>", 1, WORDS_MOST, command_run},
	{"",        "",                 "and --dir <path> let it use those, --net, --audio, --telemetry", 0, 0, nil},
	{"",        "",                 "--launch and --clipboard as well: docs/program.md",   0, 0, nil},
	{"wallpaper", "<path>",         "put a PNG picture behind the windows",    1, 1, command_wallpaper},
	{"net",     "[sync [host]]",    "describe the network, or set the clock",  0, 2, command_net},
	{"ping",    "<host>",           "ask a host for four answers",             1, 1, command_ping},
	{"wget",    "<url> [path]",     "get a page, and save it",                 1, 2, command_wget},
	{"play",    "<path>",           "play a WAV file",                         1, 1, command_play},
	{"tone",    "[hertz]",          "play a note for a second",                0, 1, command_tone},
	{"vol",     "<percent>",        "set the volume of everything",            1, 1, command_vol},
	{"log",     "",                 "print the kernel log",                    0, 0, command_log},
	{"irq",     "",                 "count the interrupts",                    0, 0, command_irq},
	{"threads", "",                 "list the threads",                        0, 0, command_threads},
	{"mem",     "",                 "print physical memory use",               0, 0, command_mem},
	{"pci",     "",                 "list PCI devices",                        0, 0, command_pci},
	{"disks",   "",                 "list disks",                              0, 0, command_disks},
	{"parts",   "",                 "list partitions",                         0, 0, command_parts},
	{"reboot",  "",                 "reset the machine",                       0, 0, command_reboot},
	{"halt",    "",                 "power off",                               0, 0, command_halt},
	{"exit",    "",                 "close this terminal",                     0, 0, command_exit},
}

command_help :: proc "contextless" (_: []string) {
	row :: proc "contextless" (name, args, about: string) {
		out_puts("  ", name, " ", args)
		for _ in len(name) + len(args) ..< 28 {
			out_putc(' ')
		}
		out_puts("  ", about, "\n")
	}
	for command in g_commands {
		row(command.name, command.args, command.about)
	}
	out_puts("Tools, for files or behind a command and |. With > and a path, a line saves what it prints:\n")
	for tool in proto.tools {
		row(tool.name, tool.args, tool.about)
	}
}

// -- Programs --

// A path, and not a word that was meant as a command.
is_program :: proc "contextless" (word: string) -> bool {
	return proto.has(word, '/') || proto.has(word, '.') || proto.has(word, ':')
}

// Adds a file or folder to the request to init, by our connection to its volume.
run_path :: proc "contextless" (word: string, folder := false) -> bool {
	@(static) p: Path
	if !path_find(&p, word) {
		return false
	}
	f := files_of(&p)
	return f != nil && (proto.run_give(f, path_text(&p), folder) || error_write("That is too long\n"))
}

run_program :: proc "contextless" (word: string) -> bool {
	return run_path(word) if is_program(word) else proto.run_add(word)
}

run_start :: proc "contextless" () {
	proto.run_end()
	if error := proto.request(.Run); error != .None {
		error_write("It cannot be started: ", proto.fs_error_text(error), "\n")
	}
}

command_edit :: proc "contextless" (args: []string) {
	proto.run_begin({})
	proto.run_add("edit")
	if run_path(args[0]) {
		run_start()
	}
}

command_wallpaper :: proc "contextless" (args: []string) {
	proto.run_begin({.Wallpaper})
	proto.run_add("wallpaper")
	if run_path(args[0]) {
		run_start()
	}
}

// Starts a program with a window. It gets what the options name, and nothing else.
command_run :: proc "contextless" (args: []string) {
	flags: proto.Run_Flags
	at := 0
	options: for ; at < len(args); at += 1 {
		switch args[at] {
		case "--net":       flags += {.Net}
		case "--audio":     flags += {.Audio}
		case "--telemetry": flags += {.Telemetry}
		case "--launch":    flags += {.Launch}
		case "--clipboard": flags += {.Clipboard}
		case "--file", "--dir":
			at += 1 // its path is looked at below
		case:
			break options
		}
	}
	if at >= len(args) {
		error_write("Usage: run [--file path] [--dir path] [--net] [--audio] [--telemetry] [--launch] [--clipboard] <program> [args...]\n")
		return
	}
	proto.run_begin(flags)
	if !run_program(args[at]) {
		return
	}
	for i := 0; i < at; i += 1 {
		if args[i] == "--file" || args[i] == "--dir" {
			i += 1
			if !run_path(args[i], folder = args[i - 1] == "--dir") {
				return
			}
		}
	}
	for arg in args[at + 1:] {
		if !proto.run_add(arg) {
			error_write("That is too long\n")
			return
		}
	}
	run_start()
}

command_exit :: proc "contextless" (_: []string) {
	if proto.g_window == nil {
		error_write("This is the only terminal at COM1\n")
		return
	}
	proto.exit()
}

command_reboot :: proc "contextless" (_: []string) {
	proto.request(.Reboot)
}

command_halt :: proc "contextless" (_: []string) {
	show_puts("Powering off\n")
	proto.request(.Halt)
}

// -- What the kernel knows --

telemetry :: proc "contextless" () -> ^proto.Telemetry {
	proto.telemetry_refresh(g_telemetry)
	return g_telemetry
}

command_log :: proc "contextless" (_: []string) {
	@(static) log: [proto.LOG_BYTES]u8 // our copy, as it can change while a tool reads slowly
	t := telemetry()
	out_text(log[:copy(log[:], t.log[:min(t.log_count, proto.LOG_BYTES)])])
}

command_irq :: proc "contextless" (_: []string) {
	for &v, number in telemetry().vectors {
		if v.name[0] == 0 && v.count == 0 {
			continue
		}
		out_puts("  ")
		out_hex(u64(number), 2)
		out_u64(v.count, 10)
		out_puts("  ", proto.name_text(&v.name) if v.name[0] != 0 else "(nobody's)", "\n")
	}
}

command_threads :: proc "contextless" (_: []string) {
	for &t in telemetry().threads {
		if t.state == .None {
			continue
		}
		out_puts("  core ")
		out_u64(u64(t.core))
		@(static, rodata) states := [proto.Thread_State]string{.None = "", .Ready = "  ready    ", .Running = "  running  ", .Waiting = "  waiting  "}
		out_puts(states[t.state], proto.name_text(&t.name), "  ")
		out_u64(t.ran_us / 1000)
		out_puts(" ms\n")
	}
}

command_mem :: proc "contextless" (_: []string) {
	t := telemetry()
	out_puts("boot arena: ")
	out_u64(t.arena_bytes / 1024)
	out_puts(" KiB; free: ")
	out_u64(t.pages_free * sys.PAGE_BYTES / 1024)
	out_puts(" KiB of ")
	out_u64(t.pages_all * sys.PAGE_BYTES / (1024 * 1024))
	out_puts(" MiB\n")
}

device_name :: proc "contextless" (class, subclass, progif: u8) -> string {
	switch u32(class) << 16 | u32(subclass) << 8 | u32(progif) {
	case 0x010601: return "AHCI SATA"
	case 0x010802: return "NVMe SSD"
	case 0x0C0300: return "UHCI USB1"
	case 0x0C0320: return "EHCI USB2"
	case 0x0C0330: return "xHCI USB3"
	}
	switch u32(class) << 8 | u32(subclass) {
	case 0x0101: return "IDE Storage"
	case 0x0200: return "Ethernet"
	case 0x0300: return "VGA Display"
	case 0x0403: return "HD Audio"
	case 0x0600: return "Host Bridge"
	case 0x0601: return "ISA Bridge"
	case 0x0604: return "PCI Bridge"
	case 0x0680: return "Bridge"
	case 0x0C05: return "SMBus"
	}
	return "Device"
}

command_pci :: proc "contextless" (_: []string) {
	for d in telemetry().devices {
		if d.vendor == 0 && d.device == 0 {
			continue
		}
		out_puts("  ")
		out_hex(u64(d.bus), 2)
		out_putc(':')
		out_hex(u64(d.slot), 2)
		out_putc('.')
		out_putc('0' + d.function)
		out_puts("  ")
		out_hex(u64(d.vendor), 4)
		out_putc(':')
		out_hex(u64(d.device), 4)
		out_puts("  ", device_name(d.class, d.subclass, d.progif), "\n")
	}
}

command_disks :: proc "contextless" (_: []string) {
	for &d, i in telemetry().disks {
		if d.block_size == 0 {
			continue
		}
		out_puts("  [")
		out_u64(u64(i))
		out_puts("] ", proto.name_text(&d.name), "  ")
		out_u64(d.blocks * u64(d.block_size) / (1024 * 1024))
		out_puts(" MiB in blocks of ")
		out_u64(u64(d.block_size))
		out_putc('\n')
	}
}

command_parts :: proc "contextless" (_: []string) {
	for &p, i in telemetry().partitions {
		if p.block_size == 0 {
			continue
		}
		out_puts("  ")
		out_u64(u64(i))
		out_puts(":/  disk ")
		out_u64(u64(p.disk))
		out_puts("  ")
		out_u64(p.blocks * u64(p.block_size) / (1024 * 1024))
		out_puts(" MiB  ", "writable  " if p.writable else "read only  ")
		name, _ := cut_at(string(p.name[:]), 0)
		out_text(transmute([]u8)name)
		out_putc('\n')
	}
}

parse_u64 :: proc "contextless" (s: string) -> (value: u64, ok: bool) {
	if len(s) == 0 || len(s) > 18 {
		return
	}
	for c in transmute([]u8)s {
		if c < '0' || c > '9' {
			return
		}
		value = value * 10 + u64(c - '0')
	}
	return value, true
}

// -- The network. Services 4 --

NET_US :: u64(60_000_000) // our choice: for one response
WGET_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen

command_net :: proc "contextless" (args: []string) {
	switch {
	case len(args) == 0:    net_print(.Status, "")
	case args[0] == "sync": net_print(.Sync, args[1] if len(args) == 2 else "")
	case:                   error_write("Usage: net [sync [host]]\n")
	}
}

command_ping :: proc "contextless" (args: []string) {
	net_print(.Ping, args[0])
}

command_wget :: proc "contextless" (args: []string) {
	if len(args) == 1 {
		net_print(.Get, args[0])
		return
	}
	if g_saving || g_run_id != 0 {
		error_write("Either a path or > and |\n")
		return
	}
	if !path_find(&g_save, args[1]) || !check_status(save_begin(&g_save), args[1]) {
		return
	}
	g_out = save_put
	net_print(.Get, args[0])
	g_out = nil
	save_finish(args[1])
}

// Sends a request, and prints all that comes back. A note about a page is not part of the page.
net_print :: proc "contextless" (op: proto.Net_Op, text: string) {
	c := g_net.channel
	if c == nil {
		error_write("There is no network card\n")
		return
	}
	c.text_count = u32(copy(c.text[:], text))
	c.op = op
	shown := 0
	for {
		intrinsics.atomic_store(&c.turn, .Requested)
		sys.event_raise(g_net.peer)
		end := proto.now_us() + NET_US
		for intrinsics.atomic_load(&c.turn) != .Responded {
			if g_cancelled || proto.now_us() >= end {
				net_cancel()
				if !g_cancelled {
					error_write("The network does not answer\n")
				}
				return
			}
			wait(end)
		}
		data := c.data[:min(c.data_count, proto.NET_DATA_BYTES)]
		switch c.response {
		case .End:
			c.turn = .Idle
			return
		case .Note:
			if op == .Get {
				show_text(data)
			} else {
				out_text(data)
			}
		case .Body:
			out_text(data)
			shown += len(data)
			if g_out == nil && shown >= WGET_BYTES_MOST {
				show_puts("\n(stopped at 64 KiB)\n")
				net_cancel()
				return
			}
		case .Failed:
			c.turn = .Idle
			error_write(string(data), "\n")
			return
		case:
			c.turn = .Idle
			error_write("The network service makes no sense\n")
			return
		}
		if line_over() {
			net_cancel()
			return
		}
		c.op = .More
	}
}

// The service notices, and drops what it was doing. Until then the channel is its own.
net_cancel :: proc "contextless" () {
	c := g_net.channel
	for intrinsics.atomic_load(&c.turn) == .Requested {
		wait()
	}
	c.op = .Cancel
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(g_net.peer)
	for intrinsics.atomic_load(&c.turn) == .Requested {
		wait()
	}
	c.turn = .Idle
}
