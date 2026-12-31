#+vet !unused-procedures
/*
INI files: lines of "key = value" below "[section]" titles. A line that is not understood is skipped, so a mistake
costs only that line. The caller owns the text, and all results point into it. Services 38
*/
// [doc:services/38#38]
package ini

import "../../strconv"
import "../../strings"
import "../../text/utf8"
import "../hex"

BYTES_MOST :: 64 * 1024 // our choice, for a file whose caller sets no other limit

// -- Reading --

Reader :: struct {
	text:    string,
	at:      int,
	section: string,
	lost:    bool, // the last title was invalid, so the section of the keys below it is unknown
}

// A text longer than `most` reads as empty.
reader :: proc "contextless" (text: string, most := BYTES_MOST) -> Reader {
	return {text = text if len(text) <= most else ""}
}

// Returns the next key and value. `section` is "" above the first title. A duplicate key is returned each time, and the
// last one counts.
next :: proc "contextless" (r: ^Reader) -> (section, key, value: string, ok: bool) {
	for {
		line := line_next(r) or_break
		if line.kind == .Key {
			return r.section, line.key, line.value, true
		}
	}
	return
}

@(private)
Line :: struct {
	kind:       enum u8 {
		Other, // empty, a comment, or not understood
		Title,
		Key,
	},
	whole:      string, // with its line end
	key, value: string,
}

@(private)
line_next :: proc "contextless" (r: ^Reader) -> (l: Line, ok: bool) {
	if r.at >= len(r.text) {
		return
	}
	start := r.at
	line := line_take(r)
	l.whole = r.text[start:r.at]
	if line == "" || line[0] == '#' || !is_text(line) {
		return l, true
	}
	if line[0] == '[' {
		end := max(len(line) - 1, 1)
		name := strings.trim(line[1:end])
		r.lost = line[end:] != "]" || !is_name(name)
		r.section = name
		l.kind = .Title
		return l, true
	}
	for i in 0 ..< len(line) {
		if line[i] == '=' {
			l.key, l.value = strings.trim(line[:i]), strings.trim(line[i + 1:])
			break
		}
	}
	if l.key != "" && !r.lost {
		l.kind = .Key
	}
	return l, true
}

@(private)
line_take :: proc "contextless" (r: ^Reader) -> string {
	start := r.at
	for r.at < len(r.text) && r.text[r.at] != '\n' {
		r.at += 1
	}
	line := r.text[start:r.at]
	r.at = min(r.at + 1, len(r.text))
	if len(line) > 0 && line[len(line) - 1] == '\r' {
		line = line[:len(line) - 1]
	}
	return strings.trim(line)
}

@(private)
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}

// Whether a text is valid UTF-8 without control characters other than tabs
@(private)
is_text :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		c, count := utf8.decode_rune(transmute([]u8)text[at:])
		if count == 0 || c < ' ' && c != '\t' || c == 0x7F {
			return false
		}
		at += count
	}
	return true
}

@(private)
is_name :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] == '[' || text[i] == ']' {
			return false
		}
	}
	return text != ""
}

// -- Values. Not ok unless the whole text is one --

parse_i64 :: proc "contextless" (text: string) -> (value: i64, ok: bool) {
	negative := len(text) > 0 && text[0] == '-'
	digits := text[1:] if negative else text
	size := strconv.parse_u64(digits) or_return
	if size > u64(max(i64)) || len(digits) > 19 { // refuses min(i64) too, for simplicity
		return
	}
	return -i64(size) if negative else i64(size), true
}

parse_bool :: proc "contextless" (text: string) -> (value, ok: bool) {
	return text == "true", text == "true" || text == "false"
}

// Parses "#RRGGBB" into 0x00RRGGBB.
parse_color :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	if len(text) != 7 || text[0] != '#' {
		return
	}
	for i in 1 ..< 7 {
		digit := hex.digit_value(text[i])
		if digit > 15 {
			return 0, false
		}
		color = color << 4 | u32(digit)
	}
	return color, true
}

// The place, from 0, of a section with a number from 1 to `most` behind its name: "loop 3" is 2 for "loop ".
section_number :: proc "contextless" (section, name: string, most: int) -> (number: int, ok: bool) {
	if len(section) <= len(name) || section[:len(name)] != name {
		return
	}
	n := parse_i64(section[len(name):]) or_return
	return int(n) - 1, n >= 1 && n <= i64(most)
}

// -- Writing --

Error :: enum u8 {
	None,
	Full,
	Bad_Section,
	Bad_Key,
	Bad_Value,
}

Writer :: struct {
	into:    []u8, // memory of the caller
	most:    int, // limit in bytes, for a file larger than BYTES_MOST. 0 means BYTES_MOST
	count:   int, // bytes written
	section: string, // points into `into`, as the caller may reuse the memory of the title it passed
}

// Appends a key, after a title if the section changes. Refuses anything that `next` would not return unchanged.
// Nothing is written after an error.
put :: proc "contextless" (w: ^Writer, section, key, value: string) -> Error {
	if section != w.section && (!is_name(section) || !is_whole(section)) {
		return .Bad_Section
	}
	if key == "" || key[0] == '#' || key[0] == '[' || !is_whole(key) {
		return .Bad_Key
	}
	for i in 0 ..< len(key) {
		if key[i] == '=' {
			return .Bad_Key
		}
	}
	if !is_whole(value) {
		return .Bad_Value
	}
	before := w.count
	fits, written := true, w.section
	if section != w.section {
		if fits = add(w, "\n[" if w.count > 0 else "[", section, "]\n"); fits {
			end := w.count - len("]\n")
			written = string(w.into[end - len(section):end])
		}
	}
	if !fits || !add(w, key, " = ", value, "\n") {
		w.count = before
		return .Full
	}
	w.section = written
	return .None
}

