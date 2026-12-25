package meta

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

/*
Files that say what a machine has to do, one step in each line, for `test --vm`. Each step is a request to the bridge, or
two. There are no variables, conditions or loops on purpose: what needs them is a program that calls `rpc`.

{home} in a step is the address of a web server for the files in tests/vm/home, and {other} the host and port of the same
one as the server of another site; home.odin.

  # why                       nothing
  machine <options>           before all steps: what `run` calls --memory, --cores, --screens, --no-net, --clock and --disk
  run <line>                  a line of tools as at the prompt, with |, > and "words with spaces". It has to succeed
  says <text>                 what the last one put out has that in it
  open <app> [<path>...]      and its window has to come
  type <text>                 with the keys of a US keyboard
  key <key>                   such as enter, control+s or super+shift+m
  click <x> <y>               within the window that has the keys, from its corner
  click <text>                on the first place there that shows it
  shows <text>                that window has this in one line, or gets it within the time of a step. Spaces count as one
  wait window <text>          until there is a window with that in its title
  wait gone <text>            until there is none
  wait ended <program>        until no program of that name runs
  wait log <text>             until the kernel has said that, since the start
  wait volume <path>          until there is one that begins so, such as 2:/, and volume_gone until there is none
  wait still [<ms>]           until no window has drawn for that long, or 300 ms
  wait written <disk> <size>  so much, such as 64K, went to that disk since the last `begin`. It goes on meanwhile, for a cut or
                              unplug in the middle of it, which a time cannot be sure of on a computer that is busy
  text                        print what that window shows, to find out what `shows` and `click` can name
  picture <name>              save the screen as build/<name>.png, to look at
  restart                     the machine, with the same disks
  begin <line>                as run, but the next step does not wait for it if it is one of those below. Any other one
                              waits, and it may have failed: `says` has what it put out, and what it complained of
  button                      the one for the power, pressed for a moment
  off                         until the machine has turned itself off, which ends it
  cut [<ms>]                  the power, after so long at least, and start again. What was written to a disk is there
  unplug <disk> [<ms>]        one that --disk has made, after so long
  plug <disk>                 the same one again
  change <disk> <name> <text> while it is out, as another computer would: it has only that file on its first volume then
*/

SCENARIOS  :: "tests/vm"
// Our choices. What comes after them goes by what the machine does: patience.odin
STEP_LIMIT :: 30 * time.Second // for what a step waits for
ASK_MS     :: 10_000 // for one question whether it is there
TOOL_MS    :: 300_000 // for a line of tools, which cannot be asked again

Step :: struct {
	number:     int, // of its line
	line:       string,
	verb, rest: string,
}

// Files by their path, or those in tests/vm/ with that in their name. All of these if there is no name.
scenarios_named :: proc(names: []string) -> []string {
	found, err := os.read_all_directory_by_path(SCENARIOS, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", SCENARIOS, err)
	}
	ours: [dynamic]string
	for file in found {
		if strings.has_suffix(file.name, ".txt") {
			append(&ours, fmt.tprintf("%s/%s", SCENARIOS, file.name))
		}
	}
	slice.sort(ours[:])
	if len(names) == 0 {
		return ours[:]
	}
	files: [dynamic]string
	for name in names {
		if os.is_file(name) {
			append(&files, name)
			continue
		}
		before := len(files)
		for path in ours {
			if strings.contains(scenario_name(path), name) {
				append(&files, path)
			}
		}
		if len(files) == before {
			fail("there is no file '%s', and none in %s has that in its name", name, SCENARIOS)
		}
	}
	return files[:]
}

scenario_name :: proc(path: string) -> string {
	name := path[strings.last_index_any(path, "/\\") + 1:]
	return strings.trim_suffix(name, ".txt")
}

