package meta

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

/*
Opens the real sites of meta/sites.txt in `browse`, each in a machine of its own, and says for each whether the words that it
has to show are there, how long it took, and what errors its scripts had. It needs the internet, and sites change, so this is
no test that a commit has to pass: it shows what to do next. build/sites/ has a picture and a report of each.
*/

SITES        :: "meta/sites.txt"
SITES_FOLDER :: "build/sites"
// Our choices
SITE_STILL   :: 2 * time.Second // without anything new, a page is there
SITE_LIMIT   :: 60 * time.Second // and one that never stops is looked at then
SITE_AGAIN   :: 500 * time.Millisecond
BARS_HEIGHT   :: 76 // of `browse`, in pixels
SITE_PARALLEL :: 4 // the times are to mean something, and each machine takes more than 2 GiB

Site :: struct {
	name, address, words: string,
}

sites_read :: proc() -> []Site {
	all: [dynamic]Site
	text := string(read_file(SITES))
	for line in strings.split_lines_iterator(&text) {
		fields := strings.fields(line)
		if len(fields) == 0 || fields[0][0] == '#' {
			continue
		}
		if len(fields) < 3 {
			fail("%s: a line needs a name, an address and words: %s", SITES, line)
		}
		append(&all, Site{fields[0], fields[1], strings.join(fields[2:], " ")})
	}
	return all[:]
}

sites :: proc(args: []string) {
	rest, names: [dynamic]string
	scripts, one := true, ""
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--one":                  one = value
		case arg == "--no-scripts":            scripts = false
		case strings.has_prefix(arg, "-"):     append(&rest, arg)
		case:                                  append(&names, arg)
		}
	}
	o := options_read(rest[:])
	all := sites_read()
	if one != "" {
		for s in all {
			if s.name == one {
				site_open(o, s, all, scripts)
				return
			}
		}
		fail("%s has no '%s'", SITES, one)
	}
	if !o.ephemeral {
		system_build(o.build, o.sign)
	}
	Child :: struct {
		site:    Site,
		process: os.Process,
		runs:    bool,
	}
	children: [dynamic]Child
	for s in all {
		wanted := len(names) == 0
		for name in names {
			wanted ||= strings.contains(s.name, name)
		}
		if wanted {
			append(&children, Child{site = s})
		}
	}
	if len(children) == 0 {
		fail("%s has no such site", SITES)
	}
	os.make_directory_all(SITES_FOLDER)
	empty_image_make()
	at_once := min(o.build.jobs, SITE_PARALLEL) if o.build.counted else min(places_count(), SITE_PARALLEL)
	started, running, good := 0, 0, 0
	for started < len(children) || running > 0 {
		for started < len(children) && running < at_once {
			c := &children[started]
			os.remove(site_path(c.site, "line"))
			said, said_err := os.open(site_path(c.site, "log"), {.Write, .Create, .Trunc, .Inheritable})
			if said_err != nil {
				fail("cannot write into %s: %v", SITES_FOLDER, said_err)
			}
			command: [dynamic]string
			append(&command, g_own_path, "sites", "--ephemeral", fmt.tprintf("--one=%s", c.site.name))
			if o.machine.memory != 0 {
				append(&command, fmt.tprintf("--memory=%dM", o.machine.memory >> 20))
			}
			if !scripts {
				append(&command, "--no-scripts")
			}
			err: os.Error
			c.process, err = os.process_start({command = command[:], stdout = said, stderr = said})
			os.close(said)
			if err != nil {
				fail("cannot run %s: %v", command[0], err)
			}
			host_tie(c.process)
			c.runs = true
			started += 1
			running += 1
		}
		time.sleep(20 * time.Millisecond)
		for &c in children[:started] {
			if !c.runs {
				continue
			}
			if _, err := os.process_wait(c.process, 0); err == .Timeout {
				continue
			}
			c.runs = false
			running -= 1
			line, err := os.read_entire_file(site_path(c.site, "line"), context.allocator)
			text := string(line) if err == nil else fmt.tprintf("  %-14s failed; see %s", c.site.name, site_path(c.site, "log"))
			good += 1 if strings.contains(text, SITE_GOOD) else 0
			fmt.println(text)
		}
	}
	fmt.printfln("  sites   %d of %d show what they should; %s has pictures and reports", good, len(children), SITES_FOLDER)
}

SITE_GOOD :: " ok "

site_path :: proc(s: Site, ending: string) -> string {
	return fmt.tprintf("%s/%s.%s", SITES_FOLDER, s.name, ending)
}

