#+vet !unused-procedures
package lib_fmt

// Texts of lines that a person may also have written: a change leaves every other byte as it was.

// The line that begins there, without its LF or CRLF, and where the next one begins.
line_at :: proc "contextless" (text: string, at: int) -> (line: string, end: int) {
	end = at
	for end < len(text) && text[end] != '\n' {
		end += 1
	}
	line = text[at:end]
	if end < len(text) {
		end += 1
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
	}
	return
}

// The text with one more line at its end, which ends as its first one does. False if there is no room.
line_add :: proc "contextless" (text, line: string, into: []u8) -> (count: int, ok: bool) {
	first, end := line_at(text, 0)
	newline := "\r\n" if end - len(first) == 2 else "\n"
	open := text != "" && text[len(text) - 1] != '\n'
	if len(text) + len(line) + len(newline) * (2 if open else 1) > len(into) {
		return
	}
	count = copy(into, text)
	if open {
		count += copy(into[count:], newline)
	}
	count += copy(into[count:], line)
	count += copy(into[count:], newline)
	return count, true
}

// The text without the line that begins there. `into` has to be as large as the text.
line_remove :: proc "contextless" (text: string, at: int, into: []u8) -> (count: int) {
	_, end := line_at(text, at)
	count = copy(into, text[:at])
	return count + copy(into[count:], text[end:])
}

// Where such a line begins: at `near` if it is still there, else the first one. -1 if there is none.
line_find :: proc "contextless" (text, line: string, near: int) -> int {
	found := -1
	for at := 0; at < len(text); {
		other, end := line_at(text, at)
		if other == line {
			if at == near {
				return at
			}
			if found < 0 {
				found = at
			}
		}
		at = end
	}
	return found
}
