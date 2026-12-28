package terminal

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/hardware"
import "lib:system/registry"

// What does the work of each utility. Those without are programs between pipes. The compiler wants all of them.
g_runners := [registry.Id]proc "contextless" (args: []string) {
	.Ls        = command_ls,
	.Cat       = command_cat,
	.Cp        = command_cp,
	.Mv        = command_mv,
	.Rm        = command_rm,
	.Mkdir     = command_mkdir,
	.Check     = command_check,
	.Repair    = command_repair,
	.Wallpaper = command_wallpaper,
	.Grep ..= .Splash = nil,
	.Net       = command_net,
	.Wifi      = command_wifi,
	.Ping      = command_ping,
	.Wget      = command_wget,
	.Http ..= .Ssh_Keygen = nil,
	.Tone      = command_tone,
	.Vol       = command_vol,
	.Log       = command_log,
	.Irq       = command_irq,
	.Perf      = command_perf,
	.Threads   = command_threads,
	.Mem       = command_mem,
	.Hw        = command_hw,
	.Pci       = command_pci,
	.Disks     = command_disks,
	.Parts     = command_parts,
	.Reboot    = command_reboot,
	.Halt      = command_halt,
	.Echo      = command_echo,
	.Shell     = nil, // lib:terminal/shell does it before it comes here
	.Help      = command_help,
	.Cd        = command_cd,
	.Run       = command_run,
	.Exit      = command_exit,
}

// Compares what was typed behind a name with what the registry says. Otherwise tells how it is used.
args_check :: proc "contextless" (entry: ^registry.Entry, args: []string) -> bool {
	reader := registry.Reader{entry = entry}
	known := true
	for arg in args {
		kind, _ := registry.word_read(&reader, arg)
		known &&= kind != .Unknown
	}
	count := reader.operands
	verb := reader.entry
	if known && reader.pending == nil && (len(verb.verbs) == 0 || verb.bare) && count >= registry.args_least(verb) && (count == 0 || registry.arg_at(verb, count - 1) != nil) {
		return true
	}
	buffer: [128]u8
	usage := registry.usage(verb, buffer[:])
	return error_write("Usage: ", entry.name, " " if verb != entry else "", verb.name if verb != entry else "", " " if usage != "" else "", usage, "\n")
}

command_help :: proc "contextless" (args: []string) {
	if len(args) == 1 {
		help_entry(args[0])
		return
	}
	@(static, rodata) titles := [registry.Kind]string {
		.Builtin = "Utilities:\n",
		.Stream  = "Utilities for text, for files or behind a command and |:\n",
		.Prompt  = "This terminal:\n",
	}
	for title, kind in titles {
		out_puts(title)
		for &t in registry.utilities {
			if t.kind == kind {
				help_row(&t)
			}
		}
	}
	out_puts("Apps, each in a window of its own:\n")
	at := 0
	for a in registry.app_next(&at) {
		help_row(a)
	}
	out_puts("With > and a path, a line saves what it prints. 'help <name>' tells more.\n")
}

help_row :: proc "contextless" (entry: ^registry.Entry, before := "") {
	buffer: [128]u8
	usage := registry.usage(entry, buffer[:])
	space := " " if before != "" else ""
	out_puts("  ", before, space, entry.name, " ", usage)
	for _ in len(before) + len(space) + len(entry.name) + len(usage) ..< 36 {
		out_putc(' ')
	}
	out_puts("  ", entry.about, "\n")
}

// All that the registry knows of one of them.
help_entry :: proc "contextless" (name: string) {
	entry: ^registry.Entry
	grants: registry.Grants
	if id, ok := registry.utility_find(name); ok {
		entry, grants = &registry.utilities[id], registry.utilities[id].grants
	} else if app := registry.app_find(name); app != nil {
		entry = app
	} else {
		error_write("Nothing is called ", name, "\n")
		return
	}
	help_row(entry)
	flags_help(entry)
	for &verb in entry.verbs {
		help_row(&verb, entry.name)
		flags_help(&verb)
	}
	separator := "  It needs "
	for text, grant in registry.grant_names {
		if grant in grants {
			out_puts(separator, text)
			separator = ", "
		}
	}
	out_puts("\n" if grants != {} else "")
}

flags_help :: proc "contextless" (entry: ^registry.Entry) {
	for flag in entry.flags {
		start := "      -" if len(flag.name) == 1 else "      --"
		out_puts(start, flag.name, " ", flag.value)
		for _ in len(start) + len(flag.name) + len(flag.value) ..< 36 {
			out_putc(' ')
		}
		out_puts("   ", flag.about, "\n")
	}
}

// -- Programs --

// A path, and not a word that was meant as a command.
is_program :: proc "contextless" (word: string) -> bool {
	return ipc.has(word, '/') || ipc.has(word, '.') || ipc.has(word, ':')
}

