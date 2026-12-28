package read

import "lib:document/bundle"
import "lib:encoding/xml"
import "lib:fmt"

/*
Markdown as in CommonMark 0.31.2, by its appendix "A parsing strategy": first the lines become blocks, then the text of
each block is looked through for emphasis, code and links. Tables and tasks are those of GitHub. Left out: references to links
that are defined elsewhere, and footnotes, which all stay as they are written. https://spec.commonmark.org/0.31.2/
*/

CONTAINERS_MOST :: 16 // our choice: lists and quotes within each other
INLINE_BYTES    :: 64 * 1024 // our choice: longer paragraphs are looked through in parts
RUNS_MOST       :: 1024 // our choice: * or _ in one part. The rest are only signs
BRACKETS_MOST   :: 32 // our choice
TARGET_BYTES    :: 1024 // our choice: of the address of a link, or a tag
TICKS_MOST      :: 32 // our choice

@(private = "file")
Container :: struct {
	is_quote: bool,
	sign:     u8, // of a list: - + * . or )
	indent:   int, // columns that belong to it, at the start of each line
	number:   u32,
	shape:    Block, // of what is in it
}

// What becomes of a byte
@(private = "file")
Marks :: bit_set[enum u16 {
	Hidden,
	On, // a style begins here
	Off,
	Strong,
	Emphasis,
	Link,
	Code,
	As_Is, // no reference begins here
	Break,
}; u16]

@(private = "file")
Run :: struct {
	at, count, length: int, // what is left of it, and what it was
	sign:              u8,
	opens, closes:     bool,
}

Markdown :: struct {
	b:            ^Book,
	text:         string,
	at:           int, // the next line
	stack:        [CONTAINERS_MOST]Container,
	depth:        int,
	paragraph:    [INLINE_BYTES]u8, // its lines, with a '\n' where one has to end
	marks:        [INLINE_BYTES]Marks,
	runs:         [RUNS_MOST]Run,
	count:        int,
	fence:        u8, // the sign of the block of code that is open, or 0
	fence_length: int,
	fence_indent: int,
	is_indented:  bool, // in a block of code without a fence
	is_table:     bool,
	no_comment:   bool, // no more of them end
}

markdown_read :: proc "contextless" (m: ^Markdown, b: ^Book, text: string) {
	m.b, m.text, m.at, m.depth, m.count = b, text, 0, 0, 0
	m.fence, m.is_indented, m.is_table, m.no_comment = 0, false, false, false
	shape_set(m)
	for m.at < len(text) && !b.is_cut {
		line_read(m)
	}
	leaf_end(m)
	b.next, b.keeps_spaces = {}, false
	names_settle(b)
}

// -- A line, from left to right --

@(private = "file")
Cursor :: struct {
	line:   string,
	at:     int,
	column: int,
	spare:  int, // columns of a tab that was only taken in part
}

@(private = "file")
indent_of :: proc "contextless" (c: ^Cursor) -> int {
	n, column := c.spare, c.column
	for at in c.at ..< len(c.line) {
		width := 1 if c.line[at] == ' ' else TAB_COLUMNS - column % TAB_COLUMNS if c.line[at] == '\t' else 0
		if width == 0 {
			break
		}
		n += width
		column += width
	}
	return n
}

@(private = "file")
indent_take :: proc "contextless" (c: ^Cursor, columns: int) {
	for left := columns; left > 0; {
		if c.spare > 0 {
			part := min(c.spare, left)
			c.spare -= part
			left -= part
			continue
		}
		if c.at == len(c.line) || (c.line[c.at] != ' ' && c.line[c.at] != '\t') {
			return
		}
		c.spare = 1 if c.line[c.at] == ' ' else TAB_COLUMNS - c.column % TAB_COLUMNS
		c.column += c.spare
		c.at += 1
	}
}

@(private = "file")
rest_of :: proc "contextless" (c: ^Cursor) -> string {
	at := c.at
	for at < len(c.line) && xml.is_space(c.line[at]) {
		at += 1
	}
	return c.line[at:]
}

