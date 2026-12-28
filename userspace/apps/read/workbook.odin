package read

import "lib:document/model"
import "lib:document/office"
import "lib:document/sheet"
import "lib:encoding/xml"
import "lib:ipc"

// Workbooks of office programs, only to look at: each sheet is a heading and a table of the results that are in the file.

GAP_CELLS_MOST :: COLUMNS_MOST // our choice: signs between two cells that are far from each other

@(private = "file")
Rows :: struct {
	b:           ^model.Document,
	m:           ^sheet.Import,
	hour_24:     bool,
	row, column: int, // of the last cell
}

// An error if there is nothing to show, with a text about it.
workbook_read :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64) -> (error: office.Error, text: string) {
	memory, failed := ipc.memory_try(size_of(sheet.Import))
	if failed != .None {
		return .Damaged, "There is not enough memory for it"
	}
	defer ipc.memory_free(memory, size_of(sheet.Import))
	m, b := (^sheet.Import)(memory), &d.flow
	error = sheet.import_open(m, size, ipc.fs_fill, files, {office_take, office_drop}, office_watch)
	defer sheet.import_close(m)
	if error != .None {
		return error, office.error_text(m, error)
	}
	r := Rows{b = b, m = m, hour_24 = bool(ipc.window_preferences().hour_24)}
	for one, i in m.sheets[:m.sheet_count] {
		if b.is_cut {
			break
		}
		model.gap_want(b, model.GAP_CHAPTER)
		b.next = {kind = .Heading, level = 1}
		text_add(b, one.name)
		text_add(b, " (hidden)" if one.is_hidden else "")
		model.block_end(b)
		model.gap_want(b, 1)
		b.next = {kind = .Row}
		r.row, r.column = -1, 0
		error = office.workbook_read(m, i, &r, cell_add)
		model.block_end(b)
		b.damaged += 1 if error != .None && error != .Stopped else 0
		error = .None
	}
	b.next = {}
	for count, extra in m.extras {
		d.extras += {extra} if count > 0 else {}
	}
	return .None, ""
}

@(private = "file")
cell_add :: proc "contextless" (user_ptr: rawptr, c: ^office.Cell) -> bool {
	r := (^Rows)(user_ptr)
	if c.row != r.row {
		model.block_end(r.b)
		r.row, r.column = c.row, 0
	}
	for _ in 0 ..< min(c.column - r.column, GAP_CELLS_MOST) {
		model.cell_end(r.b)
	}
	r.column = c.column
	buffer: [sheet.SHOW_BYTES]u8
	text_add(r.b, sheet.import_show(r.m, c, r.hour_24, &buffer))
	return !r.b.is_cut
}

@(private = "file")
text_add :: proc "contextless" (b: ^model.Document, text: string) {
	for at := 0; at < len(text); {
		model.char_put(b, xml.char_next(text, &at, false))
	}
}

// lib:document/office calls it as it goes through the file, also where there is nothing to show.
office_watch :: proc "contextless" (_: rawptr) -> bool {
	loading_check()
	return true
}

// Memory only while the file is read
office_take :: proc "contextless" (bytes: int) -> []u8 {
	if !memory_fits(bytes) {
		return nil
	}
	at, error := ipc.memory_try(bytes)
	if error != .None {
		return nil
	}
	g_taken += bytes
	return at[:bytes]
}

office_drop :: proc "contextless" (part: []u8) {
	g_taken -= len(part)
	ipc.memory_free(raw_data(part), len(part))
}