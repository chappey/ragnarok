package self_test

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"
import "../build"
import "../host"
import "../vm"
import "../ota"

/*
Boots the system in QEMU and has it do what the scripts in meta/self-test say. Each script gets a machine with an empty disk of
its own, on 1 core and on 8. A script has one step in each line:

  # why                  nothing
  run <line>             utilities, with | and > and "words with spaces". They have to succeed
  says <text>            the last run put that out
  console <line>         typed over COM1, all of it at once
  prints <text>          COM1 has a line with only that, or gets it
  open <app> [<path>]    and its window has to come
  key <key>              such as enter, control+s or super+r, to the window that has the keys
  type <text>            the same with text
  shows <text>           that window has this in one line, or gets it
  click <text>           the first place in it that shows this
  wait window <title>    until there is one
  wait gone <title>      until there is none
  wait ended <program>   until no program of that name runs
  restart                the machine, with the same disk
*/

SCRIPTS         :: "meta/self-test"
SCRIPT_CORES    :: []string{"--cores=1", "--cores=8"}
SCRIPTS_AT_ONCE :: 3 // our choice: each machine keeps several processors busy
STEP_LIMIT      :: 60 * time.Second // our choice, as is the next: many times what a step takes
STEP_MS         :: int(STEP_LIMIT / time.Millisecond)
BOOT_LIMIT      :: 90 * time.Second

@(private = "file")
Machine :: struct {
	wire:    ota.Wire,
	port:    int, // of the bridge
	console: net.TCP_Socket, // COM1
	log:     string, // the file with all that came over COM1
	starts:  int,
	output:  string, // of the last `run`
	why:     string, // what went wrong
}

self_test :: proc(args: []string) {
	o, rest := build.options_take(args)
	script := ""
	machine: vm.Machine_Options
	for arg in rest {
		if name, value := host.option_split(arg); name == "--script" && value != "" {
			script = value
		} else if !vm.machine_option_read(&machine, arg) {
			host.fail("unknown option '%s'. 'help' lists them", arg)
		}
	}
	if script != "" {
		script_run(script, machine)
		return
	}
	build.system_build(o, false)
	vm.files_image_make(vm.EMPTY_IMAGE) // once, before all of them want it
	scripts_run()
}

// Every script on each number of cores, in a process of its own.
@(private = "file")
scripts_run :: proc() {
	Run :: struct {
		name, cores, said: string,
		process:           os.Process,
		began:             time.Tick,
		is_over:           bool,
	}
	files, dir_err := os.read_all_directory_by_path(SCRIPTS, context.allocator)
	if dir_err != nil {
		host.fail("cannot read %s: %v", SCRIPTS, dir_err)
	}
	runs: [dynamic]Run
	for file in files {
		if !strings.has_suffix(file.name, ".txt") {
			continue
		}
		for cores in SCRIPT_CORES {
			append(&runs, Run{name = strings.trim_suffix(file.name, ".txt"), cores = cores})
		}
	}
	began := time.tick_now()
	started, running, failed := 0, 0, 0
	for started < len(runs) || running > 0 {
		if started < len(runs) && running < SCRIPTS_AT_ONCE {
			r := &runs[started]
			r.said, r.began = fmt.tprintf("%s/said-%d.txt", vm.folder(), started), time.tick_now()
			said, err := os.open(r.said, {.Write, .Create, .Trunc, .Inheritable})
			if err == nil {
				r.process, err = os.process_start({command = {host.g_own_path, "self-test", fmt.tprintf("--script=%s", r.name), r.cores}, stdout = said, stderr = said})
				os.close(said)
			}
			if err != nil {
				host.fail("cannot start %s: %v", r.name, err)
			}
			host.tie(r.process)
			started += 1
			running += 1
			continue
		}
		time.sleep(20 * time.Millisecond)
		for &r in runs[:started] {
			if r.is_over {
				continue
			}
			state, err := os.process_wait(r.process, 0)
			if err == .Timeout {
				continue
			}
			r.is_over = true
			running -= 1
			good := err == nil && state.exit_code == 0
			fmt.printfln("  %s  %-10s %s  [%.1fs]", "ok    " if good else "FAILED", r.name, r.cores, time.duration_seconds(time.tick_since(r.began)))
			if !good {
				failed += 1
				fmt.eprint(string(host.read_file(r.said)))
			}
		}
	}
	os.remove_all(vm.folder())
	if failed > 0 {
		host.fail("%d of %d self-tests failed", failed, len(runs))
	}
	fmt.printfln("  self-test  %d passed  [%.1fs]", len(runs), time.duration_seconds(time.tick_since(began)))
}