// All of it is read before a machine starts, so that a slip in the last line does not take a start to find. `machine` is what stands at its top.
scenario_read :: proc(path: string) -> (all: []Step, machine: []string) {
	steps: [dynamic]Step
	options: [dynamic]string
	wanted: Machine_Options
	text := string(read_file(path))
	number := 0
	for whole in strings.split_lines_iterator(&text) {
		number += 1
		line := strings.trim_space(whole)
		if line == "" || line[0] == '#' {
			continue
		}
		verb, _, rest := strings.partition(line, " ")
		step := Step{number, line, verb, strings.trim_space(rest)}
		if verb == "machine" && len(steps) == 0 {
			for word in strings.fields(step.rest) {
				if !machine_option_read(&wanted, word) {
					fail("%s:%d: %s: a machine has no %s", path, number, line, word)
				}
				append(&options, word)
			}
			continue
		}
		if why := step_check(step, wanted); why != "" {
			fail("%s:%d: %s: %s", path, number, line, why)
		}
		append(&steps, step)
	}
	return steps[:], options[:]
}

step_check :: proc(s: Step, m: Machine_Options) -> string {
	words := strings.fields(s.rest)
	is_time :: proc(words: []string) -> bool { // nothing, or how many milliseconds
		if len(words) == 0 {
			return true
		}
		_, good := strconv.parse_uint(words[0], 10)
		return good && len(words) == 1
	}
	switch s.verb {
	case "restart", "button", "off":
		return "nothing follows that" if s.rest != "" else ""
	case "machine":
		return "that stands above all steps"
	case "cut":
		return "" if is_time(words) else "it takes nothing but a number of milliseconds"
	case "unplug", "plug", "change":
		if len(words) == 0 || disk_named(m, words[0]) == nil {
			return "there is no such disk at the top"
		}
		if d := disk_named(m, words[0]); d.nvme || d.path != "" {
			return "only a disk on USB that --disk has made can be pulled out"
		}
		switch s.verb {
		case "unplug": return "" if is_time(words[1:]) else "behind the disk there is only a number of milliseconds"
		case "plug":   return "" if len(words) == 1 else "it takes only a disk"
		}
		return "" if len(words) >= 3 else "it needs the name of a file, and what is in it"
	case "text":
		return "" if s.rest == "" else "nothing follows it"
	case "run", "begin", "says", "open", "type", "key", "picture", "click", "shows":
		return "it needs something behind it" if s.rest == "" else ""
	case "wait":
		what, _, text := strings.partition(s.rest, " ")
		switch what {
		case "window", "gone", "ended", "log", "volume", "volume_gone":
			return "it needs something to wait for" if text == "" else ""
		case "written":
			if len(words) != 3 || disk_named(m, words[1]) == nil {
				return "it needs a disk that is at the top, and a size"
			}
			size_read(words[2])
			return ""
		case "still":
			_, good := strconv.parse_uint(text, 10)
			return "" if good || text == "" else "that is not a number of milliseconds"
		}
		return "it waits for window, gone, ended, log, volume, volume_gone, written or still"
	}
	return "there is no such step; meta/scenario.odin has all of them"
}

disk_named :: proc(m: Machine_Options, name: string) -> ^Disk_Options {
	for &d in m.disks {
		if d.name == name {
			return &d
		}
	}
	return nil
}

