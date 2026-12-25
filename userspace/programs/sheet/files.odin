package sheet

import "lib:app"
import "lib:calc"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:office"
import "lib:sheet"
import "lib:ui"

/*
Files: one that was given by itself, and the folder for sheets, where new ones go. The list and the line for a name are all
that chooses files here, so that something better can take their place: they end in file_load and save_to.
*/

FILE_MOST     :: 32 << 20 // our choice, as the others. More does not fit beside the cells
TEXT_LONG     :: 2 << 20 // from here on the window says that it reads
WORKBOOK_LONG :: 64 * 1024 // the same, packed
SHEETS_MOST   :: 1024 // in the list
ENTRIES_MOST  :: 1 << 16 // that are looked at for it
NAMES_BYTES   :: 64 * 1024
NUMBER_MOST   :: 9999 // in the name of a new sheet

Entry :: struct {
	at, count: u32, // of its name in g_names
}

g_folder: ^ipc.Files // nil: there is nowhere for new sheets
g_files: ^ipc.Files // where the sheet is: that folder, or the file itself
g_single: bool // the latter
g_name: ui.Field
g_kept: bool // the file is there and is this sheet, so saving replaces it
g_stamp: struct {
	size:     u64,
	modified: i64,
}
g_overwrites: bool // the user was told that somebody else has changed the file
g_csv := sheet.Csv{separator = ',', crlf = true}
g_loss_told: bool // the user knows what this CSV does not keep
g_save_waits: bool // a CSV is saved once all is computed
g_before: struct { // what the last five were before Save as
	is_set:       bool,
	name:         ui.Field,
	files:        ^ipc.Files,
	single, kept: bool,
	told:         bool,
}
g_fitted: [calc.COLUMNS_MOST]u8 // the widths of columns that the user has not set. 0 is the usual one
g_names: [NAMES_BYTES]u8
g_names_count: int
g_entries: [SHEETS_MOST]Entry
g_entry_count: int
g_list: ui.List // a new sheet, and g_entries
g_reading: ui.Phrase // what the window says in place of all else while it cannot answer
g_save: ipc.Save
g_output: [4096]u8

is_csv_name :: proc "contextless" (name: string) -> bool {
	return fmt.ends_fold(name, ".csv") || fmt.ends_fold(name, ".tsv")
}

is_sheet_name :: proc "contextless" (name: string) -> bool {
	return fmt.ends_fold(name, ".sheet") || is_csv_name(name)
}

// Finds out what was given, and shows it. Returns why it cannot, or "".
files_open :: proc "contextless" () -> string {
	single: ^app.Folder
	error: ipc.Fs_Error
	for &given in app.g_folders[:app.g_folder_count] {
		found := ipc.fs_call(&given.files, .Open)
		if found == .None && given.channel.is_directory {
			g_folder = &given.files if g_folder == nil else g_folder
		} else if single == nil {
			single, error = &given, found
		}
	}
	if single == nil {
		list_show()
		if g_entry_count == 0 {
			sheet_new()
		}
		return ""
	}
	path := string(single.root[:single.root_count])
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	if error == .Not_Found { // a new one of that name
		if !is_sheet_name(path) {
			return "The name of a new sheet has to end with .sheet or .csv"
		}
		sheet_new()
		g_files, g_single = &single.files, true
		ui.field_set(&g_name, path[start:])
		return ""
	}
	if error != .None {
		return ipc.fs_error_text(error)
	}
	return file_load(&single.files, path[start:], is_single = true)
}

// What was let go over the window
dropped_open :: proc "contextless" () {
	if app.g_dropped_count == 0 {
		return
	}
	app.dropped_take(keep_last = g_folder != nil && app.g_folder_count > 1)
	g_folder, g_files = nil, nil
	if why := files_open(); why != "" {
		list_show()
		if g_folder == nil {
			sheet_new()
		}
		note_set(true, why)
	}
}