// What the page in the window with the keys shows, line by line, without the bars above it, which have its title and address.
window_text :: proc(m: ^Machine) -> string {
	_, object, why := rpc_call(&m.wire, "text", "{}", STEP_LIMIT)
	if m.wire.broken != "" {
		machine_fail(m, why)
	}
	line := strings.builder_make()
	for value in object["pieces"].(json.Array) or_else nil {
		piece := value.(json.Object) or_else nil
		if (piece["y"].(json.Integer) or_else i64(piece["y"].(json.Float) or_else 0)) < BARS_HEIGHT {
			continue
		}
		if strings.builder_len(line) > 0 {
			strings.write_byte(&line, '\n' if piece["new_line"].(json.Boolean) or_else false else ' ')
		}
		strings.write_string(&line, piece["text"].(json.String) or_else "")
	}
	return strings.to_string(line)
}

site_open :: proc(o: Options, s: Site, all: []Site, scripts: bool) {
	o := o
	o.ephemeral = true
	if o.machine.memory == 0 {
		o.machine.memory = MEMORY_RUN
	}
	place_take(o.machine)
	o.machine.control, o.rpc = port_free(), port_free()
	m := Machine{options = o.machine, port = o.rpc, name = fmt.tprintf("site-%s", s.name)}
	machine_start(&m, o)
	machine_ready(&m)
	step :: proc(m: ^Machine, line: string) {
		verb, _, rest := strings.partition(line, " ")
		scenario_step(m, SITES, {line = line, verb = verb, rest = rest})
	}
	if scripts {
		// Where one of them leads to another host, that may have scripts as well.
		hosts := strings.builder_make()
		for each in all {
			host := each.address[len("https://"):]
			host, _, _ = strings.partition(host, "/")
			fmt.sbprintf(&hosts, "scripts = https://%s\n", host)
		}
		path := fmt.tprintf("%s/history.ini", vm_folder())
		write_file(path, hosts.buf[:])
		file_put(&m.wire, path, "1:/history.ini")
	}
	step(&m, "key super+r") // one that the bridge opens gets no history, and so does not know which sites have scripts
	step(&m, "wait window launcher")
	step(&m, "type browse")
	step(&m, "key enter")
	step(&m, "wait window New tab")
	step(&m, "key super+f")
	step(&m, "key control+l")
	step(&m, fmt.tprintf("type %s", s.address))
	began := time.tick_now()
	step(&m, "key enter")
	words := strings.to_lower(s.words)
	text, found_after := "", f64(-1)
	was, moved := "", time.tick_now()
	for time.tick_since(began) < SITE_LIMIT {
		text = window_text(&m)
		if found_after < 0 && strings.contains(strings.to_lower(text), words) {
			found_after = time.duration_seconds(time.tick_since(began))
		}
		if text != was {
			was, moved = text, time.tick_now()
		} else if time.tick_since(moved) > SITE_STILL && (found_after >= 0 || time.tick_since(began) > SITE_LIMIT / 2) {
			break
		}
		time.sleep(SITE_AGAIN)
	}
	took := time.duration_seconds(time.tick_since(began))
	_, picture, _ := rpc_call(&m.wire, "screenshot", "{}", STEP_LIMIT)
	picture_write(site_path(s, "png"), picture)

	step(&m, "key control+l")
	step(&m, "type about:memory")
	step(&m, "key enter")
	costs := ""
	for _ in 0 ..< 20 {
		time.sleep(SITE_AGAIN)
		costs = window_text(&m)
		if strings.contains(costs, "Memory and time") {
			break
		}
	}
	step(&m, "key page_down")
	time.sleep(SITE_AGAIN)
	more := window_text(&m)
	errors := strings.builder_make()
	first, count := "", "0"
	lines := costs
	for line in strings.split_lines_iterator(&lines) {
		if at := strings.index(line, " errors in scripts:"); at >= 0 {
			count = strings.trim_space(line[:at])
		} else if count != "0" && first == "" {
			first = strings.trim_left(line, "•- ")
		}
	}
	bad := said_wrong(string(read_file(m.log)))
	fmt.sbprintf(&errors, "%s\n%s\nWords: %s\n\n-- What it shows --\n%s\n\n-- What it cost --\n%s\n%s\n\n%s\n", s.name, s.address, s.words, text, costs, more, bad)
	write_file(site_path(s, "txt"), errors.buf[:])
	state := "crash" if bad != "" else "ok" if found_after >= 0 else "MISSING"
	time_text := fmt.tprintf("%.1fs", found_after if found_after >= 0 else took)
	write_file(site_path(s, "line"), transmute([]u8)fmt.tprintf("  %-14s %-8s %6s  %4s errors  %s", s.name, state, time_text, count, first))
	machine_halt(&m)
}
