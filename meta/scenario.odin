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

  # why                       nothing
  run <line>                  a line of tools as at the prompt, with |, > and "words with spaces". It has to succeed
  says <text>                 what the last one put out has that in it
  open <app> [<path>...]      and its window has to come
  type <text>                 with the keys of a US keyboard
  key <key>                   such as enter, control+s or super+shift+m
  click <x> <y>               within the window that has the keys, from its corner
  wait window <text>          until there is a window with that in its title
  wait gone <text>            until there is none
  wait ended <program>        until no program of that name runs
  wait log <text>             until the kernel has said that, since the start
  wait still [<ms>]           until no window has drawn for that long, or 300 ms
  picture <name>              save the screen as build/<name>.png, to look at
  restart                     the machine, with the same disks
*/

SCENARIOS  :: "tests/vm"
STEP_MS    :: 30_000 // our choice: a computer that runs many machines is slow
STEP_LIMIT :: 60 * time.Second // our choice: then the bridge itself does not answer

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

// All of it is read before a machine starts, so that a slip in the last line does not take a start to find.
scenario_read :: proc(path: string) -> []Step {
	steps: [dynamic]Step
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
		if why := step_check(step); why != "" {
			fail("%s:%d: %s: %s", path, number, line, why)
		}
		append(&steps, step)
	}
	return steps[:]
}

step_check :: proc(s: Step) -> string {
	switch s.verb {
	case "restart":
		return "nothing follows that" if s.rest != "" else ""
	case "run", "says", "open", "type", "key", "picture":
		return "it needs something behind it" if s.rest == "" else ""
	case "click":
		x, _, y := strings.partition(s.rest, " ")
		_, x_good := strconv.parse_uint(x, 10)
		_, y_good := strconv.parse_uint(y, 10)
		return "" if x_good && y_good else "it needs two numbers"
	case "wait":
		what, _, text := strings.partition(s.rest, " ")
		switch what {
		case "window", "gone", "ended", "log":
			return "it needs something to wait for" if text == "" else ""
		case "still":
			_, good := strconv.parse_uint(text, 10)
			return "" if good || text == "" else "that is not a number of milliseconds"
		}
		return "it waits for window, gone, ended, log or still"
	}
	return "there is no such step; meta/scenario.odin has all of them"
}

scenario_step :: proc(m: ^Machine, path: string, s: Step) {
	@(static) said: string // by the last line of tools
	stop :: proc(m: ^Machine, path: string, s: Step, why: string) -> ! {
		machine_fail(m, fmt.tprintf("%s:%d: %s: %s", path, s.number, s.line, why))
	}
	ask :: proc(m: ^Machine, path: string, s: Step, method, params: string) -> json.Object {
		result, object, why := rpc_call(&m.wire, method, params, STEP_LIMIT)
		if why != "" {
			stop(m, path, s, why)
		}
		if !(object["ok"].(json.Boolean) or_else true) {
			stop(m, path, s, result[:min(len(result), 2000)])
		}
		return object
	}

	switch s.verb {
	case "run":
		params, why := line_params(s.rest)
		if why != "" {
			stop(m, path, s, why)
		}
		object := ask(m, path, s, "call", params)
		said, _ = object["stdout"].(json.String)
		if code, _ := object["code"].(json.Float); code != 0 {
			stop(m, path, s, fmt.tprintf("it ended with %v: %v%v", code, said, object["stderr"]))
		}
	case "says":
		if !strings.contains(said, s.rest) {
			stop(m, path, s, fmt.tprintf("it was: %s", said))
		}
	case "open":
		words := words_split(s.rest)
		ask(m, path, s, "open", fmt.tprintf(`{{"name":%s,"args":%s}}`, json_text(words[0]), json_list(words[1:])))
	case "type":
		ask(m, path, s, "input", fmt.tprintf(`{{"text":%s}}`, json_text(s.rest)))
	case "key":
		keys := strings.split(s.rest, "+")
		ask(m, path, s, "input", fmt.tprintf(`{{"key":%s,"modifiers":%s}}`, json_text(keys[len(keys) - 1]), json_list(keys[:len(keys) - 1])))
	case "click":
		x, _, y := strings.partition(s.rest, " ")
		screen := ask(m, path, s, "windows", "{}")
		windows, _ := screen["windows"].(json.Array)
		for value in windows {
			w := value.(json.Object) or_else nil
			if !(w["focused"].(json.Boolean) or_else false) {
				continue
			}
			left, top := int(w["x"].(json.Float) or_else 0), int(w["y"].(json.Float) or_else 0)
			dx, _ := strconv.parse_int(x, 10)
			dy, _ := strconv.parse_int(y, 10)
			ask(m, path, s, "input", fmt.tprintf(`{{"mouse_move":[%d,%d],"mouse_button":"left"}}`, left + dx, top + dy))
			return
		}
		stop(m, path, s, "no window has the keys")
	case "wait":
		what, _, text := strings.partition(s.rest, " ")
		if what == "still" {
			ask(m, path, s, "wait", fmt.tprintf(`{{"still_ms":%s,"timeout_ms":%d}}`, text if text != "" else "300", STEP_MS))
		} else {
			ask(m, path, s, "wait", fmt.tprintf(`{{"%s":%s,"timeout_ms":%d}}`, what, json_text(text), STEP_MS))
		}
	case "picture":
		object := ask(m, path, s, "screenshot", "{}")
		file := fmt.tprintf("build/%s.png", s.rest)
		picture_write(file, object)
		fmt.println("  Saved", file)
	case "restart":
		machine_restart(m)
	}
}

// A line of tools as what `call` takes. It gets the volumes that it names, and the first one of ours.
line_params :: proc(line: string) -> (params, why: string) {
	tools, volumes, words: [dynamic]string
	append(&volumes, "1:/")
	save := ""
	all := words_split(line)
	for i := 0; i < len(all); i += 1 {
		word := all[i]
		if len(word) >= 2 && word[0] >= '0' && word[0] <= '9' && word[1] == ':' && !slice.contains(volumes[:], fmt.tprintf("%s/", word[:2])) {
			append(&volumes, fmt.tprintf("%s/", word[:2]))
		}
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
		case:
			append(&words, word)
		}
	}
	append(&tools, json_list(words[:]))
	return fmt.tprintf(`{{"tools":[%s],"dir":%s,"net":true,"telemetry":true,"timeout_ms":%d%s}}`, strings.join(tools[:], ","), json_list(volumes[:]), STEP_MS, save), ""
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