// Reads a sheet or a CSV, whatever it is called. Returns why it cannot, or "". What was open is gone then.
file_load :: proc "contextless" (files: ^ipc.Files, name: string, is_single: bool) -> string {
	@(static) said: ui.Phrase
	said = {}
	name := name
	copied: ui.Field
	ui.field_set(&copied, name) // it can be in the list
	name = ui.field_text(&copied)
	path := "" if is_single else name
	if error := ipc.fs_call(files, .Open, path); error != .None {
		return ipc.fs_error_text(error)
	}
	if files.channel.is_directory {
		return "This is a folder"
	}
	size := files.channel.size
	stamp := files.channel.modified
	workbook_forget()
	if head, _ := ipc.fs_read(files, 0, 4); is_workbook_name(name) || office.is_office(string(head)) {
		return workbook_load(files, copied, is_single, -1)
	}
	if size > FILE_MOST {
		return "This file is larger than 32 MiB"
	}
	if size > TEXT_LONG {
		reading_show(name)
	}
	data: []u8
	if size > 0 {
		if data = memory_take(int(size)); data == nil {
			return sheet.refusal_text(.Memory)
		}
	}
	defer if data != nil {
		memory_drop(data)
	}
	count, error := ipc.fs_load(files, data)
	if error != .None {
		return ipc.fs_error_text(error)
	}
	read: sheet.Read_Error
	line: int
	is_text := false
	now_set()
	if sheet.is_sheet(data[:count]) || fmt.ends_fold(name, ".sheet") && count > 0 {
		read, line = sheet.file_read(&g_sheet, data[:count])
	} else {
		is_text = true
		g_csv, read, line = sheet.csv_read(&g_sheet, data[:count], '\t' if fmt.ends_fold(name, ".tsv") else 0)
	}
	if read != .None {
		ui.phrase_add(&said, "Line ")
		ui.phrase_number(&said, u64(line))
		ui.phrase_add(&said, ": ", sheet.read_error_text(read, g_sheet.refusal))
		return ui.phrase_text(&said)
	}
	g_files, g_single, g_name = files, is_single, copied
	g_kept, g_overwrites, g_loss_told = true, false, false
	g_stamp = {size, stamp}
	g_fitted = {}
	view_reset()
	if is_text {
		// A CSV has neither, so this is no change
		for column in 0 ..< g_sheet.column_end {
			g_fitted[column] = u8(max(width_wanted(column, 200, 4) + 1, 6))
		}
		g_sheet.widths = g_fitted
		if has_names(sheet.extent(&g_sheet)) {
			g_sheet.frozen = {0, 1}
			g_first.row, g_cursor.row, g_anchor.row = 1, 1, 1
		}
		if g_csv.is_latin {
			note_set(false, "It was in Windows-1252, and is saved as UTF-8")
		} else if g_sheet.comma {
			note_set(false, "Decimals are behind a comma here")
		}
		if !is_csv_name(name) { // written over it would be something else
			g_kept = false
			name_find(name, plain = true)
			g_files, g_single = g_folder, false
		}
	}
	g_next_minute_us, g_save_waits, g_before.is_set = 0, false, false
	compute_wanted()
	return ""
}

// The window says what it does before something that takes longer than a moment, as it answers nothing meanwhile.
reading_show :: proc "contextless" (name: string) {
	g_note.count = 0
	ui.phrase_add(&g_reading, "Reading ", name, " …")
	view_draw()
	g_reading = {}
}

view_reset :: proc "contextless" () {
	g_mode, g_whole = .Grid, .None
	g_cursor, g_anchor, g_first = {}, {}, g_sheet.frozen
	g_copied.marked, g_copied.cut = false, false
	g_edits += 1
	g_follows = true
}

sheet_new :: proc "contextless" () {
	workbook_forget()
	sheet.clear(&g_sheet)
	g_fitted = {}
	g_csv = {separator = ',', crlf = true}
	g_files, g_single, g_kept, g_overwrites, g_loss_told = g_folder, false, false, false, false
	name_find("sheet", plain = false)
	g_computes, g_stopped, g_save_waits, g_before.is_set = false, false, false, false
	view_reset()
}

