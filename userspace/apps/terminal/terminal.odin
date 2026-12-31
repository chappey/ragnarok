/*
The prompt: a line editor, commands for files, the network and the machine, and pipelines of utilities.
Each window is a program of its own; one without a window talks through COM1, or does a single line for
whoever started it (headless.odin). [doc:services/09-terminal#9]
*/
package terminal

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"
import "lib:system/settings"
import "lib:terminal/line"
import "lib:ui/keys"

g_serial: ^ipc.Serial // or a window
g_serial_notify: sys.Handle
g_files: [FILES_MOST]Reach
g_net: struct {
	channel: ^ipc.Net_Channel, // nil: there is none
	peer:    sys.Handle,
}
g_audio: struct {
	stream: ^ipc.Audio_Stream,
	peer:   sys.Handle,
	loud:   bool, // it can set the volume of all
}
g_telemetry: ^ipc.Telemetry
g_records: bool // it can pass on the right to give orders to `record`
g_desktop: ^ipc.Desktop // nil: there is no screen, or it was not given

g_typing: keys.State
g_line: line.Editor
g_decoder: line.Terminal
g_keys: [4096]keys.Key // typed and not used yet
g_key_count: int
g_dropped: [2048]u8 // paths to type
g_dropped_count: int
g_busy: bool // a line runs, so Ctrl+C ends it
g_waiting: bool // for a volume that takes long
g_drop_waits: bool // something was dropped meanwhile
g_failed, g_cancelled: bool // the line, so nothing more of it should happen
g_notice: [256]u8 // on a program that ended, for before the next prompt
g_notice_count: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	g_telemetry, g_desktop = ipc.telemetry_map(), ipc.desktop_map()
	collect()
	if ipc.g_window != nil {
		for ipc.g_window.text_size == 0 { // until it has a tile
			ipc.wake_wait()
			collect()
		}
		screen_open()
		ipc.g_fs_wait = volume_wait
		ipc.window_title("terminal")
		ipc.drop_accept(.Reads)
	} else if g_serial == nil {
		headless_run()
	}
	folder_start()
	if ipc.g_window != nil {
		history_open()
	}
	for {
		notice_show()
		prompt()
		line.begin(&g_line)
		result := line_read()
		if result == .End {
			if g_pending_count > 0 {
				g_pending_count = 0
				out_color(.Plain)
				out_puts("\n")
				continue
			}
			history_leave()
			ipc.exit()
		}
		out_color(.Plain)
		out_puts("\n" if result == .Done else "^C\n")
		if result == .Cancelled {
			g_pending_count = 0
		}
		if result == .Done {
			if !g_private {
				history_note(line.text(&g_line))
			}
			g_busy = true
			typed_run(line.text(&g_line))
			g_busy = false
		}
	}
}

// Says that a program ended, if one did.
notice_show :: proc "contextless" () {
	if g_notice_count > 0 {
		out_color(.Error)
		out_puts(string(g_notice[:g_notice_count]))
		g_notice_count = 0
	}
}

// Where we are, such as "1:/notes> ". The end of a deep path is enough, so that there is room to type.
prompt :: proc "contextless" () {
	if g_pending_count > 0 {
		out_color(.Mark)
		out_puts("... ")
		out_color(.Typed)
		return
	}
	room := max((g_grid.columns if ipc.g_window != nil else 80) / 2 - len("0:/../> "), 8)
	path := path_text(&g_folder)
	cut := path_shorten(path, room)
	out_color(.Prompt)
	out_u64(u64(g_folder.volume))
	out_puts(":/", "../" if len(cut) < len(path) else "")
	out_text(transmute([]u8)cut)
	out_color(.Mark)
	out_puts("> " if path != "" else " > ")
	out_color(.Typed)
}

line_read :: proc "contextless" () -> line.Result {
	for {
		key := key_next()
		if g_recall.on {
			key = recall_key(key)
			if key == 0 {
				line.draw(&g_line, out_putc)
				continue
			}
		} else if key == keys.CONTROL | 'r' && ipc.g_window != nil {
			recall_open()
			continue
		}
		place, lines := g_line.lines % len(g_line.history), g_line.lines
		replaced := g_line.history[place]
		result := line.edit(&g_line, key)
		if result == .Done {
			// A line that begins with a space or has a passphrase is not kept, and neither is what goes on from there.
			g_private = (g_line.count > 0 && g_line.bytes[0] == ' ') || has_passphrase(line.text(&g_line)) || (g_pending_count > 0 && g_private)
			if g_private {
				g_line.history[place], g_line.lines = replaced, lines
			}
		}
		if result == .Clear {
			screen_clear()
			prompt()
			line.redraw(&g_line)
		}
		if key == '\t' {
			complete()
		}
		if result == .End && g_pending_count == 0 && ipc.g_window == nil {
			continue
		}
		line.draw(&g_line, out_putc)
		if result == .Done || result == .Cancelled || result == .End {
			return result
		}
	}
}