// Adds a file or folder to the request to init, by our connection to its volume.
run_path :: proc "contextless" (word: string, type := registry.Type.Path, read_only := false) -> bool {
	@(static) p: Path
	if !path_find(&p, word) {
		return false
	}
	folder := registry.is_folder(type)
	if type == .Either {
		c := path_open(&p) or_return
		folder = bool(c.is_directory)
	}
	f, path := files_of(&p)
	if type == .Either_New {
		folder = f != nil && ipc.fs_call(f, .Open, path) == .None && bool(f.channel.is_directory)
	}
	fits := f != nil && (registry.app_give(f, path, folder, read_only) if type == .Either else ipc.run_give(f, path, folder, read_only))
	return fits || (f != nil && error_write("That is too long\n"))
}

run_program :: proc "contextless" (word: string) -> bool {
	return run_path(word) if is_program(word) else word_add(word)
}

word_add :: proc "contextless" (word: string) -> bool {
	return ipc.run_add(word) || error_write("A program cannot be given an empty word\n" if word == "" else "A program cannot be given that: it is too long, or begins with a sign of ours\n")
}

run_start :: proc "contextless" () {
	ipc.run_end()
	if error := ipc.request(.Run); error != .None {
		error_write("It could not open: ", ipc.start_error_text(error), "\n")
	}
}

// Opens an app with what its arguments name, which are files and folders. An optional one that is not
// there is the current folder.
app_start :: proc "contextless" (app: ^registry.App, args: []string) {
	if app.overlay {
		error_write("Only the window manager opens that (Super+R): ", app.about, "\n")
		return
	}
	grants := app.grants
	if g_audio.stream == nil {
		grants -= {.Audio}
	}
	if g_net.channel == nil {
		grants -= {.Net}
	}
	ipc.run_begin(grants)
	ipc.run_add(app.name)
	for i in 0 ..< max(len(app.args), len(args)) {
		arg := app.args[min(i, len(app.args) - 1)] // the last one may come more than once
		if arg.type == .Page && (i >= len(args) || registry.is_address(args[i])) {
			if i < len(args) && !word_add(args[i]) {
				return
			}
			continue
		}
		if arg.type == .Text { // no file, and nothing stands for one that is missing
			if i < len(args) && !word_add(args[i]) {
				return
			}
			continue
		}
		if !(run_path(args[i], arg.type, app.reads) if i < len(args) else run_path("", .Folder)) {
			return
		}
	}
	if app.makes != "" {
		if !run_made(app.makes) {
			return
		}
	}
	run_start()
}

// Gives it a folder of its own on the first volume that can be written, if there is one.
run_made :: proc "contextless" (folder: string) -> bool {
	first: ^Reach
	for &r in g_files {
		if r.channel != nil && r.writable && r.root_count == 0 && (first == nil || r.volume < first.volume) {
			first = &r
		}
	}
	if first == nil {
		return true
	}
	if !history_yield(&first.files) {
		g_failed = true
		return false
	}
	return ipc.run_give_made(&first.files, folder) || error_write("That is too long\n")
}

// Gives a program what it `looks` at, only to read: each from the first volume that has it. One that no volume has is
// given all the same where it could be, so that the program can tell that it is missing.
run_looks :: proc "contextless" (looks: []string) -> bool {
	for name in looks {
		from: ^Reach
		path: string
		there, folder := false, false
		for &r in g_files {
			if r.channel == nil {
				continue
			}
			below := path_below(&r, name) or_continue
			history_yield(&r.files) or_continue
			error := ipc.fs_call(&r.files, .Open, below)
			found := error == .None
			if !found && (error != .Not_Found || !r.writable) {
				continue
			}
			if from == nil || (found && !there) || (found == there && r.volume < from.volume) {
				from, path, there, folder = &r, below, found, found && bool(r.channel.is_directory)
			}
		}
		if from != nil && !ipc.run_give(&from.files, path, folder, read_only = true) {
			return error_write("That is too long\n")
		}
	}
	return true
}

