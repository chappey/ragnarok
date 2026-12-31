#+vet !unused-procedures
package markdown

import "lib:document/model"
import "lib:encoding/xml"
import "lib:strconv"
import "lib:strings"

/*
Reads Markdown: CommonMark 0.31.2 (https://spec.commonmark.org/0.31.2/), by its appendix "A parsing strategy", with the
tables and task lists of GFM (https://github.github.com/gfm/). Link reference definitions and footnotes are not supported.

  markdown.odin    blocks
  inline.odin      what is in a paragraph
  extensions.odin  what is not in CommonMark
*/
// [spec:commonmark]

CONTAINERS_MOST :: 16 // our choice: lists and quotes within each other
INLINE_BYTES    :: 64 * 1024 // our choice: longer paragraphs are looked through in parts
RUNS_MOST       :: 1024 // our choice: * or _ in one part. The rest are only signs
BRACKETS_MOST   :: 32 // our choice
TARGET_BYTES    :: 1024 // our choice: of the address of a link, or a tag
TICKS_MOST      :: 32 // our choice

@(private)
Container :: struct {
	is_quote: bool,
	sign:     u8, // of a list: - + * . or )
	indent:   int, // columns that belong to it, at the start of each line
	number:   u32,
	shape:    model.Block, // of what is in it
}

// What becomes of a byte
Marks :: bit_set[enum u16 {
	Hidden, // it is only a sign
	On, // a style begins here
	Off,
	Strong,
	Emphasis,
	Link,
	Code,
	As_Is, // no reference begins here
	Break,
	Strikeout,
	Wiki_Link, // beside Link
	Bare_Address, // all of it, as for Tag. Neither counts inside of a link
	Tag,
	Line_End, // a space between two lines of a paragraph
}; u16]

@(private)
Run :: struct {
	at, count, length: int, // what is left of it, and what it was
	sign:              u8,
	opens, closes:     bool,
}

Reader :: struct {
	d:            ^model.Document,
	hooks:        Hooks,
	text:         string,
	at:           int, // the next line
	stack:        [CONTAINERS_MOST]Container,
	depth:        int,
	paragraph:    [INLINE_BYTES]u8, // its lines, with a '\n' where one has to end
	marks:        [INLINE_BYTES]Marks, // empty but for Line_End, until all of the paragraph is there
	runs:         [RUNS_MOST]Run,
	count:        int,
	fence:        u8, // the sign of the block of code that is open, or 0
	fence_length: int,
	fence_indent: int,
	is_indented:  bool, // in a block of code without a fence
	is_table:     bool,
	no_comment:   bool, // no more of them end
}

// A place in a text that becomes a link, though it is not written as one.
Auto_Link :: struct {
	first, end: int, // in the text
	address:    string, // valid until the next call
	target:     u32, // the anchor of a block that it leads to, or 0
}

// Lets the caller link its own kind of references. Both calls for links go through one text from left to right.
Hooks :: struct {
	links_begin: proc "contextless" (text: string),
	link_next:   proc "contextless" () -> (link: Auto_Link, ok: bool),
	anchor:      proc "contextless" (d: ^model.Document, block: ^model.Block) -> u32, // 0: it has none
}

read :: proc "contextless" (m: ^Reader, d: ^model.Document, text: string, hooks := Hooks{}) {
	m.d, m.hooks, m.text, m.at, m.depth, m.count = d, hooks, text, 0, 0, 0
	m.fence, m.is_indented, m.is_table, m.no_comment = 0, false, false, false
	shape_set(m)
	for m.at < len(text) && !d.is_cut {
		line_read(m)
	}
	leaf_end(m)
	d.next, d.keeps_spaces = {}, false
	links_resolve(m)
}

// -- A line, from left to right --

@(private)
Cursor :: struct {
	line:   string,
	at:     int,
	column: int,
	spare:  int, // columns of a tab that was only taken in part
}

@(private)
indent_of :: proc "contextless" (c: ^Cursor) -> int {
	n, column := c.spare, c.column
	for at in c.at ..< len(c.line) {
		width := 1 if c.line[at] == ' ' else model.TAB_COLUMNS - column % model.TAB_COLUMNS if c.line[at] == '\t' else 0
		if width == 0 {
			break
		}
		n += width
		column += width
	}
	return n
}

@(private)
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
		c.spare = 1 if c.line[c.at] == ' ' else model.TAB_COLUMNS - c.column % model.TAB_COLUMNS
		c.column += c.spare
		c.at += 1
	}
}

