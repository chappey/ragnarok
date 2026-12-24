package meta

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"

// Finds mistakes without a machine: `check` has the compiler look at everything, and `test` runs tests/ on this computer.
// `test --vm` starts a machine, and sees whether it works.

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
	append(&jobs,
		check_job(KERNEL, {"kernel"}, FLAGS, {vet}),
		check_job("tests", {"tests", "-no-entry-point"}, TEST_FLAGS),
		check_job("conform-web", {"meta/conform_web"}, TEST_FLAGS),
		check_job("conform-js on Windows", {"meta/conform_js", "-target:windows_amd64"}, TEST_FLAGS),
		check_job("conform-js on Linux", {"meta/conform_js", "-target:linux_amd64"}, TEST_FLAGS),
		check_job("meta on Windows", {"meta", "-target:windows_amd64"}, META_FLAGS),
		check_job("meta on Linux", {"meta", "-target:linux_amd64"}, META_FLAGS),
	)
	if !jobs_run(&s, jobs[:], o) {
		jobs_fail(jobs[:])
	}
	fmt.printfln("Checked %d targets in %.1f s", len(jobs), time.duration_seconds(time.tick_since(began)))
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
	// One thread: the libraries make their tables when they are first used, as each program of the system has only one.
	command: [dynamic]string
	append(&command, "odin", "test", "tests", "-out:build/tests.exe", "-define:ODIN_TEST_FANCY=false", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_LOG_LEVEL=warning")
	append(&command, ..TEST_FLAGS)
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

BOOT_LIMIT :: 90 * time.Second // our choice: several times what a slow computer takes
HALT_LIMIT :: 15 * time.Second

// Builds the system, starts it without a window, has it do a few things, and turns it off again.
vm_test :: proc(args: []string) {
	o := options_read(args)
	if o.ephemeral || o.headless || o.forward != 0 || o.files != "" {
		fail("test --vm only takes --rpc=<port>, --sign, and the options of a build")
	}
	if o.rpc == 0 {
		o.rpc = port_free()
	}
	system_build(o.build, o.sign)
	o.ephemeral = true // nothing that it writes stays

	command := concat(prepare_vm(o), HEADLESS)
	log_path := fmt.tprintf("%s/com1.txt", vm_folder())
	log, log_err := os.open(log_path, {.Write, .Create, .Trunc, .Inheritable})
	keys, typed, pipe_err := os.pipe()
	if log_err != nil || pipe_err != nil {
		fail("cannot make a place for COM1")
	}
	began := time.tick_now()
	vm_start(command, keys, log)
	fmt.printfln("QEMU is process %d, at port %d", g_vm.pid, o.rpc)

	// The firmware talks on the same channel until the kernel begins, so nobody listens before that.
	wire := Wire{broken = "the kernel does not start"}
	for wire.broken != "" {
		if _, err := os.process_wait(g_vm, 0); err != .Timeout {
			vm_test_fail(log_path, "QEMU ended")
		}
		if time.tick_since(began) > BOOT_LIMIT {
			vm_test_fail(log_path, wire.broken)
		}
		time.sleep(100 * time.Millisecond)
		if strings.contains(string(read_file(log_path)), "=== Ragnarok ===") {
			wire_close(&wire)
			wire = rpc_try({port = o.rpc}, 1)
		}
	}	result, screen := rpc_ask(&wire, "windows", "{}")
	if _, has_windows := screen["windows"].(json.Array); !has_windows {
		vm_test_fail(log_path, fmt.tprintf("the window manager makes no sense: %s", result))
	}
	fmt.printfln("  The desktop is there after %.1f s", time.duration_seconds(time.tick_since(began)))

	// Over the files disk and back, through three programs and two pipes
	tool_test(&wire, log_path, `{"tools":[["sort"]],"stdin":"two\none\ntwo\n","dir":["1:/"],"save":"1:/meta-test.txt"}`, "")
	tool_test(&wire, log_path, `{"tools":[["grep","-n","t","1:/meta-test.txt"],["sort","-r"]],"dir":["1:/"]}`, "3:two\n2:two\n")
	tool_test(&wire, log_path, `{"tools":[["ls","0:/"]],"dir":["0:/"]}`, "PROGRAMS")
	fmt.println("  Tools, pipes and both disks work")
	wire_close(&wire)

	os.write(typed, transmute([]u8)string("halt\n"))
	state, err := os.process_wait(g_vm, HALT_LIMIT)
	if err != nil {
		vm_test_fail(log_path, "it does not turn itself off")
	}
	g_vm = {}
	os.close(log)
	said := string(read_file(log_path))
	bad := said_wrong(said)
	os.remove_all(vm_folder())
	if state.exit_code != 0 || bad != "" {
		fmt.eprint(said)
		fail("QEMU ended with %d; %s", state.exit_code, bad)
	}
	fmt.printfln("Good: it started, worked and turned itself off in %.1f s", time.duration_seconds(time.tick_since(began)))
}

// Runs a line of tools that has to put out this, or something with this in it if that is not the end of a line.
tool_test :: proc(wire: ^Wire, log_path, params, wanted: string) {
	result, object := rpc_ask(wire, "call", params)
	out, _ := object["stdout"].(json.String)
	same := out == wanted if wanted == "" || strings.has_suffix(wanted, "\n") else strings.contains(out, wanted)
	if !(object["ok"].(json.Boolean) or_else false) || !same {
		vm_test_fail(log_path, fmt.tprintf("call %s gave %s", params, result))
	}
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

vm_test_fail :: proc(log_path, why: string) -> ! {
	if data, err := os.read_entire_file(log_path, context.allocator); err == nil {
		fmt.eprint(string(data))
	}
	fail("%s", why)
}

// A port that nobody listens at. Another program could take it before we do, but hardly will.
port_free :: proc() -> int {
	socket, err := net.listen_tcp({net.IP4_Loopback, 0})
	if err != nil {
		fail("cannot find a free port: %v", err)
	}
	defer net.close(socket)
	end, end_err := net.bound_endpoint(socket)
	if end_err != nil {
		fail("cannot find a free port: %v", end_err)
	}
	return end.port
}