// The first of <base>-1.sheet, <base>-2.sheet and so on that is not there, or <base>.sheet if `plain` and that is not.
name_find :: proc "contextless" (name: string, plain: bool) {
	base := name
	for i in 1 ..= min(6, len(name)) { // without its ending
		if name[len(name) - i] == '.' && i < len(name) {
			base = name[:len(name) - i]
			break
		}
	}
	base = ipc.name_cut(base, ipc.NAME_UNITS_MOST - 12)
	for number in (0 if plain else 1) ..= NUMBER_MOST {
		field: ui.Field
		if number == 0 {
			field.count = len(fmt.bprintf(field.bytes[:], "%s.sheet", base))
		} else {
			field.count = len(fmt.bprintf(field.bytes[:], "%s-%i.sheet", base, number))
		}
		g_name = field
		if g_folder == nil || ipc.fs_call(g_folder, .Open, ui.field_text(&field)) != .None {
			return
		}
	}
}

// -- The list --

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(g_names[e.at:][:e.count])
}

list_show :: proc "contextless" () {
	g_entry_count, g_names_count = 0, 0
	if g_folder == nil {
		return
	}
	g_mode = .List
	g_computes, g_save_waits = false, false
	error := ipc.fs_call(g_folder, .Open)
	for left := ENTRIES_MOST; left > 0 && error == .None; left -= 1 {
		if error = ipc.fs_call(g_folder, .Next); error != .None {
			break
		}
		c := g_folder.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !is_sheet_name(name) && !is_workbook_name(name) || g_entry_count == SHEETS_MOST || g_names_count + len(name) > NAMES_BYTES {
			continue
		}
		g_entries[g_entry_count] = {u32(g_names_count), u32(len(name))}
		g_entry_count += 1
		g_names_count += copy(g_names[g_names_count:], name)
	}
	if error != .None && error != .Not_Found { // the second is the end
		note_set(true, ipc.fs_error_text(error))
	}
	dsa.sort(g_entries[:g_entry_count], proc "contextless" (a, b: ^Entry) -> bool {
		return fmt.before_natural(entry_name(a), entry_name(b))
	})
	g_list = {count = g_entry_count + 1}
	for i in 0 ..< g_entry_count { // the one that was open stays picked
		if fmt.equal_fold(entry_name(&g_entries[i]), ui.field_text(&g_name)) {
			g_list.picked = i + 1
		}
	}
}

list_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_list, key) {
		return
	}
	switch key {
	case '\n', 'l', keys.RIGHT:                   list_open()
	case 'n', keys.CONTROL | 'n':                 sheet_new()
	case 'q', keys.ESCAPE, keys.CONTROL | 'q', keys.CONTROL | 'w': ask(.Quit)
	}
}

list_open :: proc "contextless" () {
	if g_list.picked == 0 {
		sheet_new()
		return
	}
	if why := file_load(g_folder, entry_name(&g_entries[g_list.picked - 1]), is_single = false); why != "" {
		note_set(true, why)
	}
}

// -- Saving --

save :: proc "contextless" () {
	name := ui.field_text(&g_name)
	if g_files == nil {
		note_set(true, "There is no folder to save in")
		return
	}
	if is_csv_name(name) && !g_loss_told {
		if loss := sheet.csv_loss(&g_sheet); loss.formulas > 0 || loss.formats || loss.chart {
			g_question = .Loss
			return
		}
	}
	if is_csv_name(name) {
		if size := sheet.csv_size(&g_sheet); size > FILE_MOST {
			megabytes: ui.Phrase
			ui.phrase_number(&megabytes, u64(size >> 20))
			note_set(true, "Not saved: a CSV with all places up to the last cell would have ", ui.phrase_text(&megabytes), " MiB, and 32 is the most")
			return
		}
		if sheet.is_computing(&g_sheet) { // it has the results and nothing else
			compute_wanted()
			g_save_waits = true
			return
		}
	}
	if save_to(g_files, name, g_single, is_new = !g_kept) {
		g_kept = true
	}
}

