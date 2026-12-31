package edit

import "lib:encoding/charset"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:sys"

/*
What a file is written in. The text itself is always UTF-8. A file is only read as something else if it is that to the
last byte, so that a text that is saved as it was gives the same file; any other is shown as the bytes that it has. It is
saved as what it was, until `:encode` says something else. [doc:services/08-edit#8] (8.17)
*/

@(private="file")
g_said: [96]u8

// Of a file that is not in plain UTF-8.
encoding_text :: proc "contextless" (b: ^Buffer) -> string {
	switch b.encoding {
	case .Unknown, .Utf8:      return "UTF-8 with a mark" if b.has_mark else ""
	case .Utf16_Le, .Utf16_Be: return charset.names[b.encoding] if b.has_mark else "UTF-16LE, no mark" if b.encoding == .Utf16_Le else "UTF-16BE, no mark"
	case .Windows_1252 ..= .Mac_Cyrillic, .Euc_Kr ..= .Iso_2022_Jp:
	}
	return charset.names[b.encoding]
}

Written :: struct {
	encoding:   charset.Encoding, // .Utf8 if that is not known, as any bytes are kept
	has_mark:   bool, // U+FEFF in front, which is not in the text
	is_unsound: bool, // it is not what it says, or what was chosen
}

// The text that is in a file, and how it is written there: what the user has chosen, or what its first bytes say.
// `memory` is for the caller to free, unless it is nil. `trouble` if there is no text, and why.
text_in :: proc "contextless" (file: []u8) -> (text: []u8, how: Written, memory: [^]u8, room: int, trouble: string) {
	encoding, mark := charset.bom_read(file)
	is_16 :: proc "contextless" (e: charset.Encoding) -> bool {
		return e == .Utf16_Le || e == .Utf16_Be
	}
	if c := g.chosen; c != .Unknown && encoding != c && !(is_16(c) && is_16(encoding)) {
		encoding, mark = c, 0
	}
	encoding = .Utf8 if encoding == .Unknown else encoding
	how = {encoding, mark > 0, false}
	if encoding == .Utf8 {
		return file[mark:], how, nil, 0, ""
	}
	room = clamp(3 * len(file), 1, TEXT_MOST) // the most that a character of one byte becomes
	error: sys.Error
	if memory, error = ipc.memory_try(room); error != .None {
		return nil, how, nil, 0, NOT_READ
	}
	count, cut := charset.decode(memory[:room], file[mark:], encoding, keeps_lines = true)
	if cut {
		return nil, how, memory, room, "The file is larger than 4 MiB as UTF-8"
	}
	if !charset.is_same(file[mark:], memory[:count], encoding) {
		return file, {.Utf8, false, true}, memory, room, ""
	}
	return memory[:count], how, memory, room, ""
}

// What a file has to be for the text on show. `memory` as above.
file_of_text :: proc "contextless" () -> (file: []u8, memory: [^]u8, room: int, trouble: string) {
	text := g.text[:g.count]
	if g.encoding == .Utf8 && !g.has_mark {
		return text, nil, 0, ""
	}
	room = 4 + 3 * g.count // in ISO-2022-JP a letter and a kanji have 9 bytes, and 4 here
	error: sys.Error
	if memory, error = ipc.memory_try(room); error != .None {
		return nil, nil, 0, "Not saved: there is not enough memory"
	}
	count := 0
	if g.has_mark {
		bytes, size := charset.put(0xFEFF, g.encoding)
		count = copy(memory[:room], bytes[:size])
	}
	if g.encoding == .Utf8 { // also what is none
		return memory[:count + copy(memory[count:room], text)], memory, room, ""
	}
	size, wrong := charset.encode(memory[count:room], text, g.encoding)
	if wrong >= 0 {
		trouble = fmt.bprintf(g_said[:], "%s cannot hold line %i, column %i: ':encode utf-8' can", charset.names[g.encoding], line_number(wrong) + 1, column_of(wrong) + 1)
	} else if count + size > TEXT_MOST {
		trouble = fmt.bprintf(g_said[:], "As %s it would be larger than 4 MiB", charset.names[g.encoding])
	}
	return memory[:count + size], memory, room, trouble
}

// Whether a file has what is in the text on show.
is_in_file :: proc "contextless" (file: []u8) -> bool {
	encoding, mark := charset.bom_read(file)
	if g.has_mark && encoding != g.encoding {
		return false
	}
	rest := file[mark if g.has_mark else 0:]
	return string(rest) == string(g.text[:g.count]) if g.encoding == .Utf8 else charset.is_same(rest, g.text[:g.count], g.encoding)
}

// What there is to say about a file that has just been read, or nothing.
encoding_note :: proc "contextless" () -> string {
	if g.is_unsound {
		return "Its encoding has errors, so these are the bytes as they are"
	}
	text := g.text[:g.count]
	if g.encoding != .Utf8 || g.chosen != .Unknown || charset.is_utf8(text) || strings.contains_byte(string(text), 0) {
		return ""
	}
	return "Not UTF-8: ':decode windows-1252', or another, makes it readable"
}

// `:decode`: reads the file as another encoding, or without one as what its first bytes say.
decode_as :: proc "contextless" (label: string) {
	encoding := charset.encoding_find(label, .Unknown)
	switch {
	case g.slot == nil:
		status_set("This text has no file yet")
		return
	case is_unsaved(g):
		status_set("There are changes: ':w' saves them, ':e!' drops them")
		return
	case label != "" && encoding == .Unknown:
		status_set(UNKNOWN)
		return
	}
	was := g.chosen
	g.chosen = encoding
	trouble, _ := disk_read()
	if trouble != "" { // the text is still the one before
		g.chosen = was
		status_set(trouble)
		return
	}
	if g.is_unsound && encoding != .Unknown {
		trouble = fmt.bprintf(g_said[:], "The file has bytes that mean nothing in %s", charset.names[encoding])
		g.chosen = was
		disk_read()
	}
	undo_forget() // what was before is another reading of the same bytes, and must not be saved as this one
	undo_clean()
	selection_set(0, 0)
	g.indent = indent_find()
	if trouble == "" {
		text := encoding_text(g)
		trouble = fmt.bprintf(g_said[:], "Read as %s", text if text != "" else "UTF-8")
	}
	status_set(trouble)
}

// `:encode`: the text is saved as this from now on. UTF-16 gets a mark, as nothing else tells it apart.
encode_as :: proc "contextless" (label: string) {
	encoding := charset.encoding_find(label, .Unknown)
	if encoding == .Unknown {
		status_set(UNKNOWN)
		return
	}
	g.encoding, g.has_mark, g.is_recoded = encoding, encoding == .Utf16_Le || encoding == .Utf16_Be, true
	g.undo_clean, g.modified = -1, true
	status_set(fmt.bprintf(g_said[:], "':w' saves it as %s", charset.names[encoding]))
}

@(private="file")
UNKNOWN :: "Such as utf-8, utf-16, windows-1252, iso-8859-2, or koi8-r"
