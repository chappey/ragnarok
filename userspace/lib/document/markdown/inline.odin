#+vet !unused-procedures
package markdown

import "lib:checksum"
import "lib:document/model"
import "lib:document/xhtml"
import "lib:encoding/xml"
import "lib:strings"
import "lib:text/utf8"

// What is in a paragraph, a heading or a cell: emphasis, code, links and references. CommonMark 0.31.2, 6

@(private)
paragraph_add :: proc "contextless" (m: ^Reader, line: string) {
	end := len(line)
	for end > 0 && strings.is_space(line[end - 1]) {
		end -= 1
	}
	if m.count > 0 {
		signs := 0
		for signs < m.count && m.paragraph[m.count - 1 - signs] == '\\' {
			signs += 1
		}
		if signs % 2 == 1 { // it ends the line, unless that is the last one. 6.7
			m.paragraph[m.count - 1] = '\n'
		}
		byte_add(m, ' ')
		m.marks[m.count - 1] = {.Line_End}
	}
	for i in 0 ..< end {
		byte_add(m, line[i])
	}
	if len(line) - end >= 2 { // 6.7
		byte_add(m, '\n')
	}
}

// When there is no more room, all but the last word goes on.
@(private)
byte_add :: proc "contextless" (m: ^Reader, c: u8) {
	if m.count == INLINE_BYTES {
		cut := INLINE_BYTES
		for cut > 0 && m.paragraph[cut - 1] != ' ' {
			cut -= 1
		}
		if cut == 0 { // one word. No character may be cut
			cut = INLINE_BYTES - 1
			for cut > INLINE_BYTES - 4 && m.paragraph[cut] & 0xC0 == 0x80 {
				cut -= 1
			}
		}
		m.count = cut
		inline_flush(m)
		m.count = copy(m.paragraph[:], m.paragraph[cut:])
	}
	m.paragraph[m.count] = c
	m.count += 1
}

// Adds the text to the document, whose block stays open.
@(private)
inline_flush :: proc "contextless" (m: ^Reader, base: model.Style = {}) {
	text := string(m.paragraph[:m.count])
	m.count = 0
	inline_mark(m, text, {.Raw_Html})
	auto: Auto_Link
	is_auto := false
	if m.hooks.link_next != nil {
		m.hooks.links_begin(text)
		auto, is_auto = m.hooks.link_next()
	}
	auto_from := -1 // in the document, once it has begun
	strong, emphasis, links := 0, 0, 0
	link_from, link_open := 0, 0 // in the document, and in the text
	for at := 0; at < len(text); {
		marks := m.marks[at]
		by := 1 if .On in marks else -1 if .Off in marks else 0
		strong += by if .Strong in marks else 0
		emphasis += by if .Emphasis in marks else 0
		if .Link in marks && by != 0 {
			links += by
			if links == 1 && by == 1 {
				link_from, link_open = m.d.count, at
			} else if links == 0 && text[at] == ']' {
				_, address := target_find(text[at + 1:])
				link_add(m.d, link_from, address, has_signs = true)
			} else if links == 0 { // <so>
				link_add(m.d, link_from, text[link_open + 1:at], has_signs = false)
			}
		}
		if .Break in marks || (text[at] == '\n' && .Hidden not_in marks) {
			model.break_put(m.d)
			at += 1
			continue
		}
		if .Hidden in marks {
			at += 1
			continue
		}
		if is_auto && at >= auto.first && auto_from < 0 {
			if at == auto.first && links == 0 && .Code not_in marks {
				auto_from = m.d.count
			} else {
				auto, is_auto = m.hooks.link_next()
			}
		}
		style := base
		style += {.Link} if auto_from >= 0 else {}
		style += {.Strong} if strong > 0 else {}
		style += {.Emphasis} if emphasis > 0 else {}
		style += {.Link} if links > 0 else {}
		style += {.Code} if .Code in marks else {}
		style += {.Line_End} if .Line_End in marks else {}
		model.char_put(m.d, xml.char_next(text, &at, .As_Is not_in marks), style)
		if auto_from >= 0 && at >= auto.end {
			count := m.d.link_count
			link_add(m.d, auto_from, auto.address, has_signs = false)
			if m.d.link_count > count && auto.target != 0 {
				m.d.links[count].target = auto.target
			}
			auto, is_auto = m.hooks.link_next()
			auto_from = -1
		}
	}
	for &marks in m.marks[:len(text)] {
		marks = {}
	}
}