// The question before a CSV loses something
loss_text :: proc "contextless" () -> (text: ui.Phrase) {
	loss := sheet.csv_loss(&g_sheet)
	if loss.formulas > 0 {
		ui.phrase_number(&text, u64(loss.formulas))
		ui.phrase_add(&text, " formula" if loss.formulas == 1 else " formulas")
	}
	if loss.formats {
		ui.phrase_add(&text, "Number formats" if text.count == 0 else ", number formats" if loss.chart else " and number formats")
	}
	if loss.chart {
		ui.phrase_add(&text, " and the chart" if text.count > 0 else "The chart")
	}
	ui.phrase_add(&text, " would be lost")
	return
}

is_unsaved :: proc "contextless" () -> bool {
	return g_save_waits || sheet.is_modified(&g_sheet)
}

// Does not save what was to be saved once all is computed.
save_forget :: proc "contextless" () {
	if g_save_waits {
		g_save_waits = false
		name_restore()
	}
}

// Offers the name with the ending that keeps everything.
save_as_begin :: proc "contextless" () {
	save_forget()
	if g_folder == nil {
		note_set(true, "There is no folder to save in")
		return
	}
	g_mode = .Save_As
	kept := g_name
	if is_csv_name(ui.field_text(&kept)) {
		name_find(ui.field_text(&kept), plain = true)
	}
	g_input, g_name = g_name, kept
	g_input.after = 0
}

save_as :: proc "contextless" () {
	name := g_input
	text := ui.field_text(&name)
	if !is_sheet_name(text) {
		if !ui.field_put(&name, ".sheet") {
			note_set(true, "This name is too long")
			return
		}
		text = ui.field_text(&name)
	}
	same := !g_single && g_kept && fmt.equal_fold(text, ui.field_text(&g_name))
	was_csv := is_csv_name(ui.field_text(&g_name))
	g_before = {true, g_name, g_files, g_single, g_kept, g_loss_told}
	g_name, g_files, g_single, g_kept = name, g_folder, false, same
	g_loss_told = g_loss_told && same
	if is_csv_name(text) && !was_csv {
		g_csv = {separator = '\t' if fmt.ends_fold(text, ".tsv") else ';' if g_sheet.comma else ',', crlf = true}
	}
	save()
	if g_question == .None && !g_save_waits {
		name_restore()
	}
}

// After Save as: if nothing was saved, it still is the file that it was.
name_restore :: proc "contextless" () {
	b := &g_before
	if b.is_set && !g_kept {
		g_name, g_files, g_single, g_kept, g_loss_told = b.name, b.files, b.single, b.kept, b.told
	}
	b.is_set = false
}

// Writes the sheet in the format that the name asks for. The file on the disk stays as it was until the new one is whole.
save_to :: proc "contextless" (files: ^ipc.Files, name: string, is_single, is_new: bool) -> bool {
	path := "" if is_single else name
	error := ipc.fs_call(files, .Open, path)
	switch {
	case error == .None && is_new && !(is_single && files.channel.size == 0):
		return note_set(true, "Not saved: there already is a ", name, ". Ctrl+Shift+S takes another name")
	case error == .None && !is_new && !g_overwrites && g_stamp != {files.channel.size, files.channel.modified}:
		g_overwrites = true
		return note_set(true, "Not saved: another program has changed the file. Ctrl+S again writes over it")
	case error != .None && error != .Not_Found:
		return note_set(true, "Not saved: ", ipc.fs_error_text(error))
	}
	o := sheet.Output{buffer = g_output[:], flush = proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		return ipc.save_put(&g_save, bytes)
	}}
	if error = ipc.save_begin(&g_save, files, path); error == .None {
		if is_csv_name(name) {
			sheet.csv_write(&g_sheet, g_csv, &o)
		} else {
			sheet.file_write(&g_sheet, &o)
		}
		error = ipc.save_keep(&g_save)
	}
	if error != .None {
		return note_set(true, "Not saved: ", ipc.fs_error_text(error))
	}
	g_overwrites, g_stamp = false, {}
	if ipc.fs_call(files, .Open, path) == .None {
		g_stamp = {files.channel.size, files.channel.modified}
	}
	sheet.saved_set(&g_sheet)
	note_set(false, "Saved ", name)
	return true
}
