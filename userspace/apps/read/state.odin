package read

import "lib:document/model"
import "lib:encoding/charset"
import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/config"
import "lib:ui/app"

/*
Where each document was left: the place, the zoom and the marks, in a file that init gives this program besides what it
reads. Without that file it only lasts as long as the window. The last document is the first in the file, so when there
are too many the end of it is what goes. Another window may write it too, so it is read again before each change.
*/

STATE_FILE     :: "read_state.ini" // at the top of the first volume that can be written
DOCUMENTS_MOST :: 100 // our choice
PAUSE_US       :: u64(2_000_000) // our choice: after the last change, until it is written
STATE_TRIES    :: 5 // our choice: while another program writes it
PART_MOST      :: 1 << 20 // our choice, far below the start of any page or line

// What is kept of a document
State :: struct {
	place:   Place,
	fit:     Fit,
	percent: int,
	dual:    bool,
	cover:   bool,
	marks:   [MARKS_MOST]Mark,
	encoding: charset.Encoding, // that was chosen, or .Unknown
}

g_has_state: bool // the file is the last one of app.g_folders
@(private = "file")
g_state: struct {
	seen, kept: State, // the last one, and the one that is in the file
	is_on:      bool, // for this document
	is_new:     bool, // `seen` and `kept` are of no worth yet
	write_us:   u64, // 0: there is nothing new
	tries:      int,
}
// How many files or folders there are to read, which come first.
given_count :: proc "contextless" () -> int {
	return app.g_folder_count - int(g_has_state)
}

// Finds the file by its name, and because it can be written: a document cannot. It becomes the last one, where
// app.dropped_take leaves it.
state_find :: proc "contextless" () {
	#reverse for &f, i in app.g_folders[:app.g_folder_count] {
		if f.writable && string(f.root[:f.root_count]) == STATE_FILE {
			last := &app.g_folders[app.g_folder_count - 1]
			if i != app.g_folder_count - 1 {
				kept := f
				f = last^
				last^ = kept
			}
			g_has_state = true
			return
		}
	}
}

@(private = "file")
state_file :: proc "contextless" () -> ^app.Folder {
	return &app.g_folders[app.g_folder_count - 1]
}

// The whole path of the document, such as 1:/documents/a.pdf. Empty if it is too long, or that file itself.
document_path :: proc "contextless" (into: []u8) -> string {
	folder := given()
	path := app.folder_path(folder, into)
	below := string(g_path[:g_path_count])
	if below != "" {
		count := len(path)
		if folder.root_count > 0 {
			count += copy(into[count:], "/")
		}
		if count + len(below) > len(into) {
			return ""
		}
		path = string(into[:count + copy(into[count:], below)])
	}
	own: [32]u8
	return "" if strings.equal_fold(path, app.folder_path(state_file(), own[:])) else path
}

// -- As text --

// Takes the next word off a line.
@(private = "file")
word_take :: proc "contextless" (text: ^string) -> (word: string, ok: bool) {
	first := 0
	for first < len(text) && text[first] == ' ' {
		first += 1
	}
	end := first
	for end < len(text) && text[end] != ' ' {
		end += 1
	}
	word = text[first:end]
	text^ = text[end:]
	return word, word != ""
}

@(private = "file")
number_take :: proc "contextless" (text: ^string) -> (number: int, ok: bool) {
	word := word_take(text) or_return
	value := strconv.parse_u64(word) or_return
	return int(min(value, 1 << 40)), true
}

// A page or a block, a byte of the text, and hundredths below that
@(private = "file")
place_take :: proc "contextless" (text: ^string) -> (p: Place, ok: bool) {
	p.unit = number_take(text) or_return
	p.at = number_take(text) or_return
	part := number_take(text) or_return
	p.part = f32(min(part, PART_MOST * 100)) / 100
	return p, true
}

@(private = "file")
place_put :: proc "contextless" (into: []u8, p: Place) -> string {
	return fmt.bprintf(into, "%i %i %i", max(p.unit, 0), max(p.at, 0), int(clamp(p.part, 0, PART_MOST) * 100 + 0.5))
}

