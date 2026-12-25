package meta

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math/rand"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

// Finds mistakes without a machine: `check` has the compiler look at everything, and `test` runs tests/ on this computer.
// `test --vm` starts machines, and has each do what a file in tests/vm/ says. scenario.odin

// This one says that a program of the system is only looked at from outside, and so needs no program_main.
HOST_FLAG :: "-define:HOST=true"
TEST_FLAGS :: []string{"-collection:lib=userspace/lib", "-vet", "-strict-style"}

check :: proc(args: []string) {
	o, rest := build_options_take(args)
	if len(rest) > 0 {
		fail("unknown option '%s'\n%s", rest[0], USAGE)
	}
	began := time.tick_now()
	// The compiler wants to see the files that others load. No stamp fits these, so a build makes the real ones.
	if !os.exists(PUBLIC_FILE) {
		key_open(BUILD_KEY_FILE)
	}
	faults := docs_check()
	names := concat(PROGRAMS, AWAY)
	for name in names[:EMBEDDED] {
		if path := fmt.tprintf("build/%s.exe", name); !os.exists(path) {
			write_file(path, nil)
		}
	}
	s: Sources
	vet := vet_packages(&s)
	jobs: [dynamic]Job
	for name in names {
		folder := fmt.tprintf("userspace/programs/%s", name)
		append(&jobs, check_job(name, {folder}, FLAGS, {vet}, away_flags(&s, folder, o)))
	}
	append(&jobs, check_job(KERNEL, {"kernel"}, FLAGS, {vet}))
	append(&jobs, ..host_checks())
	if !jobs_run(&s, jobs[:], o) {
		jobs_fail(jobs[:])
	}
	docs_fail(faults)
	fmt.printfln("Checked %d targets in %.1f s", len(jobs), time.duration_seconds(time.tick_since(began)))
}

// What a build of the system does not look at.
host_checks :: proc() -> []Job {
	return slice.clone([]Job{
		check_job("tests", {"tests", "-no-entry-point", HOST_FLAG}, TEST_FLAGS),
		check_job("conform-web", {"meta/conform_web"}, TEST_FLAGS),
		check_job("conform-js on Windows", {"meta/conform_js", "-target:windows_amd64"}, TEST_FLAGS),
		check_job("conform-js on Linux", {"meta/conform_js", "-target:linux_amd64"}, TEST_FLAGS),
		check_job("meta on Windows", {"meta", "-target:windows_amd64"}, META_FLAGS),
		check_job("meta on Linux", {"meta", "-target:linux_amd64"}, META_FLAGS),
	})
}

check_job :: proc(name: string, flags: ..[]string) -> Job {
	return {name = name, commands = one_command(concat({"odin", "check"}, concat(..flags)))}
}

one_command :: proc(command: []string) -> [][]string {
	commands := make([][]string, 1)
	commands[0] = command
	return commands
}

test :: proc(args: []string) {
	rest: [dynamic]string
	in_machine := false
	for arg in args {
		if arg == "--vm" {
			in_machine = true
		} else {
			append(&rest, arg)
		}
	}
	if in_machine {
		vm_test(rest[:])
		return
	}
	if len(rest) > 1 || len(rest) == 1 && strings.has_prefix(rest[0], "-") {
		fail("test takes a part of a name, or --vm\n%s", USAGE)
	}
	command: [dynamic]string
	append(&command, ..test_command())
	if len(rest) == 1 {
		names := tests_named(rest[0])
		if len(names) == 0 {
			fail("no test in tests/ has '%s' in its name", rest[0])
		}
		append(&command, fmt.tprintf("-define:ODIN_TEST_NAMES=%s", strings.join(names, ",")))
	}
	began := time.tick_now()
	if !finish(start(command[:])) {
		fail("the tests failed")
	}
	fmt.printfln("All good in %.1f s", time.duration_seconds(time.tick_since(began)))
}

