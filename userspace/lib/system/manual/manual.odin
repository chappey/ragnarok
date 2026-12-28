#+vet !unused-procedures
/*
The documents in docs/ and their sections: which section a line begins, and which ones a text cites, as in
"Services 22.13". `doc` shows them, and `meta -- check` looks whether they are there. Services 90
*/
package manual

import "../../strconv"
import "../../strings"

// By name. Their files in docs/ have the same names in small letters, and .md behind them.
@(rodata)
documents := [?]string{"ABI", "Architecture", "Coding-Style", "Drivers", "Foundations", "Interfaces", "Program", "Security", "Services"}

// 22 or 22.13. The zero value is none.
Number :: struct {
	section, point: int, // no point: all of the section
}

// What a line begins, if it is a heading or a point with a number.
Mark :: struct {
	number: Number, // {} if the heading has none
	title:  string, // as it is written, with its code and all; a point may have none
	rest:   string, // what the same line says of it
	level:  int, // of a heading; 0 for a point
}

// A line such as `## 22 Utilities`, `### 2.1 Spawning`, `- **22.13 What a utility looks at:** ...` or `- **1.2** ...`
mark_read :: proc "contextless" (line: string) -> (m: Mark, ok: bool) {
	POINT :: "- **"
	if len(line) > len(POINT) && line[:len(POINT)] == POINT {
		text := line[len(POINT):]
		number, digits := number_read(text)
		if number.point == 0 || digits == len(text) {
			return
		}
		title := text[digits:]
		if title[0] == '*' && len(title) > 1 && title[1] == '*' {
			return {number = number, rest = title[2:]}, true
		}
		if title[0] != ' ' {
			return
		}
		title = title[1:]
		for i in 0 ..< len(title) - 1 {
			if title[i:i + 2] == "**" {
				m = {number = number, title = title[:i], rest = title[i + 2:]}
				if i > 0 && title[i - 1] == ':' {
					m.title = title[:i - 1]
				}
				return m, true
			}
		}
		return
	}
	for m.level < len(line) && line[m.level] == '#' {
		m.level += 1
	}
	if m.level == 0 || m.level > 6 || m.level == len(line) || line[m.level] != ' ' {
		return {}, false
	}
	m.title = line[m.level + 1:]
	if number, digits := number_read(m.title); digits > 0 && digits < len(m.title) && m.title[digits] == ' ' {
		m.number, m.title = number, m.title[digits + 1:]
	}
	return m, true
}

// The number that a text begins with, and how many characters it has. A point at the end is not part of it.
number_read :: proc "contextless" (text: string) -> (number: Number, count: int) {
	DIGITS_MOST :: 4
	section, digits := strconv.read_u64(text)
	if digits == 0 || digits > DIGITS_MOST || section == 0 {
		return
	}
	number.section, count = int(section), digits
	if count < len(text) && text[count] == '.' {
		point, more := strconv.read_u64(text[count + 1:])
		if more > 0 && more <= DIGITS_MOST && point > 0 {
			number.point = int(point)
			count += 1 + more
		}
	}
	return
}

OWN :: -1 // the document that the text is in

Citation :: struct {
	document: int, // in documents, or OWN
	number:   Number,
	from, to: int, // where it is in the text
}

// Goes through the citations of a text. In "Services 22.2, 22.5 and Security 3" there are three.
Reader :: struct {
	text:    string,
	has_own: bool, // it is from one of our documents, where (22.13) alone is a section of the same one
	at:      int,
	last:    int, // the document that a number alone belongs to, and 2 more; 0: none
}

next :: proc "contextless" (r: ^Reader) -> (c: Citation, ok: bool) {
	if r.last > 0 {
		if gap := joint(r.text[r.at:]); gap > 0 {
			if number, count := number_read(r.text[r.at + gap:]); count > 0 && ends(r.text[r.at + gap + count:], number) {
				c = {document = r.last - 2, number = number, from = r.at + gap, to = r.at + gap + count}
				r.at = c.to
				return c, true
			}
		}
		r.last = 0
	}
	for r.at < len(r.text) {
		at := r.at
		r.at += 1
		if r.has_own && r.text[at] == '(' {
			number, count := number_read(r.text[r.at:])
			if behind := r.text[r.at + count:]; number.point > 0 && (joint(behind) > 0 || behind != "" && behind[0] == ')') {
				c = {document = OWN, number = number, from = r.at, to = r.at + count}
				r.at, r.last = c.to, OWN + 2
				return c, true
			}
			continue
		}
		if r.text[at] < 'A' || r.text[at] > 'Z' || at > 0 && is_letter(r.text[at - 1]) {
			continue
		}
		rest := r.text[at:]
		for name, i in documents {
			if len(rest) <= len(name) || rest[len(name)] != ' ' || !strings.equal_fold(rest[:len(name)], name) {
				continue
			}
			number, count := number_read(rest[len(name) + 1:])
			if count == 0 {
				continue
			}
			c = {document = i, number = number, from = at, to = at + len(name) + 1 + count}
			r.at, r.last = c.to, i + 2
			return c, true
		}
	}
	return
}

// The document of a name in any case, with or without its ending.
document_find :: proc "contextless" (name: string) -> (index: int, ok: bool) {
	name := name
	if strings.ends_fold(name, ".md") {
		name = name[:len(name) - 3]
	}
	for d, i in documents {
		if strings.equal_fold(d, name) {
			return i, true
		}
	}
	return
}

// What stands between two numbers of the same document, or 0
@(private)
joint :: proc "contextless" (text: string) -> int {
	for word in ([?]string{", and ", ", ", " and ", " to ", " or ", "–"}) {
		if len(text) > len(word) && text[:len(word)] == word {
			return len(word)
		}
	}
	return 0
}

// Whether a number alone is a section, and not a count: "3.7, 512 bytes" cites only one.
@(private)
ends :: proc "contextless" (rest: string, number: Number) -> bool {
	if number.point > 0 || rest == "" {
		return true
	}
	switch rest[0] {
	case ' ', '-', '%': return false
	}
	return !is_letter(rest[0])
}

@(private)
is_letter :: proc "contextless" (c: u8) -> bool {
	return strings.lower(c) >= 'a' && strings.lower(c) <= 'z' || c == '_'
}
