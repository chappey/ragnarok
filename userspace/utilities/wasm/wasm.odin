/*
Runs WebAssembly programs that were made for WASI, once or each time a file changes. lib:wasm is the machine, and
lib:wasm/wasi what the module finds around it; here are the words, the memory, and the pipes. Services 67
*/
package wasm_tool

import "base:intrinsics"
import "lib:crypto/random"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:sys"
import "lib:system/utility"
import "lib:wasm"
import "lib:wasm/wasi"

MIB           :: 1 << 20
MEMORY_USUAL  :: 64 // our choice: MiB that a module can have
MEMORY_MOST   :: 96 // our choice: with it, all the rest still fits in what a program gets
STAGE_BYTES   :: 24 * MIB // our choice: for files that it writes
STAGE_LESS    :: 12 * MIB // the same if it can have more memory than usual
STACK_SLOTS   :: 256 * 1024 // our choice
FRAMES        :: 32 * 1024 // our choice: calls within calls
CODE_FAULT    :: 134 // our choice, and that of others: abort, as shells know it
TRACE_LINES   :: 16 // our choice

g_module: wasm.Module
g_machine: wasm.Machine
g_wasi: wasi.Wasi
g_bytes: []u8 // the file of the module
g_bytes_room: int // how many there could be in the same memory
g_arena: []u8
g_linear: []u8
g_stage: []u8
g_args: [utility.OPERANDS_MOST]string
g_env: [utility.REPEATS_MOST + 1]string
g_at_prompt: bool // a person sees the output, and errors among it
g_errors: [ipc.STATUS_BYTES_MOST]u8 // or else the end of those, for whoever has started it
g_error_count: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := utility.open(start)
	columns, _ := utility.screen_size()
	g_at_prompt = columns > 0
	for word, i in words {
		g_args[i] = word.text
	}
	g_wasi.args = g_args[:len(words)]
	count, at := 0, 0
	for value in utility.option_next("env", &at) {
		if !strings.contains_byte(value.text, '=') {
			utility.fail("--env needs NAME=value, and not ", value.text)
		}
		g_env[count] = value.text
		count += 1
	}
	g_wasi.env = g_env[:count]
	g_wasi.streams = {read = input_read, write = output_write, flush = output_flush, random = random_fill, terminal = g_at_prompt}
	stack := ipc.memory_new(STACK_SLOTS * size_of(u64))
	frames := ipc.memory_new(FRAMES * size_of(wasm.Frame))
	g_machine.stack = ([^]u64)(stack)[:STACK_SLOTS]
	g_machine.frames = ([^]wasm.Frame)(frames)[:FRAMES]

	source, watches := utility.option("watch")
	if watches {
		watch(words[0], source)
	}
	module_read(words[0])
	code, error := run()
	if error != "" {
		error_put(error)
	}
	if g_error_count > 0 {
		ipc.status_set(string(g_errors[:g_error_count]))
	}
	if error != "" { // what came out is not all, and nobody may take it for that
		utility.leave()
		ipc.g_start.code, ipc.g_start.failed = code, true
		ipc.exit()
	}
	utility.finish(code)
}

// -- The module --

module_read :: proc "contextless" (word: utility.Word) {
	f := word.files
	if error := ipc.fs_call(f, .Open); error != .None {
		utility.fail(word.text, ": ", ipc.fs_error_text(error))
	}
	size := int(min(f.channel.size, u64(MEMORY_MOST * MIB)))
	if f.channel.is_directory || size == 0 {
		utility.fail(word.text, ": not a WebAssembly module")
	}
	if size > g_bytes_room {
		if g_bytes_room > 0 {
			ipc.memory_free(raw_data(g_bytes), g_bytes_room)
		}
		g_bytes, g_bytes_room = ipc.memory_new(size)[:size], size
	}
	g_bytes = ([^]u8)(raw_data(g_bytes))[:size]
	count, error := ipc.fs_load(f, g_bytes)
	if error != .None || count < size {
		utility.fail(word.text, ": ", ipc.fs_error_text(error if error != .None else .Broken))
	}
}

