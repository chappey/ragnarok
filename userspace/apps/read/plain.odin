package read

import "lib:encoding/xml"
import "lib:fmt"

// Plain text. An empty line ends a paragraph, and there is no more to know, so the rest are guesses.

// Our choice: a paragraph whose longest line is this wide was wrapped by a program or by hand.
WRAPPED_LEAST :: 50
WRAPPED_MOST  :: 85

plain_read :: proc "contextless" (b: ^Book, text: string) {
	b.next = {}
	b.keeps_spaces = true
	for at := 0; at < len(text) && !b.is_cut; {
		empty := 0
		for at < len(text) {
			end := line_end(text, at)
			if !is_blank(text[at:end]) {
				break
			}
			at = min(end + 1, len(text))
			empty += 1
		}
		gap_want(b, u8(min(empty, 2)))
		first := at
		widest, lines, has_columns := 0, 0, false
		for at < len(text) {
			end := line_end(text, at)
			if is_blank(text[at:end]) {
				break
			}
			widest = max(widest, columns_of(text[at:end]))
			has_columns ||= columns_seen(text[at:end])
			at = min(end + 1, len(text))
			lines += 1
		}
		paragraph := text[first:at]
		b.next.kind, b.next.level = .Paragraph, 0
		if lines == 1 && is_chapter(paragraph) {
			b.next.kind, b.next.level = .Heading, 1
		}
		paragraph_read(b, paragraph, 0 if has_columns || widest < WRAPPED_LEAST || widest > WRAPPED_MOST else widest)
		block_end(b)
	}
	b.keeps_spaces = false
}

// Lines are joined again where one ended only because the next word had no room. `widest` is 0 if none did.
@(private = "file")
paragraph_read :: proc "contextless" (b: ^Book, text: string, widest: int) {
	for at := 0; at < len(text); {
		end := line_end(text, at)
		line := text[at:end]
		for i := 0; i < len(line); {
			letter_put(b, xml.char_next(line, &i))
		}
		at = min(end + 1, len(text))
		word := at
		for word < len(text) && !xml.is_space(text[word]) {
			word += 1
		}
		if widest > 0 && word > at && columns_of(line) + 1 + columns_of(text[at:word]) > widest {
			letter_put(b, ' ')
		} else {
			break_put(b)
		}
	}
}

line_end :: proc "contextless" (text: string, from: int) -> int {
	at := from
	for at < len(text) && text[at] != '\n' {
		at += 1
	}
	return at
}

is_blank :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		if !xml.is_space(text[i]) {
			return false
		}
	}
	return true
}

@(private = "file")
columns_of :: proc "contextless" (text: string) -> (count: int) {
	for i in 0 ..< len(text) {
		count += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}

// A table, or a drawing
@(private = "file")
columns_seen :: proc "contextless" (line: string) -> bool {
	run, seen := 0, false
	for i in 0 ..< len(line) {
		if line[i] == '\t' || line[i] == '|' {
			return seen || line[i] == '|'
		}
		if !xml.is_space(line[i]) {
			if seen && run >= 3 {
				return true
			}
			run, seen = 0, true
		} else {
			run += 1
		}
	}
	return false
}

// "Chapter 4. The Ship", "PART II": the only headings that are looked for
@(private = "file")
is_chapter :: proc "contextless" (line: string) -> bool {
	@(static, rodata) WORDS := [?]string{"chapter ", "part ", "book ", "act "}
	first := 0
	for first < len(line) && xml.is_space(line[first]) {
		first += 1
	}
	line := line
	line = line[first:]
	if len(line) > 80 {
		return false
	}
	for word in WORDS {
		if len(line) <= len(word) || !fmt.equal_fold(line[:len(word)], word) {
			continue
		}
		digits, romans, at := 0, 0, len(word)
		for ; at < len(line); at += 1 {
			switch line[at] {
			case '0' ..= '9':                       digits += 1
			case 'I', 'V', 'X', 'L', 'C', 'D', 'M': romans += 1
			case:                                   return (digits > 0) != (romans > 0) && (xml.is_space(line[at]) || line[at] == '.' || line[at] == ':')
			}
		}
		return (digits > 0) != (romans > 0)
	}
	return false
}