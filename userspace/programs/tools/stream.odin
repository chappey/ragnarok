package tools

import "base:intrinsics"
import "lib:sys"
import "lib:proto"

// Input and output in chunks, and lines of text. Services 7.3

LINE_BYTES_MOST :: 1 << 20 // our choice
LINE_AT :: 0 // where lines are put together in the work memory
REST_AT :: LINE_AT + LINE_BYTES_MOST // the rest is for whichever tool runs
FLUSH_BYTES :: 16 * 1024 // our choice: output that is worth waking somebody for

g: struct {
	input, output: ^proto.Pipe,
	before, after: sys.Handle, // raised for whoever writes the one and reads the other
	work:          []u8,
}
g_file: u32 // of the input
g_read: u64
g_written: u64 // of the output, and how much of that the next one knows of
g_told: u64
g_from, g_to: int // what is left of the lines at LINE_AT
g_ended: bool // the file has no more than that
g_open_line: bool // the output so far ends in a line without its end

// Goes on to the next file, whatever is left of this one.
file_next :: proc "contextless" () -> bool {
	in_ := g.input
	if g_file != 0 {
		intrinsics.atomic_store(&in_.left, g_file)
		sys.event_raise(g.before)
	}
	for intrinsics.atomic_load(&in_.file) == g_file {
		if intrinsics.atomic_load(&in_.last) {
			return false
		}
		input_wait()
	}
	g_file += 1
	g_from, g_to, g_ended = 0, 0, false
	return true
}

file_title :: proc "contextless" () -> string {
	name := string(g.input.name[:min(g.input.name_count, proto.TITLE_BYTES_MOST)])
	return name if name != "" else "-" // from a pipe
}

// Puts out what there is before it waits, as somebody may watch.
input_wait :: proc "contextless" () {
	flush()
	proto.wake_wait()
}

// Takes some bytes of the file, at least one; 0 at its end.
take :: proc "contextless" (into: []u8) -> int {
	in_ := g.input
	for {
		ended := intrinsics.atomic_load(&in_.ended) == g_file
		if ready := intrinsics.atomic_load(&in_.written) - g_read; ready > 0 {
			at := int(g_read % proto.PIPE_BYTES)
			count := copy(into, in_.data.bytes[at:min(at + int(min(ready, proto.PIPE_BYTES)), proto.PIPE_BYTES)])
			g_read += u64(count)
			intrinsics.atomic_store(&in_.read, g_read)
			sys.event_raise(g.before)
			return count
		}
		if ended {
			return 0
		}
		input_wait()
	}
}

// The next bytes of the file, for a tool that needs no lines. They stay until the next call.
chunk_next :: proc "contextless" () -> (data: []u8, ok: bool) {
	data = g.work[REST_AT:][:proto.PIPE_BYTES]
	data = data[:take(data)]
	return data, len(data) > 0
}

// The next line of the file, without its end; `whole` if it had one. It stays until the next call.
line :: proc "contextless" () -> (text: []u8, whole, ok: bool) {
	lines := g.work[LINE_AT:][:LINE_BYTES_MOST]
	scan := g_from
	for {
		for at in scan ..< g_to {
			if lines[at] == '\n' {
				text = lines[g_from:at]
				g_from = at + 1
				return text, true, true
			}
		}
		scan = g_to
		if g_ended {
			text = lines[g_from:g_to]
			g_from = g_to
			return text, false, len(text) > 0
		}
		scan -= lines_more()
	}
}

// Takes more of the file behind the lines that are there. Returns by how much those moved.
lines_more :: proc "contextless" () -> (moved: int) {
	lines := g.work[LINE_AT:][:LINE_BYTES_MOST]
	if g_from > 0 && (g_from == g_to || g_to == len(lines)) {
		moved = g_from
		copy(lines, lines[g_from:g_to])
		g_from, g_to = 0, g_to - moved
	}
	if g_to == len(lines) {
		fail("a line is longer than 1 MiB")
	}
	count := take(lines[g_to:])
	g_to += count
	g_ended = count == 0
	return
}

// True if no line follows. Takes nothing, so the current line stays where it is.
at_end :: proc "contextless" () -> bool {
	for g_from == g_to && !g_ended {
		ended := intrinsics.atomic_load(&g.input.ended) == g_file
		if intrinsics.atomic_load(&g.input.written) != g_read {
			return false
		}
		if ended {
			return true
		}
		input_wait()
	}
	return g_from == g_to
}

put :: proc {
	put_bytes,
	put_string,
}

put_string :: proc "contextless" (text: string) {
	put_bytes(transmute([]u8)text)
}

put_bytes :: proc "contextless" (data: []u8) {
	out := g.output
	if g_open_line && len(data) > 0 { // a file ended like that, and more follows
		g_open_line = false
		put_bytes({'\n'})
	}
	for done := 0; done < len(data); {
		room := proto.PIPE_BYTES - (g_written - intrinsics.atomic_load(&out.read))
		if intrinsics.atomic_load(&out.quit) || intrinsics.atomic_load(&out.left) != 0 { // no more of our only file
			finish()
		}
		if room == 0 {
			flush()
			proto.wake_wait()
			continue
		}
		at := int(g_written % proto.PIPE_BYTES)
		count := copy(out.data.bytes[at:min(at + int(min(room, proto.PIPE_BYTES)), proto.PIPE_BYTES)], data[done:])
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
		intrinsics.atomic_store(&g.output.written, g_told)
		sys.event_raise(g.after)
	}
}

put_line :: proc "contextless" (text: []u8, whole := true) {
	put(text)
	if whole {
		put("\n")
	} else {
		g_open_line = true
	}
}

put_number :: proc "contextless" (value: u64, width := 0) {
	buffer: [20]u8
	digits := proto.format_u64(&buffer, value)
	for _ in len(digits) ..< width {
		put(" ")
	}
	put(digits)
}

// The end of the tool, with a word on what went wrong. The output does not count as complete, so the next one
// does not take a part of it for all, and is stopped with the line.
fail :: proc "contextless" (parts: ..string) -> ! {
	leave()
	proto.exit(..parts)
}

finish :: proc "contextless" (code: u32 = 0) -> ! {
	flush()
	intrinsics.atomic_store(&g.output.ended, 1)
	intrinsics.atomic_store(&g.output.last, true)
	leave()
	proto.g_start.code = code
	proto.exit()
}

leave :: proc "contextless" () {
	flush()
	intrinsics.atomic_store(&g.input.quit, true)
	sys.event_raise(g.after)
	sys.event_raise(g.before)
}