// Opens the module and runs it to its end. `error` is a reason why it did not get there.
run :: proc "contextless" () -> (code: u32, error: string) {
	if error := module_open(); error != .None {
		return CODE_FAULT, wasm.error_text(error)
	}
	m, w := &g_module, &g_wasi
	folders_give()
	wasi.link(w, m)
	for i in m.imports {
		if i.kind != .Func || i.func == nil {
			return CODE_FAULT, text_join("the module needs ", i.module, ".", i.name, ", which is not there")
		}
	}
	linear_make()
	failed, trap := wasm.instantiate(m, g_linear)
	if failed == .No_Memory {
		return CODE_FAULT, "the module needs more memory than it can have, see --mem"
	}
	if failed != .None {
		return CODE_FAULT, wasm.error_text(failed)
	}
	begin, ok := wasm.export_find(m, "_start", .Func)
	if !ok || len(m.funcs[begin].type.params) > 0 {
		return CODE_FAULT, "the module is a library: it has no _start"
	}
	g_machine.fuel, g_machine.depth = max(int), 0
	if trap == .None {
		trap = wasm.start_run(&g_machine, m)
	}
	if trap == .None {
		trap = wasm.call(&g_machine, m.funcs[begin], nil)
	}
	ended := trap == .None || trap == .Exit
	kept := wasi.finish(w, keep = ended)
	if !ended {
		return CODE_FAULT, trace(trap)
	}
	if kept != .Success {
		return 1, text_join("a file could not be written: ", wasi.errno_text(kept))
	}
	return w.exit_code, ""
}

// How much the instructions of a module take is only known afterwards, so there is more memory if the first is too little.
module_open :: proc "contextless" () -> wasm.Error {
	least := wasm.MEMORY_BYTES_LEAST + MIB
	want := least + 3 * len(g_bytes)
	for {
		if len(g_arena) < want {
			if g_arena != nil {
				ipc.memory_free(raw_data(g_arena), len(g_arena))
			}
			g_arena = ipc.memory_new(want)[:want]
		}
		error := wasm.open(&g_module, g_bytes, g_arena)
		if error != .No_Memory || want >= least + 9 * len(g_bytes) {
			return error
		}
		want = least + (len(g_arena) - least) * 2
	}
}

// The memory of the module, all of it zero. It is there for the first time, or from the time before.
linear_make :: proc "contextless" () {
	limit := u64(MEMORY_USUAL)
	if word, given := utility.option("mem"); given {
		ok: bool
		limit, ok = strconv.parse_u64(word.text)
		if !ok || limit < 1 || limit > MEMORY_MOST {
			utility.fail("--mem is 1 to 96 MiB")
		}
	}
	m := &g_module
	if m.has_memory {
		want := int(min(limit * MIB / wasm.PAGE_BYTES, u64(m.memory_limits.most))) * wasm.PAGE_BYTES
		if want > len(g_linear) {
			if g_linear != nil {
				ipc.memory_free(raw_data(g_linear), len(g_linear))
			}
			g_linear = ipc.memory_new(want)[:want] if want > 0 else nil
		} else {
			intrinsics.mem_zero(raw_data(g_linear), len(g_linear))
		}
	}
}

// The folders by the names that were typed, and the first of them once more as the current one.
folders_give :: proc "contextless" () {
	at := 0
	_, some := utility.option("dir")
	if some && g_stage == nil {
		_, more := utility.option("mem")
		bytes := STAGE_LESS if more else STAGE_BYTES
		g_stage = ipc.memory_new(bytes)[:bytes]
	}
	wasi.open(&g_wasi, g_stage)
	first := true
	for word in utility.option_next("dir", &at) {
		if (first && !wasi.folder_give(&g_wasi, word.files, ".")) || !wasi.folder_give(&g_wasi, word.files, word.text) {
			utility.fail("too many folders")
		}
		first = false
	}
}

