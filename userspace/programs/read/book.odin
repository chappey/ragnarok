/*
A text of any kind as blocks, such as paragraphs, headings and code: plain text, Markdown, EPUB books and office files all
become this, and nothing behind it knows which it was. All text is in one piece of memory of the caller. Services 50
*/
package read

import "lib:fmt"

LEFT_MOST   :: 32 // our choice: columns that a block can be moved in
TAB_COLUMNS :: 4
GAP_CHAPTER :: 3 // lines

// These stand for a number in front of an item.
BULLET :: max(u32)
TASK   :: BULLET - 1
DONE   :: BULLET - 2 // a task, and its text is struck through

Kind :: enum u8 {
	Paragraph,
	Heading,
	Code,
	Row, // of a table
	Rule, // has no text
	Picture, // `number` is which. Its text is what it is called, and is not seen
}

Block :: struct {
	first, end:       u32, // in Book.text. A '\n' in there ends a line
	number:           u32, // in front of the first line, as this is an item of a list: or BULLET, TASK, DONE, or 0
	bars:             u32, // the columns that have a bar, for what is quoted
	kind:             Kind,
	level:            u8, // of a heading, from 1
	marker_count:     u8, // of `marker`, which stands in front in place of a number, such as "a)"
	marker:           [8]u8,
	left:             u8, // columns
	gap:              u8, // empty lines in front
	opens_chapter:    bool, // which has no heading
	table:            u16, // the number of its table, from 1 on, or 0. See table.odin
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
	links:        []Link, // that can be followed. Only for some kinds of files
	link_count:   int,
	addresses:    []u8,
	address_count: int,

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

Link :: struct {
	first, end: u32, // in the text
	address:    u32, // in Book.addresses, with its length
	count:      u32,
	target:     u32, // the place it leads to in the file, and one more, or 0. While it is made: the hash of its name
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
	b.next.number, b.next.marker_count = 0, 0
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
letter_put :: proc "contextless" (b: ^Book, c: rune, style: Style = {}) {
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
			letter_put(b, ' ')
			letter_put(b, CELL_SIGN)
			letter_put(b, ' ')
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

block_of :: proc "contextless" (b: ^Book, at: int) -> int {
	low, high := 0, max(b.block_count - 1, 0)
	for low < high {
		middle := (low + high + 1) / 2
		if int(b.blocks[middle].first) > at {
			high = middle - 1
		} else {
			low = middle
		}
	}
	return low
}