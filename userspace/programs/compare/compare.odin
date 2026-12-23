/*
Shows how two texts differ. Services 47

  compare.odin  the files, the keys and the mouse
  view.odin     the window
  rows.odin     what stands in each row
*/
package compare

import "lib:app"
import "lib:diff"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

BYTES_MOST :: 16 << 20 // our choice: of one file
LINES_MOST :: 1 << 20 // our choice: of both, so that all fits into the 128 MiB of a task
STEPS_MOST :: 1 << 26 // our choice: one to three seconds, the more the larger the files are
ASIDE      :: 8 // our choice: columns that a key moves
#assert(2 * BYTES_MOST + LINES_MOST * (size_of(diff.Line) + 2 * size_of(i32) + size_of(Row)) < 80 << 20)

// Which view the user wants. `Fitting` is by the width of the window.
View :: enum u8 {
	Fitting,
	Side_By_Side,
	Unified,
}

File :: struct {
	using text: diff.Text,
	measure:    Measure,
	room:       []diff.Line, // of the lines
	refused:    string, // why it cannot be shown
	name_bytes: [ipc.PATH_BYTES_MOST + 24]u8,
	name:       string,
}

g_ui: ui.Context
g_files: [2]File // the old and the new one
g_refused: string // why nothing is shown, if it is not for one of them
g_rows: []Row // room for them
g_count: int // of rows
g_hunks: int
g_hunk: int // the one that the user is at, from 1. 0: before the first
g_changed: [2]int // lines that are only in this text
g_view: View
g_unified: bool // what is on show
g_top: int // the first row on show
g_left: int // the first column
g_fitting: int // rows that fit
g_columns_most: int // of the longest line, with what may be said behind it

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "compare")
	ipc.drop_accept(.Reads)
	g_refused = "Comparing..."
	window_draw()
	g_refused = files_compare()
	window_draw()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event) || key != 0
			key_take(key)
			if event.kind == .Drop {
				files_drop(int(event.x))
				stale = true
			}
			if event.kind == .Button {
				window_draw()
			}
		}
		if stale || idle { // waking for nothing may mean a new size
			window_draw()
		}
		app.wait()
	}
}

// Two files take the place of both, and one that of the one on whose side it was dropped.
files_drop :: proc "contextless" (x: int) {
	if app.g_dropped_count == 0 {
		return
	}
	for &file in g_files {
		if file.bytes != nil {
			ipc.memory_free(raw_data(file.bytes), max(len(file.bytes), 1))
		}
		if file.room != nil {
			ipc.memory_free(([^]u8)(raw_data(file.room)), len(file.room) * size_of(diff.Line))
		}
		file = {}
	}
	if g_rows != nil {
		ipc.memory_free(([^]u8)(raw_data(g_rows)), len(g_rows) * size_of(Row))
	}
	g_rows, g_count, g_hunks, g_hunk, g_changed = nil, 0, 0, 0, {}
	g_top, g_left, g_columns_most = 0, 0, 0
	if app.g_dropped_count == 1 && app.g_folder_count == 2 {
		side := 0 if x < int(ipc.g_window.width) / 2 else 1
		ipc.files_leave(&app.g_folders[side])
		app.g_folders[side] = app.g_dropped[0]
		app.g_dropped_count = 0
	} else {
		app.dropped_take()
	}
	g_refused = "Comparing..."
	window_draw()
	g_refused = files_compare()
}