// What was running when it failed, the innermost first
trace :: proc "contextless" (trap: wasm.Trap) -> string {
	reason := wasm.trap_text(trap)
	if !g_at_prompt {
		at := 0
		f, _ := wasm.trace_next(&g_machine, &at)
		name := wasm.func_name(f.module, f.index) if f != nil else ""
		return text_join("trap: ", reason, " in " if name != "" else "", name)
	}
	utility.put("trap: ")
	utility.put(reason)
	utility.put("\n")
	at, lines := 0, 0
	for f in wasm.trace_next(&g_machine, &at) {
		if lines == TRACE_LINES {
			utility.put("  ...\n")
			break
		}
		lines += 1
		utility.put("  in ")
		if name := wasm.func_name(f.module, f.index); name != "" {
			plain_put(transmute([]u8)name)
		} else {
			utility.put("function ")
			utility.put_number(u64(f.index))
		}
		utility.put("\n")
	}
	return "it was ended"
}

text_join :: proc "contextless" (parts: ..string) -> string {
	@(static) bytes: [ipc.STATUS_BYTES_MOST]u8
	count := 0
	for part in parts {
		count += copy(bytes[count:], part)
	}
	return string(bytes[:count])
}

// -- The streams --

g_in: ipc.Pipe_End
g_in_file: u32 // the one that is being read, or 0

// One file after the other, as if they were one. A wasi.Streams.read. At a prompt nothing is typed for the module.
input_read :: proc "contextless" (_: rawptr, into: []u8) -> (count: int, ready, over: bool) {
	if g_at_prompt {
		return 0, false, true
	}
	if g_in.pipe == nil {
		g_in = {pipe = utility.g_pipes.input, peer = utility.g_pipes.before}
	}
	p := g_in.pipe
	for {
		if g_in_file == 0 {
			last, file := intrinsics.atomic_load(&p.last), intrinsics.atomic_load(&p.file)
			if file <= intrinsics.atomic_load(&p.left) {
				return 0, false, bool(last)
			}
			g_in_file = file
		}
		ended := intrinsics.atomic_load(&p.ended) >= g_in_file
		data, ok := ipc.pipe_look(&g_in)
		if !ok {
			utility.fail("what comes in makes no sense")
		}
		if len(data) > 0 {
			count = copy(into, data)
			if count > 0 {
				ipc.pipe_take(&g_in, count)
			}
			return count, true, false
		}
		if !ended {
			return 0, false, false
		}
		intrinsics.atomic_store(&p.left, g_in_file)
		sys.event_raise(g_in.peer)
		g_in_file = 0
	}
}

output_write :: proc "contextless" (_: rawptr, is_error: bool, data: []u8) {
	if !is_error || g_at_prompt {
		utility.put(data)
		return
	}
	errors_keep(data)
}

output_flush :: proc "contextless" (_: rawptr) {
	utility.flush()
}

error_put :: proc "contextless" (text: string) {
	if g_error_count > 0 {
		errors_keep({'\n'})
	}
	errors_keep(transmute([]u8)text)
}

// Only the end of it, and only what can be shown.
errors_keep :: proc "contextless" (data: []u8) {
	for c in data {
		if g_error_count == len(g_errors) {
			half := len(g_errors) / 2
			copy(g_errors[:half], g_errors[half:])
			g_error_count = half
		}
		if (c >= ' ' && c != 0x7F) || (c == '\n' && g_error_count > 0) {
			g_errors[g_error_count] = c if c != '\n' else ' '
			g_error_count += 1
		}
	}
}

plain_put :: proc "contextless" (text: []u8) {
	for c, i in text {
		utility.put(text[i:i + 1] if c >= ' ' && c != 0x7F else {'?'})
	}
}

// A wasi.Streams.random.
random_fill :: proc "contextless" (_: rawptr, into: []u8) {
	if !random.fill(into) {
		utility.fail("the processor gives no random numbers")
	}
}
