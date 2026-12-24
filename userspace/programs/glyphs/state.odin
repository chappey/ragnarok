package glyphs

import "lib:app"
import "lib:ini"
import "lib:ipc"

/*
What stays after the window is closed: the characters that the user keeps, those that were copied last, and the font. All
of it is in one file, and lasts as long as the window without that. Another window may write it too, so each change is
made again to what is there by then. Services 48
*/

STATE_FILE   :: "glyphs.ini" // at the top of the first volume that can be written
KEPT_MOST    :: 32 // our choice
RECENT_MOST  :: 16 // our choice
CHANGES_MOST :: 64 // our choice: until they are written
PAUSE_US     :: u64(1_000_000) // our choice: after the last change, until then
TRIES_MOST   :: 5 // our choice: while another window writes it

List :: struct {
	characters: [KEPT_MOST]rune,
	count:      int,
}
#assert(RECENT_MOST <= KEPT_MOST)

State :: struct {
	kept:   List, // in the order in which they came
	recent: List, // the last one first
	face:   Face,
}

Change :: struct {
	kind:      enum u8 {
		Keep,
		Forget,
		Copied,
		Face,
	},
	face:      Face,
	character: rune,
}

g_state: State
@(private = "file")
g_changes: [CHANGES_MOST]Change // that are not in the file yet
@(private = "file")
g_change_count: int
@(private = "file")
g_write_us: u64 // 0: there is nothing new
@(private = "file")
g_tries: int
@(private = "file")
g_text: [ini.BYTES_MOST]u8

@(private = "file")
FACE_WORDS :: [Face]string{.Mono = "mono", .Sans = "sans", .Serif = "serif"}

list_find :: proc "contextless" (l: ^List, character: rune) -> int {
	for c, i in l.characters[:l.count] {
		if c == character {
			return i
		}
	}
	return -1
}

@(private = "file")
list_remove :: proc "contextless" (l: ^List, character: rune) {
	if at := list_find(l, character); at >= 0 {
		copy(l.characters[at:l.count], l.characters[at + 1:l.count])
		l.count -= 1
	}
}

@(private = "file")
change_make :: proc "contextless" (s: ^State, change: Change) {
	switch change.kind {
	case .Face:   s.face = change.face
	case .Forget: list_remove(&s.kept, change.character)
	case .Keep:
		if list_find(&s.kept, change.character) < 0 && s.kept.count < KEPT_MOST {
			s.kept.characters[s.kept.count] = change.character
			s.kept.count += 1
		}
	case .Copied:
		list_remove(&s.recent, change.character)
		s.recent.count = min(s.recent.count, RECENT_MOST - 1)
		copy(s.recent.characters[1:], s.recent.characters[:s.recent.count])
		s.recent.characters[0] = change.character
		s.recent.count += 1
	}
}

state_change :: proc "contextless" (change: Change) {
	change_make(&g_state, change)
	if state_file() == nil {
		return
	}
	if g_change_count == CHANGES_MOST { // the oldest goes: only a file that cannot be written gets so far behind
		copy(g_changes[:], g_changes[1:])
		g_change_count -= 1
	}
	g_changes[g_change_count] = change
	g_change_count += 1
	g_write_us, g_tries = ipc.now_us() + PAUSE_US, 0
}

// Nil if it was not granted.
@(private = "file")
state_file :: proc "contextless" () -> ^ipc.Files {
	for &f in app.g_folders[:app.g_folder_count] {
		if f.writable && string(f.root[:f.root_count]) == STATE_FILE {
			return &f.files
		}
	}
	return nil
}

@(private = "file")
state_load :: proc "contextless" (file: ^ipc.Files) -> (s: State, error: ipc.Fs_Error) {
	if error = ipc.fs_call(file, .Open); error != .None {
		return s, .None if error == .Not_Found else error
	}
	count: int
	count, error = ipc.fs_load(file, g_text[:])
	r := ini.reader(string(g_text[:count]))
	for section, key, value in ini.next(&r) {
		if section != "glyphs" {
			continue
		}
		switch key {
		case "font":
			for word, face in FACE_WORDS {
				if word == value {
					s.face = face
				}
			}
		case "kept":   list_read(&s.kept, value, KEPT_MOST)
		case "recent": list_read(&s.recent, value, RECENT_MOST)
		}
	}
	return
}

// Codes with spaces between them. What is no character is passed over.
@(private = "file")
list_read :: proc "contextless" (l: ^List, text: string, most: int) {
	l.count = 0
	start := 0
	for end in 0 ..= len(text) {
		if end < len(text) && text[end] != ' ' {
			continue
		}
		code, digits := code_read(text[start:end])
		start = end + 1
		is_character := digits > 0 && code > 0 && code <= 0x10FFFF && (code < 0xD800 || code > 0xDFFF)
		if is_character && l.count < most && list_find(l, code) < 0 {
			l.characters[l.count] = code
			l.count += 1
		}
	}
}

@(private = "file")
list_put :: proc "contextless" (w: ^ini.Writer, key: string, l: ^List) -> ini.Error {
	text: [KEPT_MOST * 7]u8 // six digits and a space
	count := 0
	for c in l.characters[:l.count] {
		if count > 0 {
			text[count] = ' '
			count += 1
		}
		code: [6]u8
		count += copy(text[count:], code_text(&code, c))
	}
	return ini.put(w, "glyphs", key, string(text[:count]))
}

state_begin :: proc "contextless" () {
	if file := state_file(); file != nil {
		g_state, _ = state_load(file)
	}
}

// Puts a new file in place of the old one: what is there, and what has changed here. From Create on nobody else can
// write it.
@(private = "file")
state_write :: proc "contextless" (file: ^ipc.Files) -> ipc.Fs_Error {
	ipc.fs_call(file, .Create) or_return
	s, error := state_load(file)
	if error == .None {
		for change in g_changes[:g_change_count] {
			change_make(&s, change)
		}
		w := ini.Writer{into = g_text[:]}
		words := FACE_WORDS
		ini.put_comment(&w, "Written by glyphs: characters by their codes. Services 48")
		if ini.put(&w, "glyphs", "font", words[s.face]) != .None || list_put(&w, "kept", &s.kept) != .None || list_put(&w, "recent", &s.recent) != .None {
			error = .Refused
		} else {
			#assert(ini.BYTES_MOST <= ipc.FILE_BYTES) // so one Write takes all
			file.channel.count = u32(copy(file.channel.data.bytes[:], g_text[:w.count]))
			error = ipc.fs_call(file, .Write)
		}
	}
	end := ipc.fs_call(file, .Keep if error == .None else .Forget)
	error = end if error == .None else error
	if error == .None {
		s.face = g_state.face // the one on show stays, whatever another window has chosen
		g_state, g_change_count = s, 0
	}
	return error
}

// Writes a while after the last change, or with `now` at once. False if that is not possible.
state_look :: proc "contextless" (now := false) -> bool {
	file := state_file()
	if g_write_us == 0 || file == nil || !now && ipc.now_us() < g_write_us {
		return true
	}
	g_write_us = 0
	error := state_write(file)
	if error == .None {
		return true
	}
	if g_tries += 1; error == .Busy && g_tries < TRIES_MOST {
		g_write_us = ipc.now_us() + PAUSE_US
		return true
	}
	return false
}

// When state_look has to be called next, or 0
state_due :: proc "contextless" () -> u64 {
	return g_write_us
}