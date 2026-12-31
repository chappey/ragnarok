#+vet !unused-procedures
package html

import "lib:document/model"
import "lib:encoding/hex"
import "lib:fmt"

/*
Writes a document as HTML, in the way that the examples of CommonMark have it. The model has no tree: which lists and quotes
a block is in is found again from its indent, its bars, and its number. Services 50.2
*/
// [doc:services/50#50]

CONTAINERS_MOST :: 32 // our choice. Deeper blocks stand in the last one

Writer :: struct {
	put:   proc "contextless" (text: string),
	stack: [CONTAINERS_MOST]Container,
	depth: int,
	line:  Line,
}

// What the last line that was written has so far
@(private)
Line :: enum u8 {
	Nothing,
	Item, // only the <li>, which text without a <p> stands right behind
	Text,
}

@(private)
Container_Kind :: enum u8 {
	Quote,
	Bullets,
	Numbers,
}

@(private)
Container :: struct {
	kind:     Container_Kind,
	left:     int, // the columns in front of what is in it
	number:   u32, // of the last item
	is_loose: bool, // its items have paragraphs
}

write :: proc "contextless" (w: ^Writer, d: ^model.Document) {
	w.depth, w.line = 0, .Nothing
	in_table := false
	for &block, i in d.blocks[:d.block_count] {
		if in_table && (block.kind != .Row || block.gap > 0) {
			w.put("</table>\n")
			in_table = false
		}
		containers_set(w, d, i)
		is_plain := block.kind == .Paragraph && w.depth > 0 && w.stack[w.depth - 1].kind != .Quote && !w.stack[w.depth - 1].is_loose
		if !is_plain || w.line == .Text {
			line_begin(w)
		}
		switch block.kind {
		case .Paragraph:
			w.put("" if is_plain else "<p>")
			switch block.number {
			case model.TASK: w.put("<input type=\"checkbox\" disabled=\"\" /> ")
			case model.DONE: w.put("<input type=\"checkbox\" checked=\"\" disabled=\"\" /> ")
			}
			text_write(w, d, int(block.first), int(block.end))
			w.put("" if is_plain else "</p>\n")
			w.line = .Text if is_plain else .Nothing
		case .Heading:
			digits: [1]u8 = {'0' + clamp(block.level, 1, 6)}
			w.put("<h")
			w.put(string(digits[:]))
			w.put(">")
			text_write(w, d, int(block.first), int(block.end))
			w.put("</h")
			w.put(string(digits[:]))
			w.put(">\n")
		case .Code:
			w.put("<pre><code>")
			escape_put(w, d.text[block.first:block.end])
			w.put("\n</code></pre>\n" if block.end > block.first else "</code></pre>\n")
		case .Row:
			w.put("" if in_table else "<table>\n")
			in_table = true
			row_write(w, d, &block)
		case .Rule: w.put("<hr />\n")
		case .Picture:
			w.put("<p><img alt=\"")
			escape_put(w, d.text[block.first:block.end])
			w.put("\" /></p>\n")
		}
	}
	if in_table {
		w.put("</table>\n")
	}
	for w.depth > 0 {
		container_close(w)
	}
}

@(private)
line_begin :: proc "contextless" (w: ^Writer) {
	w.put("\n" if w.line != .Nothing else "")
	w.line = .Nothing
}

// -- Lists and quotes --

@(private)
ITEM_NONE :: -1

// The columns in front of an item that begins with this block: what is in it stands further in, by model.item_indent.
@(private)
marker_width :: proc "contextless" (number: u32) -> int {
	shape: model.Block
	model.item_indent(&shape, model.BULLET if number >= model.DONE else number)
	return int(shape.left)
}

// Where the content of the item stands that a block begins, or ITEM_NONE. Quotes in the item are further in.
@(private)
item_left :: proc "contextless" (block: ^model.Block) -> int {
	if block.number == 0 {
		return ITEM_NONE
	}
	left := int(block.left)
	for left >= 2 && block.bars & (1 << uint(left - 2)) != 0 {
		left -= 2
	}
	return left
}

