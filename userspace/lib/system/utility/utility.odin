#+vet !unused-procedures
package utility

import "base:intrinsics"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"
import "lib:system/registry"

/*
What every stream utility does first and last, in `tools` or in a program of its own: it takes its two pipes
and its files, puts out text, may write a file, and ends. Services 22.10
*/
// [doc:services/22#22]

FILES_MOST    :: 16 // init gives no program more
OPERANDS_MOST :: 32 // no line has more words
OPTIONS_MOST  :: 16 // our choice: of one utility
REPEATS_MOST  :: 16 // our choice: values of options that came once more
FLUSH_BYTES   :: 16 * 1024 // our choice: output that is worth waking somebody for

g_files: [FILES_MOST]ipc.Files // files and folders among the words, in that order
g_file_count: int
g_recorder: ^ipc.Recorder // nil: it was not given
g_recorder_peer: sys.Handle
g_net: ipc.Net // without a channel: it was not given
g_made: ^ipc.Files // the folder that the utility `makes`, or nil
LOOKS_MOST :: 4 // our choice
g_looked: [LOOKS_MOST]^ipc.Files // what the utility `looks` at, in that order; nil if nobody had it to give
g_near: ^ipc.Files // the folder that the utility is `near`, or nil
g_below: string // the way from there to where the user is
g_pipes: struct {
	input, output: ^ipc.Pipe,
	before, after: sys.Handle, // raised for whoever writes the one and reads the other
}
@(private)
g_written, g_told: u64 // of the output, and how much of that the next one knows of
@(private)
g_open_line: bool // the output so far ends in a line without its end

// The first thing in program_main, unless `open` does it.
connect :: proc "contextless" (start: ^ipc.Start) {
	ipc.start_open(start)
	for m in ipc.message_pop() {
		#partial switch m.service {
		case .Input:  g_pipes.input, g_pipes.before = ipc.connect(ipc.Pipe, m), m.peer
		case .Output: g_pipes.output, g_pipes.after = ipc.connect(ipc.Pipe, m), m.peer
		case .Recorder: g_recorder, g_recorder_peer = ipc.connect(ipc.Recorder, m), m.peer
		case .Net:      g_net = ipc.net_open(m)
		case .Files:
			if g_file_count < len(g_files) {
				g_files[g_file_count] = ipc.files_open(m)
				g_file_count += 1
			}
		}
	}
	if g_pipes.input == nil || g_pipes.output == nil {
		ipc.exit("It works between two pipes")
	}
	g_pipes.output.file = 1
}

// -- The words, for a program of its own --

Word :: struct {
	text:  string,
	files: ^ipc.Files, // of a file or folder: a connection to only that, where its path is ""
	second: ^ipc.Files, // of an .Output_Twice: another connection to the same
}

@(private)
g_operands: [OPERANDS_MOST]Word
@(private)
g_options: [OPTIONS_MOST]struct {
	using word: Word, // its value
	given:      bool,
}
@(private)
g_repeats: [REPEATS_MOST]struct {
	flag: int,
	word: Word,
}
@(private)
g_repeat_count: int
@(private)
g_entry: ^registry.Entry // of the verb, if there are any
@(private)
g_name: string // of the utility
@(private)
g_usage: [128]u8

/*
Instead of `connect`: reads all words as the registry has them, and ends the program if they do not fit. The
operands come in their order, without the verb. A file or folder that is missing is only found out by
.Open, and one that is no .Output cannot be written.
*/
open :: proc "contextless" (start: ^ipc.Start) -> (id: registry.Id, verb: string, operands: []Word) {
	connect(start)
	at := 0
	name, _ := ipc.arg_next(&at)
	found: bool
	if id, found = registry.utility_find(name); !found {
		fail("no such utility")
	}
	g_entry, g_name = &registry.utilities[id], name
	reader := registry.Reader{entry = g_entry}
	option: ^Word
	files, count := 0, 0
	if registry.utilities[id].near != "" { // before all that the user wrote come the folder and the way down from there, behind a /
		_, _ = ipc.arg_next(&at)
		below, ok := ipc.arg_next(&at)
		if !ok || below == "" || g_file_count == 0 {
			fail("it was not given a folder with ", registry.utilities[id].near)
		}
		g_near, g_below, files = &g_files[0], below[1:], 1
	}
	for text in ipc.arg_next(&at) {
		if rest := at; files + 1 == g_file_count && is_made(text, registry.utilities[id].makes) {
			if _, more := ipc.arg_next(&rest); !more { // it always comes last
				g_made = &g_files[files]
				break
			}
		}
		if look := look_find(text, registry.utilities[id].looks); look >= 0 && files < g_file_count {
			g_looked[look] = &g_files[files]
			files += 1
			continue
		}
		kind, type := registry.word_read(&reader, text)
		word := Word{text = text}
		arg: registry.Arg
		known := false
		if kind == .Operand {
			arg, known = registry.arg_for(reader.entry, reader.operands - 1, text)
		}
		if (kind == .Value && registry.is_file(type)) || (known && registry.is_given(arg)) {
			if files == g_file_count {
				fail("a file is missing: ", text)
			}
			word.files = &g_files[files]
			files += 1
			if type == .Output_Twice { // whose path then comes twice
				ipc.arg_next(&at)
				if files == g_file_count {
					fail("a file is missing: ", text)
				}
				word.second = &g_files[files]
				files += 1
			}
		}
		switch kind {
		case .Verb:
			g_entry, verb = reader.entry, text
			g_options = {} // what came before it was for whoever started the utility
		case .Unknown: usage_fail("does not know ", text)
		case .Value:   option^ = word
		case .Option:  option = option_take(text)
		case .Operand:
			if !known || count == len(g_operands) {
				usage_fail("does not need ", text)
			}
			g_operands[count] = word
			count += 1
		}
	}
	if reader.pending != nil {
		usage_fail("needs a value behind ", reader.pending.name)
	}
	if len(g_entry.verbs) > 0 || count < registry.args_least(g_entry) {
		usage_fail("needs more words", "")
	}
	for f, i in g_entry.flags {
		if f.needed && !g_options[i].given {
			usage_fail("needs the option ", f.name)
		}
	}
	return id, verb, g_operands[:count]
}

