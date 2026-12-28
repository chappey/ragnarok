package doc

import "lib:fmt"
import "lib:system/utility"

g_columns: int // of the screen; 0: there is none, and lines are as long as they are
g_colors: bool

// Goes through a line of Markdown without its marks. Of a link only the text is there.
Inline :: struct {
	text:       string,
	at:         int,
	bold, code: bool,
	link_end:   int, // where the text of a link ends; 0: we are in none
	link_after: int, // and what is behind it
}

inline_next :: proc "contextless" (s: ^Inline) -> (c: u8, ok: bool) {
	for s.at < len(s.text) {
		at := s.at
		c = s.text[at]
		s.at += 1
		if s.link_end > 0 && at == s.link_end {
			s.at, s.link_end = s.link_after, 0
			continue
		}
		if c == '`' {
			s.code = !s.code
			return c, true
		}
		if s.code {
			return c, true
		}
		switch c {
		case '*':
			if s.at < len(s.text) && s.text[s.at] == '*' {
				s.at += 1
				s.bold = !s.bold
				continue
			}
			before := s.text[at - 1] if at > 0 else ' '
			after := s.text[s.at] if s.at < len(s.text) else ' '
			if (before == ' ') != (after == ' ') { // it begins or ends leaning letters
				continue
			}
		case '[':
			if end, after, is_link := link_find(s.text, at); is_link && s.link_end == 0 {
				s.link_end, s.link_after = end, after
				continue
			}
		}
		return c, true
	}
	return
}

// Of `[text](address)`: where the text ends, and what is behind all of it
@(private = "file")
link_find :: proc "contextless" (text: string, from: int) -> (end, after: int, ok: bool) {
	for i in from ..< len(text) - 1 {
		if text[i] == ']' {
			if text[i + 1] != '(' {
				return
			}
			for j in i + 2 ..< len(text) {
				if text[j] == ')' {
					return i, j + 1, true
				}
			}
			return
		}
	}
	return
}

// The same as a text of its own
text_strip :: proc "contextless" (line: string, buffer: []u8) -> string {
	s := Inline{text = line}
	count := 0
	for c in inline_next(&s) {
		if count == len(buffer) || (count == 0 && c == ' ') {
			continue
		}
		buffer[count] = c
		count += 1
	}
	return string(buffer[:count])
}

// Puts out a line of Markdown. On a screen it is broken between words, and what follows begins at `indent`.
text_put :: proc "contextless" (line: string, indent: int, bold := false, wraps := true) {
	WORD_BYTES :: 256
	word: [WORD_BYTES + 16]u8
	bytes, width, column := 0, 0, 0
	blanks := 0 // that wait for the word behind them
	s := Inline{text = line}
	is_bold, is_code := bold, false
	if bold {
		style_put(bold = true)
	}
	for {
		c, more := inline_next(&s)
		if !more || c == ' ' || bytes >= WORD_BYTES {
			if width > 0 {
				if wraps && g_columns > 0 && column > indent && column + blanks + width > g_columns {
					utility.put("\n")
					blanks, column = indent, 0
				}
				for _ in 0 ..< blanks {
					utility.put(" ")
				}
				column += blanks + width
				blanks = 0
			}
			utility.put(word[:bytes])
			bytes, width = 0, 0
			if !more {
				break
			}
			if c == ' ' {
				blanks += 1
				continue
			}
		}
		if g_colors && (is_bold != (bold || s.bold) || is_code != s.code) {
			is_bold, is_code = bold || s.bold, s.code
			bytes += copy(word[bytes:], style_text(is_bold, is_code))
		}
		if c == '`' && g_colors { // the color says it
			continue
		}
		word[bytes] = c
		bytes += 1
		width += 1 if c & 0xC0 != 0x80 else 0 // not for the rest of a character: RFC 3629, 3
	}
	if is_bold || is_code {
		style_put()
	}
}

// A part of a line that fits behind `used` columns, around the first of the words. The line has no marks any more.
excerpt_put :: proc "contextless" (plain: string, words: []utility.Word, used: int) {
	room := g_columns - used if g_columns > 0 else EXCERPT_BYTES
	if room < EXCERPT_LEAST {
		return
	}
	at, count := 0, 0
	for w in words {
		if found := fmt.find_fold(plain, w.text); found >= 0 && (count == 0 || found < at) {
			at, count = found, len(w.text)
		}
	}
	from := max(at - room / 3, 0)
	to := min(from + room, len(plain))
	from = max(min(from, to - room), 0)
	for from > 0 && from < at && plain[from - 1] != ' ' {
		from += 1
	}
	for to < len(plain) && to > at + count && plain[to] != ' ' {
		to -= 1
	}
	if from >= to {
		from, to = at, at + count
	}
	utility.put(plain[from:at])
	style_put(bold = true)
	utility.put(plain[at:][:min(count, to - at)])
	style_put()
	utility.put(plain[min(at + count, to):to])
}

// Whether a line begins or ends code
is_fence :: proc "contextless" (line: string) -> bool {
	text := line
	for text != "" && text[0] == ' ' {
		text = text[1:]
	}
	return len(text) >= 3 && text[:3] == "```"
}

// Where the lines behind the first one of a paragraph begin: below its text, if it is in a list.
indent_of :: proc "contextless" (line: string) -> int {
	at := 0
	for at < len(line) && line[at] == ' ' {
		at += 1
	}
	mark := at
	for mark < len(line) && line[mark] >= '0' && line[mark] <= '9' {
		mark += 1
	}
	if mark == at && mark < len(line) && line[mark] == '-' || mark > at && mark < len(line) && line[mark] == '.' {
		if mark + 1 < len(line) && line[mark + 1] == ' ' {
			return mark + 2
		}
	}
	return at
}

// ECMA-48, 8.3.117. Bold letters are yellow as well, as a terminal shows no others (Services 9.16).
@(private = "file")
style_text :: proc "contextless" (bold, code: bool) -> string {
	switch {
	case bold && code: return "\x1B[0;1;33m"
	case bold:         return "\x1B[0;1;33m"
	case code:         return "\x1B[0;36m"
	}
	return "\x1B[0m"
}

style_put :: proc "contextless" (bold := false, code := false) {
	if g_colors {
		utility.put(style_text(bold, code))
	}
}