@(private)
rest_of :: proc "contextless" (c: ^Cursor) -> string {
	at := c.at
	for at < len(c.line) && strings.is_space(c.line[at]) {
		at += 1
	}
	return c.line[at:]
}

// -- Blocks --

@(private)
shape_set :: proc "contextless" (m: ^Reader) {
	m.d.next = m.stack[m.depth - 1].shape if m.depth > 0 else {}
}

@(private)
leaf_end :: proc "contextless" (m: ^Reader) {
	if m.count > 0 {
		inline_flush(m)
	}
	model.block_end(m.d)
	if m.depth > 0 { // the number was for the first block
		m.stack[m.depth - 1].shape.number = m.d.next.number
	}
	if m.fence != 0 || m.is_table {
		model.gap_want(m.d, 1)
	}
	m.fence, m.is_indented, m.is_table = 0, false, false
	m.d.keeps_spaces = false
	shape_set(m)
}

@(private)
container_push :: proc "contextless" (m: ^Reader, c: Container) {
	m.stack[m.depth] = c
	m.stack[m.depth].shape = m.d.next
	shape := &m.stack[m.depth].shape
	if c.is_quote {
		model.quote_indent(shape)
	} else {
		model.item_indent(shape, c.number)
	}
	m.depth += 1
	shape_set(m)
}

@(private)
line_read :: proc "contextless" (m: ^Reader) {
	d := m.d
	end := model.line_end(m.text, m.at)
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
		} else if !model.is_blank(c.line[c.at:]) {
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
			model.gap_want(d, 1)
			sign_take(&c, 1)
			container_push(m, {is_quote = true})
		} else {
			if is_thematic(rest) || (m.count > 0 && matched == m.depth && setext_level(rest) > 0) {
				break
			}
			sign, width, number := marker_read(rest)
			if width == 0 || (m.count > 0 && matched == m.depth && (len(rest) == width || (number != model.BULLET && number != 1))) {
				break
			}
			if matched < m.depth && !m.stack[matched].is_quote && m.stack[matched].sign == sign && number != model.BULLET {
				number = m.stack[matched].number + 1
			}
			before := indent_of(&c)
			containers_cut(m, matched)
			indent_take(&c, before)
			c.at += width
			c.column += width
			behind := indent_of(&c)
			if behind > 4 || model.is_blank(c.line[c.at:]) {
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
			model.char_put(d, '\n')
			return
		}
		if m.count > 0 || m.is_table {
			leaf_end(m)
		}
		if !is_new {
			model.gap_want(d, 1)
		}
		return
	}
	indent := indent_of(&c)
	if is_new && indent < 4 && d.next.number == model.BULLET {
		if done, width := task_read(rest); width > 0 && !model.is_blank(rest[width:]) {
			m.stack[m.depth - 1].shape.number = model.DONE if done else model.TASK
			shape_set(m)
			for strings.is_space(rest[width]) {
				width += 1
			}
			paragraph_add(m, rest[width:])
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
			model.block_end(d)
			d.next.kind, d.keeps_spaces, m.is_indented = .Code, true, true
		}
		indent_take(&c, 4)
		code_put(d, &c)
		return
	}
	if m.is_indented {
		leaf_end(m)
	}
	if m.count > 0 {
		if level := setext_level(rest); level > 0 && indent < 4 && matched == m.depth {
			model.gap_want(d, 1)
			d.next.kind, d.next.level = .Heading, level
			leaf_end(m)
			model.gap_want(d, 1)
			return
		}
	}
	if !is_leaf {
		if m.is_table {
			row_read(m, rest, {})
		} else if m.count == 0 && table_starts(m, rest) {
			model.gap_want(d, 1)
			m.is_table = true
			row_read(m, rest, {.Strong})
			m.at = min(model.line_end(m.text, m.at) + 1, len(m.text))
		} else {
			paragraph_add(m, rest)
		}
		return
	}
	leaf_end(m)
	switch {
	case heading_level(rest) > 0:
		level := heading_level(rest)
		model.gap_want(d, 1)
		d.next.kind, d.next.level = .Heading, u8(level)
		paragraph_add(m, heading_text(rest[level:]))
		leaf_end(m)
		model.gap_want(d, 1)
	case is_thematic(rest): model.rule_put(d)
	case fence_length(rest) > 0:
		model.gap_want(d, 1)
		m.fence, m.fence_length, m.fence_indent = rest[0], fence_length(rest), indent
		d.next.kind, d.keeps_spaces = .Code, true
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
@(private)
sign_take :: proc "contextless" (c: ^Cursor, width: int) {
	indent_take(c, indent_of(c))
	c.at += width
	c.column += width
	if indent_of(c) > 0 {
		indent_take(c, 1)
	}
}

@(private)
containers_cut :: proc "contextless" (m: ^Reader, depth: int) {
	leaf_end(m)
	m.depth = depth
	shape_set(m)
}

@(private)
code_put :: proc "contextless" (d: ^model.Document, c: ^Cursor) {
	for _ in 0 ..< c.spare {
		model.char_put(d, ' ')
	}
	for at := c.at; at < len(c.line); {
		model.char_put(d, xml.char_next(c.line, &at))
	}
	model.char_put(d, '\n')
}

@(private)
fence_read :: proc "contextless" (m: ^Reader, c: ^Cursor) {
	rest := rest_of(c)
	if indent_of(c) < 4 && len(rest) > 0 && rest[0] == m.fence {
		length := 0
		for length < len(rest) && rest[length] == m.fence {
			length += 1
		}
		if length >= m.fence_length && model.is_blank(rest[length:]) {
			leaf_end(m)
			return
		}
	}
	indent_take(c, m.fence_indent)
	code_put(m.d, c)
}

// Whether a line begins a block of its own, even right behind a paragraph
@(private)
leaf_starts :: proc "contextless" (rest: string) -> bool {
	return heading_level(rest) > 0 || is_thematic(rest) || fence_length(rest) > 0 || xml.begins(rest, "<!--")
}

heading_level :: proc "contextless" (rest: string) -> int {
	level := 0
	for level < len(rest) && rest[level] == '#' {
		level += 1
	}
	return level if level <= 6 && (level == len(rest) || strings.is_space(rest[level])) else 0
}

// Without the # that can close it. 4.2
heading_text :: proc "contextless" (text: string) -> string {
	end := len(text)
	for end > 0 && strings.is_space(text[end - 1]) {
		end -= 1
	}
	signs := end
	for signs > 0 && text[signs - 1] == '#' {
		signs -= 1
	}
	return text[:signs] if signs == 0 || strings.is_space(text[signs - 1]) else text[:end]
}

@(private)
setext_level :: proc "contextless" (rest: string) -> u8 {
	length := 0
	for length < len(rest) && rest[length] == rest[0] {
		length += 1
	}
	if length == 0 || (rest[0] != '=' && rest[0] != '-') || !model.is_blank(rest[length:]) {
		return 0
	}
	return 1 if rest[0] == '=' else 2
}

is_thematic :: proc "contextless" (rest: string) -> bool {
	count := 0
	for i in 0 ..< len(rest) {
		if rest[i] == rest[0] {
			count += 1
		} else if !strings.is_space(rest[i]) {
			return false
		}
	}
	return count >= 3 && (rest[0] == '-' || rest[0] == '*' || rest[0] == '_')
}

// 0 if it is none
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
marker_read :: proc "contextless" (rest: string) -> (sign: u8, width: int, number: u32) {
	value, digits := strconv.read_u64(rest)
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
		number = model.BULLET
	case: return 0, 0, 0
	}
	if digits + 1 < len(rest) && !strings.is_space(rest[digits + 1]) {
		return 0, 0, 0
	}
	return sign, digits + 1, number
}