// One thread: the libraries make their tables when they are first used, as each program of the system has only one.
test_command :: proc() -> []string {
	return concat({
		"odin", "test", "tests", "-out:build/tests.exe", HOST_FLAG, "-define:ODIN_TEST_FANCY=false", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_LOG_LEVEL=warning",
	}, TEST_FLAGS)
}

// The tests with that in their name, or in the name of their file, as core:testing wants them.
tests_named :: proc(part: string) -> []string {
	names: [dynamic]string
	s: Sources
	for path in package_files(&s, "tests") {
		text := string(read_file(path))
		is_test := false
		for line in strings.split_lines_iterator(&text) {
			if is_test {
				name, _, _ := strings.partition(line, " ")
				if strings.contains(name, part) || strings.contains(path[len("tests/"):], part) {
					append(&names, fmt.tprintf("tests.%s", name))
				}
			}
			is_test = line == "@(test)"
		}
	}
	return names[:]
}

// -- A machine --

// Our choices: several times what it takes. patience.odin says what comes after them
BOOT_LIMIT :: 90 * time.Second
HALT_LIMIT :: 15 * time.Second

// One without a window, which a scenario drives.
Machine :: struct {
	port:    int,
	log:     string, // the file with what it says over COM1
	said:    ^os.File,
	errors:  string, // the file with what QEMU says itself
	keys:    ^os.File, // to COM1
	wire:    Wire,
	options: Machine_Options,
	begun:   string, // the request that nobody has waited for yet, or ""
	midway:  bool, // a scenario has seen that it is under way, and counts on that
	output:  string, // of the last line of tools
	starts:  int,
	began:   time.Tick,
	seen:    Seen, // whether it did something lately
	name:    string, // of the scenario, for the files that say why it failed
	home:    int, // the port of the web server for it, or 0
}

// Builds the system, and has a machine go through each scenario. Nothing that they write stays.
vm_test :: proc(args: []string) {
	rest, names, wanted: [dynamic]string // the last: what each machine is to have
	times := 0
	for arg in args {
		name, value := option_split(arg)
		if name == "--times" {
			ok: bool
			if times, ok = strconv.parse_int(value, 10); !ok || times < 1 || times > 64 {
				fail("--times is how many machines start, from 1 to 64")
			}
		} else if strings.has_prefix(arg, "-") {
			append(&rest, arg)
			ignored: Machine_Options
			if machine_option_read(&ignored, arg) {
				append(&wanted, arg)
			}
		} else {
			append(&names, arg)
		}
	}
	o := options_read(rest[:])
	if o.headless || o.forward != 0 || o.files != "" {
		fail("test --vm only takes --rpc=<port>, --times=<n>, --sign, --ephemeral, names of scenarios, and the options of a machine and of a build")
	}
	files := scenarios_named(names[:])
	if !o.ephemeral {
		system_build(o.build, o.sign)
	}
	o.ephemeral = true
	if len(files) == 1 && times <= 1 {
		vm_test_one(o, files[0], wanted[:])
		return
	}
	vm_test_all(o, files, max(times, len(files)), wanted[:])
}