// Gives a utility the nearest folder that has something of the name it asks for, from the current one or the one that its
// words name upward, and then the way down from there. It never looks above what was given to us. To read, that can be a
// whole volume. To write, for a verb that says so, it is always a folder in one, and one that we can write ourselves.
// Security 3.12
run_near :: proc "contextless" (entry: ^registry.Utility, words: []string) -> bool {
	@(static) from, at: Path
	start := ""
	reader := registry.Reader{entry = entry}
	for word in words[1:] {
		if kind, type := registry.word_read(&reader, word); (kind == .Value || kind == .Operand) && type == .Near {
			start = word
		}
	}
	writes, starts := reader.entry.writes, reader.entry.starts
	path_find(&from, start) or_return
	if c := path_open(&from) or_return; !c.is_directory {
		return error_write("Not a folder: ", start, "\n")
	}
	for at = from; ; at.count = len(path_above(&at)) {
		count := at.count
		for &r in g_files {
			if r.channel == nil || r.volume != at.volume {
				continue
			}
			folder := path_below(&r, path_text(&at)) or_continue // whoever has only what is in it cannot give it
			is_there := starts
			if !starts {
				if !path_add(&at, entry.near) {
					break
				}
				below, _ := path_below(&r, path_text(&at))
				is_there = history_yield(&r.files) && ipc.fs_call(&r.files, .Open, below) == .None
				at.count = count
			}
			if is_there {
				if writes && count == 0 {
					return error_write("This is the top of a volume, and ", entry.name, " is not given all of one to write. Use a folder in it\n")
				}
				if writes && !r.writable {
					return error_write("Nothing can be written there\n")
				}
				rest := path_text(&from)[count:]
				if rest != "" && rest[0] == '/' {
					rest = rest[1:]
				}
				return (ipc.run_give(&r.files, folder, folder = true, read_only = !writes) && ipc.run_add("/", rest)) || error_write("That is too long\n")
			}
		}
		if starts {
			return error_write("That folder was not given\n")
		}
		if count == 0 {
			return error_write("No ", entry.near, " here, and in no folder above that this may look into\n")
		}
	}
}

command_wallpaper :: proc "contextless" (args: []string) {
	ipc.run_begin({.Wallpaper})
	ipc.run_add("wallpaper")
	if run_path(args[0]) {
		run_start()
	}
}

// Starts a program with a window. It gets what the options name, and nothing else.
command_run :: proc "contextless" (args: []string) {
	entry := &registry.utilities[.Run]
	flags: ipc.Run_Flags
	reader := registry.Reader{entry = entry}
	at := 0 // behind the program
	for ; reader.operands == 0; at += 1 {
		if kind, _ := registry.word_read(&reader, args[at]); kind == .Option {
			if flag := registry.flag_find(entry, args[at][2:]); flag != nil {
				flags += flag.grants
			}
		}
	}
	ipc.run_begin(flags)
	if !run_program(args[at - 1]) {
		return
	}
	reader = {entry = entry}
	for arg in args[:at - 1] {
		if kind, type := registry.word_read(&reader, arg); kind == .Value && !run_path(arg, type) {
			return
		}
	}
	for arg in args[at:] {
		if !word_add(arg) {
			return
		}
	}
	run_start()
}

command_echo :: proc "contextless" (args: []string) {
	for arg, i in args {
		out_puts(" " if i > 0 else "")
		out_text(transmute([]u8)arg)
	}
	out_putc('\n')
}

command_exit :: proc "contextless" (_: []string) {
	if ipc.g_window == nil {
		error_write("This is the only terminal at COM1\n")
		return
	}
	history_leave()
	ipc.exit()
}

command_reboot :: proc "contextless" (_: []string) {
	history_leave()
	check_status(ipc.request(.Reboot))
}

command_halt :: proc "contextless" (_: []string) {
	show_puts("Powering off\n")
	history_leave()
	check_status(ipc.request(.Halt))
}

// -- What the kernel knows --

telemetry :: proc "contextless" () -> ^ipc.Telemetry {
	ipc.telemetry_refresh(g_telemetry)
	return g_telemetry
}

command_log :: proc "contextless" (_: []string) {
	@(static) log: [ipc.LOG_BYTES]u8 // our copy, as it can change while a utility reads slowly
	t := telemetry()
	out_text(log[:copy(log[:], t.log[:min(t.log_count, ipc.LOG_BYTES)])])
}

command_irq :: proc "contextless" (_: []string) {
	for &v, number in telemetry().vectors {
		if v.name[0] == 0 && v.count == 0 {
			continue
		}
		out_puts("  ")
		out_hex(u64(number), 2)
		out_u64(v.count, 10)
		out_puts("  ", ipc.name_text(&v.name) if v.name[0] != 0 else "(nobody's)", "\n")
	}
}

// For scripts: each number stands behind its name, and each interrupt and window has a row. What is counted
// only rises, so what something costs is the difference between two of these. Services 5.14
command_perf :: proc "contextless" (_: []string) {
	t := telemetry()
	count_put("now_us", t.now_us)
	count_put("cores", u64(t.cores))
	count_put("idle_us", t.idle_us)
	count_put("total_us", t.now_us * u64(t.cores))
	for &v, number in t.vectors {
		if v.count != 0 {
			out_puts("irq ")
			out_u64(u64(number))
			out_puts(" count ")
			out_u64(v.count)
			out_puts(" name ", ipc.name_text(&v.name) if v.name[0] != 0 else "-", "\n")
		}
	}
	d := ipc.desktop_read(g_desktop)
	if d.frames == 0 { // there is no screen
		return
	}
	count_put("frames", d.frames)
	count_put("pixels_flushed", d.pixels_flushed)
	count_put("compose_last_us", u64(d.compose_last_us))
	count_put("compose_max_us", u64(d.compose_max_us))
	count_put("flush_wait_last_us", u64(d.flush_wait_last_us))
	for w in d.windows[:d.count] {
		count_put("window", u64(w.id), " ")
		count_put("width", u64(w.width), " ")
		count_put("height", u64(w.height), " ")
		count_put("draws", w.draws, " ")
		count_put("last_us", u64(w.last_us), " ")
		count_put("max_us", u64(w.max_us), " ")
		count_put("rows_last", u64(w.rows_last))
	}
}

