package terminal

import "base:intrinsics"
import "lib:ipc"
import "lib:line"
import "lib:sys"
import "lib:tool"

/*
A typed line: a command or program, more programs behind |, and a file behind >. This feeds the first
program with files or with what a command prints, takes what comes out of the last, and trusts
neither. Services 7
*/

WORDS_MOST :: 32 // our choice
FEED_BYTES :: 16 * 1024 // our choice: input that is worth waking a program for

Stage :: struct {
	words: []string,
	ended: bool,
}

g_stages: [ipc.STAGES_MOST]Stage // those that are programs
g_stage_count: int
g_run_id: u32
g_code: u32 // that the last of them left
g_feed, g_drain: ipc.Pipe_End // to the first and from the last of them

// Our own counts, as a program can write what it likes into its pipes.
g_file: u32 // that the first one is fed
g_fed, g_told: u64 // bytes put into its pipe, and how many of them it knows of
g_names: bool // there may be several files

g_save: Path
g_words: [WORDS_MOST]string
g_paths: [WORDS_MOST]string // of the first tool

OF_APP :: " opens a window, so it cannot be a part of a line with | or >\n"

execute :: proc "contextless" (typed: string) {
	g_failed, g_cancelled = false, false
	stages: [ipc.STAGES_MOST][]string
	if count, into, ok := line_split(typed, &stages); ok && count > 0 {
		line_run(stages[:count], into)
	}
}

line_run :: proc "contextless" (stages: [][]string, into: string) {
	count := len(stages)
	name, args := stages[0][0], stages[0][1:]
	if app := tool.app_find(name); app != nil {
		if count > 1 || into != "" {
			error_write(name, OF_APP)
		} else if args_check(app, args) {
			app_start(app, args)
		}
		return
	}
	id, known := tool.tool_find(name)
	command := g_runners[id] if known else nil
	if command != nil && !args_check(&tool.tools[id], args) {
		return
	}
	programs := stages[1 if command != nil else 0:count]
	if len(programs) > 0 && !stages_prepare(programs, command == nil) {
		return
	}
	if into != "" && (!path_find(&g_save, into) || !check_status(save_begin(&g_save), into)) {
		return
	}
	if len(programs) == 0 || stages_begin() {
		if command == nil && len(programs) == 1 && into == "" && lent_allowed(id, known) {
			lent_feed(name, tool.tools[id].colors)
		} else if command == nil {
			files_feed()
		} else {
			if len(programs) > 0 {
				file_begin("")
				g_out = feed_put
			} else if into != "" {
				g_out = save_put
			}
			command(args)
			g_out = g_result_put
			if len(programs) > 0 {
				file_end()
			}
		}
	}
	stages_end()
	if g_lent.colors {
		g_lent.colors = false
		colors_end()
	}
	if g_cancelled {
		show_puts("^C\n")
	}
	if into != "" {
		save_finish(into)
	}
}

// Takes a line apart into words, without the quotes around some of them, and those into stages.
line_split :: proc "contextless" (typed: string, stages: ^[ipc.STAGES_MOST][]string) -> (count: int, into: string, ok: bool) {
	@(static) bytes: [line.BYTES_MOST]u8
	used, start, words, first := 0, 0, 0, 0
	quote := u8(0)
	within, saves := false, false
	for i in 0 ..= len(typed) {
		c := typed[i] if i < len(typed) else 0
		if quote != 0 && c != 0 {
			if c == quote {
				quote = 0
				continue
			}
		} else if c == '"' || c == '\'' {
			quote, within = c, true
			continue
		} else if c == ' ' || c == '|' || c == '>' || c == 0 {
			if within {
				if words == len(g_words) {
					return 0, "", error_write("More than 32 words\n")
				}
				g_words[words] = string(bytes[start:used])
				words += 1
				start, within = used, false
			}
			if c == ' ' {
				continue
			}
			if saves {
				if c != 0 || words != first + 1 || g_words[first] == "" {
					return 0, "", error_write("Behind > goes one path, and nothing else\n")
				}
				into = g_words[first]
				break
			}
			if words == first {
				return 0, "", c == 0 && count == 0 || error_write("Something is missing next to ", "|" if c != '>' else ">", "\n")
			}
			if count == len(stages) {
				return 0, "", error_write("More than 4 parts\n")
			}
			stages[count] = g_words[first:words]
			count += 1
			first = words
			saves = c == '>'
			if c == 0 {
				break
			}
			continue
		}
		bytes[used] = c
		used += 1
		within = true
	}
	if quote != 0 {
		return 0, "", error_write("A quote is not closed\n")
	}
	return count, into, true
}