// Makes a typed line fit as a value: trims it, and cuts it to `most` bytes between two characters.
value_fit :: proc "contextless" (text: string, most: int) -> string {
	whole := strings.trim(text)
	count := min(len(whole), most)
	for count > 0 && count < len(whole) && whole[count] & 0xC0 == 0x80 {
		count -= 1
	}
	return strings.trim(whole[:count])
}

// Writes a comment line.
put_comment :: proc "contextless" (w: ^Writer, text: string) -> Error {
	if !is_text(text) {
		return .Bad_Value
	}
	return .None if add(w, "# ", text, "\n") else .Full
}

@(private)
is_whole :: proc "contextless" (text: string) -> bool {
	return strings.trim(text) == text && is_text(text)
}

@(private)
add :: proc "contextless" (w: ^Writer, parts: ..string) -> bool {
	at, most := w.count, min(len(w.into), w.most if w.most > 0 else BYTES_MOST)
	for part in parts {
		if len(part) > most - at {
			return false
		}
		at += copy(w.into[at:], part)
	}
	w.count = at
	return true
}

// -- Changing a file that others write to --

// Copies all lines except those of the section `own`, so that the caller can write it anew after them. Nothing is
// written after an error.
put_others :: proc "contextless" (w: ^Writer, text, own: string) -> Error {
	if len(text) > BYTES_MOST { // the reader would take it for empty
		return .Full
	}
	before := w^
	r := reader(text)
	end := w.count // of the last line that is not blank
	for {
		line := line_next(&r) or_break
		if r.section == own && !r.lost {
			continue
		}
		if !line_add(w, line.whole) {
			w^ = before
			return .Full
		}
		if trim_end(line.whole) != "" {
			end = w.count
		}
	}
	w.count, w.section = end, "" // `put` adds a blank line before a title
	return .None
}

/*
Updates `old` with the keys of `new`, a text written by this package. Comments, order, and keys that `new` lacks are
kept, except in the section `whole`, where keys that `new` lacks are removed. A new key goes to the end of its section.
Nothing is written after an error.
*/
put_merged :: proc "contextless" (w: ^Writer, old, new: string, whole := "") -> Error {
	if max(len(old), len(new)) > BYTES_MOST {
		return .Full
	}
	before := w^
	if !merge(w, old, new, whole) {
		w^ = before
		return .Full
	}
	return .None
}

@(private)
merge :: proc "contextless" (w: ^Writer, old, new, whole: string) -> bool {
	r := reader(old)
	waits := 0 // start of the blank lines and comments not copied yet, which may belong to the next title
	section, lost := "", false
	for {
		start := r.at
		line, ok := line_next(&r)
		if !ok || line.kind == .Title {
			if !lost {
				merge_missing(w, old[:start], old, new, section) or_return
			}
			line_add(w, r.text[waits:start]) or_return
			if !ok {
				break
			}
			section, lost = r.section, r.lost
		}
		if line.kind == .Other {
			continue
		}
		if line.kind == .Key {
			line_add(w, r.text[waits:start]) or_return
			value, is_there := find(new, section, line.key)
			switch {
			case is_there && value != line.value: add(w, line.key, " = ", value, "\n") or_return
			case is_there || section != whole || whole == "": line_add(w, line.whole) or_return
			}
		} else {
			line_add(w, line.whole) or_return
		}
		waits = r.at
	}
	// Sections that `old` lacks
	n := reader(new)
	w.section = ""
	for name, key, value in next(&n) {
		if !has_section(old, name) {
			if put(w, name, key, value) != .None {
				return false
			}
		}
	}
	return true
}

// Adds the keys that a section lacks, at its end. `above` is `old` up to there: if the section continues further down,
// they are added there instead.
@(private)
merge_missing :: proc "contextless" (w: ^Writer, above, old, new, section: string) -> bool {
	r := reader(old[len(above):])
	for {
		line := line_next(&r) or_break
		if line.kind == .Title && !r.lost && r.section == section { // it continues
			return true
		}
	}
	n := reader(new)
	for name, key, value in next(&n) {
		if name != section {
			continue
		}
		if _, is_there := find(old, section, key); !is_there {
			add(w, key, " = ", value, "\n") or_return
		}
	}
	return true
}

// Returns the last value of a key, which is the one that counts.
@(private)
find :: proc "contextless" (text, section, key: string) -> (value: string, ok: bool) {
	r := reader(text)
	for s, k, v in next(&r) {
		if s == section && k == key {
			value, ok = v, true
		}
	}
	return
}

@(private)
has_section :: proc "contextless" (text, section: string) -> bool {
	r := reader(text)
	for {
		line := line_next(&r) or_break
		if line.kind == .Title && !r.lost && r.section == section {
			return true
		}
	}
	return section == ""
}

@(private)
trim_end :: proc "contextless" (text: string) -> string {
	end := len(text)
	for end > 0 && (is_space(text[end - 1]) || text[end - 1] == '\r' || text[end - 1] == '\n') {
		end -= 1
	}
	return text[:end]
}

// Appends whole lines, and the line end that the last line of a file may lack.
@(private)
line_add :: proc "contextless" (w: ^Writer, lines: string) -> bool {
	return add(w, lines, "" if lines == "" || lines[len(lines) - 1] == '\n' else "\n")
}