// A link from there to the end of the document so far. In an address \ and references stand for other signs. 6.3
link_add :: proc "contextless" (d: ^model.Document, from: int, address: string, has_signs: bool) {
	if address == "" || d.link_count == len(d.links) || d.address_count + len(address) + 4 > len(d.addresses) {
		return
	}
	SIGN :: "│"
	first := from // behind what came with its first letter
	for first < d.count && (d.text[first] <= ' ' || xml.begins(string(d.text[first:d.count]), SIGN)) {
		first += 1 if d.text[first] <= ' ' else len(SIGN)
	}
	if first >= d.count {
		return
	}
	link := &d.links[d.link_count]
	link^ = {first = u32(first), end = u32(d.count), address = u32(d.address_count)}
	for at := 0; at < len(address); {
		if has_signs && address[at] == '\\' && at + 1 < len(address) && is_sign(address[at + 1]) {
			at += 1
		}
		bytes, count := utf8.encode_rune(xml.char_next(address, &at, has_signs))
		if d.address_count + count > len(d.addresses) {
			break
		}
		d.address_count += copy(d.addresses[d.address_count:], bytes[:count])
	}
	link.count = u32(d.address_count) - link.address
	if text := string(d.addresses[link.address:d.address_count]); xml.begins(text, "#") {
		link.target = max(checksum.fnv32a_fold(text[1:]), 1)
	}
	d.link_count += 1
}

// Links such as #first-steps lead to the heading "First steps", as on GitHub: blanks become -, and most signs are left out.
@(private)
links_resolve :: proc "contextless" (m: ^Reader) {
	d := m.d
	HEADINGS :: 4096 // our choice, as in the list of them
	places: [HEADINGS]struct {
		hash, at: u32,
	}
	count := 0
	for &block in d.blocks[:d.block_count] {
		if block.kind == .Heading && count < HEADINGS {
			places[count] = {heading_hash(d, block), block.first}
			count += 1
		}
		if m.hooks.anchor == nil || count == HEADINGS {
			continue
		}
		if hash := m.hooks.anchor(d, &block); hash != 0 {
			places[count] = {hash, block.first}
			count += 1
		}
	}
	for &link in d.links[:d.link_count] {
		wanted := link.target
		link.target = 0
		for place in places[:count if wanted != 0 else 0] {
			if place.hash == wanted {
				link.target = place.at + 1
				break
			}
		}
	}
}

@(private)
heading_hash :: proc "contextless" (d: ^model.Document, block: model.Block) -> u32 {
	name: [256]u8
	length := 0
	for c in d.text[block.first:block.end] {
		if length < len(name) && (!is_sign(c) || c == '-' || c == '_') {
			name[length] = '-' if c == ' ' else c
			length += 1
		}
	}
	return max(checksum.fnv32a_fold(string(name[:length])), 1)
}

// The block of the heading that a link such as #first-steps leads to
heading_find :: proc "contextless" (d: ^model.Document, name: string) -> (index: int, ok: bool) {
	wanted := max(checksum.fnv32a_fold(name), 1)
	for block, i in d.blocks[:d.block_count] {
		if block.kind == .Heading && heading_hash(d, block) == wanted {
			return i, true
		}
	}
	return
}

@(private)
hide :: proc "contextless" (m: ^Reader, from, end: int) {
	for &marks in m.marks[from:end] {
		marks = {.Hidden}
	}
}