// The width of [ ] or [x] at the start of an item, or 0. GitHub Flavored Markdown 0.29, 5.3
task_read :: proc "contextless" (rest: string) -> (done: bool, width: int) {
	if len(rest) < 3 || rest[0] != '[' || rest[2] != ']' || (len(rest) > 3 && !strings.is_space(rest[3])) {
		return
	}
	switch rest[1] {
	case ' ':      return false, 3
	case 'x', 'X': return true, 3
	}
	return
}

// -- Tables --

// The next line has to be one like |---|:-:|
@(private)
table_starts :: proc "contextless" (m: ^Reader, rest: string) -> bool {
	line := m.text[m.at:model.line_end(m.text, m.at)]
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

@(private)
row_read :: proc "contextless" (m: ^Reader, line: string, style: model.Style) {
	line := line
	for len(line) > 0 && strings.is_space(line[len(line) - 1]) {
		line = line[:len(line) - 1]
	}
	if xml.begins(line, "|") {
		line = line[1:]
	}
	if len(line) > 0 && line[len(line) - 1] == '|' && !(len(line) > 1 && line[len(line) - 2] == '\\') {
		line = line[:len(line) - 1]
	}
	m.d.next.kind = .Row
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
		model.cell_end(m.d)
	}
	model.block_end(m.d)
	shape_set(m)
}
