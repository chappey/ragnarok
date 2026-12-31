package terminal

import "lib:document/model"
import "lib:fmt"

/*
Writes a document for a terminal, with the styles of ECMA-48, 8.3.117. Without a screen each paragraph is one line and code
stands between backquotes, for grep and the like. Services 90.3
*/
// [spec:ecma-48#8.3.117] [doc:services/90#90]

CODE_INDENT  :: 4 // our choice, as in Markdown itself
COLUMNS_MOST :: 16 // our choice: a table with more is not aligned

Writer :: struct {
	put:     proc "contextless" (text: string),
	columns: int, // of the screen; 0: there is none, so nothing wraps or has a color
	style:   model.Style, // that is on now
}

write :: proc "contextless" (w: ^Writer, d: ^model.Document) {
	blocks := d.blocks[:d.block_count]
	for i := 0; i < len(blocks); {
		for _ in 0 ..< blocks[i].gap {
			w.put("\n")
		}
		if blocks[i].kind == .Row {
			end := i + 1
			for end < len(blocks) && blocks[end].kind == .Row && blocks[end].gap == 0 {
				end += 1
			}
			rows_write(w, d, blocks[i:end])
			i = end
			continue
		}
		block_write(w, d, &blocks[i])
		i += 1
	}
}

@(private)
block_write :: proc "contextless" (w: ^Writer, d: ^model.Document, block: ^model.Block) {
	left := indent_write(w, block, true)
	base := model.Style{.Strong} if block.kind == .Heading else {}
	column, blanks := 0, 0
	for at := int(block.first); at < int(block.end); {
		switch d.text[at] {
		case '\n':
			line_break(w, block)
			column, blanks = 0, 0
			at += 1
			continue
		case ' ':
			blanks += 1
			at += 1
			continue
		}
		first := at
		for at < int(block.end) && d.text[at] != ' ' && d.text[at] != '\n' {
			at += 1
		}
		width := width_of(d.text[first:at])
		if w.columns > 0 && block.kind != .Code && column > 0 && left + column + blanks + width > w.columns {
			line_break(w, block)
			column, blanks = 0, 0
		}
		blanks_put(w, blanks)
		text_write(w, d, first, at, base)
		column += blanks + width
		blanks = 0
	}
	if block.kind == .Rule {
		for _ in left ..< (w.columns if w.columns > 0 else left + 3) {
			w.put("-")
		}
	}
	style_set(w, {})
	w.put("\n")
}

// Writes a range of the text as it is. The style stays on if it goes on behind the range.
text_write :: proc "contextless" (w: ^Writer, d: ^model.Document, first, end: int, base := model.Style{}) {
	index := model.span_find(d, first)
	for at := first; at < end; {
		style, to := base, end
		if index < d.span_count {
			if span := d.spans[index]; int(span.first) > at {
				to = min(end, int(span.first))
			} else {
				style += span.style
				to = min(end, int(span.end))
				index += 1 if int(span.end) <= end else 0
			}
		}
		style_set(w, style)
		w.put(string(d.text[at:to]))
		at = to
	}
	if index == d.span_count || int(d.spans[index].first) >= end {
		style_set(w, base)
	}
}

// Rows of one table, with their cells below each other if the screen is wide enough.
@(private)
rows_write :: proc "contextless" (w: ^Writer, d: ^model.Document, rows: []model.Block) {
	widths: [COLUMNS_MOST]int
	fits := true
	for &row in rows {
		column := 0
		for at := int(row.first); at < int(row.end); column += 1 {
			end := cell_end(d, at, int(row.end))
			if column == COLUMNS_MOST {
				fits = false
				break
			}
			widths[column] = max(widths[column], width_of(d.text[at:end]))
			at = end + len(CELL_SIGN)
		}
	}
	total := int(rows[0].left)
	for width in widths {
		total += width + 1 if width > 0 else 0
	}
	if w.columns == 0 || total > w.columns || !fits {
		for &row in rows {
			block_write(w, d, &row)
		}
		return
	}
	for &row in rows {
		indent_write(w, &row, true)
		column := 0
		for at := int(row.first); at < int(row.end); column += 1 {
			end := cell_end(d, at, int(row.end))
			text_write(w, d, at, end)
			style_set(w, {})
			if end < int(row.end) {
				blanks_put(w, widths[column] - width_of(d.text[at:end]))
				w.put(CELL_SIGN)
			}
			at = end + len(CELL_SIGN)
		}
		w.put("\n")
	}
}

@(private)
CELL_SIGN :: "│"

@(private)
cell_end :: proc "contextless" (d: ^model.Document, from, most: int) -> int {
	for at in from ..= most - len(CELL_SIGN) {
		if string(d.text[at:][:len(CELL_SIGN)]) == CELL_SIGN {
			return at
		}
	}
	return most
}

@(private)
line_break :: proc "contextless" (w: ^Writer, block: ^model.Block) {
	style := w.style
	if w.columns > 0 {
		style_set(w, {})
	}
	w.put("\n")
	indent_write(w, block, false)
	style_set(w, style)
}

// Puts out what is in front of a line, and says how wide that is. The first line of an item has its marker there.
@(private)
indent_write :: proc "contextless" (w: ^Writer, block: ^model.Block, is_first: bool) -> int {
	digits: [16]u8
	marker: string
	switch block.number {
	case 0:            marker = string(block.marker[:block.marker_count])
	case model.BULLET: marker = "•" if w.columns > 0 else "-"
	case model.TASK:   marker = "[ ]"
	case model.DONE:   marker = "[x]"
	case:              marker = fmt.bprintf(digits[:], "%i.", int(block.number))
	}
	width := width_of(transmute([]u8)marker)
	left := max(int(block.left), width + 1 if width > 0 else 0)
	marker_at := left - width - 1 if is_first && width > 0 else left
	for column in 0 ..< marker_at {
		w.put("│" if column < 32 && block.bars & (1 << uint(column)) != 0 else " ")
	}
	if marker_at < left {
		w.put(marker)
		w.put(" ")
	}
	if block.kind == .Code {
		blanks_put(w, CODE_INDENT)
		left += CODE_INDENT
	}
	return left
}

@(private)
blanks_put :: proc "contextless" (w: ^Writer, count: int) {
	for _ in 0 ..< count {
		w.put(" ")
	}
}

@(private)
width_of :: proc "contextless" (text: []u8) -> (width: int) {
	for c in text {
		width += 1 if c & 0xC0 != 0x80 else 0 // not for the rest of a character: [spec:rfc-3629#3]
	}
	return
}

// Strong letters are yellow as well, as our terminal shows no others. Services 9.16 [doc:services/09#9]
style_set :: proc "contextless" (w: ^Writer, style: model.Style) {
	style := style
	style &= {.Strong, .Code}
	if style == w.style {
		return
	}
	if w.columns > 0 {
		w.put("\x1B[0;1;33m" if .Strong in style else "\x1B[0;36m" if .Code in style else "\x1B[0m")
	} else if (.Code in style) != (.Code in w.style) {
		w.put("`")
	}
	w.style = style
}