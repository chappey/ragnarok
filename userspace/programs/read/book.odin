/*
A text of any kind as blocks, such as paragraphs, headings and code: plain text, Markdown and EPUB books all become
this, and nothing behind it knows which it was. All text is in one piece of memory of the caller. Services 50
*/
package read

import "lib:fmt"

LEFT_MOST   :: 32 // our choice: columns that a block can be moved in
TAB_COLUMNS :: 4
GAP_CHAPTER :: 3 // lines
BULLET      :: max(u32)

Kind :: enum u8 {
	Paragraph,
	Heading,
	Code,
	Row, // of a table
	Rule, // has no text
}

Block :: struct {
	first, end:       u32, // in Book.text. A '\n' in there ends a line
	number:           u32, // in front of the first line, as this is an item of a list: or BULLET, or 0
	bars:             u32, // the columns that have a bar, for what is quoted
	kind:             Kind,
	level:            u8, // of a heading, from 1
	left:             u8, // columns
	gap:              u8, // empty lines in front
	opens_chapter:    bool, // which has no heading
}

Style :: bit_set[enum u8 {Strong, Emphasis, Code, Link}; u8]

Span :: struct {
	first, end: u32,
	style:      Style, // not empty
}

Book :: struct {
	text:         []u8, // UTF-8
	blocks:       []Block,
	spans:        []Span, // in order. When they are full, the rest of the text is plain
	count:        int,
	block_count:  int,
	span_count:   int,
	title:        [128]u8,
	title_count:  int,
	is_cut:       bool, // there was more than has room
	missing:      int, // chapters that are not there or cannot be read
	damaged:      int, // chapters that may not be whole

	// While it is made
	next:         Block, // what the next block will be, once it has a character
	is_open:      bool, // the last block still gets text
	keeps_spaces: bool,
	gap:          u8,
	spaces:       int, // these wait for a character behind them, so none are at the end of a block
	breaks:       int,
	column:       int,
	cells:        int, // of a table, that wait in the same way
}

// -- Making it --

block_end :: proc "contextless" (b: ^Book) {
	if b.is_open {
		b.blocks[b.block_count - 1].end = u32(b.count)
	}
	b.is_open = false
	b.spaces, b.breaks, b.column, b.cells = 0, 0, 0, 0
}

// At least so many empty lines in front of the next block
gap_want :: proc "contextless" (b: ^Book, lines: u8) {
	b.gap = max(b.gap, lines)
}

@(private = "file")
block_begin :: proc "contextless" (b: ^Book) -> bool {
	if b.block_count == len(b.blocks) {
		b.is_cut = true
		return false
	}
	block := b.next
	block.first, block.end = u32(b.count), u32(b.count)
	block.left = min(block.left, LEFT_MOST)
	block.gap = b.gap if b.block_count > 0 else 0
	b.blocks[b.block_count] = block
	b.block_count += 1
	b.next.number = 0
	b.is_open, b.gap = true, 0
	return true
}

rule_put :: proc "contextless" (b: ^Book) {
	block_end(b)
	gap_want(b, 1)
	kept := b.next
	b.next.kind = .Rule
	block_begin(b)
	b.next = kept
	block_end(b)
	gap_want(b, 1)
}

break_put :: proc "contextless" (b: ^Book) {
	if b.is_open {
		b.breaks += 1
	}
	b.spaces, b.column = 0, 0
}

