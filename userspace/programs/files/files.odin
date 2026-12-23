// A file browser for the folders it was given: looks through them, opens files with
// edit, read, imgview, play or hexedit, makes and renames folders and files, and removes them.
package files

import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

// What the keys go to: the list, or a line that is being typed or answered.
Mode :: enum {
	List,
	Filter,
	Make_File,
	Make_Folder,
	Rename,
	Remove,
	Unpack,
}

g_mode: Mode
g_input: Name
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "files")
	g_at = 0 if app.g_folder_count == 1 else TOP
	folder_read("")
	if app.g_folder_count == 0 {
		message_set("Nothing to browse: start it with --dir and a folder")
	}
	for {
		due, idle := false, true
		for event, key in app.next() {
			idle = false
			if g_mode != .List && g_mode != .Remove && g_mode != .Unpack && (event.kind == .Button || event.kind == .Wheel) {
				continue // what is typed is about the entry that is picked now
			}
			due |= ui.event(&g_ui, event)
			if event.kind == .Key && event.down {
				key_take(key)
			} else if key != 0 && g_mode == .List { // it repeats: only moving does
				ui.list_key(list_now(), key)
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		if app.g_trouble_count > 0 {
			message_set(string(app.g_trouble[:app.g_trouble_count]))
			app.g_trouble_count = 0
			due = true
		}
		if due || idle { // waking for nothing may mean a new size
			view_draw()
		}
		if unpack_follow() { // what a drawing may have learned
			view_draw()
		}
		app.wait()
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	if key == 0 {
		return
	}
	if g_unpacks {
		if key == keys.ESCAPE || key == 'q' {
			unpack_stop()
		}
		return
	}
	g_message_count = 0
	if g_mode != .List {
		line_key(key)
		return
	}
	if ui.list_key(list_now(), key) {
		return
	}
	if g_archive_memory != nil {
		archive_key(key)
		return
	}
	switch key {
	case 'h', keys.LEFT, keys.BACKSPACE: folder_leave()
	case 'l', keys.RIGHT, '\n':          picked_open()
	case '/':                            g_mode = .Filter
	case 'p':                            picked_play()
	case 'x':                            picked_inspect()
	case 'v':                            picked_read()
	case 'e':                            picked_edit()
	case 'R':                            folder_reread()
	case 'n', 'N':
		if change_allowed() {
			g_mode = .Make_File if key == 'n' else .Make_Folder
			g_input.count = 0
		}
	case 'r':
		if change_allowed() && g_list.count > 0 {
			g_mode = .Rename
			g_input = picked_entry().name
		}
	case 'd':
		if change_allowed() && g_list.count > 0 {
			g_mode = .Remove
		}
	case keys.ESCAPE:
		if g_filter.count == 0 {
			ipc.exit()
		}
		g_filter.count = 0
		filter_apply()
	case 'q': ipc.exit()
	}
}

list_now :: proc "contextless" () -> ^ui.List {
	return &g_archive_list if g_archive_memory != nil else &g_list
}

line_key :: proc "contextless" (key: keys.Key) {
	if g_mode == .Remove || g_mode == .Unpack {
		dialog_answer(ui.dialog_key(key))
		return
	}
	line := &g_filter if g_mode == .Filter else &g_input
	switch key {
	case '\n':
		mode := g_mode
		g_mode = .List
		#partial switch mode {
		case .Make_File:   file_make()
		case .Make_Folder: folder_make()
		case .Rename:      picked_rename()
		}
		return
	case keys.ESCAPE:
		if g_mode == .Filter {
			g_filter.count = 0
			filter_apply()
		}
		g_mode = .List
		return
	}
	if ui.field_key(line, key) && g_mode == .Filter {
		filter_apply()
	}
}

dialog_answer :: proc "contextless" (answer: ui.Answer) {
	mode := g_mode
	if answer != .None {
		g_mode = .List
	}
	if answer == .Yes {
		if mode == .Unpack {
			unpack_begin()
		} else {
			picked_remove()
		}
	}
}
