/*
Shows how two texts or two folders differ, and copies changes from one text to the other. [doc:services/47-compare#47]

  compare.odin   the start, the keys and the mouse
  pair.odin      the two texts: loading and saving
  merge.odin     the changes, and what was copied
  rows.odin      what stands in each row
  words.odin     what differs within a line
  view.odin      the window with two texts
  folders.odin   two folders with all that is in them
  overview.odin  the window with two folders
*/
package compare

import "lib:ipc"
import "lib:text/diff"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

ASIDE      :: 8 // our choice: columns that a key moves
WORK_US    :: 8_000 // our choice: of comparing folders, between two looks at the keys
PICTURE_US :: 100_000 // our choice: between two pictures while that goes on

// Which view the user wants. `Fitting` is by the width of the window.
View :: enum u8 {
	Fitting,
	Side_By_Side,
	Unified,
}

Showing :: enum u8 {
	Pair, // two texts, or why there are none
	Folders,
}

g_ui: ui.Context
g_showing: Showing
g_has_folders: bool // the texts are from two folders, so there is a way back to those
g_refused: string // why there are no texts, if it is not for one of them
g_message: string // until the next key
g_message_good: bool
g_rows: []Row // room for them
g_count: int // of rows
g_hunk: int // the change that the user is at, from 1. 0: before the first
g_view: View
g_unified: bool // what is on show
g_folds: bool // equal lines are folded, but for those where the user wants it the other way
g_top: int // the first row on show
g_left: int // the first column
g_fitting: int // rows that fit
g_columns_most: int // of the longest line, with what may be said behind it

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "compare")
	app.g_closes = .Later
	ipc.drop_accept(.Reads)
	given_compare()
	window_draw()
	drawn_us: u64
	version: int // of the folders in the last picture
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event) || key != 0
			key_take(key)
			#partial switch event.kind {
			case .Drop:
				files_take(0 if int(event.x) < int(ipc.g_window.width) / 2 else 1)
				stale = true
			case .Chosen:
				if app.g_choosing == .Save {
					copy_save()
				} else if app.chosen_drop() {
					files_chosen()
				}
				stale = true
			}
			if event.kind == .Button {
				window_draw()
			}
		}
		if app.g_closes == .Wished {
			app.g_closes = .Later
			quit(discard = false)
			stale = true
		}
		more := g_showing == .Folders && folders_work(WORK_US)
		if g_showing == .Folders && version != g_version && (!more || ipc.now_us() - drawn_us > PICTURE_US) {
			stale = true
		}
		if stale || (idle && !more) { // waking for nothing may mean a new size
			version = g_version
			window_draw()
			drawn_us = ipc.now_us()
		}
		if !more {
			app.wait()
		}
	}
}

// What the program was started with, or what was dropped
given_compare :: proc "contextless" () {
	g_showing, g_has_folders = .Pair, false
	g_refused = "Comparing..."
	window_draw()
	switch app.g_folder_count {
	case 0:
		g_refused = "O opens two texts, or first the old one"
		return
	case 1:
		g_refused = "This is one: O opens the new one"
		g_files[0].name = app.folder_path(&app.g_folders[0], g_files[0].name_bytes[:])
		return
	case 2:
	case:
		g_refused = "It needs two files or two folders, and not more"
		return
	}
	folders := 0
	for &f in app.g_folders[:2] {
		if ipc.fs_call(&f.files, .Open) == .None && f.channel.is_directory {
			folders += 1
		}
	}
	switch folders {
	case 0:
		g_refused = pair_compare("", {})
	case 1:
		g_refused = "One is a file, and the other one a folder"
	case 2:
		g_refused = ""
		g_showing, g_has_folders = .Folders, true
		folders_begin()
	}
}

open_ask :: proc "contextless" () {
	if is_unsaved() {
		message_set("Not saved: 's' saves, and 'R' drops the changes")
		return
	}
	app.choose_open(many = true) // only to read: where to save is asked again
}

// One file is the new one, unless there is no text yet that it could be compared with.
files_chosen :: proc "contextless" () {
	if d := app.g_dropped[:]; app.g_dropped_count == 2 { // they come in the order of the list, which tells nothing
		first, second := ipc.fs_call(&d[0].files, .Open), ipc.fs_call(&d[1].files, .Open)
		if first == .None && second == .None && d[0].channel.modified > d[1].channel.modified {
			d[0], d[1] = d[1], d[0]
		}
	}
	f := &app.g_folders[0].files
	if app.g_folder_count > 0 && !is_unsaved() && ipc.fs_call(f, .Open) == .None && f.channel.is_directory {
		pair_close()
		app.dropped_take()
		given_compare()
		return
	}
	files_take(1)
}

// Two files take the place of both, and one that of the one on this side.
files_take :: proc "contextless" (side: int) {
	if app.g_dropped_count == 0 {
		return
	}
	if is_unsaved() {
		for &f in app.g_dropped[:app.g_dropped_count] {
			ipc.files_leave(&f.files)
		}
		app.g_dropped_count = 0
		message_set("Not saved: 's' saves, and 'R' drops the changes")
		return
	}
	pair_close()
	if app.g_dropped_count == 1 && (app.g_folder_count == 1 || app.g_folder_count == 2) {
		if app.g_folder_count == 2 {
			ipc.files_leave(&app.g_folders[side])
		} else {
			app.g_folders[1 - side] = app.g_folders[0]
		}
		app.g_folders[side] = app.g_dropped[0]
		app.g_folder_count, app.g_dropped_count = 2, 0
	} else {
		app.dropped_take()
	}
	given_compare()
}