@(private)
Bracket :: struct {
	at:       int,
	runs:     int, // how many there were in front of it
	is_image: bool,
	is_dead:  bool, // a link has no other link in it
}

// Finds out what each byte is: a letter, or a sign for something else. It leaves that in m.marks. The text has at most
// INLINE_BYTES. Where its lines end is there already, and in code those are spaces as any other.
inline_mark :: proc "contextless" (m: ^Reader, text: string, extensions: Extensions) {
	for &marks in m.marks[:len(text)] {
		marks &= {.Line_End}
	}
	run_count := 0
	brackets: [BRACKETS_MOST]Bracket
	bracket_count := 0
	no_ticks: [TICKS_MOST + 1]bool // no more runs of that length
	no_comment := false
	for at := 0; at < len(text); {
		rest := text[at:]
		length := 1
		switch rest[0] {
		case '\\':
			if len(rest) > 1 && is_sign(rest[1]) {
				m.marks[at], m.marks[at + 1] = {.Hidden}, {.As_Is}
				length = 2
			}
		case '`':
			for length < len(rest) && rest[length] == '`' {
				length += 1
			}
			if length <= TICKS_MOST && !no_ticks[length] {
				if end := ticks_find(text, at + length, length); end >= 0 {
					hide(m, at, at + length)
					for &marks in m.marks[at + length:end] {
						marks = {.Code, .As_Is}
					}
					hide(m, end, end + length)
					first, last := at + length, end - 1
					if last - first > 1 && text[first] == ' ' && text[last] == ' ' && !model.is_blank(text[first:end]) {
						hide(m, first, first + 1)
						hide(m, last, end)
					}
					length = end + length - at
				} else {
					no_ticks[length] = true
				}
			}
		case '<':
			if xml.begins(rest, "<!--") {
				if .Raw_Html not_in extensions {
					break
				}
				if end := xml.end_find(rest, 4, "-->", &no_comment); end > 0 {
					hide(m, at, at + end)
					length = end
				}
			} else if end, is_address := tag_find(rest); end > 0 && (is_address || .Raw_Html in extensions) {
				hide(m, at, at + end)
				if is_address {
					for &marks in m.marks[at + 1:at + end - 1] {
						marks = {.As_Is}
					}
					m.marks[at], m.marks[at + end - 1] = {.Hidden, .On, .Link}, {.Hidden, .Off, .Link}
				} else if element, _ := xhtml.element_find(rest[1:3]); element == .Break {
					m.marks[at] += {.Break}
				}
				length = end
			}
		case '[', '!':
			if rest[0] == '[' && .Wiki_Links in extensions {
				if l := wiki_link_read(rest); l.whole > 0 {
					hide(m, at, at + l.first)
					for &marks in m.marks[at + l.first:at + l.end] {
						marks = {.As_Is}
					}
					hide(m, at + l.end, at + l.whole)
					m.marks[at] += {.On, .Link, .Wiki_Link}
					m.marks[at + l.end] += {.Off, .Link, .Wiki_Link}
					length = l.whole
					break
				}
			}
			is_image := rest[0] == '!'
			if is_image && .Wiki_Links in extensions && wiki_link_read(rest[1:]).whole > 0 {
				hide(m, at, at + 1) // the link behind it leads to the picture
				break
			}
			if is_image && !xml.begins(rest, "![") {
				break
			}
			length = 2 if is_image else 1
			if bracket_count == BRACKETS_MOST {
				copy(brackets[:], brackets[1:])
				bracket_count -= 1
			}
			brackets[bracket_count] = {at = at, runs = run_count, is_image = is_image}
			bracket_count += 1
		case ']':
			if bracket_count == 0 {
				break
			}
			bracket_count -= 1
			one := brackets[bracket_count]
			if one.is_dead {
				break
			}
			if end, _ := target_find(rest[1:]); end > 0 {
				style := Marks{.Emphasis} if one.is_image else {.Link}
				hide(m, one.at, one.at + (2 if one.is_image else 1))
				hide(m, at, at + 1 + end)
				m.marks[one.at] += {.On} + style
				m.marks[at] += {.Off} + style
				length = 1 + end
				emphasis_match(m, m.runs[one.runs:run_count]) // none goes on behind the link
				run_count = one.runs
				for &outer in brackets[:bracket_count if !one.is_image else 0] {
					outer.is_dead ||= !outer.is_image
				}
			}
		case 'h', 'H':
			if .Bare_Addresses not_in extensions {
				break
			}
			if end := bare_address_end(text, at, bracket_count > 0); end > at {
				for &marks in m.marks[at:end] {
					marks = {.Bare_Address, .As_Is}
				}
				length = end - at
			}
		case '#':
			if .Tags not_in extensions {
				break
			}
			if end := tag_end(text, at); end > at {
				for &marks in m.marks[at:end] {
					marks = {.Tag}
				}
				length = end - at
			}
		case '*', '_', '~':
			if rest[0] == '~' && .Strikeout not_in extensions {
				break
			}
			for length < len(rest) && rest[length] == rest[0] {
				length += 1
			}
			if run_count < RUNS_MOST && (rest[0] != '~' || length <= 2) {
				m.runs[run_count] = run_make(text, at, length)
				run_count += 1
			}
		}
		at += length
	}
	emphasis_match(m, m.runs[:run_count])
}