// -- Blocks --

@(private = "file")
shape_set :: proc "contextless" (m: ^Markdown) {
	m.b.next = m.stack[m.depth - 1].shape if m.depth > 0 else {}
}

@(private = "file")
leaf_end :: proc "contextless" (m: ^Markdown) {
	if m.count > 0 {
		inline_flush(m)
	}
	block_end(m.b)
	if m.depth > 0 { // the number was for the first block
		m.stack[m.depth - 1].shape.number = m.b.next.number
	}
	if m.fence != 0 || m.is_table {
		gap_want(m.b, 1)
	}
	m.fence, m.is_indented, m.is_table = 0, false, false
	m.b.keeps_spaces = false
	shape_set(m)
}

@(private = "file")
container_push :: proc "contextless" (m: ^Markdown, c: Container) {
	m.stack[m.depth] = c
	m.stack[m.depth].shape = m.b.next
	shape := &m.stack[m.depth].shape
	if c.is_quote {
		quote_shape(shape)
	} else {
		item_shape(shape, c.number)
	}
	m.depth += 1
	shape_set(m)
}

@(private = "file")
line_read :: proc "contextless" (m: ^Markdown) {
	b := m.b
	end := line_end(m.text, m.at)
	c := Cursor{line = m.text[m.at:end]}
	m.at = min(end + 1, len(m.text))

	// The containers that go on
	matched := 0
	for matched < m.depth {
		one := &m.stack[matched]
		indent := indent_of(&c)
		if one.is_quote {
			if indent >= 4 || !xml.begins(rest_of(&c), ">") {
				break
			}
			sign_take(&c, 1)
		} else if indent >= one.indent {
			indent_take(&c, one.indent)
		} else if !is_blank(c.line[c.at:]) {
			break
		}
		matched += 1
	}
	if m.fence != 0 {
		if matched == m.depth {
			fence_read(m, &c)
			return
		}
		leaf_end(m)
	}

	// New ones
	is_new := false
	for m.depth < CONTAINERS_MOST || matched < m.depth {
		rest := rest_of(&c)
		if indent_of(&c) >= 4 || rest == "" {
			break
		}
		if rest[0] == '>' {
			containers_cut(m, matched)
			gap_want(b, 1)
			sign_take(&c, 1)
			container_push(m, {is_quote = true})
		} else {
			if is_thematic(rest) || (m.count > 0 && matched == m.depth && setext_level(rest) > 0) {
				break
			}
			sign, width, number := marker_read(rest)
			if width == 0 || (m.count > 0 && matched == m.depth && (len(rest) == width || (number != BULLET && number != 1))) {
				break
			}
			if matched < m.depth && !m.stack[matched].is_quote && m.stack[matched].sign == sign && number != BULLET {
				number = m.stack[matched].number + 1
			}
			before := indent_of(&c)
			containers_cut(m, matched)
			indent_take(&c, before)
			c.at += width
			c.column += width
			behind := indent_of(&c)
			if behind > 4 || is_blank(c.line[c.at:]) {
				behind = 1
			}
			indent_take(&c, behind)
			container_push(m, {sign = sign, indent = before + width + behind, number = number})
		}
		matched = m.depth
		is_new = true
	}

	rest := rest_of(&c)
	if rest == "" {
		if m.is_indented {
			letter_put(b, '\n')
			return
		}
		if m.count > 0 || m.is_table {
			leaf_end(m)
		}
		if !is_new {
			gap_want(b, 1)
		}
		return
	}
	indent := indent_of(&c)
	if is_new && indent < 4 && b.next.number == BULLET {
		if done, text := task_read(rest); text != "" {
			m.stack[m.depth - 1].shape.number = DONE if done else TASK
			shape_set(m)
			paragraph_add(m, text)
			return
		}
	}
	is_leaf := indent < 4 && leaf_starts(rest)
	if matched < m.depth && (m.count == 0 || is_leaf) { // else it goes on with the paragraph, though it lacks a sign
		containers_cut(m, matched)
	}
	if indent >= 4 && m.count == 0 {
		if m.is_table {
			leaf_end(m)
		}
		if !m.is_indented {
			block_end(b)
			b.next.kind, b.keeps_spaces, m.is_indented = .Code, true, true
		}
		indent_take(&c, 4)
		code_put(b, &c)
		return
	}
	if m.is_indented {
		leaf_end(m)
	}
	if m.count > 0 {
		if level := setext_level(rest); level > 0 && indent < 4 && matched == m.depth {
			gap_want(b, 1)
			b.next.kind, b.next.level = .Heading, level
			leaf_end(m)
			gap_want(b, 1)
			return
		}
	}
	if !is_leaf {
		if m.is_table {
			row_read(m, rest, {})
		} else if m.count == 0 && table_starts(m, rest) {
			gap_want(b, 1)
			m.is_table = true
			row_read(m, rest, {.Strong})
			m.at = min(line_end(m.text, m.at) + 1, len(m.text))
		} else {
			paragraph_add(m, rest)
		}
		return
	}
	leaf_end(m)
	switch {
	case heading_level(rest) > 0:
		level := heading_level(rest)
		gap_want(b, 1)
		b.next.kind, b.next.level = .Heading, u8(level)
		paragraph_add(m, heading_text(rest[level:]))
		leaf_end(m)
		gap_want(b, 1)
	case is_thematic(rest): rule_put(b)
	case fence_length(rest) > 0:
		gap_want(b, 1)
		m.fence, m.fence_length, m.fence_indent = rest[0], fence_length(rest), indent
		b.next.kind, b.keeps_spaces = .Code, true
	case: // a comment
		from := end - len(rest)
		if behind := xml.end_find(m.text[from:], 4, "-->", &m.no_comment); behind > 0 {
			m.at = from + behind
		} else {
			paragraph_add(m, rest)
		}
	}
}