// One script, with what was built last.
@(private = "file")
script_run :: proc(name: string, machine: vm.Machine_Options) {
	path := fmt.tprintf("%s/%s.txt", SCRIPTS, name)
	text := string(host.read_file(path))

	o := vm.Options{rpc = vm.port_free(), ephemeral = true, headless = true, machine = machine}
	if o.machine.memory == 0 {
		o.machine.memory = vm.MEMORY_RUN
	}
	m := Machine{port = o.rpc, log = fmt.tprintf("%s/com1.txt", vm.folder())}
	// COM1 is a socket and not stdio: on Windows QEMU drops what it reads from stdio while the FIFO of the port is full, which it
	// is after 14 bytes. https://github.com/qemu/qemu/blob/v11.2.0/chardev/char-win-stdio.c
	com1 := vm.port_free()
	console := fmt.tprintf("socket,id=com1,host=127.0.0.1,port=%d,server=on,wait=off,logfile=%s", com1, m.log)
	command := vm.prepare(o)
	vm.start(host.concat(command, {"-display", "none", "-chardev", console, "-serial", "chardev:com1"}, vm.SILENT), nil, os.stdout, os.stderr)

	why := console_open(&m, com1)
	if why == "" {
		why = machine_ready(&m)
	}
	if why != "" {
		machine_fail(&m, why)
	}
	number := 0
	for line in strings.split_lines_iterator(&text) {
		number += 1
		step := strings.trim_space(line)
		if step == "" || step[0] == '#' {
			continue
		}
		if !step_do(&m, step) {
			machine_fail(&m, fmt.tprintf("%s:%d: %s: %s", path, number, step, m.why))
		}
	}

	ota.wire_close(&m.wire)
	console_send(&m, "halt\n")
	if _, err := os.process_wait(host.g_child, STEP_LIMIT); err != nil {
		machine_fail(&m, "it does not turn itself off")
	}
	host.g_child = {}
	if wrong := log_wrong(&m); wrong != "" {
		machine_fail(&m, wrong)
	}
	os.remove_all(vm.folder())
}

// Shows the end of the log, and ends the machine.
@(private = "file")
machine_fail :: proc(m: ^Machine, why: string) -> ! {
	LINES :: 30 // our choice
	if data, err := os.read_entire_file(m.log, context.allocator); err == nil {
		lines := strings.split_lines(strings.trim_space(string(data)))
		for line in lines[max(len(lines) - LINES, 0):] {
			fmt.eprintln(line)
		}
	}
	host.fail("%s", why)
}

// The first line of the log that says that the kernel or a program failed.
@(private = "file")
log_wrong :: proc(m: ^Machine) -> string {
	data, _ := os.read_entire_file(m.log, context.allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		for mark in ([]string{"PANIC", "Exception: ", " at RIP=", "WARN] Task "}) {
			if strings.contains(line, mark) {
				return line
			}
		}
	}
	return ""
}

@(private = "file")
console_open :: proc(m: ^Machine, port: int) -> (why: string) {
	for began := time.tick_now(); time.tick_since(began) < STEP_LIMIT; {
		time.sleep(20 * time.Millisecond)
		err: net.Network_Error
		if m.console, err = net.dial_tcp(net.IP4_Loopback, port); err == nil {
			return ""
		}
		if _, wait_err := os.process_wait(host.g_child, 0); wait_err != .Timeout {
			break
		}
	}
	return "QEMU does not start"
}

@(private = "file")
console_send :: proc(m: ^Machine, text: string) {
	_, _ = net.send_tcp(m.console, transmute([]u8)text) // if it fails, so does what waits for it
}

// Waits until the kernel has started once more, and the bridge answers.
@(private = "file")
machine_ready :: proc(m: ^Machine) -> (why: string) {
	m.starts += 1
	for began := time.tick_now(); time.tick_since(began) < BOOT_LIMIT; {
		time.sleep(20 * time.Millisecond)
		if _, err := os.process_wait(host.g_child, 0); err != .Timeout {
			return "QEMU ended"
		}
		// The firmware talks on the same channel as the bridge until the kernel begins.
		log, _ := os.read_entire_file(m.log, context.allocator)
		if strings.count(string(log), "=== Ragnarok ===") < m.starts {
			continue
		}
		if strings.contains(string(log), "PANIC") {
			return "the kernel stopped"
		}
		if m.wire = ota.rpc_try({port = m.port}, 4); m.wire.broken == "" {
			return ""
		}
		ota.wire_close(&m.wire)
	}
	return "the desktop does not come"
}