scenario_step :: proc(m: ^Machine, path: string, s: Step) {
	stop :: proc(m: ^Machine, path: string, s: Step, why: string) -> ! {
		machine_fail(m, fmt.tprintf("%s:%d: %s: %s", path, s.number, s.line, why))
	}
	begun_end :: proc(m: ^Machine, path: string, s: Step) {
		if m.begun != "" {
			_, object, why := rpc_end(&m.wire, m.begun, STEP_LIMIT)
			m.begun = ""
			if why != "" {
				stop(m, path, s, fmt.tprintf("what was begun before it: %s", why))
			}
			m.output = fmt.tprintf("%v%v", object["stdout"], object["stderr"])
		}
	}
	after :: proc(words: []string) {
		ms, _ := strconv.parse_int(words[0] if len(words) > 0 else "0", 10)
		time.sleep(time.Duration(ms) * time.Millisecond)
	}
	ask :: proc(m: ^Machine, path: string, s: Step, method, params: string) -> json.Object {
		begun_end(m, path, s)
		result, object, why := rpc_call(&m.wire, method, params, STEP_LIMIT)
		if why != "" {
			stop(m, path, s, why)
		}
		if !(object["ok"].(json.Boolean) or_else true) {
			stop(m, path, s, result[:min(len(result), 2000)])
		}
		return object
	}

	wait :: proc(m: ^Machine, path: string, s: Step, params: string) {
		begun_end(m, path, s)
		p := patience_begin(m, STEP_LIMIT)
		for {
			result, object, why := rpc_call(&m.wire, "wait", params, STEP_LIMIT)
			if why != "" {
				stop(m, path, s, why)
			}
			if object["ok"].(json.Boolean) or_else false {
				return
			}
			if status, _ := object["status"].(json.String); status != "timeout" {
				stop(m, path, s, result[:min(len(result), 2000)])
			}
			if end := patience_end(m, &p); end != "" {
				stop(m, path, s, fmt.tprintf("%v; %s", object["stderr"], end))
			}
		}
	}

	s := s
	s.rest = home_put(m, s.rest)
	words := strings.fields(s.rest)
	switch s.verb {
	case "run", "begin":
		params, why := line_params(s.rest, m.options)
		if why != "" {
			stop(m, path, s, why)
		}
		if s.verb == "begin" {
			begun_end(m, path, s)
			for &d in m.options.disks {
				d.written, _ = disk_written(m.options.control, d)
			}
			m.midway = false
			m.begun = rpc_begin(&m.wire, "call", params)
			return
		}
		object := ask(m, path, s, "call", params)
		m.output, _ = object["stdout"].(json.String)
		if code := json_int(object["code"]); code != 0 {
			stop(m, path, s, fmt.tprintf("it ended with %v: %v%v", code, m.output, object["stderr"]))
		}
	case "says":
		begun_end(m, path, s)
		if !strings.contains(m.output, s.rest) {
			stop(m, path, s, fmt.tprintf("it was: %s", m.output))
		}
	case "open":
		names := words_split(s.rest)
		ask(m, path, s, "open", fmt.tprintf(`{{"name":%s,"args":%s}}`, json_text(names[0]), json_list(names[1:])))
	case "type":
		ask(m, path, s, "input", fmt.tprintf(`{{"text":%s}}`, json_text(s.rest)))
	case "key":
		keys := strings.split(s.rest, "+")
		ask(m, path, s, "input", fmt.tprintf(`{{"key":%s,"modifiers":%s}}`, json_text(keys[len(keys) - 1]), json_list(keys[:len(keys) - 1])))
	case "shows":
		begun_end(m, path, s)
		words_wait(m, path, s, stop)
	case "click":
		x, _, y := strings.partition(s.rest, " ")
		dx, x_good := strconv.parse_int(x, 10)
		dy, y_good := strconv.parse_int(y, 10)
		if !x_good || !y_good {
			begun_end(m, path, s)
			dx, dy = words_wait(m, path, s, stop)
		}
		screen := ask(m, path, s, "windows", "{}")
		windows, _ := screen["windows"].(json.Array)
		for value in windows {
			w := value.(json.Object) or_else nil
			if !(w["focused"].(json.Boolean) or_else false) {
				continue
			}
			left, top := json_int(w["x"]), json_int(w["y"])
			ask(m, path, s, "input", fmt.tprintf(`{{"mouse_move":[%d,%d],"mouse_button":"left"}}`, left + dx, top + dy))
			return
		}
		stop(m, path, s, "no window has the keys")
	case "wait":
		what, _, text := strings.partition(s.rest, " ")
		if what == "written" {
			d := disk_named(m.options, words[1])
			p := patience_begin(m, STEP_LIMIT)
			for {
				now, wrong := disk_written(m.options.control, d^)
				if wrong != "" {
					stop(m, path, s, wrong)
				}
				if now - d.written >= int(size_read(words[2])) {
					m.midway = m.begun != ""
					return
				}
				if end := patience_end(m, &p); end != "" {
					stop(m, path, s, fmt.tprintf("it is %d bytes; %s", now - d.written, end))
				}
				time.sleep(5 * time.Millisecond)
			}
		}
		if what == "still" {
			ms := strconv.parse_int(text, 10) or_else 300
			wait(m, path, s, fmt.tprintf(`{{"still_ms":%d,"timeout_ms":%d}}`, ms, ASK_MS + ms))
		} else {
			wait(m, path, s, fmt.tprintf(`{{"%s":%s,"timeout_ms":%d}}`, what, json_text(text), ASK_MS))
		}
	case "text":
		object := ask(m, path, s, "text", "{}")
		line := strings.builder_make()
		for value, i in object["pieces"].(json.Array) or_else nil {
			piece := value.(json.Object) or_else nil
			if i > 0 {
				strings.write_string(&line, "\n    " if piece["new_line"].(json.Boolean) or_else false else " | ")
			}
			strings.write_string(&line, piece["text"].(json.String) or_else "")
		}
		fmt.printfln("  Line %d, what the window shows:\n    %s", s.number, strings.to_string(line))
	case "picture":
		object := ask(m, path, s, "screenshot", "{}")
		file := fmt.tprintf("build/%s.png", s.rest)
		picture_write(file, object)
		fmt.println("  Saved", file)
	case "restart":
		begun_end(m, path, s)
		machine_restart(m)
	case "button":
		if why := control(m.options.control, {"system_powerdown", "{}"}); why != "" {
			stop(m, path, s, why)
		}
	case "off":
		machine_off(m)
	case "cut":
		after(words)
		if m.midway && rpc_is_there(&m.wire, m.begun) {
			stop(m, path, s, "what was begun had come to its end already, so there is nothing to cut")
		}
		machine_cut(m)
	case "unplug":
		after(words[1:])
		if why := disk_unplug(m.options.control, disk_named(m.options, words[0])^); why != "" {
			stop(m, path, s, why)
		}
	case "plug":
		d := disk_named(m.options, words[0])^
		if why := disk_plug(m.options.control, d, disk_path(d, true)); why != "" {
			stop(m, path, s, why)
		}
	case "change":
		_, _, text := strings.partition(strings.trim_space(s.rest[len(words[0]):]), " ")
		d := disk_named(m.options, words[0])^
		disk_make(d, disk_path(d, true), {{name = words[1], data = transmute([]u8)strings.concatenate({text, "\n"})}})
	}
}

