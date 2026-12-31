package terminal

import "base:intrinsics"
import "lib:ipc"
import "lib:system/registry"
import "lib:terminal/shell"

/*
One line without a person, for whoever starts the terminal between two pipes instead of with a window. It
holds only what came with the line, does it as at a prompt, and ends. What it prints comes back as the first
file of the pipe, and what a person would be told as the second. [doc:services/09-terminal#9] (9.13)
*/

NOTE_BYTES :: 4096 // our choice: more is not worth reading

g_result, g_input: ipc.Pipe_End // to and from whoever started it
g_headless: bool
g_words: [WORDS_MOST]string
g_input_given: bool // it has something for the first utility
g_folder_missing: bool // no folder was given, so none is the current one
g_result_full: bool // nobody wants more
g_result_bytes: [4096]u8 // that wait, as commands print letter by letter
g_result_count: int
g_notes: [NOTE_BYTES]u8
g_note_count: int

headless_run :: proc "contextless" () -> ! {
	if g_feed.pipe == nil || g_drain.pipe == nil {
		ipc.exit("It needs a window")
	}
	g_result, g_input = g_feed, g_drain // the messages of the line's own programs come later
	g_feed, g_drain = {}, {}
	g_result_put, g_out, g_headless = result_put, result_put, true
	headless_folder()
	ipc.pipe_file(&g_result, "")

	stages: [ipc.STAGES_MOST][]string
	if count, into, ok := words_read(&stages); ok {
		l := shell.Line{stages = stages[:count], output = into}
		scripts_open()
		if shell.do_line(&g_shell, &l) {
			g_code = g_shell.status
		}
		g_failed ||= g_shell.over
	}
	result_flush()
	ipc.pipe_end(&g_result)
	ipc.pipe_file(&g_result, "notes")
	ipc.pipe_write(&g_result, g_notes[:g_note_count])
	ipc.pipe_end(&g_result, last = true)
	if g_failed {
		ipc.exit("The line failed")
	}
	ipc.g_start.code = g_code
	ipc.exit()
}

// A path without a volume begins in the first folder that was given.
headless_folder :: proc "contextless" () {
	for &r in g_files {
		if r.channel != nil && !r.single {
			g_folder.volume = r.volume
			g_folder.count = copy(g_folder.bytes[:], r.root[:r.root_count])
			return
		}
	}
	g_folder_missing = true
}

// The line as arguments: "=" in front of each word, "|" between programs, ">" in front of a path to save
// to, and "<" if there is input. Those with a digit in front are what was given.
words_read :: proc "contextless" (stages: ^[ipc.STAGES_MOST][]string) -> (count: int, into: string, ok: bool) {
	at, words, first := 0, 0, 0
	for {
		arg, more := ipc.arg_next(&at)
		mark := arg[0] if arg != "" else 0
		switch {
		case !more || mark == '|':
			if words == first || count == len(stages) {
				return 0, "", error_write("A line has 1 to 4 programs, and each a name\n")
			}
			stages[count] = g_words[first:words]
			count += 1
			first = words
			if !more {
				return count, into, true
			}
		case mark == '=':
			if words == len(g_words) {
				return 0, "", error_write("More than 128 words\n")
			}
			g_words[words] = arg[1:]
			words += 1
		case mark == '>': into = arg[1:]
		case mark == '<': g_input_given = true
		}
	}
}

// What makes no sense without a person, or was not given.
line_allowed :: proc "contextless" (stages: [][]string) -> bool {
	for words in stages {
		id, known := registry.utility_find(words[0])
		if registry.app_find(words[0]) != nil {
			return error_write(words[0], " opens a window, so it cannot be part of a pipeline\n")
		}
		if !known {
			continue
		}
		t := &registry.utilities[id]
		if t.kind == .Prompt {
			return error_write(words[0], " only makes sense at a prompt\n")
		}
		missing := t.grants - {.Read, .Write} // init holds it to that as well: this only tells why
		missing -= {.Net, .Tcp} if g_net.channel != nil else {}
		missing -= {.Audio} if g_audio.stream != nil else {}
		missing -= {.Telemetry} if g_telemetry != nil else {}
		missing -= {.Record} if g_records else {}
		for text, grant in registry.grant_names {
			if grant in missing {
				return error_write(words[0], " needs ", text, ", which was not given or is not there\n")
			}
		}
	}
	return true
}

result_put :: proc "contextless" (data: []u8) {
	for done := 0; done < len(data); {
		n := copy(g_result_bytes[g_result_count:], data[done:])
		done += n
		g_result_count += n
		if g_result_count == len(g_result_bytes) {
			result_flush()
		}
	}
}

// False if there was nothing.
result_flush :: proc "contextless" () -> bool {
	if g_result_count == 0 {
		return false
	}
	g_result_full ||= !ipc.pipe_write(&g_result, g_result_bytes[:g_result_count])
	g_result_count = 0
	return true
}

note_put :: proc "contextless" (c: u8) {
	if g_note_count < len(g_notes) {
		g_notes[g_note_count] = c
		g_note_count += 1
	}
}

// Feeds what came with the line to its first program.
input_feed :: proc "contextless" () {
	if !file_begin("") {
		return
	}
	for !line_over() {
		ended := intrinsics.atomic_load(&g_input.pipe.ended) > 0
		data := ipc.pipe_look(&g_input) or_break
		if len(data) == 0 {
			if ended {
				break
			}
			if !drain() {
				wait()
			}
			continue
		}
		if !feed(data) {
			break
		}
		ipc.pipe_take(&g_input, len(data))
	}
	file_end()
}
