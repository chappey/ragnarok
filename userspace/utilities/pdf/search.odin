package pdf

import "lib:document/pdf"
import "lib:fmt"
import "lib:ipc"
import "lib:system/tool"
import "lib:text/pattern"

// The lines of all pages that match a pattern, as `12:3: text`. Lines count as `pdf text 12` has them. Services 55.19

SNIPPET_BYTES :: 160 // our choice, of a line that is longer
BEFORE_BYTES  :: 60 // of them in front of what matches

g_pattern: pattern.Pattern
g_machine: pattern.Machine

search_put :: proc "contextless" (text: string) {
	if error := pattern.compile(&g_pattern, text, any_case = !has_capital(text)); error != .None {
		tool.fail(pattern.error_text(error), " in ", text)
	}
	chars := ([^]pdf.Char)(ipc.memory_new(CHARS_MOST * size_of(pdf.Char)))[:CHARS_MOST]
	line := ipc.memory_new(CHARS_MOST * 4)[:CHARS_MOST * 4]
	found := false
	bad_page, bad := 0, pdf.Error.None
	for page in 0 ..< pdf.page_count(&g_document) {
		count, error := pdf.page_text(&g_document, page, chars)
		if error != .None && bad == .None {
			bad_page, bad = page + 1, error
		}
		number, length := 1, 0
		for i in 0 ..= count {
			if i < count && chars[i].letter != '\n' {
				bytes, n := fmt.utf8_put(max(chars[i].letter, ' '))
				length += copy(line[length:], bytes[:n])
				continue
			}
			if match, ok := pattern.find(&g_pattern, &g_machine, line[:length]); ok && length > 0 {
				found = true
				tool.put_number(u64(page + 1))
				tool.put(":")
				tool.put_number(u64(number))
				tool.put(": ")
				snippet_put(line[:length], int(match[0]))
			}
			number, length = number + 1, 0
		}
	}
	if bad != .None {
		digits: [20]u8
		tool.fail(g_name, ": page ", fmt.format_u64(&digits, u64(bad_page)), ": ", pdf.error_text(bad))
	}
	if !found {
		tool.finish(1) // as grep does
	}
}

snippet_put :: proc "contextless" (line: []u8, match: int) {
	from, to := 0, len(line)
	if len(line) > SNIPPET_BYTES {
		from = clamp(match - BEFORE_BYTES, 0, len(line) - SNIPPET_BYTES)
		to = from + SNIPPET_BYTES
		for from > 0 && line[from] & 0xC0 == 0x80 { // no half of a character
			from -= 1
		}
		for to < len(line) && line[to] & 0xC0 == 0x80 {
			to += 1
		}
	}
	tool.put("..." if from > 0 else "")
	tidy_put(string(line[from:to]))
	tool.put("...\n" if to < len(line) else "\n")
}

// Without one, capitals and small letters are the same. What follows a backslash is no letter.
has_capital :: proc "contextless" (text: string) -> bool {
	for i := 0; i < len(text); i += 1 {
		if text[i] == '\\' {
			i += 1
		} else if text[i] >= 'A' && text[i] <= 'Z' {
			return true
		}
	}
	return false
}
