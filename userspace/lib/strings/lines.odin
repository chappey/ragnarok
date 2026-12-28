#+vet !unused-procedures
package lib_strings

// Edits text files that people write too: each change leaves all other bytes as they were.

// Returns the line that starts at `at`, without its LF or CRLF, and where the next line starts.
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

// Appends a line, with the same line end as the first line has. Not ok if `into` is too small.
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

// Removes the line that starts at `at`. `into` must be at least as large as the text.
line_remove :: proc "contextless" (text: string, at: int, into: []u8) -> (count: int) {
	_, end := line_at(text, at)
	count = copy(into, text[:at])
	return count + copy(into[count:], text[end:])
}

// Returns where an equal line starts: `near` if it is still there, otherwise the first one, or -1.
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
