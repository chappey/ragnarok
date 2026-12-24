package http

import "lib:fmt"
import "lib:ipc"
import "lib:tool"

/*
How far a file is, for a person: one line that only grows, as a tool cannot go back on it without taking the whole
screen. A page that does not say how long it is only gets its size at the end. Services 58.8
*/

BAR_COLUMNS :: 40 // our choice

g_bar: struct {
	is_on:   bool,
	columns: int, // between the brackets, or 0
	drawn:   int,
	size:    u64, // that is expected
	done:    u64,
}

bar_begin :: proc "contextless" (name, head: string) {
	b := &g_bar
	if g_columns == 0 {
		return
	}
	b.is_on = true
	tool.put(name)
	tool.put(" ")
	at := 0
	_, is_packed := ipc.http_field(head, "Content-Encoding", &at) // the length is that of the packed page
	at = 0
	if length, there := ipc.http_field(head, "Content-Length", &at); there && !is_packed {
		b.size, _ = fmt.parse_u64(length)
	}
	if room := g_columns - len(name) - len(" [] 1023.9 MiB "); b.size > 0 && room >= 8 {
		b.columns = min(BAR_COLUMNS, room)
		tool.put("[")
	}
	tool.flush()
}

bar_step :: proc "contextless" (count: int) {
	b := &g_bar
	b.done += u64(count)
	if !b.is_on || b.columns == 0 {
		return
	}
	full := int(min(b.done, b.size) * u64(b.columns) / b.size)
	if b.drawn == full {
		return
	}
	for ; b.drawn < full; b.drawn += 1 {
		tool.put("#")
	}
	tool.flush()
}

bar_end :: proc "contextless" () {
	b := &g_bar
	if !b.is_on {
		return
	}
	buffer: [32]u8
	tool.put("] " if b.columns > 0 else "")
	tool.put(size_text(buffer[:], b.done))
	tool.put("\n")
	b.is_on = false
}

// For a word on what went wrong, which needs a line of its own.
bar_break :: proc "contextless" () {
	if g_bar.is_on {
		tool.put("\n")
		g_bar.is_on = false
	}
}

size_text :: proc "contextless" (buffer: []u8, bytes: u64) -> string {
	if bytes < 1024 {
		return fmt.bprintf(buffer, "%i bytes", bytes)
	}
	unit, name := u64(1024), "KiB"
	if bytes >= 1 << 20 {
		unit, name = 1 << 20, "MiB"
	}
	return fmt.bprintf(buffer, "%i.%i %s", bytes / unit, bytes % unit * 10 / unit, name)
}