is_sign :: proc "contextless" (c: u8) -> bool {
	return c > ' ' && c < 0x7F && !(c >= '0' && c <= '9') && !strings.is_letter(c)
}

// The next run of exactly that length, or -1. 6.1
ticks_find :: proc "contextless" (text: string, from, length: int) -> int {
	for at := from; at < len(text); {
		if text[at] != '`' {
			at += 1
			continue
		}
		first := at
		for at < len(text) && text[at] == '`' {
			at += 1
		}
		if at - first == length {
			return first
		}
	}
	return -1
}

// <https://a.b>, or a tag of HTML that is known: any other could be meant as text, like List<Item>. 6.5 and 6.6
@(private)
tag_find :: proc "contextless" (text: string) -> (end: int, is_address: bool) {
	spaces := false
	end = 1
	for ; end < min(len(text), TARGET_BYTES) && text[end] != '>'; end += 1 {
		if text[end] == '<' {
			return 0, false
		}
		spaces ||= strings.is_space(text[end])
	}
	if end == min(len(text), TARGET_BYTES) || end < 2 {
		return 0, false
	}
	inside := text[1:end]
	first := 1 if inside[0] == '/' else 0
	name := first
	loop: for ; name < len(inside) && !strings.is_space(inside[name]); name += 1 {
		switch inside[name] {
		case '+', '-', '.': // in the scheme of an address. 6.5
		case:
			if is_sign(inside[name]) {
				break loop
			}
		}
	}
	if name < len(inside) && inside[name] == ':' && name >= 2 && !spaces {
		return end + 1, true
	}
	if name == len(inside) || strings.is_space(inside[name]) || inside[name] == '/' {
		if _, known := xhtml.element_find(inside[first:name]); known {
			return end + 1, false
		}
	}
	return 0, false
}

