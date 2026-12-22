package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:line"
import "kernel:memory"
import "kernel:display"
import "kernel:thread"
import tools "../nuggets/tools/shared"

/*
A typed line: a command or tool, more tools behind |, and a file behind >. The kernel feeds the first
tool with files or with what a command prints, takes what comes out of the last, and trusts neither.
Nuggets 12
*/

WORDS_MOST  :: 32 // our choice, as is the next
STAGES_MOST :: 4
FEED_BYTES  :: 16 * 1024 // our choice: input that is worth waking a tool for
POLL_US     :: u64(100_000) // our choice: how soon Ctrl+C is seen

Slot :: struct {
	nugget: ^Nugget,
	talk:   ^tools.Talk,
	wake:   thread.Event,
	tool:   ^tools.Tool, // that it is now
}

// Each slot reads the pipe with its number and writes the next. The last slots are used, so what
// comes out is always in the last pipe.
g_slots: [STAGES_MOST]Slot
g_pipes: [STAGES_MOST + 1]^tools.Pipe
g_first: int // slot in use; STAGES_MOST: none is
g_tools_wake: thread.Event

// Our own counts, as a tool can write what it likes into its pipes.
g_file: u32 // that the first one is fed
g_fed, g_told: u64 // bytes put into its pipe, and how many of them it knows of
g_drained: u64 // bytes taken out of the last pipe

g_failed, g_cancelled: bool // the line, so nothing more should happen
g_save: Path

g_words: [WORDS_MOST]string
g_paths: [WORDS_MOST]string // of the first tool

pipeline_start :: proc "contextless" () {
	@(static, rodata) image := #load("../build/tools.exe")
	pages :: proc "contextless" (bytes: int) -> []u8 {
		return ([^]u8)(uintptr(memory.boot_push_pages(bytes / memory.PAGE_SIZE)))[:bytes]
	}
	for &pipe in g_pipes {
		pipe = (^tools.Pipe)(raw_data(pages(size_of(tools.Pipe))))
	}
	for &slot, i in g_slots {
		talk := pages(size_of(tools.Talk))
		slot.talk = (^tools.Talk)(raw_data(talk))
		input := ([^]u8)(g_pipes[i])[:size_of(tools.Pipe)]
		output := ([^]u8)(g_pipes[i + 1])[:size_of(tools.Pipe)]
		handles := [4]^thread.Event{tools.WAKE = &slot.wake, tools.BEFORE = &g_tools_wake, tools.AFTER = &g_tools_wake}
		slot.nugget = nugget_start("tool", image, handles[:], {talk, {.Read, .Write}}, {input, {.Read, .Write}}, {output, {.Read, .Write}}, {pages(tools.WORK_BYTES), {.Read, .Write}})
	}
	g_first = STAGES_MOST
}

monitor_execute :: proc "contextless" (typed: string) {
	g_failed, g_cancelled = false, false
	stages: [STAGES_MOST][]string
	count, into, ok := line_split(typed, &stages)
	if !ok || count == 0 {
		return
	}
	command: ^Monitor_Command
	for &c in monitor_commands {
		if c.name == stages[0][0] {
			command = &c
		}
	}
	args := stages[0][1:]
	if command != nil && (len(args) < command.least || len(args) > command.most) {
		complain("Usage: ", command.name, " ", command.args, "\n")
		return
	}
	first := STAGES_MOST - count + (1 if command != nil else 0)
	for i in first ..< STAGES_MOST {
		if !slot_prepare(&g_slots[i], stages[count - STAGES_MOST + i], i == STAGES_MOST - count) {
			return
		}
	}
	uses_files := command == nil || command.files || into != ""
	if uses_files {
		thread.mutex_lock(&g_files_mutex)
	}
	defer if uses_files {
		thread.mutex_unlock(&g_files_mutex)
	}
	if into != "" && (!path_find(&g_save, into) || !files_good(save_begin(&g_save), into)) {
		return
	}
	tools_begin(first)
	if command == nil {
		files_feed()
	} else {
		if first < STAGES_MOST {
			file_begin("")
			display.g_out = tools_put
		} else if into != "" {
			display.g_out = save_put
		}
		command.run(args)
		display.g_out = nil
		if first < STAGES_MOST {
			file_end()
		}
	}
	tools_end()
	if g_cancelled {
		display.out_puts("^C\n")
	}
	if into == "" {
		return
	}
	keep := !g_failed && !g_cancelled
	if files_good(save_end(keep), into) && keep {
		display.out_puts("Saved ")
		display.out_put_u64(g_saved_bytes)
		display.out_puts(" bytes\n")
	} else {
		display.out_puts("Nothing was saved\n")
	}
}

