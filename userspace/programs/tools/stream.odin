package tools

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:tool"

// Input in chunks, and lines of text. Services 7.3

LINE_BYTES_MOST :: 1 << 20 // our choice
LINE_AT :: 0 // where lines are put together in the work memory
REST_AT :: LINE_AT + LINE_BYTES_MOST // the rest is for whichever tool runs

g: struct {
	input:  ^ipc.Pipe,
	before: sys.Handle, // raised for whoever writes it
	work:   []u8,
}
g_file: u32 // of the input
g_read: u64
g_from, g_to: int // what is left of the lines at LINE_AT
g_ended: bool // the file has no more than that

// Goes on to the next file, whatever is left of this one.
file_next :: proc "contextless" () -> bool {
	in_ := g.input
	if g_file != 0 {
		intrinsics.atomic_store(&in_.left, g_file)
		sys.event_raise(g.before)
	}
	for {
		last := intrinsics.atomic_load(&in_.last) // first, as one more can begin and end between the two
		if intrinsics.atomic_load(&in_.file) != g_file {
			break
		}
		if last {
			return false
		}
		input_wait()
	}
	g_file += 1
	g_from, g_to, g_ended = 0, 0, false
	return true
}

file_title :: proc "contextless" () -> string {
	name := string(g.input.name[:min(g.input.name_count, ipc.TITLE_BYTES_MOST)])
	return name if name != "" else "-" // from a pipe
}

// Puts out what there is before it waits, as somebody may watch.
input_wait :: proc "contextless" () {
	flush()
	ipc.wake_wait()
}

// Takes some bytes of the file, at least one; 0 at its end.
take :: proc "contextless" (into: []u8) -> int {
	in_ := g.input
	for {
		ended := intrinsics.atomic_load(&in_.ended) == g_file
		if ready := intrinsics.atomic_load(&in_.written) - g_read; ready > 0 {
			at := int(g_read % ipc.PIPE_BYTES)
			count := copy(into, in_.data.bytes[at:min(at + int(min(ready, ipc.PIPE_BYTES)), ipc.PIPE_BYTES)])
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
	data = g.work[REST_AT:][:ipc.PIPE_BYTES]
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

// The rest is in lib:tool, for tools in programs of their own as well.
put         :: tool.put
put_bytes   :: tool.put_bytes
put_line    :: tool.put_line
put_number  :: tool.put_number
flush       :: tool.flush
fail        :: tool.fail
finish      :: tool.finish
save_begin  :: tool.save_begin
save_put    :: tool.save_put
save_keep   :: tool.save_keep
save_forget :: tool.save_forget