// Moves behind a sign after some spaces, and one space behind that.
@(private = "file")
sign_take :: proc "contextless" (c: ^Cursor, width: int) {
	indent_take(c, indent_of(c))
	c.at += width
	c.column += width
	if indent_of(c) > 0 {
		indent_take(c, 1)
	}
}

@(private = "file")
containers_cut :: proc "contextless" (m: ^Markdown, depth: int) {
	leaf_end(m)
	m.depth = depth
	shape_set(m)
}

@(private = "file")
code_put :: proc "contextless" (b: ^Book, c: ^Cursor) {
	for _ in 0 ..< c.spare {
		letter_put(b, ' ')
	}
	for at := c.at; at < len(c.line); {
		letter_put(b, xml.char_next(c.line, &at))
	}
	letter_put(b, '\n')
}

@(private = "file")
fence_read :: proc "contextless" (m: ^Markdown, c: ^Cursor) {
	rest := rest_of(c)
	if indent_of(c) < 4 && len(rest) > 0 && rest[0] == m.fence {
		length := 0
		for length < len(rest) && rest[length] == m.fence {
			length += 1
		}
		if length >= m.fence_length && is_blank(rest[length:]) {
			leaf_end(m)
			return
		}
	}
	indent_take(c, m.fence_indent)
	code_put(m.b, c)
}

// Whether a line begins a block of its own, even right behind a paragraph
@(private = "file")
leaf_starts :: proc "contextless" (rest: string) -> bool {
	return heading_level(rest) > 0 || is_thematic(rest) || fence_length(rest) > 0 || xml.begins(rest, "<!--")
}

@(private = "file")
heading_level :: proc "contextless" (rest: string) -> int {
	level := 0
	for level < len(rest) && rest[level] == '#' {
		level += 1
	}
	return level if level <= 6 && (level == len(rest) || xml.is_space(rest[level])) else 0
}

// Without the # that can close it. 4.2
@(private = "file")
heading_text :: proc "contextless" (text: string) -> string {
	end := len(text)
	for end > 0 && xml.is_space(text[end - 1]) {
		end -= 1
	}
	signs := end
	for signs > 0 && text[signs - 1] == '#' {
		signs -= 1
	}
	return text[:signs] if signs == 0 || xml.is_space(text[signs - 1]) else text[:end]
}