count_put :: proc "contextless" (name: string, value: u64, end := "\n") {
	out_puts(name, " ")
	out_u64(value)
	out_puts(end)
}

command_threads :: proc "contextless" (_: []string) {
	for &t in telemetry().threads {
		if t.state == .None {
			continue
		}
		out_puts("  core ")
		out_u64(u64(t.core))
		@(static, rodata) states := [ipc.Thread_State]string{.None = "", .Ready = "  ready    ", .Running = "  running  ", .Waiting = "  waiting  "}
		out_puts(states[t.state], ipc.name_text(&t.name), "  ")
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
	out_puts(" MiB\n   own KiB  shared KiB  at most KiB\n")
	for &row in t.threads {
		if m := row.memory; m.own != 0 {
			out_u64(m.own * sys.PAGE_BYTES / 1024, 10)
			out_u64(m.shared * sys.PAGE_BYTES / 1024, 12)
			out_u64(m.most * sys.PAGE_BYTES / 1024, 13)
			out_puts("  ", ipc.name_text(&row.name), "\n")
		}
	}
}

command_hw :: proc "contextless" (_: []string) {
	@(static) text: [hardware.REPORT_BYTES]u8
	out_puts(hardware.report(telemetry(), text[:]))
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
		out_puts("  ", hardware.device_name(d.class, d.subclass, d.progif), "\n")
	}
}

command_disks :: proc "contextless" (_: []string) {
	for &d, i in telemetry().disks {
		if d.block_size == 0 {
			continue
		}
		out_puts("  [")
		out_u64(u64(i))
		out_puts("] ", ipc.name_text(&d.name), "  ")
		out_u64(d.blocks * u64(d.block_size) / (1024 * 1024))
		out_puts(" MiB in blocks of ")
		out_u64(u64(d.block_size))
		out_putc('\n')
		@(static) text: [hardware.HEALTH_BYTES]u8
		if health := hardware.disk_health(d.health, text[:]); health != "" {
			out_puts("      ", health, "\n")
		}
		if advice := ipc.disk_advice(&d); advice != .None {
			out_puts("      Warning: ", ipc.disk_advice_text(advice), "\n")
		}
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
		at := 0
		name, _ := ipc.word_next(p.name[:], &at)
		out_text(transmute([]u8)name)
		if p.doubt != .None {
			out_puts("  (", ipc.partition_doubt_text(p.doubt), ")")
		}
		if p.failed > 0 {
			out_puts("  (")
			out_u64(u64(p.failed))
			out_puts(" reads or writes failed)")
		}
		out_putc('\n')
	}
}

// -- The network. Services 4 --

NET_US :: u64(60_000_000) // our choice: for one response
WGET_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen

command_net :: proc "contextless" (args: []string) {
	if len(args) == 0 {
		net_print(.Status, "")
		return
	}
	switch args[0] {
	case "host":  net_print(.Host, args[1])
	case "trace": trace(args[1])
	case "sync":  net_print(.Sync, args[1] if len(args) == 2 else "")
	}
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
	g_out = g_result_put
	save_finish(args[1])
}

// Sends a request, and prints all that comes back. A note about a page is not part of the page.
net_print :: proc "contextless" (op: ipc.Net_Op, text: string) {
	c := g_net.channel
	if c == nil {
		error_write("There is no network card\n")
		return
	}
	c.text_count = u32(copy(c.text[:], text))
	c.op = op
	shown := 0
	for {
		if !net_respond() {
			return
		}
		data := c.data[:min(c.data_count, ipc.NET_DATA_BYTES)]
		#partial switch c.response {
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

// Sends what is in the channel, and waits for the response. False, with nothing left to do, if there is none.
net_respond :: proc "contextless" () -> bool {
	c := g_net.channel
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(g_net.peer)
	end := ipc.now_us() + NET_US
	for intrinsics.atomic_load(&c.turn) != .Responded {
		if g_cancelled || ipc.now_us() >= end {
			net_cancel()
			if !g_cancelled {
				error_write("The network does not answer\n")
			}
			return false
		}
		wait(end)
	}
	return true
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
