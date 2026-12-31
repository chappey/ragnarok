#+vet !unused-procedures
/*
The document model between readers and writers, as the AST of pandoc is (https://pandoc.org/MANUAL.html): a reader turns a
format into blocks and spans, and a writer needs to know only those. Flat arrays in the caller's memory. Services 50.2
*/
// [doc:services/50#50]
package model

import "lib:strings"
import "lib:text/utf8"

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
	first, end:       u32, // in Document.text. A '\n' in there ends a line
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

Style :: bit_set[enum u8 {
	Strong,
	Emphasis,
	Code,
	Link,
	Line_End, // of a space: a line of the file ended there, which means nothing. It is SoftBreak in pandoc
}; u8]

Span :: struct {
	first, end: u32,
	style:      Style, // not empty
}

Document :: struct {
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
	line_end:     Style, // of the space that waits, if a line of the file ended there
	breaks:       int,
	column:       int,
	cells:        int, // of a table, that wait in the same way
}

Link :: struct {
	first, end: u32, // in the text
	address:    u32, // in Document.addresses, with its length
	count:      u32,
	target:     u32, // the place it leads to in the file, and one more, or 0. While it is made: the hash of its name
}

// -- Making it --

block_end :: proc "contextless" (d: ^Document) {
	if d.is_open {
		d.blocks[d.block_count - 1].end = u32(d.count)
	}
	d.is_open = false
	d.spaces, d.breaks, d.column, d.cells, d.line_end = 0, 0, 0, 0, {}
}

// At least so many empty lines in front of the next block
gap_want :: proc "contextless" (d: ^Document, lines: u8) {
	d.gap = max(d.gap, lines)
}

@(private = "file")
block_begin :: proc "contextless" (d: ^Document) -> bool {
	if d.block_count == len(d.blocks) {
		d.is_cut = true
		return false
	}
	block := d.next
	block.first, block.end = u32(d.count), u32(d.count)
	block.left = min(block.left, LEFT_MOST)
	block.gap = d.gap if d.block_count > 0 else 0
	d.blocks[d.block_count] = block
	d.block_count += 1
	d.next.number, d.next.marker_count = 0, 0
	d.is_open, d.gap = true, 0
	return true
}

rule_put :: proc "contextless" (d: ^Document) {
	block_end(d)
	gap_want(d, 1)
	kept := d.next
	d.next.kind = .Rule
	block_begin(d)
	d.next = kept
	block_end(d)
	gap_want(d, 1)
}

break_put :: proc "contextless" (d: ^Document) {
	if d.is_open {
		d.breaks += 1
	}
	d.spaces, d.column, d.line_end = 0, 0, {}
}

// Takes the next character of a block, and begins that with the first one that can be seen. Any run of spaces is one,
// unless they are kept.
char_put :: proc "contextless" (d: ^Document, c: rune, style: Style = {}) {
	c := c
	switch c {
	case '\n':
		if d.keeps_spaces {
			break_put(d)
			return
		}
		c = ' '
	case '\t', 0x2000 ..= 0x2006, 0x2008 ..= 0x200A, 0x3000: c = ' ' if c != '\t' || !d.keeps_spaces else c
	case 0xA0: // alone in a paragraph it only makes room there
		if !d.is_open {
			return
		}
	case 0 ..< ' ', 0x7F ..= 0x9F, 0xAD, 0x200B ..= 0x200F, 0x2060, 0xFEFF: return // nothing to see
	}
	if c == ' ' || c == '\t' {
		if d.keeps_spaces {
			width := TAB_COLUMNS - d.column % TAB_COLUMNS if c == '\t' else 1
			d.spaces += width
			d.column += width
		} else if d.is_open && d.breaks == 0 {
			d.spaces = 1
			d.line_end = style if .Line_End in style else d.line_end
		}
		return
	}
	if cells := d.cells; cells > 0 && !d.is_cut {
		d.cells = 0
		for _ in 0 ..< cells {
			char_put(d, ' ')
			char_put(d, CELL_SIGN)
			char_put(d, ' ')
		}
	}
	breaks := d.breaks if d.keeps_spaces else min(d.breaks, 2)
	bytes, count := utf8.encode_rune(c)
	if d.count + breaks + d.spaces + count > len(d.text) {
		d.is_cut = true
	}
	if d.is_cut || (!d.is_open && !block_begin(d)) {
		return
	}
	last := &d.spans[max(d.span_count - 1, 0)] if len(d.spans) > 0 else nil
	goes_on := d.span_count > 0 && int(last.end) == d.count && last.style == style && breaks == 0 && d.line_end == {}
	for _ in 0 ..< breaks {
		d.text[d.count] = '\n'
		d.count += 1
	}
	for _ in 0 ..< d.spaces {
		d.text[d.count] = ' '
		d.count += 1
	}
	if d.line_end != {} {
		span_add(d, d.count - 1, d.line_end)
	}
	first := d.count
	d.count += copy(d.text[d.count:], bytes[:count])
	d.spaces, d.breaks, d.line_end = 0, 0, {}
	d.column += 1
	if style != {} {
		if goes_on {
			last.end = u32(d.count)
		} else {
			span_add(d, first, style)
		}
	}
}

// From there to the end of the text so far
@(private = "file")
span_add :: proc "contextless" (d: ^Document, first: int, style: Style) {
	if d.span_count < len(d.spans) {
		d.spans[d.span_count] = {u32(first), u32(d.count), style}
		d.span_count += 1
	}
}

CELL_SIGN :: '│'

// The next character belongs to another cell of the row. Empty ones at its end leave no sign.
cell_end :: proc "contextless" (d: ^Document) {
	d.cells += 1
}

title_put :: proc "contextless" (d: ^Document, c: rune) {
	bytes, count := utf8.encode_rune(c)
	if c >= ' ' && d.title_count + count <= len(d.title) {
		d.title_count += copy(d.title[d.title_count:], bytes[:count])
	}
}

// The first span that ends behind a place
span_find :: proc "contextless" (d: ^Document, at: int) -> int {
	low, high := 0, d.span_count
	for low < high {
		middle := (low + high) / 2
		if int(d.spans[middle].end) <= at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

block_find :: proc "contextless" (d: ^Document, at: int) -> int {
	low, high := 0, max(d.block_count - 1, 0)
	for low < high {
		middle := (low + high + 1) / 2
		if int(d.blocks[middle].first) > at {
			high = middle - 1
		} else {
			low = middle
		}
	}
	return low
}

// -- What the readers share --

item_indent :: proc "contextless" (shape: ^Block, number: u32) {
	shape.left = min(shape.left + (3 if number == BULLET else 4 if number < 100 else 6), LEFT_MOST)
	shape.number = number
}

quote_indent :: proc "contextless" (shape: ^Block) {
	if shape.left < LEFT_MOST - 1 {
		shape.bars |= 1 << shape.left
		shape.left += 2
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
		if !strings.is_space(text[i]) {
			return false
		}
	}
	return true
}
