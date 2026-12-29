#+vet !unused-procedures
/*
ZIP archives whose parts name each other: EPUB books and the files of office programs. A part is found by its path, and
loaded into memory of the caller or taken apart as XML while it is unpacked. Nothing in it is believed: what is damaged,
missing or too long is said, and no path leads out of the archive. No system calls.
*/
package lib_bundle

import "lib:checksum"
import "lib:compress/inflate"
import "lib:compress/zip"
import "lib:encoding/hex"
import "lib:encoding/xml"
import "lib:filepath"
import "lib:strings"
import "lib:text/utf8"

PATH_MOST   :: 1024 // our choice, as the next
WINDOW_LEAST :: 256 << 10 // for `tokens`: a tag or a text between two is never longer in a file that makes sense

Package :: struct {
	archive: zip.Archive,
	decoder: inflate.Decoder,
	hashes:  [zip.ENTRIES_MOST]u32, // of the name of each entry
	places:  [zip.ENTRIES_MOST]u32, // of each entry in the list
	left:    int, // bytes that may still be unpacked, of all parts together. The caller sets it after `open`
	is_recovered: bool, // its list was damaged, and parts of it may be gone
}

State :: enum u8 {
	Whole,
	Missing,
	Damaged, // what is there may be wrong
	Cut, // there was no more room, or the taker had enough
}

// `list` is for the names of the parts: at least zip.ROOM_LEAST, and as long as the package is in use. With `recovers`, a
// package whose list is cut off or damaged gets a new one of what is still there: `is_recovered` says so, and any part may
// be missing then.
open :: proc "contextless" (p: ^Package, size: u64, read: zip.Read, user_ptr: rawptr, list: []u8, recovers := false) -> zip.Error {
	p.left, p.is_recovered = max(int), false
	if _, error := zip.open(&p.archive, size, read, user_ptr, list); error != .None {
		if !recovers || error != .Cut_Off && error != .List_Damaged || zip.recover(&p.archive, size, read, user_ptr, list) != .None || p.archive.entries == 0 {
			return error
		}
		p.is_recovered = true
	}
	at := 0
	for i in 0 ..< p.archive.entries {
		p.places[i] = u32(at)
		entry, _ := zip.entry_next(&p.archive, &at)
		p.hashes[i] = checksum.fnv32a_fold(entry.name)
	}
	return .None
}

// The entry of that path, whatever the case of its letters: some files do not write a name twice in the same way.
find :: proc "contextless" (p: ^Package, path: string) -> (entry: zip.Entry, ok: bool) {
	hash := checksum.fnv32a_fold(path)
	for i in 0 ..< p.archive.entries {
		if p.hashes[i] == hash {
			at := int(p.places[i])
			if entry, _ = zip.entry_next(&p.archive, &at); !entry.is_folder && strings.equal_fold(entry.name, path) {
				return entry, true
			}
		}
	}
	return {}, false
}

// Unpacks a part and unifies the ends of its lines. If it is cut, the start of it is there.
load :: proc "contextless" (p: ^Package, path: string, room: []u8) -> (text: string, state: State) {
	bytes: []u8
	bytes, state = load_bytes(p, path, room)
	return xml.newlines_unify(bytes), state
}

// The same for a part that is no text, such as a picture.
load_bytes :: proc "contextless" (p: ^Package, path: string, room: []u8) -> (bytes: []u8, state: State) {
	entry, ok := find(p, path)
	if !ok {
		return nil, .Missing
	}
	Sink :: struct {
		room:  []u8,
		count: int,
	}
	sink := Sink{room = room[:min(len(room), p.left)]}
	error := zip.entry_unpack(&p.archive, &entry, &p.decoder, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		s := (^Sink)(user_ptr)
		count := copy(s.room[s.count:], bytes)
		s.count += count
		return count == len(bytes)
	}, &sink)
	p.left -= sink.count
	return room[:sink.count], state_of(error)
}

// Takes the next token. False to stop.
Take :: proc "contextless" (user_ptr: rawptr, t: ^xml.Token) -> bool