/*
Starts so many machines at once, which share the scenarios out and begin again at the first. Each belongs to a process of
its own, so that one that fails takes no other with it, and all of them are counted.
*/
vm_test_all :: proc(o: Options, files: []string, count: int, wanted: []string = nil) {
	Child :: struct {
		process: os.Process,
		file:    string,
		said:    string,
		began:   time.Tick,
		runs:    bool,
		places:  bool, // it has one
	}
	at_once := o.build.jobs if o.build.counted else places_count()
	empty_image_make() // once, before all of them want it
	children := make([]Child, count)
	began := time.tick_now()
	started, running, failed := 0, 0, 0
	told := false
	for started < count || running > 0 {
		for started < count && running < at_once {
			c := &children[started]
			c.file, c.began, c.runs = files[started % len(files)], time.tick_now(), true
			c.said = fmt.tprintf("%s/said%d.txt", vm_folder(), started)
			said, err := os.open(c.said, {.Write, .Create, .Trunc, .Inheritable})
			if err != nil {
				fail("cannot write %s: %v", c.said, err)
			}
			command: [dynamic]string
			append(&command, g_own_path, "test", "--vm", "--ephemeral", c.file)
			append(&command, ..wanted)
			if o.rpc != 0 {
				append(&command, fmt.tprintf("--rpc=%d", o.rpc + started))
			}
			c.process, err = os.process_start({command = command[:], stdout = said, stderr = said})
			os.close(said)
			if err != nil {
				fail("cannot run %s: %v", command[0], err)
			}
			host_tie(c.process)
			started += 1
			running += 1
		}
		time.sleep(10 * time.Millisecond)
		for &c, i in children[:started] {
			if !c.runs {
				continue
			}
			state, err := os.process_wait(c.process, 0)
			if err == .Timeout {
				if c.places {
					continue
				}
				said := string(read_file(c.said))
				c.places = strings.contains(said, PLACE_HAS)
				if !c.places && strings.contains(said, PLACE_WAITS) {
					c.began = time.tick_now() // so that its time is without that
					if !told {
						told = true
						fmt.printfln("  Some wait: this computer has places for %d machines that are tested, and only so much memory", places_count())
					}
				}
				delete(said)
				continue
			}
			c.runs = false
			running -= 1
			good := err == nil && state.exit_code == 0
			fmt.printfln("  %s %2d %-24s %5.1f s", "ok    " if good else "FAILED", i + 1, scenario_name(c.file), time.duration_seconds(time.tick_since(c.began)))
			if !good {
				failed += 1
				fmt.eprint(string(read_file(c.said)))
			}
		}
	}
	os.remove_all(vm_folder())
	if failed > 0 {
		fail("%d of %d machines failed", failed, count)
	}
	fmt.printfln("Good: %d machines, up to %d at once, started, worked and turned themselves off in %.1f s", count, min(count, at_once), time.duration_seconds(time.tick_since(began)))
}

vm_test_one :: proc(o: Options, file: string, wanted: []string) {
	o := o
	steps, machine := scenario_read(file)
	o.machine = {}
	for arg in concat(machine, wanted) { // the command line is last, so it wins
		machine_option_read(&o.machine, arg)
	}
	place_take(o.machine)
	o.machine.control = port_free()
	if o.rpc == 0 {
		o.rpc = port_free()
	}
	m := Machine{options = o.machine, port = o.rpc, name = scenario_name(file)}
	machine_start(&m, o)
	fmt.printfln(PLACE_HAS + " %d, at port %d", g_vm.pid, m.port)
	machine_ready(&m)
	fmt.printfln("  The desktop is there after %.1f s", time.duration_seconds(time.tick_since(m.began)))
	for step in steps {
		scenario_step(&m, file, step)
	}
	fmt.printfln("  All %d steps of %s work", len(steps), file)
	machine_halt(&m)
	fmt.printfln("Good: it started, worked and turned itself off in %.1f s", time.duration_seconds(time.tick_since(m.began)))
}

machine_start :: proc(m: ^Machine, o: Options) {
	command := concat(prepare_vm(o), headless(o))
	m.log = fmt.tprintf("%s/com1.txt", vm_folder())
	typed, keys, pipe_err := os.pipe()
	log_err: os.Error
	m.said, log_err = os.open(m.log, {.Write, .Create, .Trunc, .Inheritable})
	if log_err != nil || pipe_err != nil {
		fail("cannot make a place for COM1")
	}
	m.errors = fmt.tprintf("%s/errors.txt", vm_folder())
	errors, errors_err := os.open(m.errors, {.Write, .Create, .Trunc, .Inheritable})
	if errors_err != nil {
		fail("cannot make a place for what QEMU says: %v", errors_err)
	}
	m.keys, m.began = keys, time.tick_now()
	vm_start(command, typed, m.said, errors)
	os.close(errors)
}