// Takes the next character of a block, and begins that with the first one that can be seen. Any run of spaces is one,
// unless they are kept.
char_put :: proc "contextless" (b: ^Book, c: rune, style: Style = {}) {
	c := c
	switch c {
	case '\n':
		if b.keeps_spaces {
			break_put(b)
			return
		}
		c = ' '
	case '\t', 0x2000 ..= 0x2006, 0x2008 ..= 0x200A, 0x3000: c = ' ' if c != '\t' || !b.keeps_spaces else c
	case 0xA0: // alone in a paragraph it only makes room there
		if !b.is_open {
			return
		}
	case 0 ..< ' ', 0x7F ..= 0x9F, 0xAD, 0x200B ..= 0x200F, 0x2060, 0xFEFF: return // nothing to see
	}
	if c == ' ' || c == '\t' {
		if b.keeps_spaces {
			width := TAB_COLUMNS - b.column % TAB_COLUMNS if c == '\t' else 1
			b.spaces += width
			b.column += width
		} else if b.is_open && b.breaks == 0 {
			b.spaces = 1
		}
		return
	}
	if cells := b.cells; cells > 0 && !b.is_cut {
		b.cells = 0
		for _ in 0 ..< cells {
			char_put(b, ' ')
			char_put(b, CELL_SIGN)
			char_put(b, ' ')
		}
	}
	breaks := b.breaks if b.keeps_spaces else min(b.breaks, 2)
	bytes, count := fmt.utf8_put(c)
	if b.count + breaks + b.spaces + count > len(b.text) {
		b.is_cut = true
	}
	if b.is_cut || (!b.is_open && !block_begin(b)) {
		return
	}
	last := &b.spans[max(b.span_count - 1, 0)] if len(b.spans) > 0 else nil
	goes_on := b.span_count > 0 && int(last.end) == b.count && last.style == style && breaks == 0
	for _ in 0 ..< breaks {
		b.text[b.count] = '\n'
		b.count += 1
	}
	for _ in 0 ..< b.spaces {
		b.text[b.count] = ' '
		b.count += 1
	}
	first := b.count
	b.count += copy(b.text[b.count:], bytes[:count])
	b.spaces, b.breaks = 0, 0
	b.column += 1
	if style != {} {
		if goes_on {
			last.end = u32(b.count)
		} else if b.span_count < len(b.spans) {
			b.spans[b.span_count] = {u32(first), u32(b.count), style}
			b.span_count += 1
		}
	}
}

CELL_SIGN :: '│'

// The next character belongs to another cell of the row. Empty ones at its end leave no sign.
cell_end :: proc "contextless" (b: ^Book) {
	b.cells += 1
}

title_put :: proc "contextless" (b: ^Book, c: rune) {
	bytes, count := fmt.utf8_put(c)
	if c >= ' ' && b.title_count + count <= len(b.title) {
		b.title_count += copy(b.title[b.title_count:], bytes[:count])
	}
}

// -- Lines --

INDEX_LINES :: 64 // our choice: from one place that is remembered to the next

// Where a line begins. In the order of the lines, each is above the one before it: by block, then gap, then at.
Walk :: struct {
	block, gap, at: u32,
}

Line :: struct {
	block:      int,
	first, end: int, // of the text
	kind:       enum u8 {Text, Gap, Rule},
	is_first:   bool, // of its block
}

walk_is_after :: proc "contextless" (a, b: Walk) -> bool {
	if a.block != b.block {
		return a.block > b.block
	}
	return a.gap > b.gap if a.gap != b.gap else a.at > b.at
}

// The columns in front of a block. In a very narrow window they give way to the text.
left_of :: proc "contextless" (block: ^Block, width: int) -> int {
	return min(int(block.left), width / 3)
}

// The columns that every line of a block but the first is moved in further
hang_of :: proc "contextless" (block: ^Block, width: int) -> int {
	return 2 if block.kind == .Row && width >= 16 else 0
}

