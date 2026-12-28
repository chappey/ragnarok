package terminal

import "lib:ipc"
import "lib:sys"
import "lib:terminal/line"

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
WAIT_US      :: u64(200_000) // our choice: for the file, before the list of 9.20 opens without it
LEAVE_US     :: u64(1_000_000) // our choice: for the last line, before this terminal ends

Past_Line :: struct {
	at, count, hash: u32,
}

// What was in the file when it was last read.
Past :: struct {
	text:  [PAST_BYTES]u8,
	lines: [PAST_LINES]Past_Line, // the newest first
	count: int,
	// What goes on with the file. A line never waits for it, as a disk can hang; whoever needs its connection does.
	step:       Past_Step,
	files:      ^ipc.Files,
	refused:    ipc.Fs_Error, // that step could not even be asked for
	is_saving:  bool, // or only read
	is_first:   bool, // Up is to lead to what is read
	sent:       [FRESH_MOST]line.Text, // the lines that are being added
	sent_count: int,
	forget:     line.Text, // the one that is to go, if any
	tries:      int,
	again_us:   u64,
	from:       u64, // in the file, of what is read
	wanted, got: int, // bytes of that
	written:    int, // bytes of the new file that the volume has
	at, chunk:  int, // while the next ones are put together: how many came before, and how many there are
	saved:      bool, // the last time it went well
}

Past_Step :: enum u8 {
	None,
	Again, // another one writes it just now
	Making,
	Opening,
	Reading,
	Writing,
	Keeping,
	Forgetting,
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

past_file :: proc "contextless" () -> (first: ^ipc.Files) {
	for &r in g_files {
		if r.channel != nil && r.writable && !r.single && r.root_count == 0 && (first == nil || r.volume < first.volume) {
			first = &r.files
		}
	}
	return
}

// -- One step after another --

@(private="file")
past_ask :: proc "contextless" (step: Past_Step, op: ipc.Fs_Op, path := "") {
	g_past.step = step
	g_past.refused = ipc.fs_begin(g_past.files, op, path)
}

// Begins to read the file, or to add the fresh lines to it, without `forget`. False if it cannot now.
@(private="file")
past_begin :: proc "contextless" (is_saving: bool, forget := "") -> bool {
	p := g_past
	f := past_file()
	if p == nil || f == nil || p.step != .None {
		return false
	}
	p.files, p.is_saving, p.tries, p.saved = f, is_saving, 0, false
	p.forget.count = copy(p.forget.bytes[:], forget)
	p.sent_count = 0
	p.count = 0 // until it is read again
	if g_recall.on { // its lines are in what is about to change
		recall_collect()
	}
	if is_saving {
		p.sent_count = copy(p.sent[:], g_fresh[:g_fresh_count])
		g_fresh_count = 0
		past_ask(.Making, .Create, HISTORY_FILE)
	} else {
		past_ask(.Opening, .Open, HISTORY_FILE)
	}
	return true
}

/*
Goes on as far as the volume has responded. The new file has what other windows have written, and what is new here: from
Create on nobody else can write it, so nothing is lost in between. It takes the place of the old one as a whole or not at
all. If another window writes it just now, the lines wait for the next time.
*/
history_step :: proc "contextless" () {
	p := g_past
	for p != nil && p.step != .None {
		if p.step == .Again {
			if ipc.now_us() < p.again_us {
				return
			}
			past_ask(.Making, .Create, HISTORY_FILE)
			continue
		}
		error := p.refused
		if error == .None {
			if ipc.fs_busy(p.files) {
				return
			}
			error = ipc.fs_end(p.files)
		}
		c := p.files.channel
		#partial switch p.step {
		case .Making:
			if p.tries += 1; error == .Busy && p.tries < BUSY_TRIES {
				p.step, p.again_us = .Again, ipc.now_us() + BUSY_US
			} else if error != .None {
				past_end(error)
			} else {
				past_ask(.Opening, .Open, HISTORY_FILE)
			}
		case .Opening:
			if error == .None && c.is_directory {
				error = .Refused
			}
			if error != .None && error != .Not_Found {
				past_fail(error)
				continue
			}
			size := c.size if error == .None else 0
			p.wanted, p.got = int(min(size, PAST_BYTES)), 0
			p.from = size - u64(p.wanted)
			past_read_on()
		case .Reading:
			count := min(int(c.count), ipc.FILE_BYTES, p.wanted - p.got)
			if error == .None && count == 0 {
				error = .Broken // or else what is missing would be lost
			}
			if error != .None {
				past_fail(error)
				continue
			}
			p.got += copy(p.text[p.got:], c.data.bytes[:count])
			past_read_on()
		case .Writing:
			p.written += p.chunk
			if error != .None {
				past_fail(error)
			} else {
				past_write_on()
			}
		case .Keeping:    past_end(error)
		case .Forgetting: past_end(.Busy) // why is told
		}
	}
}

@(private="file")
past_read_on :: proc "contextless" () {
	p := g_past
	if p.got < p.wanted {
		p.files.channel.offset = p.from + u64(p.got)
		p.files.channel.count = u32(min(p.wanted - p.got, ipc.FILE_BYTES))
		past_ask(.Reading, .Read)
		return
	}
	start := 0
	if p.from > 0 { // the first line may be only a part of one
		for start < p.got && p.text[start] != '\n' {
			start += 1
		}
		copy(p.text[:], p.text[start:p.got])
	}
	past_read(p, p.got - start)
	if p.is_saving {
		p.written = 0
		past_write_on()
	} else {
		past_end(.None)
	}
}