@(private = "file")
setext_level :: proc "contextless" (rest: string) -> u8 {
	length := 0
	for length < len(rest) && rest[length] == rest[0] {
		length += 1
	}
	if length == 0 || (rest[0] != '=' && rest[0] != '-') || !is_blank(rest[length:]) {
		return 0
	}
	return 1 if rest[0] == '=' else 2
}

@(private = "file")
is_thematic :: proc "contextless" (rest: string) -> bool {
	count := 0
	for i in 0 ..< len(rest) {
		if rest[i] == rest[0] {
			count += 1
		} else if !xml.is_space(rest[i]) {
			return false
		}
	}
	return count >= 3 && (rest[0] == '-' || rest[0] == '*' || rest[0] == '_')
}

// 0 if it is none
@(private = "file")
fence_length :: proc "contextless" (rest: string) -> int {
	length := 0
	for length < len(rest) && rest[length] == rest[0] {
		length += 1
	}
	if length < 3 || (rest[0] != '`' && rest[0] != '~') {
		return 0
	}
	for i in length ..< len(rest) {
		if rest[0] == '`' && rest[i] == '`' {
			return 0
		}
	}
	return length
}

// What an item of a list begins with. 5.2
@(private = "file")
marker_read :: proc "contextless" (rest: string) -> (sign: u8, width: int, number: u32) {
	value, digits := fmt.read_u64(rest)
	if digits > 9 || digits == len(rest) {
		return
	}
	sign, number = rest[digits], u32(value)
	switch sign {
	case '.', ')':
		if digits == 0 {
			return 0, 0, 0
		}
	case '-', '+', '*':
		if digits > 0 {
			return 0, 0, 0
		}
		number = BULLET
	case: return 0, 0, 0
	}
	if digits + 1 < len(rest) && !xml.is_space(rest[digits + 1]) {
		return 0, 0, 0
	}
	return sign, digits + 1, number
}

// What stands behind [ ] or [x] in an item, or nothing. GitHub Flavored Markdown 0.29, 5.3
@(private = "file")
task_read :: proc "contextless" (rest: string) -> (done: bool, text: string) {
	if len(rest) < 5 || rest[0] != '[' || rest[2] != ']' || !xml.is_space(rest[3]) {
		return
	}
	switch rest[1] {
	case ' ':
	case 'x', 'X': done = true
	case:          return
	}
	text = rest[4:]
	for text != "" && xml.is_space(text[0]) {
		text = text[1:]
	}
	return
}

// -- Tables --

// The next line has to be one like |---|:-:|
@(private = "file")
table_starts :: proc "contextless" (m: ^Markdown, rest: string) -> bool {
	line := m.text[m.at:line_end(m.text, m.at)]
	dashes, bars := false, false
	for i in 0 ..< len(line) {
		switch line[i] {
		case '-':           dashes = true
		case '|':           bars = true
		case ' ', '\t', ':':
		case '>':
			if dashes || bars {
				return false
			}
		case: return false
		}
	}
	if !dashes || !bars {
		return false
	}
	for i in 0 ..< len(rest) {
		if rest[i] == '|' {
			return true
		}
	}
	return false
}

@(private = "file")
row_read :: proc "contextless" (m: ^Markdown, line: string, style: Style) {
	line := line
	for len(line) > 0 && xml.is_space(line[len(line) - 1]) {
		line = line[:len(line) - 1]
	}
	if xml.begins(line, "|") {
		line = line[1:]
	}
	if len(line) > 0 && line[len(line) - 1] == '|' && !(len(line) > 1 && line[len(line) - 2] == '\\') {
		line = line[:len(line) - 1]
	}
	m.b.next.kind = .Row
	for at := 0; ; at += 1 {
		if at < len(line) && line[at] != '|' {
			if line[at] == '\\' && at + 1 < len(line) && line[at + 1] == '|' {
				at += 1 // also in code
			}
			m.paragraph[m.count] = line[at]
			m.count += 1
			if m.count == INLINE_BYTES {
				inline_flush(m, style)
			}
			continue
		}
		inline_flush(m, style)
		if at >= len(line) {
			break
		}
		cell_end(m.b)
	}
	block_end(m.b)
	shape_set(m)
}