// Writes the request to init. What the first tool reads stays here, in g_walk: a tool gets no path.
stages_prepare :: proc "contextless" (programs: [][]string, reads_files: bool) -> bool {
	g_stage_count, g_code = 0, 0
	g_names = false
	ipc.run_begin({.Pipes})
	for words, number in programs {
		id, known := tool.tool_find(words[0])
		if known && g_runners[id] == nil && (number == 0 && reads_files || tool.reads_input(&tool.tools[id])) {
			tool_prepare(&tool.tools[id], words, reads_files && number == 0) or_return
		} else {
			if known {
				return error_write(words[0], " takes nothing from a |, so it can only come first\n")
			}
			if tool.app_find(words[0]) != nil {
				return error_write(words[0], OF_APP)
			}
			if !is_program(words[0]) {
				return error_write("Unknown: ", words[0], " (try help)\n")
			}
			run_program(words[0]) or_return
			for word in words[1:] {
				word_add(word) or_return
			}
			if reads_files && number == 0 {
				g_walk = {}
			}
		}
		if number == len(programs) - 1 {
			highlight_begin(id if known else .Help, words, g_names && number == 0)
		}
		ipc.run_end()
		g_stages[number] = {words = words}
		g_stage_count += 1
	}
	return true
}
#assert(line.BYTES_MOST + WORDS_MOST + 8 * ipc.STAGES_MOST <= ipc.ARGS_BYTES_MOST)

// Adds a tool to the request. Of the paths among its words it gets the files that it is given, and does not
// hear of those that it is fed.
tool_prepare :: proc "contextless" (entry: ^tool.Tool, words: []string, reads_files: bool) -> bool {
	if .Record in entry.grants {
		ipc.g_start.request.flags += {.Record}
	}
	if .Tcp in entry.grants {
		ipc.g_start.request.flags += {.Tcp}
	} else if .Net in entry.grants {
		ipc.g_start.request.flags += {.Net}
	}
	if .Net in entry.wants && g_net.channel != nil {
		ipc.g_start.request.flags += {.Net}
	}
	if .Telemetry in entry.grants {
		ipc.g_start.request.flags += {.Telemetry}
	}
	ipc.run_add(entry.program if entry.program != "" else "tools")
	ipc.run_add(entry.name)
	paths := 0
	reader := tool.Reader{entry = entry}
	within, known := false, true
	for word in words[1:] {
		kind, type := tool.word_read(&reader, word)
		arg: tool.Arg
		if kind == .Unknown && len(reader.entry.verbs) > 0 {
			known = false
			break
		}
		if kind == .Operand {
			ok: bool
			if arg, ok = tool.arg_for(reader.entry, reader.operands - 1, word); !ok {
				known = false
				break
			}
		}
		if tool.is_given(arg) || (kind == .Value && tool.is_file(type)) {
			run_path(word, type, read_only = type != .Output && type != .Output_Folder) or_return
			continue
		}
		if kind != .Operand || type != .Path {
			within |= kind == .Option && tool.has_feeder(entry, word)
			word_add(word) or_return
			continue
		}
		if !reads_files {
			return error_write("Only the first part of a line can read files, so not ", word, "\n")
		}
		g_paths[paths] = word
		paths += 1
	}
	verb := reader.entry
	if next := tool.arg_at(verb, reader.operands); next != nil && next.count == .Optional && tool.is_folder(next.type) && tool.is_given(next^) && !g_folder_missing {
		run_path("", next.type, read_only = next.type == .Folder) or_return // the current one
	}
	// Whoever is fed nothing by name can still read the pipe, if there is one.
	waits := !entry.talks && paths == 0 && tool.reads_input(entry) && reads_files && !g_input_given
	if !known || len(verb.verbs) > 0 || reader.operands < tool.args_least(verb) || waits {
		buffer: [128]u8
		return error_write("Usage: ", entry.name, " ", verb.name if verb != entry else "", " " if verb != entry else "", tool.usage(verb, buffer[:]), "\n")
	}
	run_looks(entry.looks) or_return
	if entry.makes != "" {
		run_made(entry.makes) or_return
	}
	if !reads_files {
		return true
	}
	g_walk = {words = g_paths[:paths], within = within}
	g_names = paths > 1 || within || (paths == 1 && has_pattern(g_paths[0]))
	return true
}

// Starts them, each between its neighbors.
stages_begin :: proc "contextless" () -> bool {
	g_file, g_fed, g_told = 0, 0, 0
	error := ipc.request(.Run)
	if error != .None {
		g_stage_count = 0
		return error_write("It cannot be started: ", ipc.fs_error_text(error), "\n")
	}
	g_run_id = ipc.g_start.request.id
	collect()
	if g_feed.pipe == nil || g_drain.pipe == nil {
		return error_write("There is no room for the pipes\n")
	}
	g_feed.pipe.names = b32(g_names)
	return true
}

stage_ended :: proc "contextless" (m: ^ipc.Message) {
	if int(m.stage) >= g_stage_count {
		return
	}
	lent_follow() // so that its last word comes behind what its screen had
	stage := &g_stages[m.stage]
	stage.ended = true
	if int(m.stage) == g_stage_count - 1 {
		g_code = m.code
	}
	if m.text_count > 0 && !g_cancelled && !g_stopping {
		show_puts(stage.words[0], ": ")
		show_text(m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)])
		show_puts("\n")
	}
	g_failed |= bool(m.failed)
}

g_stopping: bool // they are ended from here, which is no news

