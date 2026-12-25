#+vet !unused-procedures
/*
Settings as text: "key = value" in lines, below the title of a "[section]". There is one way to read each line,
and one that is not understood is passed over, so whatever a person has typed costs at most what is wrong.
The caller owns the text and all that points into it. Services 38
*/
package ini

import "../fmt"

BYTES_MOST :: 64 * 1024 // our choice: of a whole file, unless the caller has another limit

// -- Reading --

Reader :: struct {
	text:    string,
	at:      int,
	section: string,
	lost:    bool, // the last title was not understood, so nobody knows whose the keys below it are
}

// Nothing is read of a text that is too large.
reader :: proc "contextless" (text: string, most := BYTES_MOST) -> Reader {
	return {text = text if len(text) <= most else ""}
}

// The next key and its value, with the section they are in, which is "" above the first title. A key that is
// there twice comes twice: the last one counts.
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
		Other, // nothing, a comment, or what is not understood
		Title,
		Key,
	},
	whole:      string, // with its end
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
		name := trim(line[1:end])
		r.lost = line[end:] != "]" || !is_name(name)
		r.section = name
		l.kind = .Title
		return l, true
	}
	for i in 0 ..< len(line) {
		if line[i] == '=' {
			l.key, l.value = trim(line[:i]), trim(line[i + 1:])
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
	return trim(line)
}

@(private)
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}

@(private)
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && is_space(text[first]) {
		first += 1
	}
	for end > first && is_space(text[end - 1]) {
		end -= 1
	}
	return text[first:end]
}

// Whether it is UTF-8 without control characters, but for tabs.
@(private)
is_text :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		c, count := fmt.utf8_read(transmute([]u8)text[at:])
		if (c < ' ' && c != '\t') || c == 0x7F || (c == 0xFFFD && (count != 3 || text[at:][:3] != "\uFFFD")) {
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

// -- Values. Not ok if there is anything else in them --

parse_i64 :: proc "contextless" (text: string) -> (value: i64, ok: bool) {
	negative := len(text) > 0 && text[0] == '-'
	digits := text[1:] if negative else text
	size := fmt.parse_u64(digits) or_return
	if size > u64(max(i64)) || len(digits) > 19 { // and so the smallest of all is refused as well
		return
	}
	return -i64(size) if negative else i64(size), true
}

parse_bool :: proc "contextless" (text: string) -> (value, ok: bool) {
	return text == "true", text == "true" || text == "false"
}

// "#RRGGBB" as 0x00RRGGBB
parse_color :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	if len(text) != 7 || text[0] != '#' {
		return
	}
	for i in 1 ..< 7 {
		digit := fmt.hex_digit(text[i])
		if digit > 15 {
			return 0, false
		}
		color = color << 4 | u32(digit)
	}
	return color, true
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
	into:    []u8, // by the caller
	most:    int, // of bytes, for a file that may be larger than BYTES_MOST. 0 is that
	count:   int, // bytes that are there
	section: string, // as it stands in there, since the caller may put the next title where this one was
}

// Adds a key, and the title in front of it if it is another section than before. Refuses what `next` would not
// give back as it was. After an error the text is as before.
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

// What can be put of a line that somebody typed: without blanks at its ends, and cut off between two characters.
value_fit :: proc "contextless" (text: string, most: int) -> string {
	whole := trim(text)
	count := min(len(whole), most)
	for count > 0 && count < len(whole) && whole[count] & 0xC0 == 0x80 {
		count -= 1
	}
	return trim(whole[:count])
}

// A line for people.
put_comment :: proc "contextless" (w: ^Writer, text: string) -> Error {
	if !is_text(text) {
		return .Bad_Value
	}
	return .None if add(w, "# ", text, "\n") else .Full
}

@(private)
is_whole :: proc "contextless" (text: string) -> bool {
	return trim(text) == text && is_text(text)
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

// -- Writing what others have a part in --

// Copies all lines but those of one section, as they are, so that this can be written anew behind them. After an error
// the text is as before.
put_others :: proc "contextless" (w: ^Writer, text, own: string) -> Error {
	before := w^
	r := reader(text)
	end := w.count // of the last line that says something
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
	w.count, w.section = end, "" // `put` puts an empty line in front of a title
	return .None
}

/*
Puts the keys of `new`, which is as this package writes it, into `old`, and leaves all else there as it is: comments, the
order, and keys that `new` does not know. Only in the section `whole` those go. A key that was not there yet comes to the
end of its section. After an error the text is as before.
*/
put_merged :: proc "contextless" (w: ^Writer, old, new: string, whole := "") -> Error {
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
	waits := 0 // from here on are empty lines and comments, which can belong to the next title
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
	// Sections that are not there at all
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

// At the end of a section: the keys that it has nowhere. `above` is what is in front of that, so that a section that is
// there twice gets them once.
@(private)
merge_missing :: proc "contextless" (w: ^Writer, above, old, new, section: string) -> bool {
	r := reader(old[len(above):])
	for {
		line := line_next(&r) or_break
		if line.kind == .Title && !r.lost && r.section == section { // it goes on further down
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

// The value that counts.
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

// The last one of a file may have no end yet.
@(private)
line_add :: proc "contextless" (w: ^Writer, lines: string) -> bool {
	return add(w, lines, "" if lines == "" || lines[len(lines) - 1] == '\n' else "\n")
}
