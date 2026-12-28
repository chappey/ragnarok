package bridge

import "lib:encoding/json"
import "lib:ipc"

/*
Waiting for something, so that whoever drives the machine need not ask again and again. It tells nothing that `windows`,
`log`, and what a utility with the telemetry prints do not tell as well. Services 24.13
*/

WAIT_POLL_US :: u64(50_000) // our choice: nobody is woken for a log, a thread or a picture
WAIT_MS      :: 10_000 // our choice, if the request says nothing
STILL_MOST   :: 60_000 // our choice, in ms

g_counters: ^ipc.Desktop // what windows have drawn. Nil: there is no screen

// All that is named has to be true at once.
wait_for :: proc "contextless" (params: []json.Value) -> bool {
	@(static) texts: [6][256]u8
	named: [6]string // title, gone, ended, log, volume, volume_gone
	for &text, i in named {
		if params[i].kind == .None {
			continue
		}
		ok: bool
		if text, ok = json.text_read(params[i], texts[i][:]); !ok || text == "" {
			return refuse("window, gone, ended, log, volume and volume_gone are strings of 1 to 256 bytes")
		}
	}
	title, gone, ended, said, volume, volume_gone := named[0], named[1], named[2], named[3], named[4], named[5]
	log_from, still_ms, timeout_ms := u64(0), u64(0), u64(WAIT_MS)
	ok := true
	if params[6].kind != .None {
		log_from, ok = json.number_read(params[6])
		if !ok || said == "" {
			return refuse("log_from is a log_end of before, and belongs to log")
		}
	}
	if params[7].kind != .None {
		if still_ms, ok = json.number_read(params[7]); !ok || still_ms == 0 || still_ms > STILL_MOST {
			return refuse("still_ms goes from 1 to 60000")
		}
	}
	if params[8].kind != .None {
		if timeout_ms, ok = json.number_read(params[8]); !ok || timeout_ms == 0 || timeout_ms > TIMEOUT_MS_MOST {
			return refuse("timeout_ms goes from 1 to 600000")
		}
	}
	if named == {} && still_ms == 0 {
		return refuse("wait needs one or more of window, gone, ended, log, volume, volume_gone and still_ms")
	}
	if g_desktop == nil && (title != "" || gone != "" || still_ms != 0) {
		return refuse("There is no screen")
	}

	began := ipc.now_us()
	deadline := began + timeout_ms * 1000
	drawn, drawn_us := u64(0), began // the windows and what they have drawn, and since when it is that
	window: ipc.Desktop_Window
	line, missing: string
	for {
		if ended != "" || said != "" {
			ipc.telemetry_refresh(g_telemetry)
		}
		now := ipc.now_us()
		missing = ""
		window = {}
		if still_ms != 0 {
			// Read first, as both are read into the same memory
			mark, all_drawn := drawn_mark(title)
			if mark != drawn || !all_drawn {
				drawn, drawn_us = mark, now
			}
			if now - drawn_us < still_ms * 1000 {
				missing = "The picture is not still"
			}
		}
		if title != "" {
			if w := window_titled(title); w != nil {
				window = w^
			} else {
				missing = "There is no window with that in its title"
			}
		}
		if gone != "" && window_titled(gone) != nil {
			missing = "That window is still there"
		}
		if ended != "" && thread_is_there(ended) {
			missing = "That program still runs"
		}
		if said != "" {
			if line = log_find(said, log_from); line == "" {
				missing = "The log does not have that"
			}
		}
		if volume != "" && !volume_is_there(volume) {
			missing = "There is no such volume"
		}
		if volume_gone != "" && volume_is_there(volume_gone) {
			missing = "That volume is still there"
		}
		if missing == "" || now >= deadline {
			break
		}
		wait(min(now + WAIT_POLL_US, deadline))
	}
	if said == "" { // else it is the one that was looked through
		ipc.telemetry_refresh(g_telemetry)
	}
	result_begin()
	bool_put("ok", missing == "")
	text_put("status", "done" if missing == "" else "timeout")
	number_put("waited_ms", (ipc.now_us() - began) / 1000)
	if window.id != 0 {
		window_put(&window)
	}
	if line != "" {
		text_put("line", line)
	}
	number_put("log_end", g_telemetry.log_end)
	text_put("stderr", missing)
	return true
}

