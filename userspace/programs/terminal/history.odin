package terminal

import "lib:ipc"
import "lib:line"

/*
The lines that were typed, in a file that all windows share: one on each line of it, the newest at the end, and none
twice. Only a terminal with a window reads or writes it, never one that does a line for another program or talks through
COM1. A line that begins with a space, or that has a passphrase in it, does not go there. Services 9.19
*/

HISTORY_FILE :: "history.shell" // at the top of the first volume that can be written
PAST_LINES   :: 2000 // our choice: then the oldest goes
PAST_BYTES   :: PAST_LINES * (line.BYTES_MOST + 1)
FRESH_MOST   :: 16 // our choice: lines that wait while others write the file
BUSY_TRIES   :: 5 // our choice
BUSY_US      :: u64(20_000) // our choice: between two of them

Past_Line :: struct {
	at, count, hash: u32,
}

// What was in the file when it was last read.
Past :: struct {
	text:  [PAST_BYTES]u8,
	lines: [PAST_LINES]Past_Line, // the newest first
	count: int,
	save:  ipc.Save,
}

g_past: ^Past // nil: this terminal has no history but its own
g_fresh: [FRESH_MOST]line.Text // not in the file yet, the oldest first
g_fresh_count: int
g_private: bool // the line that was typed last was not to be kept
g_past_told: bool // that it cannot be saved

past_line :: proc "contextless" (p: ^Past, i: int) -> string {
	l := p.lines[i]
	return string(p.text[l.at:][:l.count])
}

@(private="file")
hash_of :: proc "contextless" (text: string) -> (hash: u32) {
	hash = 0x811C9DC5 // FNV-1a
	for i in 0 ..< len(text) {
		hash = (hash ~ u32(text[i])) * 0x01000193
	}
	return
}

// Whether a line can be typed here, and is one to keep.
@(private="file")
is_kept :: proc "contextless" (text: string) -> bool {
	if len(text) == 0 || len(text) > line.BYTES_MOST || text[0] == ' ' {
		return false
	}
	for i in 0 ..< len(text) {
		if text[i] < ' ' || text[i] > '~' {
			return false
		}
	}
	return true
}

// Finds the lines in what was read from the file, which anybody can have changed: from the newest on, and each once.
past_read :: proc "contextless" (p: ^Past, bytes: int) {
	p.count = 0
	for end := bytes; end > 0 && p.count < PAST_LINES; {
		start := end
		for start > 0 && p.text[start - 1] != '\n' {
			start -= 1
		}
		text := string(p.text[start:end])
		if len(text) > 0 && text[len(text) - 1] == '\r' { // from an editor elsewhere
			text = text[:len(text) - 1]
		}
		end = start - 1
		if !is_kept(text) {
			continue
		}
		hash := hash_of(text)
		is_known := false
		for l, i in p.lines[:p.count] {
			if l.hash == hash && past_line(p, i) == text {
				is_known = true
				break
			}
		}
		if !is_known {
			p.lines[p.count] = {u32(start), u32(len(text)), hash}
			p.count += 1
		}
	}
}

// Puts out what the file is to have: what was read, without `forget`, and behind that the fresh lines.
past_write :: proc "contextless" (p: ^Past, fresh: []line.Text, forget: string, put: proc "contextless" (p: ^Past, text: string)) {
	// None of them is there twice.
	is_fresh :: proc "contextless" (fresh: []line.Text, text: string) -> bool {
		for &f in fresh {
			if string(f.bytes[:f.count]) == text {
				return true
			}
		}
		return false
	}
	room := PAST_LINES - len(fresh)
	oldest := 0 // behind the oldest one that stays
	for i in 0 ..< p.count {
		if text := past_line(p, i); room > 0 && text != forget && !is_fresh(fresh, text) {
			room -= 1
		}
		if room == 0 {
			break
		}
		oldest = i + 1
	}
	if room == 0 && oldest < p.count { // that one took the last place
		oldest += 1
	}
	for i := oldest - 1; i >= 0; i -= 1 {
		if text := past_line(p, i); text != forget && !is_fresh(fresh, text) {
			put(p, text)
		}
	}
	for &f in fresh {
		if text := string(f.bytes[:f.count]); text != forget {
			put(p, text)
		}
	}
}

// -- The file --

@(private="file")
past_file :: proc "contextless" () -> (first: ^ipc.Files) {
	for &r in g_files {
		if r.channel != nil && r.writable && !r.single && r.root_count == 0 && (first == nil || r.volume < first.volume) {
			first = &r.files
		}
	}
	return
}

