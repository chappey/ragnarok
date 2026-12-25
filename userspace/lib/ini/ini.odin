#+vet !unused-procedures
/*
Settings as text: "key = value" in lines, below the title of a "[section]". There is one way to read each line,
and one that is not understood is passed over, so whatever a person has typed costs at most what is wrong.
The caller owns the text and all that points into it. Services 38
*/
package ini

import "../fmt"

BYTES_MOST :: 64 * 1024 // our choice: of a whole file

// -- Reading --

Reader :: struct {
	text:    string,
	at:      int,
	section: string,
	lost:    bool, // the last title was not understood, so nobody knows whose the keys below it are
}

// Nothing is read of a text that is too large.
reader :: proc "contextless" (text: string) -> Reader {
	return {text = text if len(text) <= BYTES_MOST else ""}
}

// The next key and its value, with the section they are in, which is "" above the first title. A key that is
// there twice comes twice: the last one counts.
next :: proc "contextless" (r: ^Reader) -> (section, key, value: string, ok: bool) {
	for r.at < len(r.text) {
		line := line_take(r)
		if line == "" || line[0] == '#' || !is_text(line) {
			continue
		}
		if line[0] == '[' {
			end := max(len(line) - 1, 1)
			name := trim(line[1:end])
			r.lost = line[end:] != "]" || !is_name(name)
			r.section = name
			continue
		}
		for i in 0 ..< len(line) {
			if line[i] == '=' {
				key, value = trim(line[:i]), trim(line[i + 1:])
				break
			}
		}
		if key != "" && !r.lost {
			return r.section, key, value, true
		}
		key, value = "", ""
	}
	return
}

@(private)
line_take :: proc "contextless" (r: ^Reader) -> string {
	start := r.at
	for r.at < len(r.text) && r.text[r.at] != '\n' {
		r.at += 1
	}
	line := r.text[start:r.at]
	r.at += 1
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
	at := w.count
	for part in parts {
		if len(part) > min(len(w.into), BYTES_MOST) - at {
			return false
		}
		at += copy(w.into[at:], part)
	}
	w.count = at
	return true
}