key_next :: proc "contextless" () -> keys.Key {
	collect()
	for g_key_count == 0 {
		wait()
		if g_notice_count > 0 && !g_busy && !g_recall.on { // at once, above what is being typed
			out_puts("\n")
			notice_show()
			prompt()
			line.redraw(&g_line)
		}
	}
	key := g_keys[0]
	g_key_count -= 1
	copy(g_keys[:], g_keys[1:][:g_key_count])
	return key
}

// Shows what is new, sleeps until anything happens, and takes that in.
wait :: proc "contextless" (deadline_us: u64 = 0) {
	if result_flush() { // which may have slept, and through what the caller waits for
		collect()
		return
	}
	screen_draw()
	ipc.wake_wait(wait_until(deadline_us))
	collect()
}

// The deadline, or what is due before that.
wait_until :: proc "contextless" (deadline_us: u64) -> (until: u64) {
	until = deadline_us
	history_us := g_past.again_us if g_past != nil && g_past.step == .Again else 0
	for due in ([3]u64{g_typing.repeat_us, drag_due(), history_us}) {
		if due != 0 && (until == 0 || due < until) {
			until = due
		}
	}
	return
}

SLOW_US :: u64(50_000) // our choice: most of what a volume is asked takes less, and is not worth a new picture

/*
A disk that fails can keep us for half a minute and more, and until then the window goes on: it draws, and keys wait for
their turn. Messages wait too, as one of them could take away the connection that is in use. Ctrl+C gives up, but not while a file is
being saved, as that has to be ended on the same connection. [doc:services/09-terminal#9] (9.24)
*/
volume_wait :: proc "contextless" (since_us: u64) -> bool {
	if slow_us := since_us + SLOW_US; ipc.now_us() < slow_us {
		ipc.wake_wait(slow_us)
		return true
	}
	g_waiting = true
	screen_draw()
	ipc.wake_wait(wait_until(0))
	history_step()
	window_collect()
	g_waiting = false
	at_prompt := !g_busy && g_key_count > 0 && g_keys[g_key_count - 1] == keys.CONTROL | 'c'
	return g_saving || (!g_cancelled && !at_prompt)
}

// Takes in messages, keys and the mouse.
collect :: proc "contextless" () {
	for m in ipc.message_pop() {
		message(m)
	}
	if g_drop_waits {
		g_drop_waits = false
		drop_type()
	}
	history_step()
	window_collect()
	if s := g_serial; s != nil {
		read := s.typed_read.count
		for read != intrinsics.atomic_load(&s.typed.count) && g_key_count < len(g_keys) {
			byte := s.typed_bytes[read % ipc.SERIAL_BYTES]
			read += 1
			key_add(line.terminal_key(&g_decoder, byte))
		}
		intrinsics.atomic_store(&s.typed_read.count, read)
	}
}

window_collect :: proc "contextless" () {
	if ipc.g_window == nil {
		return
	}
	settings.follow(&g_typing)
	for event in ipc.event_pop(&ipc.g_window.events) {
		handle(event)
	}
	if again := g_typing.repeat_us; again != 0 && ipc.now_us() >= again {
		key_add(keys.take_repeat(&g_typing, ipc.now_us()))
	}
	drag_step()
}

key_add :: proc "contextless" (key: keys.Key) {
	looks := !g_lent.on && (g_find.on || g_mark.on)
	switch key {
	case 0: return
	case keys.PAGE_UP, keys.PAGE_DOWN:
		if !looks && !g_recall.on { // nothing to do on one line
			return
		}
	case keys.SHIFT | keys.PAGE_UP, keys.SHIFT | keys.PAGE_DOWN: // back, and all but one row further each time
		if ipc.g_window != nil { // COM1 keeps its own lines
			screen_scroll(g_grid.rows - 1 if key == keys.SHIFT | keys.PAGE_UP else 1 - g_grid.rows)
		}
		return
	}
	if looks && g_find.on && (g_find.typing || !g_mark.on) {
		find_key(key)
		return
	}
	if looks {
		mark_key(key)
		return
	}
	if g_above > 0 {
		screen_scroll(-g_above) // back to where typing shows
	}
	if g_lent.on {
		lent_key(key)
		return
	}
	if key == keys.CONTROL | 'c' && g_busy {
		g_cancelled = true
		g_key_count = 0
	} else if g_key_count < len(g_keys) {
		g_keys[g_key_count] = key
		g_key_count += 1
	}
}