// -- What is in a paragraph --

@(private = "file")
paragraph_add :: proc "contextless" (m: ^Markdown, line: string) {
	end := len(line)
	for end > 0 && xml.is_space(line[end - 1]) {
		end -= 1
	}
	if m.count > 0 {
		byte_add(m, ' ')
	}
	for i in 0 ..< end {
		byte_add(m, line[i])
	}
	if len(line) - end >= 2 { // 6.7
		byte_add(m, '\n')
	} else if end > 0 && line[end - 1] == '\\' && m.count > 1 && m.paragraph[m.count - 2] != '\\' {
		m.paragraph[m.count - 1] = '\n'
	}
}

// When there is no more room, all but the last word goes on.
@(private = "file")
byte_add :: proc "contextless" (m: ^Markdown, c: u8) {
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

// Gives the text to the book, whose block stays open.
@(private = "file")
inline_flush :: proc "contextless" (m: ^Markdown, base: Style = {}) {
	text := string(m.paragraph[:m.count])
	m.count = 0
	inline_mark(m, text)
	cites := cites_reader(text)
	cited, is_cited := cites_next(&cites)
	cited_from := -1 // in the book, once it has begun
	strong, emphasis, links := 0, 0, 0
	link_from, link_open := 0, 0 // in the book, and in the text
	for at := 0; at < len(text); {
		marks := m.marks[at]
		by := 1 if .On in marks else -1 if .Off in marks else 0
		strong += by if .Strong in marks else 0
		emphasis += by if .Emphasis in marks else 0
		if .Link in marks && by != 0 {
			links += by
			if links == 1 && by == 1 {
				link_from, link_open = m.b.count, at
			} else if links == 0 && text[at] == ']' {
				_, address := target_find(text[at + 1:])
				link_make(m.b, link_from, address, has_signs = true)
			} else if links == 0 { // <so>
				link_make(m.b, link_from, text[link_open + 1:at], has_signs = false)
			}
		}
		if .Break in marks || (text[at] == '\n' && .Hidden not_in marks) {
			break_put(m.b)
			at += 1
			continue
		}
		if .Hidden in marks {
			at += 1
			continue
		}
		if is_cited && at >= cited.from && cited_from < 0 {
			if at == cited.from && links == 0 && .Code not_in marks {
				cited_from = m.b.count
			} else {
				cited, is_cited = cites_next(&cites)
			}
		}
		style := base
		style += {.Link} if cited_from >= 0 else {}
		style += {.Strong} if strong > 0 else {}
		style += {.Emphasis} if emphasis > 0 else {}
		style += {.Link} if links > 0 else {}
		style += {.Code} if .Code in marks else {}
		letter_put(m.b, xml.char_next(text, &at, .As_Is not_in marks), style)
		if cited_from >= 0 && at >= cited.to {
			cites_put(m.b, cited_from, cited)
			cited, is_cited = cites_next(&cites)
			cited_from = -1
		}
	}
}

// A link from there to the end of the book so far. In an address \ and references stand for other signs. 6.3
link_make :: proc "contextless" (b: ^Book, from: int, address: string, has_signs: bool) {
	if address == "" || b.link_count == len(b.links) || b.address_count + len(address) + 4 > len(b.addresses) {
		return
	}
	SIGN :: "│"
	first := from // behind what came with its first letter
	for first < b.count && (b.text[first] <= ' ' || xml.begins(string(b.text[first:b.count]), SIGN)) {
		first += 1 if b.text[first] <= ' ' else len(SIGN)
	}
	if first >= b.count {
		return
	}
	link := &b.links[b.link_count]
	link^ = {first = u32(first), end = u32(b.count), address = u32(b.address_count)}
	for at := 0; at < len(address); {
		if has_signs && address[at] == '\\' && at + 1 < len(address) && is_sign(address[at + 1]) {
			at += 1
		}
		bytes, count := fmt.utf8_put(xml.char_next(address, &at, has_signs))
		if b.address_count + count > len(b.addresses) {
			break
		}
		b.address_count += copy(b.addresses[b.address_count:], bytes[:count])
	}
	link.count = u32(b.address_count) - link.address
	if text := string(b.addresses[link.address:b.address_count]); xml.begins(text, "#") {
		link.target = max(bundle.name_hash(text[1:]), 1)
	}
	b.link_count += 1
}

// Links such as #first-steps lead to the heading "First steps", as on GitHub: blanks become -, and most signs are left out.
@(private = "file")
names_settle :: proc "contextless" (b: ^Book) {
	HEADINGS :: 4096 // our choice, as in the list of them
	places: [HEADINGS]struct {
		hash, at: u32,
	}
	count := 0
	for block in b.blocks[:b.block_count] {
		if block.kind == .Heading && count < HEADINGS {
			places[count] = {heading_hash(b, block), block.first}
			count += 1
		}
		block := block
		if number := section_of(b, &block); number != {} && count < HEADINGS {
			places[count] = {section_hash(number), block.first}
			count += 1
		}
	}
	for &link in b.links[:b.link_count] {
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

@(private = "file")
heading_hash :: proc "contextless" (b: ^Book, block: Block) -> u32 {
	name: [256]u8
	length := 0
	for c in b.text[block.first:block.end] {
		if length < len(name) && (!is_sign(c) || c == '-' || c == '_') {
			name[length] = '-' if c == ' ' else c
			length += 1
		}
	}
	return max(bundle.name_hash(string(name[:length])), 1)
}

// The start of the document if there is none with that name
heading_find :: proc "contextless" (b: ^Book, name: string) -> Place {
	wanted := max(bundle.name_hash(name), 1)
	for block, i in b.blocks[:b.block_count] {
		if block.kind == .Heading && heading_hash(b, block) == wanted {
			return {i, int(block.first), 0}
		}
	}
	return {}
}

@(private = "file")
hide :: proc "contextless" (m: ^Markdown, from, end: int) {
	for &marks in m.marks[from:end] {
		marks = {.Hidden}
	}
}

@(private = "file")
Bracket :: struct {
	at:       int,
	is_image: bool,
}

// Finds out what each byte is: a letter, or a sign for something else.
@(private = "file")
inline_mark :: proc "contextless" (m: ^Markdown, text: string) {
	for &marks in m.marks[:len(text)] {
		marks = {}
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
					length = end + length - at
				} else {
					no_ticks[length] = true
				}
			}
		case '<':
			if xml.begins(rest, "<!--") {
				if end := xml.end_find(rest, 4, "-->", &no_comment); end > 0 {
					hide(m, at, at + end)
					length = end
				}
			} else if end, is_address := tag_find(rest); end > 0 {
				hide(m, at, at + end)
				if is_address {
					for &marks in m.marks[at + 1:at + end - 1] {
						marks = {.As_Is}
					}
					m.marks[at], m.marks[at + end - 1] = {.Hidden, .On, .Link}, {.Hidden, .Off, .Link}
				} else if element, _ := element_find(rest[1:3]); element == .Break {
					m.marks[at] += {.Break}
				}
				length = end
			}
		case '[', '!':
			is_image := rest[0] == '!'
			if is_image && !xml.begins(rest, "![") {
				break
			}
			length = 2 if is_image else 1
			if bracket_count == BRACKETS_MOST {
				copy(brackets[:], brackets[1:])
				bracket_count -= 1
			}
			brackets[bracket_count] = {at, is_image}
			bracket_count += 1
		case ']':
			if bracket_count == 0 {
				break
			}
			bracket_count -= 1
			one := brackets[bracket_count]
			if end, _ := target_find(rest[1:]); end > 0 {
				style := Marks{.Emphasis} if one.is_image else {.Link}
				hide(m, one.at, one.at + (2 if one.is_image else 1))
				hide(m, at, at + 1 + end)
				m.marks[one.at] += {.On} + style
				m.marks[at] += {.Off} + style
				length = 1 + end
			}
		case '*', '_':
			for length < len(rest) && rest[length] == rest[0] {
				length += 1
			}
			if run_count < RUNS_MOST {
				m.runs[run_count] = run_make(text, at, length)
				run_count += 1
			}
		}
		at += length
	}
	emphasis_match(m, m.runs[:run_count])
}