message_set :: proc "contextless" (text: string, good := false) {
	g_message, g_message_good = text, good
}

// Leaves the texts for the folders that they are from, or ends the program.
quit :: proc "contextless" (discard: bool) {
	if !discard && is_unsaved() {
		message_set("Not saved: 's' saves, 'Q' drops the changes")
		return
	}
	if g_showing == .Folders || !g_has_folders {
		ipc.exit()
	}
	pair_close()
	g_showing = .Folders
	folders_return()
}

key_take :: proc "contextless" (key: keys.Key) {
	if key == 0 {
		return
	}
	g_message = ""
	if key == 'O' || key == keys.CONTROL | 'o' {
		open_ask()
		return
	}
	if g_showing == .Folders {
		folders_key(key)
		return
	}
	switch key {
	case 'q', keys.ESCAPE: quit(discard = false)
	case 'Q':              quit(discard = true)
	case 'r':              pair_reload(discard = false)
	case 'R':              pair_reload(discard = true)
	}
	if g_count == 0 {
		return
	}
	page := max(g_fitting - 1, 1)
	switch key {
	case 'j', keys.DOWN:      g_top += 1
	case 'k', keys.UP:        g_top -= 1
	case ' ', keys.PAGE_DOWN: g_top += page
	case keys.PAGE_UP:        g_top -= page
	case keys.CONTROL | 'd':  g_top += page / 2
	case keys.CONTROL | 'u':  g_top -= page / 2
	case 'g', keys.HOME:      g_top = 0
	case 'G', keys.END:       g_top = g_count
	case 'h', keys.LEFT:      g_left -= ASIDE
	case 'l', keys.RIGHT:     g_left += ASIDE
	case '0':                 g_left = 0
	case 'n':                 hunk_show(g_hunk + 1)
	case 'p':
		// First back to the start of this one, if that is above.
		hunk_show(g_hunk if hunk_find(g_rows[:g_count], g_hunk) < g_top else g_hunk - 1)
	case 'w': g_view = .Side_By_Side if g_unified else .Unified
	case 'z':
		g_folds = !g_folds
		for &h in g_merge.hunks {
			h.toggled = false
		}
		rows_make()
	case '\n':
		fold_toggle(g_hunk - 1)
		fold_toggle(g_hunk)
	case '>': change_copy(.Old)
	case '<': change_copy(.New)
	case 'u':
		if hunk, ok := merge_undo(&g_merge); ok {
			change_show(hunk)
		} else {
			message_set("Nothing was copied yet")
		}
	case 'U':
		if hunk, ok := merge_redo(&g_merge); ok {
			change_show(hunk)
		} else {
			message_set("Nothing was taken back")
		}
	case 's': save()
	}
	view_settle()
}

// The equal lines behind a change are folded, or no longer.
fold_toggle :: proc "contextless" (hunk: int) {
	if hunk >= 0 && hunk < len(g_merge.hunks) && !fold_is_small(&g_merge, hunk) {
		g_merge.hunks[hunk].toggled = !g_merge.hunks[hunk].toggled
		rows_make()
	}
}

// Copies the change that the user is at, but none that is out of sight.
change_copy :: proc "contextless" (from: From) {
	at := hunk_find(g_rows[:g_count], g_hunk)
	switch {
	case g_hunk == 0:
		hunk_show(1)
		message_set("This is the first change")
	case at >= g_top + g_fitting || (at < g_top && !(int(g_rows[g_top].hunk) == g_hunk && is_changed(g_rows[g_top]))):
		hunk_show(g_hunk)
		message_set("This is the change: press it again to copy")
	case !hunk_copy(&g_merge, g_hunk, from):
		message_set("Both sides are the same here now: 'u' takes back what was copied")
	case:
		change_show(g_hunk)
		if side := 1 if from == .Old else 0; !g_files[side].files.writable {
			message_set("Copied. That file can only be read, so 's' asks where to save it")
		}
	}
}

// After a change was copied, or that was taken back
change_show :: proc "contextless" (hunk: int) {
	rows_make()
	if at := hunk_find(g_rows[:g_count], hunk); at < g_top || at >= g_top + g_fitting {
		hunk_show(hunk)
	}
	g_hunk = hunk
}

// Makes the rows anew, and stays at the same lines.
rows_make :: proc "contextless" () {
	at: Row
	if g_count > 0 {
		at = g_rows[clamp(g_top, 0, g_count - 1)]
	}
	had := g_count > 0
	g_map_height = 0
	g_count = rows_build(&g_merge, g_rows, g_unified, g_folds)
	if had {
		g_top = row_find(g_rows[:g_count], at)
	}
}

hunk_show :: proc "contextless" (hunk: int) {
	if hunk >= 1 && hunk < len(g_merge.hunks) {
		g_hunk = hunk
		g_top = hunk_find(g_rows[:g_count], hunk) - diff.CONTEXT
	}
}

// Keeps what is on show within the texts. Once the change that the user was at has left the window, it is the first
// one in there, or else the last one above.
view_settle :: proc "contextless" () {
	g_top = clamp(g_top, 0, max(g_count - g_fitting, 0))
	if g_count == 0 || g_fitting == 0 {
		return
	}
	first := 0
	for row in g_rows[g_top:min(g_top + g_fitting, g_count)] {
		if !is_changed(row) {
			continue
		}
		if int(row.hunk) == g_hunk {
			return
		}
		first = int(row.hunk) if first == 0 else first
	}
	g_hunk = first if first != 0 else int(g_rows[g_top].hunk)
}
