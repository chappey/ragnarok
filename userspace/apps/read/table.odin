package read

import "lib:document/model"

/*
Tables of a book, whose rows are blocks of text with a sign between two cells. Here the signs of all rows come to stand
one below the other: a sign is moved to the right by what its cell lacks. The text stays as it is, so the search and
the clipboard know nothing of it.
*/

TABLES_MOST  :: 512 // our choice. The rows of any others follow their text
COLUMNS_MOST :: 16 // our choice: a table with more is not aligned
LAST_LEAST   :: 8 // our choice: characters that have room behind a sign, or it stays where its text ends

Table :: struct {
	first, end: int, // blocks
	stops:      [COLUMNS_MOST]int, // where each sign stands, in 1/64 of a pixel from the start of the row
	count:      int, // of them, as far as they fit into the window
}

// Finds the tables of a new book: rows that follow each other without a gap.
tables_find :: proc "contextless" (f: ^Flow) {
	f.table_count = 0
	for &block, i in f.blocks[:f.block_count] {
		block.table = 0
		if block.kind != .Row {
			continue
		}
		last := &f.tables[max(f.table_count - 1, 0)]
		if f.table_count == 0 || last.end != i || block.gap > 0 || block.left != f.blocks[last.first].left {
			if f.table_count == TABLES_MOST {
				return
			}
			last = &f.tables[f.table_count]
			last^ = {first = i}
			f.table_count += 1
		}
		last.end = i + 1
		block.table = u16(f.table_count)
	}
}

// Measures them for the size of the letters and the width of now.
tables_settle :: proc "contextless" (f: ^Flow) {
	for &t in f.tables[:f.table_count] {
		t.count = 0 // so that the letters below are as wide as they are
		cells: [COLUMNS_MOST]int // the widest of each column, up to the sign
		count, is_wide := 0, false
		for &block in f.blocks[t.first:t.end] {
			pen := pen_open(f, &block, int(block.first))
			column, x := 0, 0
			for at := int(block.first); at < int(block.end) && !is_wide; {
				char, _, width := pen_next(&pen, &at)
				if char != model.CELL_SIGN {
					x += width
					continue
				}
				if column == COLUMNS_MOST {
					is_wide = true
					break
				}
				cells[column] = max(cells[column], x)
				column, x = column + 1, 0
				count = max(count, column)
			}
		}
		sign, x := char_width(.Code, model.CELL_SIGN, false), 0
		room := (f.width - left_of(&f.blocks[t.first], f.width)) * 64
		for i in 0 ..< (count if !is_wide else 0) {
			x += cells[i]
			t.stops[i] = x
			x += sign
			if x + LAST_LEAST * sign > room {
				break
			}
			t.count = i + 1
		}
	}
}