@(private = "file")
is_sign :: proc "contextless" (c: u8) -> bool {
	return c > ' ' && c < 0x7F && !(c >= '0' && c <= '9') && !(fmt.lower(c) >= 'a' && fmt.lower(c) <= 'z')
}

// The next run of exactly that length, or -1. 6.1
@(private = "file")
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
@(private = "file")
tag_find :: proc "contextless" (text: string) -> (end: int, is_address: bool) {
	spaces := false
	end = 1
	for ; end < min(len(text), TARGET_BYTES) && text[end] != '>'; end += 1 {
		if text[end] == '<' {
			return 0, false
		}
		spaces ||= xml.is_space(text[end])
	}
	if end == min(len(text), TARGET_BYTES) || end < 2 {
		return 0, false
	}
	inside := text[1:end]
	first := 1 if inside[0] == '/' else 0
	name := first
	for name < len(inside) && (is_sign(inside[name]) == false) && !xml.is_space(inside[name]) {
		name += 1
	}
	if name < len(inside) && inside[name] == ':' && name >= 2 && !spaces {
		return end + 1, true
	}
	if name == len(inside) || xml.is_space(inside[name]) || inside[name] == '/' {
		if _, known := element_find(inside[first:name]); known {
			return end + 1, false
		}
	}
	return 0, false
}