// Takes the next line for a text of that width, and moves on to the one behind it. False at the end of the book.
line_next :: proc "contextless" (b: ^Book, w: ^Walk, width: int) -> (line: Line, ok: bool) {
	if int(w.block) >= b.block_count {
		return
	}
	block := &b.blocks[w.block]
	line = {block = int(w.block), kind = .Gap}
	if w.gap < u32(block.gap) {
		w.gap += 1
		w.at = block.first
		return line, true
	}
	w.at = max(w.at, block.first)
	line.first, line.end, line.is_first = int(w.at), int(w.at), w.at == block.first
	next := int(block.end)
	if line.kind = .Rule; block.kind != .Rule {
		line.kind = .Text
		room := width - left_of(block, width) - (0 if line.is_first else hang_of(block, width))
		line.end, next = line_wrap(b.text[:block.end], int(w.at), max(room, 1), whole_words = block.kind != .Code)
	}
	w.at = u32(next)
	if next >= int(block.end) {
		w^ = {block = w.block + 1}
	}
	return line, true
}

// Ends a line behind the last word that has room, and says where the next begins. Only spaces and a '\n' are ever
// between the two. A word that is longer than the line is broken.
line_wrap :: proc "contextless" (text: []u8, from, room: int, whole_words: bool) -> (end, next: int) {
	columns := 0
	seen := false // something but spaces
	fit_end, fit_next := -1, -1
	for at := from; at < len(text); {
		c := text[at]
		if c == '\n' {
			return at, at + 1
		}
		if c == ' ' && whole_words {
			first := at
			for at < len(text) && text[at] == ' ' {
				at += 1
				columns += 1
			}
			if seen {
				fit_end, fit_next = first, at
				if at < len(text) && text[at] == '\n' {
					return first, at + 1
				}
			}
			if columns > room {
				return first, at
			}
			continue
		}
		if columns >= room {
			if fit_end > from {
				return fit_end, fit_next
			}
			return at, at
		}
		first := at
		at += 1
		for at < len(text) && text[at] & 0xC0 == 0x80 {
			at += 1
		}
		columns += 1
		seen = true
		// Behind a dash between two words
		if whole_words && first > from && at < len(text) && dash_ends(text[from:at]) && text[at] != ' ' && text[at] != '\n' {
			fit_end, fit_next = at, at
		}
	}
	return len(text), len(text)
}

@(private = "file")
dash_ends :: proc "contextless" (text: []u8) -> bool {
	n := len(text)
	if text[n - 1] == '-' {
		before := fmt.lower(text[n - 2])
		return (before >= 'a' && before <= 'z') || before >= 0x80
	}
	return n > 3 && text[n - 3] == 0xE2 && text[n - 2] == 0x80 && (text[n - 1] == 0x93 || text[n - 1] == 0x94) // – and —
}

// Goes through all lines, and leaves in `index` where every INDEX_LINES-th begins.
lines_count :: proc "contextless" (b: ^Book, width: int, index: []Walk) -> (count: int) {
	w: Walk
	for {
		if count % INDEX_LINES == 0 {
			if count / INDEX_LINES == len(index) {
				return
			}
			index[count / INDEX_LINES] = w
		}
		if _, ok := line_next(b, &w, width); !ok {
			return
		}
		count += 1
	}
}

line_walk :: proc "contextless" (b: ^Book, width: int, index: []Walk, line: int) -> Walk {
	w := index[line / INDEX_LINES]
	for _ in 0 ..< line % INDEX_LINES {
		line_next(b, &w, width)
	}
	return w
}

// The line that a place is in, also if it was the start of one with another width.
line_find :: proc "contextless" (b: ^Book, width: int, index: []Walk, count: int, place: Walk) -> int {
	low, high := 0, max((count - 1) / INDEX_LINES, 0) // the last one that is not behind the place
	for low < high {
		middle := (low + high + 1) / 2
		if walk_is_after(index[middle], place) {
			high = middle - 1
		} else {
			low = middle
		}
	}
	w := index[low]
	line := low * INDEX_LINES
	for line + 1 < count {
		line_next(b, &w, width)
		if walk_is_after(w, place) {
			break
		}
		line += 1
	}
	return line
}

// The first span that ends behind a place
span_find :: proc "contextless" (b: ^Book, at: int) -> int {
	low, high := 0, b.span_count
	for low < high {
		middle := (low + high) / 2
		if int(b.spans[middle].end) <= at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}