// Goes through the tags and texts of a part while it is unpacked, so that it can be much longer than `window`. A token is
// valid until `take` returns. Ends of lines are as they are in the file.
tokens :: proc "contextless" (p: ^Package, path: string, window: []u8, take: Take, user_ptr: rawptr) -> State {
	entry, ok := find(p, path)
	if !ok {
		return .Missing
	}
	Sink :: struct {
		p:        ^Package,
		window:   []u8,
		count:    int,
		take:     Take,
		user_ptr: rawptr,
		too_long: bool, // one token was
	}
	// Takes all that is whole, and moves the rest to the front.
	sink_take :: proc "contextless" (s: ^Sink, is_part: bool) -> bool {
		scanner := xml.Scanner{text = string(s.window[:s.count]), is_part = is_part}
		for {
			t := xml.token_next(&scanner) or_break
			s.take(s.user_ptr, &t) or_return
		}
		s.count = copy(s.window, s.window[scanner.at:s.count])
		return true
	}
	sink := Sink{p, window, 0, take, user_ptr, false}
	error := zip.entry_unpack(&p.archive, &entry, &p.decoder, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		s := (^Sink)(user_ptr)
		bytes := bytes
		if len(bytes) > s.p.left {
			return false
		}
		s.p.left -= len(bytes)
		for len(bytes) > 0 {
			count := copy(s.window[s.count:], bytes)
			s.count += count
			bytes = bytes[count:]
			if s.count == len(s.window) {
				sink_take(s, is_part = true) or_return
				if s.count == len(s.window) {
					s.too_long = true
					return false
				}
			}
		}
		return true
	}, &sink)
	state := .Damaged if sink.too_long else state_of(error)
	if state != .Cut && !sink_take(&sink, is_part = false) {
		state = .Cut
	}
	return state
}

@(private = "file")
state_of :: proc "contextless" (error: zip.Error) -> State {
	#partial switch error {
	case .None:    return .Whole
	case .Stopped: return .Cut
	}
	return .Damaged
}

// The part of a path in front of its last name, with the slash
folder_of :: proc "contextless" (path: string) -> string {
	return path[:len(path) - len(filepath.base(path))]
}

/*
The path in the archive that an address in a file of the folder `base` means, which ends with a slash. EPUB 3.3, 4.2.5
and 5.2: https://www.w3.org/TR/epub-33/#sec-container-iri. False if it is too long, leads out of the archive, or out
of the book. The path is only ever compared with the names in the archive.
*/
path_resolve :: proc "contextless" (into: []u8, base, href: string) -> (path: string, ok: bool) {
	count := 0
	name := 0 // where the last part begins
	add :: proc "contextless" (into: []u8, count, name: ^int, c: u8) -> bool {
		if c == '/' {
			switch string(into[name^:count^]) {
			case "", ".": count^ = name^
			case "..":
				if name^ == 0 {
					return false
				}
				name^ -= 1
				for name^ > 0 && into[name^ - 1] != '/' {
					name^ -= 1
				}
				count^ = name^
			case:
				if count^ == len(into) {
					return false
				}
				into[count^] = '/'
				count^ += 1
				name^ = count^
			}
			return true
		}
		if count^ == len(into) {
			return false
		}
		into[count^] = c
		count^ += 1
		return true
	}
	if !xml.begins(href, "/") {
		for i in 0 ..< len(base) {
			add(into, &count, &name, base[i]) or_return
		}
	}
	for at := 0; at < len(href); {
		if href[at] == '#' || href[at] == '?' {
			break
		}
		if coded, size := hex.percent_next(href[at:]); size > 1 {
			add(into, &count, &name, coded) or_return
			at += size
			continue
		}
		bytes, size := utf8.encode_rune(xml.char_next(href, &at, true))
		for c in bytes[:size] {
			add(into, &count, &name, c) or_return
		}
	}
	last := string(into[name:count])
	if last == "" || last == "." || last == ".." {
		return // a folder
	}
	return string(into[:count]), true
}