// Makes a place one of this document, which may be another one than when it was written.
@(private = "file")
place_fit :: proc "contextless" (d: ^Document, p: Place) -> (fits: Place, is_there: bool) {
	if d.form == .Pages {
		if p.unit >= d.paged.count {
			return {d.paged.count - 1, 0, 0}, false
		}
		return {p.unit, 0, min(p.part, d.paged.sizes[p.unit].y)}, true
	}
	at := clamp(p.at, 0, max(d.flow.count - 1, 0))
	for at > 0 && d.flow.text[at] & 0xC0 == 0x80 {
		at -= 1
	}
	return {model.block_find(&d.flow, at), at, p.part}, p.at < d.flow.count
}

@(private = "file")
state_put :: proc "contextless" (w: ^ini.Writer, path: string, s: ^State) -> ini.Error {
	text: [MARKS_MOST * 64]u8
	ini.put(w, "document", "path", path) or_return
	ini.put(w, "document", "place", place_put(text[:], s.place)) or_return
	fits := [Fit]string{.Width = "width", .Page = "page", .None = "free"}
	view := fmt.bprintf(text[:], "%s %i %s %s", fits[s.fit], s.percent, "two" if s.dual else "one", "cover" if s.cover else "even")
	ini.put(w, "document", "view", view) or_return
	if s.encoding != .Unknown {
		ini.put(w, "document", "encoding", charset.names[s.encoding]) or_return
	}
	count := 0
	for m, i in s.marks {
		if m.is_set {
			if count > 0 {
				text[count] = ' '
				count += 1
			}
			text[count], text[count + 1] = u8('a' + i), ' '
			count += 2
			count += len(place_put(text[count:][:56], m.place))
		}
	}
	return ini.put(w, "document", "marks", string(text[:count])) if count > 0 else .None
}

// -- Reading it --

// The encoding that was chosen for the document, which has to be known before it is read.
state_encoding :: proc "contextless" () -> charset.Encoding {
	buffer: [ipc.PATH_BYTES_MOST * 2]u8
	path := document_path(buffer[:]) if g_has_state else ""
	if path == "" {
		return .Unknown
	}
	text, _ := config.load(&state_file().files)
	r := ini.reader(text)
	is_ours := false
	for section, key, value in ini.next(&r) {
		if section == "document" && key == "path" {
			if is_ours {
				break
			}
			is_ours = strings.equal_fold(value, path)
		} else if is_ours && section == "document" && key == "encoding" {
			return charset.encoding_find(value, .Unknown)
		}
	}
	return .Unknown
}

// Goes on where the document was left, and begins to look for changes. What makes no sense in the file is passed over.
state_begin :: proc "contextless" (d: ^Document) {
	g_state = {}
	if !g_has_state {
		return
	}
	buffer: [ipc.PATH_BYTES_MOST * 2]u8
	path := document_path(buffer[:])
	if path == "" {
		return
	}
	g_state.is_on, g_state.is_new = true, true
	text, _ := config.load(&state_file().files)
	r := ini.reader(text)
	number, is_ours, kept := 0, false, charset.Encoding.Unknown
	for section, key, value in ini.next(&r) {
		if section != "document" {
			continue
		}
		value := value
		if key == "path" {
			if is_ours {
				break
			}
			number += 1
			is_ours = strings.equal_fold(value, path)
			continue
		}
		if !is_ours {
			continue
		}
		switch key {
		case "place":
			if place, ok := place_take(&value); ok {
				place, _ = place_fit(d, place)
				place_keep(place)
			}
		case "encoding": kept = charset.encoding_find(value, .Unknown)
		case "view":
			for word in word_take(&value) {
				switch word {
				case "width": g_fit = .Width
				case "page":  g_fit = .Page
				case "free":  g_fit = .None
				case "one":   g_dual = false
				case "two":   g_dual = true
				case "cover": g_cover = true
				case "even":  g_cover = false
				case:
					if percent, ok := strconv.parse_u64(word); ok {
						g_percent = int(clamp(percent, 10, 800))
					}
				}
			}
		case "marks":
			for name in word_take(&value) {
				place := place_take(&value) or_break
				if len(name) == 1 && name[0] >= 'a' && name[0] <= 'z' {
					m := &g_marks[name[0] - 'a']
					m.place, m.is_set = place_fit(d, place)
				}
			}
		}
	}
	if is_ours && number > 1 || g_encoding != kept {
		g_state.is_new, g_state.write_us = false, ipc.now_us() + PAUSE_US // so that it becomes the first one, or has what was chosen
	}
}