@(private)
containers_set :: proc "contextless" (w: ^Writer, d: ^model.Document, index: int) {
	block := &d.blocks[index]
	item := item_left(block)
	marker_at := item - marker_width(block.number) if item != ITEM_NONE else 0
	kind: Container_Kind = .Bullets if block.number >= model.DONE else .Numbers
	for w.depth > 0 {
		top := &w.stack[w.depth - 1]
		if top.kind == .Quote {
			if block.bars & (1 << uint(top.left - 2)) != 0 {
				break
			}
		} else if item != ITEM_NONE && marker_at < top.left {
			if marker_at == top.left - marker_width(top.number) && top.kind == kind && (kind == .Bullets || block.number == top.number + 1) {
				break // the next item
			}
		} else if int(block.left) >= top.left {
			break
		}
		container_close(w)
	}
	if w.depth > 0 && item != ITEM_NONE {
		if top := &w.stack[w.depth - 1]; top.kind != .Quote && marker_at < top.left {
			w.put("</li>\n<li>")
			w.line = .Item
			top.number, top.left = block.number, item
			quotes_open(w, block, item, int(block.left))
			return
		}
	}
	from := w.stack[w.depth - 1].left if w.depth > 0 else 0
	quotes_open(w, block, from, marker_at if item != ITEM_NONE else int(block.left))
	if item == ITEM_NONE || w.depth == CONTAINERS_MOST {
		return
	}
	w.stack[w.depth] = {kind, item, block.number, list_is_loose(d, index, item, kind)}
	w.depth += 1
	line_begin(w)
	if kind == .Bullets {
		w.put("<ul>\n<li>")
	} else if block.number == 1 {
		w.put("<ol>\n<li>")
	} else {
		digits: [48]u8
		w.put(fmt.bprintf(digits[:], "<ol start=\"%i\">\n<li>", int(block.number)))
	}
	w.line = .Item
	quotes_open(w, block, item, int(block.left))
}

@(private)
quotes_open :: proc "contextless" (w: ^Writer, block: ^model.Block, from, to: int) {
	for column in from ..< to {
		if block.bars & (1 << uint(column)) != 0 && w.depth < CONTAINERS_MOST {
			w.stack[w.depth] = {kind = .Quote, left = column + 2}
			w.depth += 1
			line_begin(w)
			w.put("<blockquote>\n")
		}
	}
}

@(private)
container_close :: proc "contextless" (w: ^Writer) {
	w.depth -= 1
	switch w.stack[w.depth].kind {
	case .Quote:   w.put("</blockquote>\n")
	case .Bullets: w.put("</li>\n</ul>\n")
	case .Numbers: w.put("</li>\n</ol>\n")
	}
	w.line = .Nothing
}

// Whether there is an empty line between what is directly in the list that begins with this block. 5.3
@(private)
list_is_loose :: proc "contextless" (d: ^model.Document, index, left: int, kind: Container_Kind) -> bool {
	marker_at := left - marker_width(d.blocks[index].number)
	for &block in d.blocks[index + 1:d.block_count] {
		item := item_left(&block)
		at := item - marker_width(block.number) if item != ITEM_NONE else int(block.left)
		if at < marker_at || (item == ITEM_NONE && at < left) || (at == marker_at && (block.number >= model.DONE) != (kind == .Bullets)) {
			return false
		}
		if block.gap > 0 && (at <= left) {
			return true
		}
	}
	return false
}

// -- Text --

@(private)
row_write :: proc "contextless" (w: ^Writer, d: ^model.Document, block: ^model.Block) {
	SIGN :: "│"
	w.put("<tr>")
	for first := int(block.first); first <= int(block.end); {
		end := first
		for end < int(block.end) && (end + len(SIGN) > int(block.end) || string(d.text[end:][:len(SIGN)]) != SIGN) {
			end += 1
		}
		next := end + len(SIGN)
		for first < end && d.text[first] == ' ' {
			first += 1
		}
		last := end
		for last > first && d.text[last - 1] == ' ' {
			last -= 1
		}
		w.put("<td>")
		text_write(w, d, first, last)
		w.put("</td>")
		if end >= int(block.end) {
			break
		}
		first = next
	}
	w.put("</tr>\n")
}

@(private)
Tag :: enum u8 {
	Link,
	Emphasis,
	Strong,
	Code,
}

@(private, rodata)
tag_names := [Tag]string{.Link = "a", .Emphasis = "em", .Strong = "strong", .Code = "code"}

