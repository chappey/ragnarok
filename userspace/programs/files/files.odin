// A file browser for the folders it was given: looks through them, opens files with
// edit or imgview, makes and renames folders and files, and removes them.
package files

import "lib:app"
import "lib:keys"
import "lib:proto"
import "lib:ui"

// What the keys go to: the list, or a line that is being typed or answered.
Mode :: enum {
	List,
	Filter,
	Make,
	Rename,
	Remove,
}

g_mode: Mode
g_input: Name
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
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
			if g_mode != .List && (event.kind == .Button || event.kind == .Wheel) {
				continue // the question is about the entry that is picked now
			}
			due |= ui.event(&g_ui, event)
			if event.kind == .Key && event.down {
				key_take(key, event.code)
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
		app.wait()
	}
}

key_take :: proc "contextless" (key, usage: u8) {
	if key == 0 && usage != keys.KEY_PAGE_UP && usage != keys.KEY_PAGE_DOWN {
		return
	}
	g_message_count = 0
	if g_mode != .List {
		line_key(key)
		return
	}
	if ui.list_key(&g_list, key, usage) {
		return
	}
	switch key {
	case 'h', keys.LEFT, keys.BACKSPACE: folder_leave()
	case 'l', keys.RIGHT, '\n':          picked_open()
	case '/':                            g_mode = .Filter
	case 'r':                            folder_reread()
	case 'n':
		if change_allowed() {
			g_mode = .Make
			g_input.count = 0
		}
	case 'R':
		if change_allowed() && g_list.count > 0 {
			g_mode = .Rename
			g_input = picked_entry().name
		}
	case 'D':
		if change_allowed() && g_list.count > 0 {
			g_mode = .Remove
		}
	case keys.ESCAPE:
		if g_filter.count == 0 {
			proto.exit()
		}
		g_filter.count = 0
		filter_apply()
	case 'q': proto.exit()
	}
}

line_key :: proc "contextless" (key: u8) {
	if g_mode == .Remove {
		g_mode = .List
		if key == 'y' {
			picked_remove()
		}
		return
	}
	line := &g_filter if g_mode == .Filter else &g_input
	switch key {
	case '\n':
		mode := g_mode
		g_mode = .List
		#partial switch mode {
		case .Make:   folder_make()
		case .Rename: picked_rename()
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