// Puts together what comes behind the bytes that are written: all of it anew, and only that part is taken.
@(private="file")
past_write_on :: proc "contextless" () {
	p := g_past
	p.at, p.chunk = 0, 0
	past_write(p, p.sent[:p.sent_count], string(p.forget.bytes[:p.forget.count]), proc "contextless" (p: ^Past, text: string) {
		for part in ([2]string{text, "\n"}) {
			if from := max(p.written - p.at, 0); from < len(part) {
				p.chunk += copy(p.files.channel.data.bytes[p.chunk:], part[from:])
			}
			p.at += len(part)
		}
	})
	if p.chunk == 0 {
		past_ask(.Keeping, .Keep)
	} else {
		p.files.channel.count = u32(p.chunk)
		past_ask(.Writing, .Write)
	}
}

@(private="file")
past_fail :: proc "contextless" (error: ipc.Fs_Error) {
	if !g_past.is_saving {
		past_end(error)
		return
	}
	past_tell(error)
	past_ask(.Forgetting, .Forget)
}

@(private="file")
past_tell :: proc "contextless" (error: ipc.Fs_Error) {
	if error == .Busy || g_past_told || g_notice_count > 0 {
		return
	}
	g_past_told = true
	for text in ([3]string{"The history cannot be saved: ", ipc.fs_error_text(error), "\n"}) {
		g_notice_count += copy(g_notice[g_notice_count:], text)
	}
}

@(private="file")
past_end :: proc "contextless" (error: ipc.Fs_Error) {
	p := g_past
	was_saving := p.is_saving
	p.step, p.saved = .None, error == .None
	if !was_saving {
		if p.is_first {
			p.is_first = false
			history_join()
		}
	} else if error != .None {
		past_tell(error)
		// They wait in front of what came since, and the oldest ones go if there are too many.
		for i := p.sent_count - 1; i >= 0 && g_fresh_count < FRESH_MOST; i -= 1 {
			if !fresh_has(p.sent[i]) {
				copy(g_fresh[1:], g_fresh[:g_fresh_count])
				g_fresh[0] = p.sent[i]
				g_fresh_count += 1
			}
		}
	}
	p.sent_count = 0
	switch {
	case g_recall.on:
		if was_saving { // the list needs what the file has now
			past_begin(is_saving = false)
		} else {
			recall_collect()
		}
	case was_saving && error == .None && g_fresh_count > 0: past_begin(is_saving = true)
	}
}

// The connection to its volume was taken away.
history_drop :: proc "contextless" (f: ^ipc.Files) {
	if g_past != nil && g_past.step != .None && g_past.files == f {
		past_end(.No_Volume)
	}
}

// Waits for the file without looking at anything else, so only for a short time. True if nothing goes on any more.
history_wait :: proc "contextless" (for_us: u64) -> bool {
	end := ipc.now_us() + for_us
	for {
		history_step()
		if g_past == nil || g_past.step == .None {
			break
		}
		if ipc.now_us() >= end {
			return false
		}
		ipc.wake_wait(min(end, g_past.again_us) if g_past.step == .Again else end)
	}
	sys.event_raise(ipc.g_start.wake) // whatever else that was for
	return true
}

// For whoever needs a connection for something else: it does one thing at a time. False if the user gave up.
history_yield :: proc "contextless" (f: ^ipc.Files) -> bool {
	since := ipc.now_us()
	for g_past != nil && g_past.step != .None && g_past.files == f {
		if !volume_wait(since) {
			return false
		}
		history_step()
	}
	return true
}

// -- For the rest of the terminal --

// Once there is a window.
history_open :: proc "contextless" () {
	g_past = (^Past)(ipc.memory_new(size_of(Past)))
	g_past.is_first = past_begin(is_saving = false)
}

// What was typed before, so that Up leads there, behind which come the lines that were typed here since.
@(private="file")
history_join :: proc "contextless" () {
	@(static) old: [len(g_line.history)]line.Text
	e := &g_line
	MOST :: len(g_line.history)
	here := min(e.lines, MOST)
	first := e.lines - here
	for i in 0 ..< here {
		old[i] = e.history[(first + i) % MOST]
	}
	before := min(g_past.count, MOST - here)
	for i in 0 ..< before {
		text := &e.history[i]
		text.count = copy(text.bytes[:], past_line(g_past, before - 1 - i))
	}
	copy(e.history[before:], old[:here])
	e.lines = before + here
	e.looking += before - first
	old = {}
}

// Reads what all windows have written, for the list of 9.20. If that takes long, the list gets it later.
history_load :: proc "contextless" () {
	past_begin(is_saving = false)
	history_wait(WAIT_US)
}

// Takes in a line that is about to run. It does not wait until that is in the file.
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
	past_begin(is_saving = true)
}

// Before this terminal ends: what still waits gets a moment.
history_leave :: proc "contextless" () {
	if g_past == nil {
		return
	}
	if history_wait(LEAVE_US) && g_fresh_count > 0 && past_begin(is_saving = true) {
		history_wait(LEAVE_US)
	}
}

@(private="file")
fresh_has :: proc "contextless" (text: line.Text) -> bool {
	for f in g_fresh[:g_fresh_count] {
		if f == text {
			return true
		}
	}
	return false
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

// Takes a line out of the file and of what Up leads to. False if the file could not be changed.
history_forget :: proc "contextless" (text: string) -> bool {
	wanted: line.Text // a copy, as it may be in what changes here
	wanted.count = copy(wanted.bytes[:], text)
	if past_file() != nil && !history_wait(WAIT_US) {
		return false
	}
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
	return past_begin(is_saving = true, forget = gone) && history_wait(WAIT_US) && g_past.saved
}