// Waits until the machine has started once more, and its desktop is there.
machine_ready :: proc(m: ^Machine) {
	m.starts += 1
	p := patience_begin(m, BOOT_LIMIT)
	// The firmware talks on the same channel until the kernel begins, so nobody listens before that.
	for strings.count(string(read_file(m.log)), "=== Ragnarok ===") < m.starts {
		machine_wait(m, &p, "the kernel does not start")
	}
	for {
		m.wire = rpc_try({port = m.port}, 4)
		if m.wire.broken == "" {
			m.wire.machine = m
			_, screen, why := rpc_call(&m.wire, "windows", "{}", BOOT_LIMIT)
			if _, has_windows := screen["windows"].(json.Array); !has_windows {
				machine_fail(m, fmt.tprintf("the window manager makes no sense: %s", why))
			}
			return
		}
		why := m.wire.broken
		wire_close(&m.wire)
		machine_wait(m, &p, why)
	}
}

machine_wait :: proc(m: ^Machine, p: ^Patience, why: string) {
	if state, err := os.process_wait(g_vm, 0); err != .Timeout {
		g_vm = {}
		machine_fail(m, ended_text(m, state, err))
	}
	if bad := said_wrong(string(read_file(m.log))); strings.contains(bad, "PANIC") { // and nothing comes after it
		machine_fail(m, bad)
	}
	if end := patience_end(m, p); end != "" {
		machine_fail(m, fmt.tprintf("%s; %s", why, end))
	}
	time.sleep(20 * time.Millisecond)
}

// As if somebody had pulled the plug: nobody in there gets to do anything first.
machine_cut :: proc(m: ^Machine) {
	wire_close(&m.wire)
	m.begun = ""
	if why := control(m.options.control, {"system_reset", "{}"}); why != "" {
		machine_fail(m, why)
	}
	machine_ready(m)
}

// What a person would do who has only COM1, as nothing there can be called to do it.
machine_restart :: proc(m: ^Machine) {
	wire_close(&m.wire)
	os.write(m.keys, transmute([]u8)string("reboot\n"))
	machine_ready(m)
}

machine_halt :: proc(m: ^Machine) {
	if g_vm.pid == 0 { // it did so itself
		return
	}
	os.write(m.keys, transmute([]u8)string("halt\n"))
	machine_off(m)
}

machine_off :: proc(m: ^Machine) {
	wire_close(&m.wire)
	p := patience_begin(m, HALT_LIMIT)
	state, err := os.process_wait(g_vm, 100 * time.Millisecond)
	for err == .Timeout {
		if end := patience_end(m, &p); end != "" {
			machine_fail(m, fmt.tprintf("it does not turn itself off; %s", end))
		}
		state, err = os.process_wait(g_vm, 100 * time.Millisecond)
	}
	g_vm = {}
	os.close(m.said)
	bad := said_wrong(string(read_file(m.log)))
	if err != nil || state.exit_code != 0 || bad != "" {
		machine_fail(m, fmt.tprintf("%s; %s", ended_text(m, state, err), bad) if bad != "" else ended_text(m, state, err))
	}
	fmt.eprint(string(read_file(m.errors))) // it can warn without ending
	os.remove_all(vm_folder())
}

// The first line of the kernel's log that says that something ended which should not have.
said_wrong :: proc(log: string) -> string {
	log := log
	for line in strings.split_lines_iterator(&log) {
		for mark in ([]string{"PANIC", "Exception: ", " at RIP=", "WARN] Task "}) {
			if strings.contains(line, mark) {
				return line
			}
		}
	}
	return ""
}