// Whether a word is how the folder that a utility `makes` is called, such as 1:/.ssh.
@(private)
is_made :: proc "contextless" (text, makes: string) -> bool {
	at := len(text) - len(makes)
	return makes != "" && at >= 2 && text[at:] == makes && text[at - 2:at] == ":/"
}

@(private)
look_find :: proc "contextless" (text: string, looks: []string) -> int {
	for name, i in looks {
		if i < LOOKS_MOST && is_made(text, name) {
			return i
		}
	}
	return -1
}

// What was given for an option, by its name without dashes.
option :: proc "contextless" (name: string) -> (value: Word, given: bool) {
	for f, i in g_entry.flags {
		if f.name == name && i < len(g_options) {
			return g_options[i].word, g_options[i].given
		}
	}
	return
}

// The same for one that can come many times: the next of its values, in the order that they were given.
option_next :: proc "contextless" (name: string, at: ^int) -> (value: Word, ok: bool) {
	for at^ < g_repeat_count {
		r := &g_repeats[at^]
		at^ += 1
		if g_entry.flags[r.flag].name == name {
			return r.word, true
		}
	}
	if at^ == g_repeat_count {
		at^ += 1
		return option(name)
	}
	return
}

// Marks the options of a word, and returns where a value in the next word goes.
@(private)
option_take :: proc "contextless" (word: string) -> (value: ^Word) {
	is_long := word[1] == '-' || (len(word) > 2 && registry.flag_find(g_entry, word[1:]) != nil)
	for f, i in g_entry.flags[:min(len(g_entry.flags), len(g_options))] {
		o := &g_options[i]
		if len(f.name) > 1 {
			if is_long && word[2 if word[1] == '-' else 1:] == f.name {
				option_repeat(i)
				o.given, value = true, &o.word
			}
			continue
		}
		if is_long {
			continue
		}
		if f.name == "n" && registry.is_count(g_entry, word) {
			o.given, o.text = true, word[1:]
			return
		}
		for j in 1 ..< len(word) {
			if word[j:j + 1] == f.name {
				option_repeat(i)
				o.given = true
				if f.value != "" {
					o.text, value = word[j + 1:], &o.word
				}
				break
			}
			if other := registry.flag_find(g_entry, word[j:j + 1]); other != nil && other.value != "" {
				break // the rest is its value
			}
		}
	}
	return
}

// Keeps what an option had so far, if it is one that counts each time.
@(private)
option_repeat :: proc "contextless" (index: int) {
	f, o := &g_entry.flags[index], &g_options[index]
	if !o.given || !f.many {
		return
	}
	if g_repeat_count == len(g_repeats) {
		fail("too many of ", f.name)
	}
	g_repeats[g_repeat_count] = {index, o.word}
	g_repeat_count += 1
}

// Ends the program with how it is used.
usage_fail :: proc "contextless" (problem, about: string) -> ! {
	fail(problem, about, ". Use: ", g_name, " " if g_entry.name != g_name else "", g_entry.name if g_entry.name != g_name else "", " ", registry.usage(g_entry, g_usage[:]))
}

// -- Output --

put :: proc {
	put_bytes,
	put_string,
}

put_string :: proc "contextless" (text: string) {
	put_bytes(transmute([]u8)text)
}