// Reads the end of the file, as far as there is room.
@(private="file")
past_load :: proc "contextless" (f: ^ipc.Files) -> ipc.Fs_Error {
	p := g_past
	p.count = 0
	error := ipc.fs_call(f, .Open, HISTORY_FILE)
	if error == .Not_Found {
		return .None
	}
	if error != .None {
		return error
	}
	if f.channel.is_directory {
		return .Refused
	}
	size := f.channel.size
	from := size - min(size, PAST_BYTES)
	count := 0
	for count < PAST_BYTES {
		data := ipc.fs_read(f, from + u64(count), min(PAST_BYTES - count, ipc.FILE_BYTES)) or_return
		if len(data) == 0 {
			break
		}
		count += copy(p.text[count:], data)
	}
	if u64(count) < min(size, PAST_BYTES) {
		return .Broken // or else what is missing would be lost
	}
	start := 0
	if from > 0 { // the first line may be only a part of one
		for start < count && p.text[start] != '\n' {
			start += 1
		}
		copy(p.text[:], p.text[start:count])
	}
	past_read(p, count - start)
	return .None
}

// Once there is a window: so that Up leads to what was typed before.
history_open :: proc "contextless" () {
	g_past = (^Past)(ipc.memory_new(size_of(Past)))
	history_load()
	e := &g_line
	for i := min(g_past.count, len(e.history)) - 1; i >= 0; i -= 1 {
		text := &e.history[e.lines % len(e.history)]
		text.count = copy(text.bytes[:], past_line(g_past, i))
		e.lines += 1
	}
}

// Reads what all windows have written.
history_load :: proc "contextless" () {
	if f := past_file(); f != nil {
		past_load(f)
	}
}

// Takes in a line that is about to run. It is written before that, since the line can end this terminal.
history_note :: proc "contextless" (text: string) {
	if g_past == nil || !is_kept(text) || has_passphrase(text) {
		return
	}
	fresh_forget(text)
	if g_fresh_count == FRESH_MOST {
		copy(g_fresh[:], g_fresh[1:])
		g_fresh_count -= 1
	}
	fresh := &g_fresh[g_fresh_count]
	fresh.count = copy(fresh.bytes[:], text)
	g_fresh_count += 1
	history_sync()
}

@(private="file")
fresh_forget :: proc "contextless" (text: string) {
	count := 0
	for i in 0 ..< g_fresh_count {
		if f := &g_fresh[i]; string(f.bytes[:f.count]) != text {
			g_fresh[count] = f^
			count += 1
		}
	}
	g_fresh_count = count
}

/*
Reads what other windows have written, adds what is new here, and writes that. From Create on nobody else can write the
file, so nothing is lost in between. If another one writes it just now, the lines wait for the next time.
*/
history_sync :: proc "contextless" (forget := "") -> bool {
	f := past_file()
	if g_past == nil || f == nil || (g_fresh_count == 0 && forget == "") {
		return false
	}
	save := &g_past.save
	error := ipc.save_begin(save, f, HISTORY_FILE)
	for i := 1; i < BUSY_TRIES && error == .Busy; i += 1 {
		ipc.wake_wait(ipc.now_us() + BUSY_US)
		error = ipc.save_begin(save, f, HISTORY_FILE)
	}
	if error == .None {
		if error = past_load(f); error == .None {
			past_write(g_past, g_fresh[:g_fresh_count], forget, proc "contextless" (p: ^Past, text: string) {
				ipc.save_put(&p.save, transmute([]u8)text)
				ipc.save_put(&p.save, {'\n'})
			})
			error = ipc.save_keep(save)
		} else {
			ipc.save_forget(save)
		}
	}
	if error == .None {
		g_fresh_count = 0
		return true
	}
	if error != .Busy && !g_past_told {
		g_past_told = true
		out_color(.Error)
		show_puts("The history cannot be saved: ", ipc.fs_error_text(error), "\n")
		out_color(.Plain)
	}
	return false
}

// Takes a line out of the file and of what Up leads to.
history_forget :: proc "contextless" (text: string) -> bool {
	wanted: line.Text // a copy, as it may be in what changes here
	wanted.count = copy(wanted.bytes[:], text)
	gone := string(wanted.bytes[:wanted.count])
	e := &g_line
	first := max(e.lines - len(e.history), 0)
	to := first
	for number in first ..< e.lines {
		if old := &e.history[number % len(e.history)]; string(old.bytes[:old.count]) != gone {
			e.history[to % len(e.history)] = old^
			to += 1
		}
	}
	for number in to ..< e.lines { // or it could be reached there
		e.history[number % len(e.history)] = {}
	}
	if first > 0 { // the numbers have to begin at 0 again, as the oldest places are empty now
		@(static) lines: [len(e.history)]line.Text
		for number in first ..< to {
			lines[number - first] = e.history[number % len(e.history)]
		}
		e.history = lines
		lines = {}
	}
	e.lines = to - first
	e.looking = e.lines
	fresh_forget(gone)
	if past_file() == nil {
		return true
	}
	return history_sync(forget = gone)
}
