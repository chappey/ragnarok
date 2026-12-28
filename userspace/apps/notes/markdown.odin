package notes

import "lib:document/markdown"

/*
A note as it is meant to look: what becomes of each of its bytes, and the rows that those make. Nothing is copied, so
every place on the sheet is one in the text. lib:document/markdown says what the signs mean. As in text.odin each line is
looked at alone, and stays one: a line break in the file is one on the sheet.
*/

EXTENSIONS :: markdown.Extensions{.Strikeout, .Bare_Addresses, .Wiki_Links, .Tags}
LINKS_MOST :: 4096 // our choice: of a note. The rest are only text

// What becomes of a byte
Look :: enum u8 {
	Hidden, // it is only a sign
	Strong,
	Emphasis,
	Code,
	Struck,
	Link,
	Tag,
}

Looks :: bit_set[Look; u8]

Link_Kind :: enum u8 {
	Note, // [[so]]: the name of a note, and maybe a heading in it
	Address, // [so](there)
}

// By places in the text
Link :: struct {
	from, to:           u32, // what is shown
	target, target_end: u32,
	kind:               Link_Kind,
}

// How a row looks. The height is up to the window.
Shape :: enum u8 {
	Text,
	Title, // a heading of the first level
	Heading, // and of the second one
	Gap, // an empty line
	Rule, // a line across
	Code,
}

Sheet_Row :: struct {
	start, end: u32,
	line:       u32,
	shape:      Shape,
	is_first:   bool, // of its line, so it has the mark
}

// Every row has a byte of its own, as in Page.
Sheet :: struct {
	looks:      [NOTE_BYTES]Looks,
	rows:       []Sheet_Row, // see table_fit
	row_count:  int,
	links:      [LINKS_MOST]Link, // in the order of the text
	link_count: int,
}

@(private = "file")
g_reader: markdown.Reader

// -- Tags --

// The next tag of a line from `at` on, without its #. Those in code do not count.
tag_next :: proc "contextless" (line: string, at: ^int) -> (tag: string, ok: bool) {
	for at^ < len(line) {
		start := at^
		switch line[start] {
		case '`':
			for at^ < len(line) && line[at^] == '`' {
				at^ += 1
			}
			if end := markdown.ticks_find(line, at^, at^ - start); end >= 0 {
				at^ += end - start
			}
		case '\\': at^ = start + 2
		case '#':
			if end := markdown.tag_end(line, start); end > start {
				at^ = end
				return line[start + 1:end], true
			}
			at^ = start + 1
		case: at^ = start + 1
		}
	}
	return
}

// -- One line --

@(private = "file")
link_add :: proc "contextless" (s: ^Sheet, l: Link) {
	if s.link_count < len(s.links) && l.from < l.to {
		s.links[s.link_count] = l
		s.link_count += 1
	}
}

// Says how text[from:to], a line without its mark, is to look.
line_look :: proc "contextless" (s: ^Sheet, text: string, from, to: int) {
	for at := from; at < to; {
		end := min(to, at + markdown.INLINE_BYTES)
		for i := end; i < to && i > end - 4; i -= 1 { // no character is cut
			if text[i] & 0xC0 != 0x80 {
				end = i
				break
			}
		}
		part_look(s, text, at, end)
		at = end
	}
}

@(private = "file")
part_look :: proc "contextless" (s: ^Sheet, text: string, from, to: int) {
	markdown.inline_mark(&g_reader, text[from:to], EXTENSIONS)
	strong, emphasis, struck, links := 0, 0, 0, 0
	link: Link
	bare_from := -1
	for marks, i in g_reader.marks[:to - from] {
		at := from + i
		by := 1 if .On in marks else -1 if .Off in marks else 0
		// A picture is a link to it. Its ends are ![ and ], where emphasis has signs of its own.
		is_link := .Link in marks || (.Emphasis in marks && by != 0 && (text[at] == '!' || text[at] == ']'))
		strong += by if .Strong in marks else 0
		emphasis += by if .Emphasis in marks && !is_link else 0
		struck += by if .Strikeout in marks else 0
		if is_link {
			links += by
			if by == 1 && links == 1 {
				link = link_begin(text[:to], at, marks)
			} else if links == 0 {
				link_end(&link, text[:to], at)
				link_add(s, link)
			}
		}
		is_bare := .Bare_Address in marks && links == 0
		if is_bare && bare_from < 0 {
			bare_from = at
		} else if !is_bare && bare_from >= 0 {
			link_add(s, {u32(bare_from), u32(at), u32(bare_from), u32(at), .Address})
			bare_from = -1
		}
		looks: Looks
		looks += {.Hidden} if .Hidden in marks else {}
		looks += {.Strong} if strong > 0 else {}
		looks += {.Emphasis} if emphasis > 0 else {}
		looks += {.Struck} if struck > 0 else {}
		looks += {.Code} if .Code in marks else {}
		looks += {.Link} if links > 0 || is_bare else {}
		looks += {.Tag} if .Tag in marks && links == 0 else {}
		s.looks[at] = looks
	}
	if bare_from >= 0 {
		link_add(s, {u32(bare_from), u32(to), u32(bare_from), u32(to), .Address})
	}
}