// Text with the elements of its styles. Whichever goes on for longer is around the other.
@(private)
text_write :: proc "contextless" (w: ^Writer, d: ^model.Document, first, end: int) {
	open: [len(Tag)]Tag
	ends: [Tag]int
	count := 0
	span := model.span_find(d, first)
	link := 0
	for link < d.link_count && int(d.links[link].end) <= first {
		link += 1
	}
	for at := first; at < end; {
		for count > 0 && ends[open[count - 1]] <= at {
			count -= 1
			close_put(w, open[count])
		}
		to := end
		for i in 0 ..< count {
			to = min(to, ends[open[i]])
		}
		// What begins here
		news: [Tag]int
		is_line_end := false
		if link < d.link_count {
			if l := &d.links[link]; int(l.first) > at {
				to = min(to, int(l.first))
			} else if ends[.Link] <= at {
				news[.Link] = min(int(l.end), end)
			}
		}
		if span < d.span_count {
			if s := d.spans[span]; int(s.first) > at {
				to = min(to, int(s.first))
			} else {
				to = min(to, int(s.end))
				is_line_end = .Line_End in s.style
				for tag in Tag {
					if tag in tags_of(s.style) && news[tag] == 0 && ends[tag] <= at && !is_line_end {
						news[tag] = min(style_end(d, span, tag), end)
						if tag == .Link && link < d.link_count { // it leads nowhere, up to one that does
							news[tag] = min(news[tag], int(d.links[link].first))
						}
					}
				}
			}
		}
		for {
			best := Tag.Link
			for tag in Tag {
				best = tag if news[tag] > news[best] else best
			}
			if news[best] == 0 {
				break
			}
			ends[best] = news[best]
			for i in 0 ..< count { // one inside of another cannot be longer
				ends[best] = min(ends[best], ends[open[i]])
			}
			news[best] = 0
			open_put(w, d, best, link, at)
			open[count] = best
			count += 1
			to = min(to, ends[best])
		}
		if is_line_end {
			w.put("\n")
		} else {
			escape_put(w, d.text[at:to], .Code not_in open_set(open[:count]))
		}
		at = to
		if span < d.span_count && int(d.spans[span].end) <= at {
			span += 1
		}
		for link < d.link_count && int(d.links[link].end) <= at {
			link += 1
		}
	}
	for count > 0 {
		count -= 1
		close_put(w, open[count])
	}
}

@(private)
open_set :: proc "contextless" (open: []Tag) -> (set: bit_set[Tag]) {
	for tag in open {
		set += {tag}
	}
	return
}

@(private)
tags_of :: proc "contextless" (style: model.Style) -> (tags: bit_set[Tag]) {
	tags += {.Strong} if .Strong in style else {}
	tags += {.Emphasis} if .Emphasis in style else {}
	tags += {.Code} if .Code in style else {}
	tags += {.Link} if .Link in style else {}
	return
}

// Where a style ends that goes on from span to span. A space between two links is in neither.
@(private)
style_end :: proc "contextless" (d: ^model.Document, span: int, tag: Tag) -> int {
	end := int(d.spans[span].end)
	for next in d.spans[span + 1:d.span_count] {
		for i in end ..< int(next.first) {
			if tag == .Link || (d.text[i] != ' ' && d.text[i] != '\n') {
				return end
			}
		}
		if tag not_in tags_of(next.style) {
			return end
		}
		end = int(next.end)
	}
	return end
}

@(private)
open_put :: proc "contextless" (w: ^Writer, d: ^model.Document, tag: Tag, link, at: int) {
	if tag != .Link {
		w.put("<")
		w.put(tag_names[tag])
		w.put(">")
		return
	}
	w.put("<a href=\"")
	if link < d.link_count && int(d.links[link].first) <= at {
		l := d.links[link]
		address_put(w, d.addresses[l.address:][:l.count])
	}
	w.put("\">")
}

@(private)
close_put :: proc "contextless" (w: ^Writer, tag: Tag) {
	w.put("</")
	w.put(tag_names[tag])
	w.put(">")
}

@(private)
escape_put :: proc "contextless" (w: ^Writer, text: []u8, has_breaks := false) {
	from := 0
	for c, i in text {
		name := ""
		switch c {
		case '&':  name = "&amp;"
		case '<':  name = "&lt;"
		case '>':  name = "&gt;"
		case '"':  name = "&quot;"
		case '\n': name = "<br />\n" if has_breaks else ""
		}
		if name != "" {
			w.put(string(text[from:i]))
			w.put(name)
			from = i + 1
		}
	}
	w.put(string(text[from:]))
}

// What cannot stand in an address is written as %XX, as [spec:rfc-3986] has it.
@(private)
address_put :: proc "contextless" (w: ^Writer, address: []u8) {
	for c in address {
		switch c {
		case '&':  w.put("&amp;")
		case '\'': w.put("&#x27;")
		case 0 ..= ' ', '"', '<', '>', '\\', '[', ']', '^', '`', '{', '|', '}', 0x7F ..= 0xFF:
			code := hex.percent_encode(c)
			w.put(string(code[:]))
		case:
			one := [1]u8{c}
			w.put(string(one[:]))
		}
	}
}