@(private = "file")
step_do :: proc(m: ^Machine, step: string) -> (ok: bool) {
	verb, _, rest := strings.partition(step, " ")
	switch verb {
	case "run":
		object := ask(m, "call", line_params(rest)) or_return
		m.output, _ = object["stdout"].(json.String)
		if code := ota.json_int(object["code"]); code != 0 {
			return wrong(m, "it ended with %d: %v%v", code, m.output, object["stderr"])
		}
	case "says":
		if !strings.contains(m.output, rest) {
			return wrong(m, "it was: %s", m.output)
		}
	case "console":
		console_send(m, fmt.tprintf("%s\n", rest))
	case "prints":
		line := fmt.tprintf("\n%s\r", rest)
		for began := time.tick_now(); time.tick_since(began) < STEP_LIMIT; {
			log, _ := os.read_entire_file(m.log, context.allocator)
			if strings.contains(string(log), line) {
				return true
			}
			time.sleep(50 * time.Millisecond)
		}
		return wrong(m, "it does not come")
	case "open":
		words := words_split(rest)
		ask(m, "open", fmt.tprintf(`{{"name":%s,"args":%s}}`, ota.json_text(words[0]), json_list(words[1:]))) or_return
	case "key":
		keys := strings.split(rest, "+")
		ask(m, "input", fmt.tprintf(`{{"key":%s,"modifiers":%s}}`, ota.json_text(keys[len(keys) - 1]), json_list(keys[:len(keys) - 1]))) or_return
	case "type":
		ask(m, "input", fmt.tprintf(`{{"text":%s}}`, ota.json_text(rest))) or_return
	case "shows":
		text_find(m, rest) or_return
	case "click":
		x, y := text_find(m, rest) or_return
		screen := ask(m, "windows", "{}") or_return
		for value in screen["windows"].(json.Array) or_else nil {
			w := value.(json.Object) or_else nil
			if w["focused"].(json.Boolean) or_else false {
				x, y = x + ota.json_int(w["x"]), y + ota.json_int(w["y"])
				ask(m, "input", fmt.tprintf(`{{"mouse_move":[%d,%d],"mouse_button":"left"}}`, x, y)) or_return
				return true
			}
		}
		return wrong(m, "no window has the keys")
	case "wait":
		what, _, text := strings.partition(rest, " ")
		ask(m, "wait", fmt.tprintf(`{{"%s":%s,"timeout_ms":%d}}`, what, ota.json_text(text), STEP_MS)) or_return
	case "restart":
		ota.wire_close(&m.wire)
		console_send(m, "reboot\n")
		m.why = machine_ready(m)
		return m.why == ""
	case:
		return wrong(m, "there is no such step")
	}
	return true
}

@(private = "file")
wrong :: proc(m: ^Machine, format: string, args: ..any) -> bool {
	m.why = fmt.tprintf(format, ..args)
	return false
}

// One request to the bridge. Services 24
@(private = "file")
ask :: proc(m: ^Machine, method, params: string) -> (object: json.Object, ok: bool) #optional_ok {
	result: string
	result, object, m.why = ota.rpc_call(&m.wire, method, params, STEP_LIMIT + 10 * time.Second)
	if m.why == "" && !(object["ok"].(json.Boolean) or_else true) {
		m.why = result[:min(len(result), 2000)]
	}
	return object, m.why == ""
}

// Waits until the window with the keys shows the words, and returns a point on them there.
@(private = "file")
text_find :: proc(m: ^Machine, wanted: string) -> (x, y: int, ok: bool) {
	shown: string
	for began := time.tick_now(); time.tick_since(began) < STEP_LIMIT; {
		_, object, _ := ota.rpc_call(&m.wire, "text", "{}", STEP_LIMIT) // a program that is busy may not tell yet
		if m.wire.broken != "" {
			return 0, 0, wrong(m, "%s", m.wire.broken)
		}
		line := strings.builder_make()
		for value in object["pieces"].(json.Array) or_else nil {
			piece := value.(json.Object) or_else nil
			text := piece["text"].(json.String) or_else ""
			if strings.builder_len(line) > 0 {
				strings.write_byte(&line, '\n' if piece["new_line"].(json.Boolean) or_else false else ' ')
			}
			strings.write_string(&line, text)
			if strings.contains(strings.to_string(line), wanted) {
				height := ota.json_int(piece["height"])
				return ota.json_int(piece["x"]) + height / 2, ota.json_int(piece["y"]) + height / 2, true
			}
		}
		shown = strings.to_string(line)
		time.sleep(200 * time.Millisecond)
	}
	return 0, 0, wrong(m, "it shows:\n%s", shown)
}

// A line of utilities as what `call` takes. It gets the volumes that it names, and the first one of ours.
@(private = "file")
line_params :: proc(line: string) -> string {
	all := words_split(line)
	pipe, words: [dynamic]string
	volumes := []string{"1:/", "0:/"} if strings.contains(line, "0:/") else []string{"1:/"}
	save := ""
	for word, i in all {
		if word == ">" && i + 2 == len(all) {
			save = fmt.tprintf(`,"save":%s`, ota.json_text(all[i + 1]))
			break
		}
		if word == "|" {
			append(&pipe, json_list(words[:]))
			clear(&words)
		} else {
			append(&words, word)
		}
	}
	append(&pipe, json_list(words[:]))
	return fmt.tprintf(`{{"tools":[%s],"dir":%s,"timeout_ms":%d%s}}`, strings.join(pipe[:], ","), json_list(volumes), STEP_MS, save)
}

// At spaces, but for those between two ".
@(private = "file")
words_split :: proc(line: string) -> []string {
	words: [dynamic]string
	for part, i in strings.split(line, "\"") {
		if i % 2 == 1 {
			append(&words, part)
		} else {
			append(&words, ..strings.fields(part))
		}
	}
	return words[:]
}

@(private = "file")
json_list :: proc(words: []string) -> string {
	parts := make([]string, len(words))
	for word, i in words {
		parts[i] = ota.json_text(word)
	}
	return fmt.tprintf("[%s]", strings.join(parts, ","))
}