// The end of (address "title") behind the text of a link, or 0, and the address. 6.3
target_find :: proc "contextless" (text: string) -> (end: int, address: string) {
	text := text
	text = text[:min(len(text), TARGET_BYTES)]
	if !xml.begins(text, "(") {
		return
	}
	spaces_skip :: proc "contextless" (text: string, from: int) -> int {
		at := from
		for at < len(text) && strings.is_space(text[at]) {
			at += 1
		}
		return at
	}
	at := spaces_skip(text, 1)
	first := at
	if at < len(text) && text[at] == '<' {
		for at += 1; at < len(text) && text[at] != '>'; at += 1 {
			switch text[at] {
			case '\\': at += 1
			case '<':  return 0, ""
			}
		}
		if at >= len(text) {
			return 0, ""
		}
		address = text[first + 1:at]
		at += 1
	} else {
		depth := 0
		loop: for ; at < len(text) && !strings.is_space(text[at]); at += 1 {
			switch text[at] {
			case '\\': at += 1
			case '(':  depth += 1
			case ')':
				if depth == 0 {
					break loop
				}
				depth -= 1
			}
		}
		address = text[first:min(at, len(text))]
	}
	behind := spaces_skip(text, at)
	if behind > at && behind < len(text) && (text[behind] == '"' || text[behind] == '\'' || text[behind] == '(') {
		quote := text[behind] if text[behind] != '(' else ')'
		at = behind + 1
		for at < len(text) && text[at] != quote {
			at += 2 if text[at] == '\\' else 1
		}
		behind = spaces_skip(text, at + 1)
	}
	return behind + 1 if behind < len(text) && text[behind] == ')' else 0, address
}

@(private)
Side :: enum u8 {
	Space,
	Sign,
	Letter,
}

@(private)
side_of :: proc "contextless" (c: rune) -> Side {
	switch c {
	case 0 ..= ' ', 0xA0, 0x2000 ..= 0x200A, 0x3000: return .Space
	case 0xA1 ..= 0xA9, 0xAB ..= 0xB1, 0xB4, 0xB6 ..= 0xB8, 0xBB, 0xBF, 0xD7, 0xF7, 0x2010 ..= 0x2BFF, 0x3001 ..= 0x3003: return .Sign
	}
	return .Sign if c < 0x80 && is_sign(u8(c)) else .Letter
}

// Whether a run can begin or end emphasis, by what is on its two sides. 6.2
@(private)
run_make :: proc "contextless" (text: string, at, length: int) -> Run {
	before, behind := Side.Space, Side.Space
	if at > 0 {
		first := at - 1
		for first > 0 && text[first] & 0xC0 == 0x80 {
			first -= 1
		}
		before = side_of(xml.char_next(text, &first))
	}
	if end := at + length; end < len(text) {
		behind = side_of(xml.char_next(text, &end))
	}
	left := behind != .Space && (behind == .Letter || before != .Letter)
	right := before != .Space && (before == .Letter || behind != .Letter)
	is_bar := text[at] == '_'
	return {
		at     = at,
		count  = length,
		length = length,
		sign   = text[at],
		opens  = left && (!is_bar || !right || before == .Sign),
		closes = right && (!is_bar || !left || behind == .Sign),
	}
}

// The appendix, "process emphasis". Pairs are marked at their two ends only.
@(private)
emphasis_match :: proc "contextless" (m: ^Reader, runs: []Run) {
	for &closer, i in runs {
		for closer.count > 0 && closer.closes {
			at := i - 1
			for ; at >= 0; at -= 1 {
				o := &runs[at]
				if o.count == 0 || !o.opens || o.sign != closer.sign {
					continue
				}
				if closer.sign == '~' {
					if o.length != closer.length {
						continue
					}
				} else if (o.closes || closer.opens) && (o.length + closer.length) % 3 == 0 && (o.length % 3 != 0 || closer.length % 3 != 0) {
					continue
				}
				break
			}
			if at < 0 {
				break
			}
			opener := &runs[at]
			used := 2 if min(opener.count, closer.count) >= 2 else 1
			style := Marks{.Strikeout} if closer.sign == '~' else {.Strong} if used == 2 else {.Emphasis}
			opener.count -= used
			hide(m, opener.at + opener.count, opener.at + opener.count + used)
			hide(m, closer.at, closer.at + used)
			m.marks[opener.at + opener.count] += {.On} + style
			m.marks[closer.at] += {.Off} + style
			closer.at += used
			closer.count -= used
			for &between in runs[at + 1:i] {
				between.count = 0
			}
		}
	}
}