// By a path that begins with its number, as describe lists them.
volume_is_there :: proc "contextless" (path: string) -> bool {
	collect()
	files, _, _ := path_split(path)
	return files != nil
}

// The one with the keys, if there are more. A title can have the name of a file, so a part is enough.
window_titled :: proc "contextless" (part: string) -> (found: ^ipc.Desktop_Window) {
	state := ipc.desktop_read(g_desktop)
	for &w in state.windows[:state.count] {
		if text_find(string(w.title[:min(w.title_count, len(w.title))]), part) >= 0 && (found == nil || w.focused) {
			found = &w
		}
	}
	return
}

/*
Another number once a window comes, goes, moves, or has drawn: all of them, or those with that in their title. What `wm`
draws itself does not count, as the load in the bar is a new one each second. Not `all_drawn` while one that is to be seen
has no picture yet.
*/
drawn_mark :: proc "contextless" (part: string) -> (mark: u64, all_drawn: bool) {
	Counted :: struct {
		id:    u32,
		draws: u64,
	}
	counted: [ipc.DESKTOP_WINDOWS]Counted
	counts := ipc.desktop_read(g_counters)
	for w, i in counts.windows[:counts.count] {
		counted[i] = {w.id, w.draws}
	}
	PRIME :: 0x100000001B3 // http://www.isthe.com/chongo/tech/comp/fnv/
	all_drawn = true
	state := ipc.desktop_read(g_desktop)
	for &w in state.windows[:state.count] {
		if part != "" && text_find(string(w.title[:min(w.title_count, len(w.title))]), part) < 0 {
			continue
		}
		draws := u64(0)
		for c in counted {
			draws = c.draws if c.id == w.id else draws
		}
		all_drawn &&= draws > 0 || w.width == 0
		for value in ([?]u64{u64(w.id), draws, u64(u32(w.x)), u64(u32(w.y)), u64(w.width), u64(w.height)}) {
			mark = (mark ~ value) * PRIME
		}
	}
	return
}

thread_is_there :: proc "contextless" (name: string) -> bool {
	for &t in g_telemetry.threads {
		if t.state == .None {
			continue
		}
		count := 0
		for count < len(t.name) && t.name[count] != 0 {
			count += 1
		}
		if string(t.name[:count]) == name {
			return true
		}
	}
	return false
}

// The first line of the log with that in it, or "". `from` is where to begin, in bytes since the start.
log_find :: proc "contextless" (text: string, from: u64) -> string {
	said := log_read()
	first := g_telemetry.log_end - u64(len(said))
	skipped := int(min(max(from, first) - first, u64(len(said))))
	at := text_find(said[skipped:], text)
	if at < 0 {
		return ""
	}
	start := skipped + at
	end := start + len(text)
	for start > skipped && said[start - 1] != '\n' {
		start -= 1
	}
	for end < len(said) && said[end] != '\n' {
		end += 1
	}
	return said[start:end]
}

// Our copy of the log, as it can change meanwhile.
log_read :: proc "contextless" () -> string {
	@(static) said: [ipc.LOG_BYTES]u8
	count := copy(said[:], g_telemetry.log[:min(g_telemetry.log_count, ipc.LOG_BYTES)])
	for &c in said[:count] { // so that it is JSON, whatever a device has called itself
		c = c if c == '\n' || c == '\t' || c >= ' ' && c < 0x7F else '?'
	}
	return string(said[:count])
}

text_find :: proc "contextless" (text, part: string) -> int {
	for at := 0; at + len(part) <= len(text); at += 1 {
		if text[at:][:len(part)] == part {
			return at
		}
	}
	return -1
}