// Waits until the window with the keys shows the words of a step, and returns the middle of their place there.
words_wait :: proc(
	m: ^Machine, path: string, s: Step,
	stop: proc(m: ^Machine, path: string, s: Step, why: string) -> !,
) -> (x, y: int) {
	AGAIN :: 100 * time.Millisecond // our choices
	AGAIN_MOST :: 2 * time.Second
	began := time.tick_now()
	wanted := strings.join(strings.fields(s.rest), " ")
	p := patience_begin(m, STEP_LIMIT)
	for {
		lines: [dynamic]string
		line := strings.builder_make()
		_, object, why := rpc_call(&m.wire, "text", "{}", STEP_LIMIT)
		if m.wire.broken != "" {
			stop(m, path, s, why)
		}
		pieces, _ := object["pieces"].(json.Array) // a program that is busy may not tell yet, and then `why` says so
		ends: [dynamic][2]int // of each piece so far in this line: where it is in the text, and its number
		for value, i in pieces {
			piece := value.(json.Object) or_else nil
			if (piece["new_line"].(json.Boolean) or_else false) && i > 0 {
				append(&lines, strings.to_string(line))
				line = strings.builder_make()
				clear(&ends)
			}
			if strings.builder_len(line) > 0 {
				strings.write_byte(&line, ' ')
			}
			strings.write_string(&line, piece["text"].(json.String) or_else "")
			append(&ends, [2]int{strings.builder_len(line), i})
			at := strings.index(strings.to_string(line), wanted)
			if at < 0 {
				continue
			}
			for end in ends { // the piece in which the words begin
				if at < end[0] {
					first := pieces[end[1]].(json.Object)
					said := first["text"].(json.String) or_else ""
					letters := max(strings.rune_count(said), 1)
					start := at - (end[0] - len(said))
					before := strings.rune_count(said[:start])
					within := strings.rune_count(said[start:min(start + len(wanted), len(said))])
					width := json_int(first["width"])
					return json_int(first["x"]) + (2 * before + within) * width / (2 * letters), json_int(first["y"]) + json_int(first["height"]) / 2
				}
			}
		}
		append(&lines, strings.to_string(line))
		// Each question has the program draw its picture again, which is work that must not be taken for its own. So what is not
		// there soon is asked for less often, and patience looks in between.
		pause := clamp(time.tick_since(began) / 10, AGAIN, AGAIN_MOST)
		for asked := time.tick_now(); time.tick_since(asked) < pause; {
			time.sleep(AGAIN)
			if end := patience_end(m, &p); end != "" {
				stop(m, path, s, fmt.tprintf("it shows:\n%s\n%s\n%s", strings.join(lines[:], "\n"), why, end))
			}
		}
	}
}