// How QEMU ended, with what it said about that. Windows says in hexadecimal why it ended a program itself:
// https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-erref/596a1078-e883-4972-9bbc-49e60bebca55
ended_text :: proc(m: ^Machine, state: os.Process_State, err: os.Error) -> string {
	if err != nil {
		return fmt.tprintf("QEMU ended, and nobody knows how: %v", err)
	}
	code := u32(state.exit_code)
	status := fmt.tprintf(" (0x%08X)", code) if code >= 0x8000_0000 else ""
	errors, _ := os.read_entire_file(m.errors, context.allocator)
	said := strings.trim_space(string(errors))
	return fmt.tprintf("QEMU ended with %d%s, and said %s", state.exit_code, status, said if said != "" else "nothing")
}

// Shows the end of what the machine said, and keeps all of it, with what QEMU said and a picture of the screen if there still
// is one.
machine_fail :: proc(m: ^Machine, why: string) -> ! {
	LINES  :: 30 // our choices
	ENDING :: 300 * time.Millisecond // a connection breaks before the process is gone
	why := why
	if g_vm.pid != 0 {
		if state, err := os.process_wait(g_vm, ENDING); err != .Timeout {
			g_vm = {}
			why = fmt.tprintf("%s; %s", why, ended_text(m, state, err))
		}
	}
	kept := fmt.tprintf("build/failed-%s-%d", m.name, os.get_pid())
	if data, err := os.read_entire_file(m.log, context.allocator); err == nil {
		lines := strings.split_lines(strings.trim_space(string(data)))
		for line in lines[max(len(lines) - LINES, 0):] {
			fmt.eprintln(line)
		}
		more := strings.builder_make()
		strings.write_bytes(&more, data)
		if crashes := crashes_text(string(data)); crashes != "" {
			fmt.eprint(crashes)
			fmt.sbprintf(&more, "\n-- What ended programs --\n%s", crashes)
		}
		errors, _ := os.read_entire_file(m.errors, context.allocator)
		fmt.sbprintf(&more, "\n-- Why it failed --\n%s\n-- What QEMU wrote to its error output --\n%s\n", why, string(errors))
		if g_vm.pid != 0 { // where its processors are, as a machine can also stop before it says anything
			answer, wrong := control_ask(m.options.control, {"human-monitor-command", `{"command-line":"info registers -a"}`})
			fmt.sbprintf(&more, "-- Its processors --\n%s\n", answer.(json.String) or_else wrong)
		}
		if os.write_entire_file(fmt.tprintf("%s.txt", kept), more.buf[:]) == nil {
			fmt.eprintfln("All of that is in %s.txt", kept)
		}
	}
	if m.wire.socket != 0 && m.wire.broken == "" {
		if _, object, broken := rpc_call(&m.wire, "screenshot", "{}", 20 * time.Second); broken == "" {
			text, _ := object["png"].(json.String)
			if png, err := base64.decode(text); err == nil && os.write_entire_file(fmt.tprintf("%s.png", kept), png) == nil {
				fmt.eprintfln("Its screen is in %s.png", kept)
			}
		}
	}
	fail("%s", why)
}

/*
A port that nobody listens at, and that no other `meta` takes until this process ends: a file beside what the worktrees
share stands for each, as for the places. They are below those that Windows gives to connections (49152 and up) and Linux
(32768 and up), as it hands these out one after another, so any program could get one before QEMU listens there.
https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/default-dynamic-port-range-tcpip-chang
*/
port_free :: proc() -> int {
	FIRST, COUNT :: 20480, 1024 // our choice
	folder := shared_path("ports")
	if folder != "" && os.make_directory_all(folder) != nil && !os.is_dir(folder) {
		folder = ""
	}
	start := rand.int_max(COUNT)
	for i in 0 ..< COUNT {
		port := FIRST + (start + i) % COUNT
		if folder != "" && !host_hold(fmt.tprintf("%s/%d", folder, port)) {
			continue
		}
		if socket, err := net.listen_tcp({net.IP4_Loopback, port}); err == nil { // another program may have it
			net.close(socket)
			return port
		}
	}
	fail("cannot find a free port")
}