@(private = "file")
link_begin :: proc "contextless" (text: string, at: int, marks: markdown.Marks) -> (l: Link) {
	if .Wiki_Link in marks {
		w := markdown.wiki_link_read(text[at:])
		return {u32(at + w.first), u32(at + w.end), u32(at + w.target), u32(at + w.target_end), .Note}
	}
	return {from = u32(at + (2 if text[at] == '!' else 1)), kind = .Address}
}

@(private = "file")
link_end :: proc "contextless" (l: ^Link, text: string, at: int) {
	if l.kind == .Note {
		return
	}
	l.to = u32(at)
	if text[at] == '>' {
		l.target, l.target_end = l.from, l.to
		return
	}
	_, address := markdown.target_find(text[at + 1:])
	l.target = u32(uintptr(raw_data(address)) - uintptr(raw_data(text)))
	l.target_end = l.target + u32(len(address))
}

// -- All of it --

// As row_end in text.odin, but what is hidden takes no room.
@(private = "file")
sheet_row_end :: proc "contextless" (s: ^Sheet, text: string, at, to, width: int) -> int {
	i, column, broken := at, 0, at
	for i < to {
		c, bytes := character(text[i:to])
		if .Hidden in s.looks[i] {
			i += bytes
			continue
		}
		column = column_after(column, c)
		if column > width && i > at {
			if is_blank(text[i]) {
				return blanks_skip(text[:to], i)
			}
			return broken if broken > at else i
		}
		i += bytes
		if is_blank(text[i - 1]) {
			broken = i
		}
	}
	return i
}

// The rows of a text that `p` was made of. `widths` are the columns that there are for the rows of each shape.
sheet_make :: proc "contextless" (s: ^Sheet, p: ^Page, text: string, widths: [Shape]int) {
	s.row_count, s.link_count = 0, 0
	table_fit(&s.rows, 0)
	fence: Fence
	for &line, index in p.lines[:p.line_count] {
		start, end := int(line.start), int(line.end)
		was_open := fence.count > 0
		line_parse(text[start:end], &fence)
		if was_open != (fence.count > 0) { // a fence itself is not to be seen
			continue
		}
		row := Sheet_Row{start = u32(end), end = u32(end), line = u32(index), is_first = true}
		at := int(line.content)
		switch {
		case line.kind == .Code:
			row.shape, at = .Code, start
			for &look in s.looks[start:end] {
				look = {}
			}
		case blanks_skip(text[start:end], 0) == end - start:                          row.shape = .Gap
		case (line.kind == .Text || line.kind == .Item) && markdown.is_thematic(text[start:end][blanks_skip(text[start:end], 0):]): row.shape = .Rule
		case line.kind == .Heading:
			switch line.column {
			case 2: row.shape = .Title
			case 3: row.shape = .Heading
			}
			// A run of # at the end is not of the heading. 4.2
			end = at + len(markdown.heading_text(text[at:end]))
		}
		if row.shape == .Gap || row.shape == .Rule {
			table_fit(&s.rows, s.row_count)
			s.rows[s.row_count] = row
			s.row_count += 1
			continue
		}
		if row.shape != .Code {
			line_look(s, text, at, end)
		}
		width := widths[row.shape]
		if line.kind != .Heading && row.shape != .Code {
			width -= min(int(line.indent), width / 2) + int(line.column)
		}
		for {
			next := sheet_row_end(s, text, at, end, max(width, 1))
			row.start, row.end = u32(at), u32(next)
			table_fit(&s.rows, s.row_count)
			s.rows[s.row_count] = row
			s.row_count += 1
			row.is_first = false
			at = next
			if at >= end {
				break
			}
		}
	}
}

// The first row of a line, or of the one behind it if it has none.
sheet_row_of :: proc "contextless" (s: ^Sheet, line: int) -> int {
	low, high := 0, s.row_count
	for low < high {
		middle := (low + high) / 2
		if int(s.rows[middle].line) < line {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return min(low, max(s.row_count - 1, 0))
}

// The link that has this place of the text, or -1.
link_at :: proc "contextless" (s: ^Sheet, at: int) -> int {
	low, high := 0, s.link_count
	for low < high {
		middle := (low + high) / 2
		if int(s.links[middle].to) <= at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low if low < s.link_count && int(s.links[low].from) <= at else -1
}

// Takes a link between notes apart: the name, without folders in front of it, and the heading.
target_split :: proc "contextless" (target: string) -> (name, heading: string) {
	name = target
	for i in 0 ..< len(target) {
		if target[i] == '#' {
			name, heading = target[:i], target[i + 1:]
			break
		}
	}
	for i in 0 ..< len(name) {
		if name[len(name) - 1 - i] == '/' {
			name = name[len(name) - i:]
			break
		}
	}
	return blanks_trim(name), blanks_trim(heading)
}

blanks_trim :: proc "contextless" (text: string) -> string {
	from, to := blanks_skip(text, 0), len(text)
	for to > from && is_blank(text[to - 1]) {
		to -= 1
	}
	return text[from:to]
}