// The end of (address "title") behind the text of a link, or 0, and the address. 6.3
@(private = "file")
target_find :: proc "contextless" (text: string) -> (end: int, address: string) {
	text := text
	text = text[:min(len(text), TARGET_BYTES)]
	if !xml.begins(text, "(") {
		return
	}
	spaces_skip :: proc "contextless" (text: string, from: int) -> int {
		at := from
		for at < len(text) && xml.is_space(text[at]) {
			at += 1
		}
		return at
	}
	at := spaces_skip(text, 1)
	first := at
	if at < len(text) && text[at] == '<' {
		for at < len(text) && text[at] != '>' {
			at += 1
		}
		address = text[first + 1:at]
		at += 1
	} else {
		depth := 0
		loop: for ; at < len(text) && !xml.is_space(text[at]); at += 1 {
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

@(private = "file")
Side :: enum u8 {
	Space,
	Sign,
	Letter,
}

@(private = "file")
side_of :: proc "contextless" (c: rune) -> Side {
	switch c {
	case 0 ..= ' ', 0xA0, 0x2000 ..= 0x200A, 0x3000: return .Space
	case 0xA1 ..= 0xA9, 0xAB ..= 0xB1, 0xB4, 0xB6 ..= 0xB8, 0xBB, 0xBF, 0xD7, 0xF7, 0x2010 ..= 0x2BFF, 0x3001 ..= 0x3003: return .Sign
	}
	return .Sign if c < 0x80 && is_sign(u8(c)) else .Letter
}

// Whether a run can begin or end emphasis, by what is on its two sides. 6.2
@(private = "file")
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
@(private = "file")
emphasis_match :: proc "contextless" (m: ^Markdown, runs: []Run) {
	for &closer, i in runs {
		for closer.count > 0 && closer.closes {
			at := i - 1
			for ; at >= 0; at -= 1 {
				o := &runs[at]
				if o.count == 0 || !o.opens || o.sign != closer.sign {
					continue
				}
				if (o.closes || closer.opens) && (o.length + closer.length) % 3 == 0 && (o.length % 3 != 0 || closer.length % 3 != 0) {
					continue
				}
				break
			}
			if at < 0 {
				break
			}
			opener := &runs[at]
			used := 2 if min(opener.count, closer.count) >= 2 else 1
			style := Marks{.Strong} if used == 2 else {.Emphasis}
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