#+vet !unused-procedures
package markdown

import "lib:document/model"
import "lib:strings"

/*
What a format has beyond CommonMark is switched on one by one, as in pandoc, whose names are behind each
(https://pandoc.org/MANUAL.html). It has no tags.
*/
Extension :: enum u8 {
	Raw_Html, // raw_html: known tags and comments are not shown
	Strikeout, // strikeout: ~~so~~, and ~so~ as in GFM 0.29, 6.5
	Bare_Addresses, // autolink_bare_uris: https://so. GFM 0.29, 6.9
	Wiki_Links, // wikilinks_title_after_pipe: [[note#heading|shown]]
	Tags, // #so, as in Obsidian
}
Extensions :: bit_set[Extension; u8]

TAG_BYTES :: 48 // our choice: longer ones are none

// Where a tag ends that begins at `at`, or `at` if there is none: a # at the start of a word, and letters, digits, _, -
// or / behind it, but not only digits.
tag_end :: proc "contextless" (line: string, at: int) -> int {
	if at >= len(line) || line[at] != '#' || (at > 0 && !is_blank(line[at - 1])) {
		return at
	}
	end, has_letter := at + 1, false
	loop: for ; end < len(line); end += 1 {
		switch line[end] {
		case '0' ..= '9', '-', '/':
		case 'a' ..= 'z', 'A' ..= 'Z', '_', 0x80 ..= 0xFF: has_letter = true
		case: break loop
		}
	}
	return end if has_letter && end - at - 1 <= TAG_BYTES else at
}

// By places in the text that begins with its [[
Wiki_Link :: struct {
	first, end:         int, // what is shown
	target, target_end: int,
	whole:              int, // the end of all of it, or 0 if it is none
}

wiki_link_read :: proc "contextless" (text: string) -> (l: Wiki_Link) {
	text := text
	text = text[:min(len(text), TARGET_BYTES)]
	if len(text) < 2 || text[:2] != "[[" {
		return
	}
	bar := 0
	for at in 2 ..< len(text) - 1 {
		if text[at] == '|' && bar == 0 {
			bar = at
		}
		if text[at] != ']' || text[at + 1] != ']' {
			continue
		}
		l = {first = 2, end = at, target = 2, target_end = at, whole = at + 2}
		if bar > 0 {
			l.target_end = bar
			if bar + 1 < at {
				l.first = bar + 1
			} else {
				l.end = bar
			}
		}
		return l if !model.is_blank(text[2:l.target_end]) else {}
	}
	return
}

// Where a bare address ends that begins at `at`, or `at`. Signs at its end are not part of it. GFM 0.29, 6.9
@(private)
bare_address_end :: proc "contextless" (text: string, at: int, in_brackets: bool) -> int {
	rest := text[at:]
	begin := 8 if strings.starts_fold(rest, "https://") else 7 if strings.starts_fold(rest, "http://") else 0
	if begin == 0 {
		return at
	}
	if at > 0 {
		switch text[at - 1] {
		case ' ', '\t', '\n', '(', '*', '_', '~':
		case '[':
			if !in_brackets {
				return at
			}
		case: return at
		}
	}
	end := at + begin
	for end < len(text) && text[end] > ' ' && text[end] != '<' && !(in_brackets && text[end] == ']') {
		end += 1
	}
	for end > at + begin {
		switch text[end - 1] {
		case '.', ',', ':', ';', '!', '?', '"', '\'', ')', ']', '*', '_', '~':
			end -= 1
			continue
		}
		break
	}
	return end if end > at + begin else at
}

@(private)
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}