// Waits until they are done and passes on what comes out, or stops them.
stages_end :: proc "contextless" () {
	if g_stage_count == 0 {
		return
	}
	if g_feed.pipe != nil {
		intrinsics.atomic_store(&g_feed.pipe.last, true)
		sys.event_raise(g_feed.peer)
	}
	running :: proc "contextless" () -> bool {
		for stage in g_stages[:g_stage_count] {
			if !stage.ended {
				return true
			}
		}
		return false
	}
	for g_run_id != 0 && running() {
		if (g_failed || g_cancelled || g_result_full) && !g_stopping {
			g_stopping = true
			ipc.g_start.request.id = g_run_id
			ipc.request(.Stop)
		}
		if !drain() {
			wait()
		}
	}
	drain()
	lent_end()
	highlight_end()
	g_stopping = false
	g_stage_count, g_run_id = 0, 0
	ipc.pipe_close(&g_feed)
	ipc.pipe_close(&g_drain)
}

// True if whatever feeds the line can stop: it failed, was cancelled, or nobody wants more.
line_over :: proc "contextless" () -> bool {
	collect()
	return g_failed || g_cancelled || g_result_full || (g_run_id != 0 && (g_stages[0].ended || bool(intrinsics.atomic_load(&g_feed.pipe.quit))))
}

// Feeds the files of g_walk.
files_feed :: proc "contextless" () {
	if len(g_walk.words) == 0 && g_input_given {
		input_feed()
		return
	}
	for walk_next(&g_walk) {
		if !walk_open(&g_walk) || !file_begin(walk_name(&g_walk)) {
			return
		}
		for offset := u64(0); !line_over(); {
			data := file_chunk(&g_walk, offset) or_break
			if len(data) == 0 || !feed(data) {
				break
			}
			offset += u64(len(data))
		}
		file_end()
	}
}

// Goes on to another file once the program is done with the one before.
file_begin :: proc "contextless" (name: string) -> bool {
	p := g_feed.pipe
	for intrinsics.atomic_load(&p.left) < g_file {
		if line_over() {
			return false
		}
		if !drain() {
			wait()
		}
	}
	// What it did not read of that one is dropped.
	read := intrinsics.atomic_load(&p.read)
	if g_fed - read > ipc.PIPE_BYTES {
		return protocol_invalid(0)
	}
	g_fed, g_told = read, read
	p.written = read
	p.name_count = u32(copy(p.name[:], name))
	g_file += 1
	intrinsics.atomic_store(&p.file, g_file)
	sys.event_raise(g_feed.peer)
	return true
}

// The file is complete. If something went wrong it never is, and stages_end stops whoever waits for the rest.
file_end :: proc "contextless" () {
	feed_tell()
	if g_failed || g_cancelled {
		return
	}
	intrinsics.atomic_store(&g_feed.pipe.ended, g_file)
	sys.event_raise(g_feed.peer)
}

feed_tell :: proc "contextless" () {
	g_told = g_fed
	intrinsics.atomic_store(&g_feed.pipe.written, g_told)
	sys.event_raise(g_feed.peer)
}

// Adds to the file of the first program. False if it wants no more of it.
feed :: proc "contextless" (data: []u8) -> bool {
	p := g_feed.pipe
	for done := 0; done < len(data); {
		if g_failed || g_cancelled || g_stages[0].ended || intrinsics.atomic_load(&p.quit) || intrinsics.atomic_load(&p.left) >= g_file {
			return false
		}
		used := g_fed - intrinsics.atomic_load(&p.read)
		if used > ipc.PIPE_BYTES {
			return protocol_invalid(0)
		}
		at := int(g_fed % ipc.PIPE_BYTES)
		count := copy(p.data.bytes[at:min(at + ipc.PIPE_BYTES - int(used), ipc.PIPE_BYTES)], data[done:])
		done += count
		g_fed += u64(count)
		if g_fed - g_told >= FEED_BYTES || (count == 0 && g_fed != g_told) {
			feed_tell()
		}
		if count == 0 && !drain() {
			wait()
		}
	}
	return true
}

feed_put :: proc "contextless" (data: []u8) {
	feed(data)
}

// Takes all that the last program has put out. False if there was nothing.
drain :: proc "contextless" () -> (moved: bool) {
	for _ in 0 ..< 2 { // the ring has two parts at most
		if g_drain.pipe == nil || g_cancelled {
			break
		}
		data, ok := ipc.pipe_look(&g_drain)
		if !ok {
			return protocol_invalid(g_stage_count - 1)
		}
		if len(data) == 0 {
			break
		}
		lent_follow()
		if g_lent.on {
			lent_show(data)
		} else if g_saving {
			save_put(data)
		} else if g_result_put != nil {
			g_result_put(data)
		} else if g_lent.colors {
			colors_show(data)
		} else {
			highlight_show(data)
		}
		ipc.pipe_take(&g_drain, len(data))
		collect()
		moved = true
	}
	return
}

protocol_invalid :: proc "contextless" (number: int) -> bool {
	return !g_failed && error_write(g_stages[number].words[0], " failed: it miscounts\n")
}