put_bytes :: proc "contextless" (data: []u8) {
	out := g_pipes.output
	if g_open_line && len(data) > 0 { // a file ended like that, and more follows
		g_open_line = false
		put_bytes({'\n'})
	}
	for done := 0; done < len(data); {
		room := ipc.PIPE_BYTES - (g_written - intrinsics.atomic_load(&out.read))
		if intrinsics.atomic_load(&out.quit) || intrinsics.atomic_load(&out.left) != 0 { // no more of our only file
			finish()
		}
		if room == 0 {
			flush()
			ipc.wake_wait()
			continue
		}
		at := int(g_written % ipc.PIPE_BYTES)
		count := copy(out.data.bytes[at:min(at + int(min(room, ipc.PIPE_BYTES)), ipc.PIPE_BYTES)], data[done:])
		done += count
		g_written += u64(count)
		if g_written - g_told >= FLUSH_BYTES {
			flush()
		}
	}
}

// Whether nobody reads the output any more, for a utility that waits for something else.
unwanted :: proc "contextless" () -> bool {
	return bool(intrinsics.atomic_load(&g_pipes.output.quit))
}

flush :: proc "contextless" () {
	if g_told != g_written {
		g_told = g_written
		intrinsics.atomic_store(&g_pipes.output.written, g_told)
		sys.event_raise(g_pipes.after)
	}
}

put_line :: proc "contextless" (text: []u8, whole := true) {
	put(text)
	if whole {
		put("\n")
	} else {
		open_line()
	}
}

// What was put out last is a line without its end, which it only gets if more follows.
open_line :: proc "contextless" () {
	g_open_line = true
}

put_number :: proc "contextless" (value: u64, width := 0) {
	buffer: [20]u8
	digits := strconv.format_u64(&buffer, value)
	for _ in len(digits) ..< width {
		put(" ")
	}
	put(digits)
}

// -- The screen of a terminal --

// How large the screen is that could be ours, or 0 if there is none: nobody is at the other end, or only a file is.
screen_size :: proc "contextless" () -> (columns, rows: int) {
	input, out := g_pipes.input, g_pipes.output
	for intrinsics.atomic_load(&input.file) == 0 && !intrinsics.atomic_load(&input.last) { // it says so before it begins one
		ipc.wake_wait()
	}
	columns, rows = int(intrinsics.atomic_load(&out.columns)), int(intrinsics.atomic_load(&out.rows))
	if columns < 2 || columns > 4096 || rows < 1 || rows > 4096 {
		return 0, 0
	}
	return
}

// Takes that screen, or gives it back. While we have it, what is put out moves a cursor about as lib:terminal/vt has it, and
// every key comes through the input as a terminal sends it, Ctrl+C too.
screen_take :: proc "contextless" (on: bool) {
	flush()
	out := g_pipes.output
	for intrinsics.atomic_load(&out.read) != g_written && !intrinsics.atomic_load(&out.quit) {
		ipc.wake_wait()
	}
	intrinsics.atomic_store(&out.raw, b32(on))
	sys.event_raise(g_pipes.after)
}

// -- The end --

// With a word on what went wrong. The output does not count as complete, so the next one does not take a
// part of it for all, and is stopped with the line.
fail :: proc "contextless" (parts: ..string) -> ! {
	leave()
	ipc.exit(..parts)
}

finish :: proc "contextless" (code: u32 = 0) -> ! {
	flush()
	intrinsics.atomic_store(&g_pipes.output.ended, 1)
	intrinsics.atomic_store(&g_pipes.output.last, true)
	leave()
	ipc.g_start.code = code
	ipc.exit()
}

// The last thing before a program ends that cannot say that its output is complete.
leave :: proc "contextless" () {
	flush()
	intrinsics.atomic_store(&g_pipes.input.quit, true)
	sys.event_raise(g_pipes.after)
	sys.event_raise(g_pipes.before)
}

// -- A file that it writes --

// As in lib:ipc, but any error ends the program with a word on it.
g_save: ipc.Save
@(private)
g_save_name: string

// Writes one file to a folder that we were given, or, without a path, that one file.
save_begin :: proc "contextless" (f: ^ipc.Files, path, name: string) {
	g_save_name = name
	if error := ipc.save_begin(&g_save, f, path); error != .None {
		fail(name, ": ", ipc.fs_error_text(error))
	}
}

save_put :: proc "contextless" (data: []u8) {
	ipc.save_put(&g_save, data)
	save_check()
}

// Writes over what was put before, once nothing more is put.
save_patch :: proc "contextless" (offset: u64, data: []u8) {
	ipc.save_patch(&g_save, offset, data)
	save_check()
}

save_keep :: proc "contextless" (modified: i64 = 0) {
	ipc.save_keep(&g_save, modified)
	save_check()
}

save_forget :: proc "contextless" () {
	ipc.save_forget(&g_save)
}

@(private)
save_check :: proc "contextless" () {
	if g_save.error != .None {
		save_forget()
		fail(g_save_name, ": ", ipc.fs_error_text(g_save.error))
	}
}