message :: proc "contextless" (m: ^ipc.Message) {
	#partial switch m.kind {
	case .Connect:
		#partial switch m.service {
		case .Serial:
			g_serial, g_serial_notify = ipc.connect(ipc.Serial, m), m.peer
			ipc.wake_add(m.arrived)
		case .Window:
			ipc.window_open(m)
			if g_grid == nil {
				screen_new()
			}
		case .Net:    g_net = {ipc.connect(ipc.Net_Channel, m), m.peer}
		case .Audio:  g_audio = {ipc.connect(ipc.Audio_Stream, m), m.peer, bool(m.writable)}
		case .Output: ipc.pipe_open(&g_feed, m)
		case .Input:  ipc.pipe_open(&g_drain, m)
		case .Recorder:
			g_records = true
			ipc.connection_drop(m)
		case .Files:
			if m.given != .No {
				path_drop(m)
				return
			}
			for &f in g_files {
				if f.channel == nil {
					f.files, f.single = ipc.files_open(m), bool(m.single)
					f.root_count = copy(f.root[:], m.text[:min(m.text_count, ipc.PATH_BYTES_MOST)])
					break
				}
			}
		}
	case .Disconnect:
		for &f in g_files {
			if f.channel != nil && f.id == m.id {
				history_drop(&f.files)
				ipc.files_close(&f.files)
			}
		}
	case .Ended:
		if m.id == g_run_id && g_run_id != 0 {
			stage_ended(m)
		} else if m.failed {
			g_notice_count = copy(g_notice[:], ipc.name_text(&m.name))
			g_notice_count += copy(g_notice[g_notice_count:], ": ")
			g_notice_count += copy(g_notice[g_notice_count:], m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)])
			g_notice_count += copy(g_notice[g_notice_count:], "\n")
		}
	}
}

handle :: proc "contextless" (event: ipc.Event) {
	#partial switch event.kind {
	case .Key:
		key := keys.take(&g_typing, event.code, event.down, ipc.now_us())
		if key == keys.CONTROL | 'f' && g_typing.modifiers & keys.SHIFT_BITS != 0 {
			find_open()
			return
		}
		if key == keys.CONTROL | 'm' && g_typing.modifiers & keys.SHIFT_BITS != 0 && !g_lent.on {
			mark_open()
			return
		}
		key_add(key)
	case .Focus: keys.locks_set(&g_typing, event.code)
	case .Blur:
		keys.release(&g_typing)
		screen_drag(event, false)
	case .Close:
		history_leave()
		ipc.exit()
	case .Drop:
		if g_waiting { // its path is in a message
			g_drop_waits = true
			return
		}
		for m in ipc.message_pop() {
			message(m)
		}
		drop_type()
	case .Paste:
		if g_lent.on {
			lent_paste(ipc.clip_pasted())
			return
		}
		for c in ipc.clip_pasted() {
			key_add(keys.Key(c) if c >= ' ' && c < 0x7F else ' ' if c == '\n' || c == '\t' else 0) // so that nothing runs by itself
		}
	case .Button:
		if event.code == 1 {
			screen_drag(event, event.down)
		}
	case .Motion: screen_drag(event, g_dragging)
	case .Wheel:
		if g_recall.on {
			g_recall.picked = clamp(g_recall.picked + int(event.y), 0, max(g_recall.fitting - 1, 0))
			g_changed = true
		} else if !lent_wheel(int(event.y)) {
			screen_scroll(3 * int(event.y))
		}
	}
}

drop_type :: proc "contextless" () {
	for r in string(g_dropped[:g_dropped_count]) {
		key_add(keys.Key(r))
	}
	g_dropped_count = 0
}

// Only the path of what was dropped is wanted here, and a space behind it. In quotes if it needs any.
path_drop :: proc "contextless" (m: ^ipc.Message) {
	name := string(m.text[:min(m.text_count, ipc.PATH_BYTES_MOST)])
	mark := [1]u8{quote_for(name)}
	quote := string(mark[:1 if mark[0] != 0 else 0])
	text: [ipc.PATH_BYTES_MOST + 32]u8
	path := fmt.bprintf(text[:], "%s%i:/%s%s ", quote, m.volume, name, quote)
	if g_dropped_count + len(path) <= len(g_dropped) {
		g_dropped_count += copy(g_dropped[g_dropped_count:], path)
	}
	f := ipc.files_open(m)
	ipc.files_leave(&f)
}

// Tells the person that the line failed, wherever its output goes. Always false.
error_write :: proc "contextless" (parts: ..string) -> bool {
	if g_errors_out && g_out == feed_put { // the programs behind it go on, with this
		for part in parts {
			feed(transmute([]u8)part)
		}
		return false
	}
	g_failed = true
	out_color(.Error)
	for part in parts {
		told_put(transmute([]u8)part)
	}
	out_color(.Plain)
	return false
}

// Shows what went wrong, or puts it where the line prints to if it says so.
told_put :: proc "contextless" (text: []u8) {
	if g_errors_out && g_saving && g_save_error == .None {
		save_put(text)
	} else if g_errors_out && g_result_put != nil {
		g_result_put(text)
	} else {
		show_text(text)
	}
}
