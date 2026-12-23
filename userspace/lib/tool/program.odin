#+vet !unused-procedures
package tool

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"

/*
What every stream tool does first and last, in `tools` or in a program of its own: it takes its two pipes
and its files, puts out text, may write a file, and ends. Services 22.10
*/

FILES_MOST    :: 16 // init gives no program more
OPERANDS_MOST :: 32 // no line has more words
OPTIONS_MOST  :: 16 // our choice: of one tool
FLUSH_BYTES   :: 16 * 1024 // our choice: output that is worth waking somebody for

g_files: [FILES_MOST]ipc.Files // files and folders among the words, in that order
g_file_count: int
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
	digits := fmt.format_u64(&buffer, value)
	for _ in len(digits) ..< width {
		put(" ")
	}
	put(digits)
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

@(private)
leave :: proc "contextless" () {
	flush()
	intrinsics.atomic_store(&g_pipes.input.quit, true)
	sys.event_raise(g_pipes.after)
	sys.event_raise(g_pipes.before)
}

// -- A file that it writes --

// It takes its place once it is complete: save_begin, save_put, then save_keep or save_forget. Services 3.3
g_save: struct {
	files: ^ipc.Files,
	name:  string, // for what goes wrong
	count: int, // bytes in g_save_chunk
}
@(private)
g_save_chunk: [ipc.FILE_BYTES]u8 // ours, as the file that is read can be in the same channel

// Writes one file to a folder that we were given, or, without a path, that one file.
save_begin :: proc "contextless" (f: ^ipc.Files, path, name: string) {
	g_save = {files = f, name = name}
	if error := ipc.fs_call(f, .Create, path); error != .None {
		fail(name, ": ", ipc.fs_error_text(error))
	}
}

save_put :: proc "contextless" (data: []u8) {
	for done := 0; done < len(data); {
		n := copy(g_save_chunk[g_save.count:], data[done:])
		done += n
		g_save.count += n
		if g_save.count == len(g_save_chunk) {
			save_flush()
		}
	}
}

@(private)
save_flush :: proc "contextless" () {
	c := g_save.files.channel
	c.count = u32(copy(c.data.bytes[:], g_save_chunk[:g_save.count]))
	g_save.count = 0
	save_check(ipc.fs_call(g_save.files, .Write))
}

save_keep :: proc "contextless" () {
	save_flush()
	save_check(ipc.fs_call(g_save.files, .Keep))
}

save_forget :: proc "contextless" () {
	ipc.fs_call(g_save.files, .Forget)
}

@(private)
save_check :: proc "contextless" (error: ipc.Fs_Error) {
	if error != .None {
		save_forget()
		fail(g_save.name, ": ", ipc.fs_error_text(error))
	}
}