// -- Writing it --

@(private = "file")
state_now :: proc "contextless" () -> State {
	return {place_aim(), g_fit, g_percent, g_dual, g_cover, g_marks, g_encoding}
}

// Writes a while after the last change. Returns true if the bar has something to say about that.
state_look :: proc "contextless" (now: u64) -> bool {
	s := &g_state
	if !s.is_on || document().form == .None || g_area.h <= 0 || g_stale {
		return false
	}
	state := state_now()
	if s.is_new {
		s.is_new, s.seen, s.kept = false, state, state
		return false
	}
	if state != s.seen {
		s.seen, s.tries = state, 0
		s.write_us = now + PAUSE_US if state != s.kept else 0
	}
	return s.write_us != 0 && now >= s.write_us && state_write(now)
}

// When state_look has to be called next, or 0.
state_due :: proc "contextless" () -> u64 {
	return g_state.write_us
}

// Before the document goes: what is new is written now.
state_end :: proc "contextless" () {
	s := &g_state
	if s.is_on && !s.is_new && document().form != .None && (s.write_us != 0 || state_now() != s.kept) {
		s.seen = state_now()
		state_write(ipc.now_us())
	}
	g_state = {}
}

@(private = "file")
state_write :: proc "contextless" (now: u64) -> bool {
	s := &g_state
	s.write_us = 0
	error := state_save(&s.seen)
	if error == .None {
		s.kept = s.seen
		return false
	}
	if s.tries += 1; error == .Busy && s.tries < STATE_TRIES {
		s.write_us = now + PAUSE_US
		return false
	}
	g_message = "The place in this document cannot be kept"
	return true
}

// This document first, and then the others as they are in the file by now.
@(private = "file")
state_save :: proc "contextless" (s: ^State) -> ipc.Fs_Error {
	return config.change(&state_file().files, "", proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
		buffer: [ipc.PATH_BYTES_MOST * 2]u8
		path := document_path(buffer[:])
		ini.put_comment(w, "Written by read: where each document was left, the last one first. Services 50") or_return
		state_put(w, path, (^State)(data)) or_return // nothing can be called that
		others_put(w, text, path)
		return .None
	}, s)
}

// Copies the lines of all other documents, as many as have room.
@(private = "file")
others_put :: proc "contextless" (w: ^ini.Writer, text, path: string) {
	KEYS :: [5]string{"path", "place", "view", "encoding", "marks"}
	values: [5]string // of one document
	put :: proc "contextless" (w: ^ini.Writer, values: ^[5]string) -> bool {
		before := w^
		for key, i in KEYS {
			if values[i] != "" && ini.put(w, "document", key, values[i]) != .None {
				w^ = before
				return false
			}
		}
		return true
	}
	r := ini.reader(text)
	count := 1
	for {
		section, key, value, ok := ini.next(&r)
		if !ok || section == "document" && key == "path" {
			if values[0] != "" {
				if count == DOCUMENTS_MOST || !put(w, &values) {
					return
				}
				count += 1
			}
			if !ok {
				return
			}
			values = {}
			if !strings.equal_fold(value, path) {
				values[0] = value
			}
			continue
		}
		if section == "document" && values[0] != "" && len(value) <= MARKS_MOST * 64 {
			for name, i in KEYS {
				if key == name {
					values[i] = value
				}
			}
		}
	}
}