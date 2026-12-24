package splash

import "lib:fmt"
import "lib:ipc"
import "lib:settings"
import "lib:sys"
import "lib:theme"
import "lib:tool"

FACTS_MOST    :: 16
RULE_COLUMNS  :: 34 // our choice
NET_US        :: u64(1_000_000) // our choice: to wait for the network service
SECOND        :: 1_000_000
PAGES_PER_MIB :: 1024 * 1024 / sys.PAGE_BYTES
PROGRAMS_MOST :: 4096 // our choice: files looked at in their folder

Kind :: enum u8 {
	Title, // only the label
	Rule,
	Fact,
	Memory, // with a bar behind it
}

Fact :: struct {
	kind:    Kind,
	label:   string,
	text:    [96]u8,
	count:   int,
	percent: u64,
}

g_facts: [FACTS_MOST]Fact
g_fact_count: int

fact_text :: proc "contextless" (f: ^Fact) -> string {
	return string(f.text[:f.count])
}

fact_add :: proc "contextless" (label, format: string, args: ..any, kind := Kind.Fact) -> ^Fact {
	f := &g_facts[g_fact_count]
	f.kind, f.label = kind, label
	f.count = len(fmt.bprintf(f.text[:], format, ..args))
	g_fact_count += 1
	return f
}
#assert(FACTS_MOST >= 14) // all there are below

facts_find :: proc "contextless" () {
	fact_add("Ragnarök", "", kind = .Title)
	fact_add("", "", kind = .Rule)
	fact_add("OS", "Ragnarök x86_64 (Odin freestanding)")

	t := ipc.telemetry_map()
	if t != nil {
		ipc.telemetry_refresh(t)
		threads := 0
		for row in t.threads {
			threads += 1 if row.state != .None else 0
		}
		fact_add("Kernel", "%i syscalls, %i tasks, %i threads", len(sys.Call), t.tasks, threads)
		seconds := t.now_us / SECOND
		fact_add("Uptime", "%ih %im %is", seconds / 3600, seconds / 60 % 60, seconds % 60)
		if thread_is_there(t, "wm") {
			fact_add("WM", "wm (tiling + floating)")
		}
	}
	if s := ipc.g_start.screen; s.width > 0 && s.height > 0 {
		fact_add("Display", "%ix%i (%s)", s.width, s.height, "UEFI GOP" if s.direct else "VirtIO GPU")
	}
	if t != nil && thread_is_there(t, "terminal") {
		fact_add("Shell", "terminal")
	}
	if file := tool.g_looked[1]; file != nil {
		if s, error := settings.load(file); error == .None {
			names := [theme.Name]string{.Dark = "Dark", .Light = "Light", .Contrast = "High contrast"}
			fact_add("Theme", "%s, JetBrains Mono", names[s.theme])
		}
	}
	if t != nil {
		if cpu := cpu_name(t); cpu != "" {
			fact_add("CPU", "%s (%i %s)", cpu, t.cores, "core" if t.cores == 1 else "cores")
		}
		used, all := (t.pages_all - min(t.pages_free, t.pages_all)) / PAGES_PER_MIB, t.pages_all / PAGES_PER_MIB
		percent := used * 100 / max(all, 1)
		fact_add("Memory", "%i / %i MiB (%i%%)", used, all, percent, kind = .Memory).percent = percent
	}
	if count := programs_count(tool.g_looked[0]); count > 0 {
		fact_add("Packages", "%i (PROGRAMS)", count)
	}
	network_find(t)
}

thread_is_there :: proc "contextless" (t: ^ipc.Telemetry, name: string) -> bool {
	for &row in t.threads {
		if row.state != .None && name_text(row.name[:]) == name {
			return true
		}
	}
	return false
}

cpu_name :: proc "contextless" (t: ^ipc.Telemetry) -> string {
	text := name_text(t.cpu[:])
	for text != "" && text[0] == ' ' { // some makers fill it from the front
		text = text[1:]
	}
	for text != "" && text[len(text) - 1] == ' ' {
		text = text[:len(text) - 1]
	}
	return text
}

name_text :: proc "contextless" (bytes: []u8) -> string {
	for c, i in bytes {
		if c == 0 {
			return string(bytes[:i])
		}
	}
	return string(bytes)
}

programs_count :: proc "contextless" (folder: ^ipc.Files) -> (count: int) {
	if folder == nil || ipc.fs_call(folder, .Open) != .None {
		return
	}
	for _ in 0 ..< PROGRAMS_MOST {
		if ipc.fs_call(folder, .Next) != .None {
			break
		}
		c := folder.channel
		if !c.is_directory && fmt.ends_fold(string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]), ".exe") {
			count += 1
		}
	}
	return
}

// The network service describes itself in lines, and one of them is "ipv4", its address and the router.
network_find :: proc "contextless" (t: ^ipc.Telemetry) {
	n := &tool.g_net
	if n.channel == nil {
		return // whoever runs us has none to give, which does not mean that there is none
	}
	@(static) text: [2048]u8
	count := 0
	end := ipc.now_us() + NET_US
	ipc.net_ask(n, .Status)
	for {
		for !ipc.net_answered(n) {
			if ipc.now_us() >= end {
				fact_add("Network", "offline")
				return
			}
			ipc.wake_wait(end)
		}
		count += copy(text[count:], ipc.net_data(n))
		if n.channel.response != .Note && n.channel.response != .Body {
			break
		}
		ipc.net_ask(n, .More)
	}
	address := line_value(string(text[:count]), "ipv4")
	if address == "" || address[0] < '0' || address[0] > '9' {
		fact_add("Network", "offline")
		return
	}
	// PCI Code and ID Assignment 1.18, 1.3
	wired := false
	if t != nil {
		for d in t.devices {
			wired |= (d.vendor != 0 || d.device != 0) && d.class == 2 && d.subclass == 0
		}
	}
	fact_add("Network", "%s%s", "Ethernet, " if wired else "", address)
}

// The first word behind the name of a line.
line_value :: proc "contextless" (text, name: string) -> string {
	for i in 0 ..< len(text) - min(len(name), len(text)) {
		if text[i:][:len(name)] != name || (i > 0 && text[i - 1] > ' ') {
			continue
		}
		from := i + len(name)
		for from < len(text) && text[from] == ' ' {
			from += 1
		}
		end := from
		for end < len(text) && text[end] > ' ' {
			end += 1
		}
		return text[from:end]
	}
	return ""
}