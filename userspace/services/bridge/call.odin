package bridge

import "base:intrinsics"
import "lib:encoding/json"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"
import "lib:system/registry"
import "lib:text/utf8"

/*
Lines of utilities. A terminal without a window does each, and init starts it as it starts anything else that
a program asks for: what the request does not name, that terminal does not hold, and neither does any utility
in its line. [doc:services/24-bridge#24] (24.5)
*/

OUTPUT_BYTES_MOST :: 1 << 20 // our choice
TIMEOUT_MS        :: 10_000 // our choice, if the request says nothing
TIMEOUT_MS_MOST   :: 600_000 // our choice

Run :: struct {
	id:            u32, // 0: nothing runs
	ended, failed: bool,
	code:          u32,
	text:          [ipc.STATUS_BYTES_MOST]u8, // its last word
	text_count:    int,
}

g_run: Run
g_to, g_from: ipc.Pipe_End // to and from it
g_file: u32 // of what comes from it: first the output, and then what a person would be told
g_input, g_output: [OUTPUT_BYTES_MOST]u8
g_notes: [8192]u8
g_word: [ipc.ARGS_BYTES_MOST]u8

// What a request names for the programs that it starts.
Given :: struct {
	dir, file, net, audio, telemetry, record: json.Value,
}

call :: proc "contextless" (params: []json.Value) -> bool {
	if line_is_there() {
		return false
	}
	tools := params[0]
	given := Given{params[1], params[2], params[3], params[4], params[5], params[6]}
	stdin, save, limit := params[7], params[8], params[9]
	timeout := u64(TIMEOUT_MS)
	if limit.kind != .None {
		ok: bool
		if timeout, ok = json.number_read(limit); !ok || timeout == 0 || timeout > TIMEOUT_MS_MOST {
			return refuse("timeout_ms goes from 1 to 600000")
		}
	}
	input := ""
	if stdin.kind != .None {
		ok: bool
		if input, ok = json.text_read(stdin, g_input[:]); !ok {
			return refuse("stdin is a string")
		}
	}

	flags := given_flags(given) or_return
	ipc.run_begin(flags + {.Pipes, .Launch}) // the last for the utilities in its line
	ipc.run_add("terminal")
	given_add(given) or_return
	if tools.kind != .Array {
		return refuse("tools is a list of lists, each a name and its arguments")
	}
	first := true
	each := json.iterator(tools)
	for _, words in json.next(&each) {
		if !first && !ipc.run_add("|") {
			return refuse(TOO_LONG)
		}
		first = false
		if words.kind != .Array {
			return refuse("tools is a list of lists, each a name and its arguments")
		}
		inner := json.iterator(words)
		for _, word in json.next(&inner) {
			word_add("=", word) or_return
		}
	}
	if save.kind != .None {
		word_add(">", save) or_return
	}
	if stdin.kind != .None && !ipc.run_add("<") {
		return refuse(TOO_LONG)
	}

	status := "refused"
	output, notes := 0, 0
	truncated := false
	if error := run_begin(); error != .None {
		notes = copy(g_notes[:], "It could not start: ")
		notes += copy(g_notes[notes:], ipc.start_error_text(error))
	} else {
		output, notes, truncated, status = run_watch(transmute([]u8)input, ipc.now_us() + timeout * 1000)
	}
	result_begin()
	bool_put("ok", status == "done")
	text_put("status", status)
	number_put("code", u64(g_run.code) if status == "done" else 2)
	bytes := g_output[:output]
	if is_text(bytes) {
		text_put("encoding", "utf-8")
		text_put("stdout", string(bytes))
	} else {
		text_put("encoding", "base64")
		json.name(&g_out, "stdout")
		json.base64_begin(&g_out)
		json.base64_add(&g_out, bytes)
		json.base64_end(&g_out)
	}
	bool_put("truncated", truncated)
	text_put("stderr", string(g_notes[:notes]))
	return true
}

TOO_LONG :: "All the words and paths together have at most 2 KiB, and none of them a zero"

word_add :: proc "contextless" (mark: string, word: json.Value) -> bool {
	text, ok := json.text_read(word, g_word[:])
	if word.kind != .Text {
		return refuse("A word is a string")
	}
	if !ok || !(ipc.run_add(mark, text) if mark != "" else ipc.run_add(text)) {
		return refuse(TOO_LONG if !ok || text != "" else "An empty word cannot be given")
	}
	return true
}

is_text :: proc "contextless" (bytes: []u8) -> bool {
	for rest := bytes; len(rest) > 0; {
		_, count := utf8.decode_rune(rest)
		if count == 0 {
			return false
		}
		rest = rest[count:]
	}
	return true
}

// -- What is given --

given_flags :: proc "contextless" (g: Given) -> (flags: ipc.Run_Flags, ok: bool) {
	Choice :: struct {
		name:  string,
		value: json.Value,
		flag:  ipc.Run_Flag,
		there: bool,
	}
	for c in ([?]Choice{{"net", g.net, .Net, g_net}, {"audio", g.audio, .Audio, g_audio}, {"telemetry", g.telemetry, .Telemetry, true}, {"record", g.record, .Record, true}}) {
		#partial switch c.value.kind {
		case .None, .False:
		case .True:
			if !c.there {
				return {}, refuse("This machine has no ", c.name)
			}
			flags += {c.flag}
			flags += {.Tcp} if c.flag == .Net else {}
		case: return {}, refuse(c.name, " is true or false")
		}
	}
	return flags, true
}

