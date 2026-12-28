package sheet

import "lib:document/formulas"
import "lib:document/sheet"
import "lib:ipc"
import "lib:ui"

/*
Copying and pasting. Other programs get the values as text between tabs. The cells themselves, with formulas and formats,
stay here: if what comes back from the clipboard is the text that was put there, they are pasted instead.
*/

g_copied: struct {
	block:  sheet.Block,
	range:  formulas.Range,
	tab:    ^sheet.Tab,
	marked: bool, // the grid shows what it was, until something changes
	cut:    bool, // it is moved when it is pasted
	edits:  u32, // of when that was
	count:  int, // of the text on the clipboard, which g_clip still has
}

@(private="file")
g_clip: [ipc.CLIP_BYTES_MOST]u8

copy_do :: proc "contextless" (cuts: bool) {
	r := selection()
	end := sheet.extent(&g_sheet).last
	if r.last.row == formulas.ROWS_MOST - 1 {
		r.last.row = max(end.row, r.first.row)
	}
	if r.last.column == formulas.COLUMNS_MOST - 1 {
		r.last.column = max(end.column, r.first.column)
	}
	if !sheet.block_copy(&g_sheet, &g_copied.block, r) {
		note_set(true, sheet.refusal_text(.Memory))
		g_copied.marked = false
		return
	}
	g_copied.range, g_copied.marked, g_copied.cut, g_copied.edits = r, true, cuts, g_edits
	g_copied.tab = g_sheet.tab
	buffer: [formulas.REFERENCE_BYTES]u8
	name := formulas.range_write(&buffer, r)
	note_set(false, "Cut " if cuts else "Copied ", name, ": it moves once you paste it" if cuts else "")
	if !g_has_clipboard {
		return
	}
	is_waiting := sheet.range_waiting(&g_sheet, r)
	o := sheet.Output{buffer = g_clip[:], flush = proc "contextless" (_: rawptr, _: []u8) -> bool {return false}}
	if !is_waiting {
		sheet.range_write(&g_sheet, r, '\t', quotes = false, o = &o)
	}
	count := o.count
	if o.failed || is_waiting {
		text: ui.Phrase
		ui.phrase_add(&text, name, " of a sheet, which ", "was still being computed" if is_waiting else "is too large for the clipboard")
		count = copy(g_clip[:], ui.phrase_text(&text))
		note_set(true, "Copied ", name, " only for this window: ", "others need the results" if is_waiting else "it is too large for others")
	}
	ipc.clip_copy(g_clip[:count])
	g_copied.count = count
}

paste_ask :: proc "contextless" () {
	if g_has_clipboard {
		ipc.clip_request()
		return
	}
	if g_mode == .Grid {
		cells_paste()
	}
}

// It has come.
paste_take :: proc "contextless" () {
	bytes := ipc.clip_pasted()
	if g_mode == .Type {
		text := string(bytes)
		for len(text) > 0 && text[len(text) - 1] == '\n' {
			text = text[:len(text) - 1]
		}
		type_put(text)
		return
	}
	if g_mode != .Grid || g_question != .None {
		return
	}
	if string(bytes) == string(g_clip[:g_copied.count]) && g_copied.count > 0 {
		cells_paste()
		return
	}
	if len(bytes) == 0 {
		note_set(true, "There is no text on the clipboard")
		return
	}
	g_copied.marked = false
	step_begin()
	range, _ := sheet.tsv_paste(&g_sheet, string(bytes), selection().first)
	if step_end() {
		widths_grow(range)
		select(range)
	}
}

@(private="file")
cells_paste :: proc "contextless" () {
	if g_copied.block.range == {} && g_copied.count == 0 && !g_copied.marked {
		note_set(true, "Nothing was copied")
		return
	}
	into := selection()
	columns, rows := formulas.range_size(g_copied.range)
	step_begin()
	range: formulas.Range
	if g_copied.cut && g_copied.edits == g_edits {
		range = {into.first, {into.first.column + i32(columns) - 1, into.first.row + i32(rows) - 1}}
		sheet.range_move(&g_sheet, g_copied.range, into.first, g_copied.tab)
		g_copied.marked, g_copied.cut = false, false
	} else {
		if g_whole != .None { // not again and again to the end of the sheet
			into.last = into.first
		}
		g_copied.cut = false
		range, _ = sheet.block_paste(&g_sheet, &g_copied.block, into)
	}
	if step_end() {
		widths_grow(range)
		select(range)
	}
}