// Returns why there is nothing to show, or "".
files_compare :: proc "contextless" () -> string {
	if app.g_folder_count != 2 {
		return "It needs two files: compare <old> <new>"
	}
	for &file, i in g_files {
		f := &app.g_folders[i]
		file.name = fmt.bprintf(file.name_bytes[:], "%i:/%s", int(f.volume), string(f.root[:f.root_count]))
		file.refused = file_load(&file, &f.files)
	}
	old, new := &g_files[0], &g_files[1]
	if old.refused != "" || new.refused != "" {
		return "These cannot be compared"
	}
	if string(old.bytes) == string(new.bytes) {
		return "The files are the same"
	}
	lines := old.measure.lines + new.measure.lines
	if lines > LINES_MOST {
		return "Both files together have more than a million lines"
	}
	for &file in g_files {
		count := file.measure.lines
		room := ([^]diff.Line)(ipc.memory_new(max(count, 1) * size_of(diff.Line)))
		file.room = room[:max(count, 1)]
		file.text, _ = diff.text_split(file.bytes, room[:count])
	}
	work := diff.work_count(old, new)
	memory := ipc.memory_new(work * size_of(i32))
	diff.compare(old, new, ([^]i32)(memory)[:work], STEPS_MOST)
	ipc.memory_free(memory, work * size_of(i32))
	for file, i in g_files {
		for line in file.lines[:file.count] {
			g_changed[i] += 1 if line.changed else 0
		}
	}
	g_columns_most = max(old.measure.columns, new.measure.columns)
	if ends := old.measure.ends + new.measure.ends; card(ends) > 1 {
		g_columns_most += END_COLUMNS
	}
	g_rows = ([^]Row)(ipc.memory_new(lines * size_of(Row)))[:lines]
	g_count, g_hunks = rows_build(old, new, g_rows, g_unified)
	hunk_show(1)
	return ""
}

file_load :: proc "contextless" (file: ^File, f: ^ipc.Files) -> string {
	if error := ipc.fs_call(f, .Open); error != .None {
		return ipc.fs_error_text(error)
	}
	if f.channel.is_directory {
		return "That is a folder"
	}
	if f.channel.size > BYTES_MOST {
		return "It has more than 16 MiB"
	}
	size := int(f.channel.size)
	file.bytes = ipc.memory_new(max(size, 1))[:size]
	if count, error := ipc.fs_load(f, file.bytes); count < size {
		return ipc.fs_error_text(error if error != .None else .Broken)
	}
	error: Text_Error
	file.measure, error = text_measure(file.bytes)
	switch error {
	case .None:
	case .Binary:   return "It is no text: it has zero bytes"
	case .Not_Utf8: return "It is no text in UTF-8"
	}
	return ""
}

key_take :: proc "contextless" (key: keys.Key) {
	page := max(g_fitting - 1, 1)
	switch key {
	case 'q', keys.ESCAPE:                   ipc.exit()
	case 'j', keys.DOWN:                     g_top += 1
	case 'k', keys.UP:                       g_top -= 1
	case ' ', keys.PAGE_DOWN:                g_top += page
	case keys.PAGE_UP:                       g_top -= page
	case keys.CONTROL | 'd':                 g_top += page / 2
	case keys.CONTROL | 'u':                 g_top -= page / 2
	case 'g', keys.HOME:                     g_top = 0
	case 'G', keys.END:                      g_top = g_count
	case 'h', keys.LEFT:                     g_left -= ASIDE
	case 'l', keys.RIGHT:                    g_left += ASIDE
	case '0':                                g_left = 0
	case 'n':                                hunk_show(g_hunk + 1)
	case 'p':
		// First back to the start of this one, if that is above.
		hunk_show(g_hunk if hunk_find(g_rows[:g_count], g_hunk) < g_top else g_hunk - 1)
	case 'w':                                g_view = .Side_By_Side if g_unified else .Unified
	}
	view_settle()
}

hunk_show :: proc "contextless" (hunk: int) {
	if hunk >= 1 && hunk <= g_hunks {
		g_hunk = hunk
		g_top = hunk_find(g_rows[:g_count], hunk) - diff.CONTEXT
	}
}

// Keeps what is on show within the texts. Once the hunk that the user was at has left the window, it is the first
// one in there, or else the last one above.
view_settle :: proc "contextless" () {
	g_top = clamp(g_top, 0, max(g_count - g_fitting, 0))
	if g_count == 0 || g_fitting == 0 {
		return
	}
	first := 0
	for row in g_rows[g_top:min(g_top + g_fitting, g_count)] {
		if row.kind == .Equal {
			continue
		}
		if int(row.hunk) == g_hunk {
			return
		}
		first = int(row.hunk) if first == 0 else first
	}
	g_hunk = first if first != 0 else int(g_rows[g_top].hunk)
}
