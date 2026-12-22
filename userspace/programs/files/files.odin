// A file browser for the folders it was given: looks through them, opens files with
// edit or imgview, makes and renames folders and files, and removes them.
package files

import "lib:app"
import "lib:keys"
import "lib:proto"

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

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	app.open(start, "files")
	g_at = 0 if app.g_folder_count == 1 else TOP
	folder_read("")
	if app.g_folder_count == 0 {
		message_set("Nothing to browse: start it with --dir and a folder")
	}
	for {
		for event, key in app.next() {
			#partial switch event.kind {
			case .Key:
				if event.down {
					key_take(key, int(event.code))
				}
			case .Button:
				if event.down && event.code == 1 && g_mode == .List {
					_, row := app.cell_at(event)
					click_take(row)
				}
			case .Wheel:
				if g_mode == .List {
					list_scroll(-int(event.y))
				}
			}
		}
		if app.g_trouble_count > 0 {
			message_set(string(app.g_trouble[:app.g_trouble_count]))
			app.g_trouble_count = 0
		}
		draw()
		app.wait()
	}
}

key_take :: proc "contextless" (key: u8, code: int) {
	page := max(list_height() / 2, 1)
	if key == 0 && code != keys.KEY_PAGE_UP && code != keys.KEY_PAGE_DOWN {
		return
	}
	g_message_count = 0
	if g_mode != .List {
		line_key(key)
		return
	}
	switch code {
	case keys.KEY_PAGE_UP:   list_move(-page)
	case keys.KEY_PAGE_DOWN: list_move(page)
	}
	switch key {
	case 'j', keys.DOWN:                 list_move(1)
	case 'k', keys.UP:                   list_move(-1)
	case keys.DELETE:                    list_move(page)
	case keys.CONTROL_U:                 list_move(-page)
	case 'g':                            list_move(-ENTRIES_MOST)
	case 'G':                            list_move(ENTRIES_MOST)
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
		if change_allowed() && g_shown_count > 0 {
			g_mode = .Rename
			g_input = picked_entry().name
		}
	case 'D':
		if change_allowed() && g_shown_count > 0 {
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
	case keys.BACKSPACE:
		// A whole character of UTF-8, not only its last byte.
		for line.count > 0 {
			line.count -= 1
			if line.bytes[line.count] & 0xC0 != 0x80 {
				break
			}
		}
	case ' ' ..= '~':
		if line.count < len(line.bytes) {
			line.bytes[line.count] = key
			line.count += 1
		}
	case:
		return
	}
	if g_mode == .Filter {
		filter_apply()
	}
}

click_take :: proc "contextless" (row: int) {
	index := g_top + row - 1
	if row < 1 || row > list_height() || index >= g_shown_count {
		return
	}
	g_message_count = 0
	if index == g_picked {
		picked_open()
	} else {
		g_picked = index
	}
}
