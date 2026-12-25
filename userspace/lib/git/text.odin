#+vet !unused-procedures
package git

// Names and messages come from strangers, and whatever shows them may take some bytes as commands.

// How many bytes the control character at `at` has, or 0 if there is none: C0, DEL, and C1 in UTF-8.
control_at :: proc "contextless" (text: string, at: int) -> int {
	c := text[at]
	if c < ' ' || c == 0x7F {
		return 1
	}
	return 2 if c == 0xC2 && at + 1 < len(text) && text[at + 1] >= 0x80 && text[at + 1] < 0xA0 else 0
}

// A text for one line that people read, with ? for each control character. What finds no room is cut off.
text_clean :: proc "contextless" (text: string, buffer: []u8) -> string {
	count := 0
	for at := 0; at < len(text) && count < len(buffer); {
		size := control_at(text, at)
		buffer[count] = '?' if size > 0 else text[at]
		count += 1
		at += max(size, 1)
	}
	return string(buffer[:count])
}

// Of `path_quote`: each byte of a path can become four, and there are two quotes.
QUOTED_BYTES_MOST :: 4 * PATH_BYTES_MOST + 16

// A path as git writes one: with " around it if it has something that would end it too early, which for some places is
// a blank as well. `before` is a few letters that belong to it. For a screen there is ? in place of C1.
path_quote :: proc "contextless" (before, path: string, buffer: ^[QUOTED_BYTES_MOST]u8, with_blanks, for_screen: bool) -> string {
	is_plain := true
	for i in 0 ..< len(path) {
		is_plain &= path[i] >= (' ' + 1 if with_blanks else ' ') && path[i] != '"' && path[i] != '\\' && path[i] != 0x7F
	}
	count := 0
	if !is_plain {
		buffer[0], count = '"', 1
	}
	count += copy(buffer[count:], before)
	for at := 0; at < len(path) && count + 5 <= len(buffer); at += 1 {
		c := path[at]
		short := u8(0)
		switch c {
		case '"', '\\': short = c
		case '\t':      short = 't'
		case '\n':      short = 'n'
		case '\r':      short = 'r'
		case 0 ..< ' ', 0x7F:
			count += copy(buffer[count:], []u8{'\\', '0' + c >> 6, '0' + c >> 3 & 7, '0' + c & 7})
			continue
		}
		if short != 0 {
			count += copy(buffer[count:], []u8{'\\', short})
			continue
		}
		if for_screen && control_at(path, at) == 2 {
			c = '?'
			at += 1
		}
		buffer[count] = c
		count += 1
	}
	if !is_plain {
		buffer[count] = '"'
		count += 1
	}
	return string(buffer[:count])
}