// Takes a line apart into words, without the quotes around some of them, and those into stages.
line_split :: proc "contextless" (typed: string, stages: ^[STAGES_MOST][]string) -> (count: int, into: string, ok: bool) {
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
					return 0, "", complain("More than 32 words\n")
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
					return 0, "", complain("Behind > goes one path, and nothing else\n")
				}
				into = g_words[first]
				break
			}
			if words == first {
				return 0, "", c == 0 && count == 0 || complain("Something is missing next to ", "|" if c != '>' else ">", "\n")
			}
			if count == len(stages) {
				return 0, "", complain("More than 4 parts\n")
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
		return 0, "", complain("A quote is not closed\n")
	}
	return count, into, true
}

// Gives a tool its words. Those of the first that are paths stay here, in g_walk.
slot_prepare :: proc "contextless" (slot: ^Slot, words: []string, reads_files: bool) -> bool {
	slot.tool = nil
	for &tool in tools.tools {
		if tool.name == words[0] {
			slot.tool = &tool
		}
	}
	if slot.tool == nil {
		return complain("Unknown: ", words[0], " (try help)\n")
	}
	nugget_stop(slot.nugget)
	slot.talk^ = {}
	used, paths := 0, 0
	kinds := tools.Words{tool = slot.tool}
	within := false
	for word, i in words {
		if i > 0 && tools.kind_of(&kinds, word) == .Path {
			if !reads_files {
				return complain("Only the first part of a line can read files, so not ", word, "\n")
			}
			g_paths[paths] = word
			paths += 1
			continue
		}
		within |= slot.tool.walks && !kinds.plain && len(word) > 1 && word[0] == '-' && tools.has(word[1:], 'r') && tools.flags_only(slot.tool, word[1:])
		used += copy(slot.talk.args[used:len(slot.talk.args) - 1], word) + 1
	}
	if reads_files && paths == 0 {
		return complain("Usage: ", slot.tool.name, " ", slot.tool.args, "\n")
	}
	slot.talk.args_count = u32(used)
	if reads_files {
		g_walk = {words = g_paths[:paths], within = within}
		slot.talk.names = b32(paths > 1 || within || has_pattern(g_paths[0]))
	}
	return true
}
#assert(line.BYTES_MOST + WORDS_MOST <= tools.ARGS_BYTES_MOST)

// Starts the tools from slot `first` on, each between its neighbours.
tools_begin :: proc "contextless" (first: int) {
	g_first = first
	g_file, g_fed, g_told, g_drained = 0, 0, 0, 0
	g_tools_wake = {}
	for i in first ..< STAGES_MOST {
		slot := &g_slots[i]
		slot.wake = {}
		slot.nugget.name = slot.tool.name
		slot.nugget.handles[tools.BEFORE] = &g_slots[i - 1].wake if i > first else &g_tools_wake
		slot.nugget.handles[tools.AFTER] = &g_slots[i + 1].wake if i + 1 < STAGES_MOST else &g_tools_wake
		header_clear(g_pipes[i])
		header_clear(g_pipes[i + 1])
	}
	for i in first ..< STAGES_MOST {
		nugget_restart(g_slots[i].nugget)
	}
}

header_clear :: proc "contextless" (p: ^tools.Pipe) {
	intrinsics.mem_zero(p, int(offset_of(tools.Pipe, data)))
}

// Waits until the tools are done, passes on what they say, and stops them.
tools_end :: proc "contextless" () {
	if g_first == STAGES_MOST {
		return
	}
	intrinsics.atomic_store(&g_pipes[g_first].last, true)
	thread.raise(&g_slots[g_first].wake)
	for !g_failed && !g_cancelled {
		last := intrinsics.atomic_load(&g_pipes[STAGES_MOST].last)
		moved := tools_drain()
		if last {
			break
		}
		if !moved {
			tools_wait()
		}
	}
	for &slot in g_slots[g_first:] {
		said := slot.talk.said
		count := min(slot.talk.said_count, len(said))
		if count > 0 && !g_cancelled {
			say(slot.tool.name)
			say(": ")
			show_text(said[:count])
			say("\n")
		}
		g_failed |= bool(slot.talk.failed)
	}
	for &slot in g_slots[g_first:] {
		nugget_stop(slot.nugget)
	}
	g_first = STAGES_MOST
}

// True if whatever feeds the line can stop: it failed, was cancelled, or nobody wants more.
tools_over :: proc "contextless" () -> bool {
	cancel_poll()
	return g_failed || g_cancelled || (g_first < STAGES_MOST && bool(intrinsics.atomic_load(&g_pipes[g_first].quit)))
}

// Feeds the files of g_walk.
files_feed :: proc "contextless" () {
	for walk_next(&g_walk) {
		if !walk_open(&g_walk) || !file_begin(walk_name(&g_walk)) {
			return
		}
		for offset := u64(0); !tools_over(); {
			data := file_piece(offset, g_walk.size) or_break
			if len(data) == 0 || !tools_feed(data) {
				break
			}
			offset += u64(len(data))
		}
		file_end()
	}
}