// A line of tools as what `call` takes. It gets the volumes that it names, and the first one of ours.
line_params :: proc(line: string, m: Machine_Options) -> (params, why: string) {
	tools, volumes, words: [dynamic]string
	append(&volumes, "1:/")
	save := ""
	all := words_split(line)
	for word in all {
		if len(word) >= 2 && word[0] >= '0' && word[0] <= '9' && word[1] == ':' && !slice.contains(volumes[:], fmt.tprintf("%s/", word[:2])) {
			append(&volumes, fmt.tprintf("%s/", word[:2]))
		}
	}
	for i := 0; i < len(all); i += 1 {
		word := all[i]
		switch word {
		case "|":
			append(&tools, json_list(words[:]))
			clear(&words)
		case ">":
			if i + 2 != len(all) {
				return "", "behind > is one path, and nothing else"
			}
			save = fmt.tprintf(`,"save":%s`, json_text(all[i + 1]))
			i += 1
		case ">>", "<", "2>&1": // they would go to the tool as words
			return "", fmt.tprintf("a step has only | and >, not %s", word)
		case:
			append(&words, word)
		}
	}
	append(&tools, json_list(words[:]))
	return fmt.tprintf(`{{"tools":[%s],"dir":%s,"net":%v,"telemetry":true,"timeout_ms":%d%s}}`, strings.join(tools[:], ","), json_list(volumes[:]), !m.no_net, TOOL_MS, save), ""
}

// At spaces, but for those between two ".
words_split :: proc(line: string) -> []string {
	words: [dynamic]string
	word := strings.builder_make()
	quoted, begun := false, false
	for i in 0 ..= len(line) {
		if i == len(line) || line[i] == ' ' && !quoted {
			if begun {
				append(&words, strings.clone(strings.to_string(word)))
			}
			strings.builder_reset(&word)
			begun = false
			continue
		}
		begun = true
		if line[i] == '"' {
			quoted = !quoted
		} else {
			strings.write_byte(&word, line[i])
		}
	}
	return words[:]
}

json_list :: proc(words: []string) -> string {
	parts := make([]string, len(words))
	for word, i in words {
		parts[i] = json_text(word)
	}
	return fmt.tprintf("[%s]", strings.join(parts, ","))
}