given_add :: proc "contextless" (g: Given) -> bool {
	for list, i in ([2]json.Value{g.dir, g.file}) {
		if list.kind == .None {
			continue
		}
		if list.kind != .Array {
			return refuse("dir and file are lists of paths")
		}
		each := json.iterator(list)
		for _, path in json.next(&each) {
			path_give(path, .Folder if i == 0 else .Path) or_return
		}
	}
	return true
}

// Adds a file or folder to the request to init, by our connection to its volume. The path has to begin at
// the top of one, and can only lead down from there. [doc:security#3] (3.3)
path_give :: proc "contextless" (path: json.Value, type: registry.Type, read_only := false) -> bool {
	text, ok := json.text_read(path, g_word[:])
	if !ok {
		return refuse("A path is a string of at most 1 KiB")
	}
	f, below, why := path_split(text)
	if why != "" {
		return refuse(why, text)
	}
	folder := type == .Folder
	if type == .Either {
		if error := ipc.fs_call(f, .Open, below); error != .None {
			return refuse(ipc.fs_error_text(error), ": ", text)
		}
		folder = bool(f.channel.is_directory)
	}
	if type == .Either_New {
		folder = ipc.fs_call(f, .Open, below) == .None && bool(f.channel.is_directory)
	}
	fits := registry.app_give(f, below, folder, read_only) if type == .Either else ipc.run_give(f, below, folder, read_only)
	return fits || refuse(TOO_LONG)
}

// The volume that a path begins with, and the way down from the top of that.
path_split :: proc "contextless" (text: string) -> (files: ^ipc.Files, below, why: string) {
	volume, at := strconv.read_u64(text)
	if at == 0 || at > 3 || at >= len(text) || text[at] != ':' {
		return nil, "", "A path begins with the number of its volume, such as 1:/notes, and not like "
	}
	below = text[at + 1:]
	if below != "" && below[0] == '/' {
		below = below[1:]
	}
	if below != "" && below[len(below) - 1] == '/' {
		below = below[:len(below) - 1]
	}
	if !ipc.path_is_below(below) {
		return nil, "", "No part of a path can be empty, . or .., as in "
	}
	for &f in g_files {
		if f.channel != nil && u64(f.volume) == volume {
			return &f, below, ""
		}
	}
	return nil, "", "There is no volume for "
}
// -- What runs --

run_begin :: proc "contextless" () -> ipc.Fs_Error {
	ipc.run_end()
	g_run = {}
	ipc.request(.Run) or_return
	g_run.id = ipc.g_start.request.id
	g_file = 1
	collect()
	return .None
}

run_end :: proc "contextless" () {
	ipc.pipe_close(&g_to)
	ipc.pipe_close(&g_from)
	g_run.id = 0
}

run_stop :: proc "contextless" () {
	ipc.g_start.request.id = g_run.id
	ipc.request(.Stop)
}

// Feeds a line, and collects what comes out of it until it ends or is out of time.
run_watch :: proc "contextless" (input: []u8, deadline_us: u64) -> (output, notes: int, truncated: bool, status: string) {
	defer run_end()
	if g_to.pipe == nil || g_from.pipe == nil {
		run_stop()
		return 0, copy(g_notes[:], "There is no room for the pipes"), false, "refused"
	}
	fed := 0
	feeding, stopped := ipc.pipe_file(&g_to, ""), false
	for {
		collect()
		ended := g_run.ended // before the last look at what it wrote
		moved := false
		if feeding {
			count, wanted := ipc.pipe_put(&g_to, input[fed:])
			fed += count
			moved = count > 0
			if !wanted || fed == len(input) {
				ipc.pipe_end(&g_to, last = true)
				feeding = false
			}
		}
		data, ok := output_look()
		if len(data) > 0 {
			moved = true
			if g_file > 1 {
				notes += copy(g_notes[notes:], data)
			} else if n := copy(g_output[output:], data); n < len(data) {
				output += n
				truncated = true
				output_leave() // it notices, and ends
				continue
			} else {
				output += n
			}
			ipc.pipe_take(&g_from, len(data))
		}
		if ended && !moved {
			break
		}
		if !stopped && (!ok || ipc.now_us() >= deadline_us) {
			stopped = true
			run_stop()
		}
		if !moved {
			wait(0 if stopped else deadline_us)
		}
	}
	status = "timeout" if stopped else "failed" if g_run.failed else "done"
	if stopped {
		notes += copy(g_notes[notes:], "Stopped: it took too long\n")
	} else if g_run.failed && notes == 0 {
		notes = copy(g_notes[:], g_run.text[:g_run.text_count])
	}
	return
}

// What there is of the current file. Goes on to the next one at its end. Not ok if the writer miscounts.
output_look :: proc "contextless" () -> (data: []u8, ok: bool) {
	p := g_from.pipe
	for {
		if intrinsics.atomic_load(&p.file) != g_file {
			return nil, true
		}
		complete := intrinsics.atomic_load(&p.ended) >= g_file
		data = ipc.pipe_look(&g_from) or_return
		if len(data) > 0 || !complete {
			return data, true
		}
		output_leave()
	}
}

output_leave :: proc "contextless" () {
	intrinsics.atomic_store(&g_from.pipe.left, g_file)
	sys.event_raise(g_from.peer)
	g_file += 1
}