// Goes on to another file once the tool is done with the one before.
file_begin :: proc "contextless" (name: string) -> bool {
	p := g_pipes[g_first]
	for intrinsics.atomic_load(&p.left) < g_file {
		if tools_over() {
			return false
		}
		if !tools_drain() {
			tools_wait()
		}
	}
	// What it did not read of that one is dropped.
	read := intrinsics.atomic_load(&p.read)
	if g_fed - read > tools.PIPE_BYTES {
		return tool_lied(g_first)
	}
	g_fed, g_told = read, read
	p.written = read
	p.name_count = u32(copy(p.name[:], name))
	g_file += 1
	intrinsics.atomic_store(&p.file, g_file)
	thread.raise(&g_slots[g_first].wake)
	return true
}

file_end :: proc "contextless" () {
	feed_tell()
	intrinsics.atomic_store(&g_pipes[g_first].ended, g_file)
	thread.raise(&g_slots[g_first].wake)
}

feed_tell :: proc "contextless" () {
	g_told = g_fed
	intrinsics.atomic_store(&g_pipes[g_first].written, g_told)
	thread.raise(&g_slots[g_first].wake)
}

// Adds to the file of the first tool. False if it wants no more of it.
tools_feed :: proc "contextless" (data: []u8) -> bool {
	p := g_pipes[g_first]
	for done := 0; done < len(data); {
		if g_failed || g_cancelled || intrinsics.atomic_load(&p.quit) || intrinsics.atomic_load(&p.left) >= g_file {
			return false
		}
		used := g_fed - intrinsics.atomic_load(&p.read)
		if used > tools.PIPE_BYTES {
			return tool_lied(g_first)
		}
		at := int(g_fed % tools.PIPE_BYTES)
		count := copy(p.data.bytes[at:min(at + tools.PIPE_BYTES - int(used), tools.PIPE_BYTES)], data[done:])
		done += count
		g_fed += u64(count)
		if g_fed - g_told >= FEED_BYTES || (count == 0 && g_fed != g_told) {
			feed_tell()
		}
		if count == 0 && !tools_drain() {
			tools_wait()
		}
	}
	return true
}

tools_put :: proc "contextless" (data: []u8) {
	tools_feed(data)
}

save_put :: proc "contextless" (data: []u8) {
	g_failed |= !save_add(data)
}

// Takes all that the last tool has put out. False if there was nothing.
tools_drain :: proc "contextless" () -> (moved: bool) {
	p := g_pipes[STAGES_MOST]
	ready := intrinsics.atomic_load(&p.written) - g_drained
	if ready > tools.PIPE_BYTES {
		return tool_lied(STAGES_MOST - 1)
	}
	for ready > 0 && !g_failed {
		at := int(g_drained % tools.PIPE_BYTES)
		data := p.data.bytes[at:min(at + int(ready), tools.PIPE_BYTES)]
		if g_saving {
			save_put(data)
		} else {
			show_text(data)
			display.con_flush()
		}
		ready -= u64(len(data))
		g_drained += u64(len(data))
		intrinsics.atomic_store(&p.read, g_drained)
		thread.raise(&g_slots[STAGES_MOST - 1].wake)
		cancel_poll()
		moved = true
	}
	for &slot in g_slots[g_first:] {
		if nugget_has_ended(slot.nugget) && !g_failed {
			complain(slot.tool.name, " failed\n")
		}
	}
	return
}

tool_lied :: proc "contextless" (number: int) -> bool {
	return complain(g_slots[number].tool.name, " failed: it miscounts\n")
}

tools_wait :: proc "contextless" () {
	display.con_flush()
	thread.wait(&g_tools_wake, arch.tsc_us() + POLL_US)
	cancel_poll()
}

g_ahead: [64]u8 // keys typed while a line runs
g_ahead_count: int

// Looks whether Ctrl+C was typed. Other keys wait for the next line.
cancel_poll :: proc "contextless" () {
	for {
		key := key_poll()
		if key == 0 {
			return
		}
		if key == 'C' & 0x1F {
			g_cancelled = true
			g_ahead_count = 0
		} else if g_ahead_count < len(g_ahead) {
			g_ahead[g_ahead_count] = key
			g_ahead_count += 1
		}
	}
}

// Tells the person that the line failed, wherever its output goes. Always false.
complain :: proc "contextless" (parts: ..string) -> bool {
	g_failed = true
	for part in parts {
		say(part)
	}
	return false
}

say :: proc "contextless" (text: string) {
	display.out_direct(text)
}

// Text from outside, wherever output goes now.
put_text :: proc "contextless" (text: []u8) {
	if display.g_out != nil {
		display.g_out(text)
	} else {
		show_text(text)
	}
}

// Puts what can be shown of it on the screen in any case, as what a command prints may go to a tool.
show_text :: proc "contextless" (text: []u8) {
	shown: [128]u8
	count := 0
	for c in text {
		switch {
		case c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E): shown[count] = c
		case c == '\r' || c & 0xC0 == 0x80: continue // half a line end, and the rest of a character
		case: shown[count] = '?' if c >= 0xC0 else '.'
		}
		count += 1
		if count == len(shown) {
			say(string(shown[:]))
			count = 0
		}
	}
	say(string(shown[:count]))
}
