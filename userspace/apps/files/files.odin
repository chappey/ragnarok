// A file browser for the folders it was given, one or two side by side, as lists or tiles, with places at the left and a
// preview at the right. It opens files with other programs, changes what is there, and keeps what is deleted in a trash.
// Each file here has one part of that; draw.odin puts the window together.
package files

import "lib:ui/app"
import "lib:draw"
import "lib:ipc"
import "lib:system/launch"
import "lib:ui/keys"
import "lib:ui"

// What the keys go to: the list, or a line that is being typed or answered.
Mode :: enum {
	List,
	Filter,
	Make_File,
	Make_Folder,
	Rename,
	Remove,
	Empty, // the trash
	Unpack,
	Path, // to go to
	Rename_Many,
	Sort,
	Open_With,
	Info,
	Replace, // a file that is there, by the one that another program saves
	Give, // a folder that has more in it than the user may think of
}

// Those that ask in a window of their own, on top of the list.
MODES_ON_TOP :: bit_set[Mode]{.Remove, .Empty, .Unpack, .Rename_Many, .Sort, .Open_With, .Info, .Replace, .Give}

g_mode: Mode
g_input: Name
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "files")
	ipc.g_fs_wait = volume_wait
	if !choose_open() {
		ipc.drop_accept(.Reads)
	}
	g = &g_panes[0]
	g.entries = entries_new()
	g.at = 0 if app.g_folder_count == 1 else TOP
	places_read()
	folder_read("")
	if app.g_folder_count == 1 && g.list.count > 0 && launch.usual_for(picked_entry().name) == "files" {
		alone_open()
	}
	if g_choose.on {
		choose_begin()
	} else {
		at := 0
		first, _ := ipc.arg_next(&at)
		// from the window manager. [doc:services/05-wm#5] (5.31)
		if path, shows := ipc.arg_next(&at); first == "show" && shows {
			path_show(path)
		}
	}
	if app.g_folder_count == 0 {
		message_set("Nothing to browse: start it with --dir and a folder")
	}
	woke := true
	for {
		due, idle := false, woke
		closing_follow()
		for event, key in app.next() {
			idle, g_wait.gave_up = false, false
			if (event.kind == .Key && event.down || event.kind == .Button || key != 0) && key != keys.ESCAPE && !choose_is_settled() { // that can only cancel
				continue
			}
			if g_mode != .List && g_mode not_in MODES_ON_TOP && (event.kind == .Button || event.kind == .Wheel) {
				continue // what is typed is about the entry that is picked now
			}
			due |= ui.event(&g_ui, event)
			if event.kind == .Drop {
				for pane, i in g_panes {
					if g_split && draw.contains(pane.area, {int(event.x), int(event.y)}) {
						pane_show(i)
					}
				}
				drop_take()
				due = true
			}
			if event.kind == .Paste {
				paste_take(ipc.clip_pasted())
				due = true
			}
			if event.kind == .Key && event.down {
				if g_choose.on {
					choose_key(key)
				} else {
					key_take(key)
				}
			} else if key != 0 && g_mode == .List { // it repeats: only moving does
				if g_side_on {
					ui.list_key(&g_side_list, key)
				} else if g_choose.typing {
					ui.field_key(&g_choose.name, key)
				} else if !move_key(key) {
					look_key_take(key)
				}
			}
			if event.kind == .Button {
				view_draw()
			}
			if press_event(event) {
				view_draw()
			}
		}
		if app.g_trouble_count > 0 {
			message_set(string(app.g_trouble[:app.g_trouble_count]))
			app.g_trouble_count, g_unpack_failed = 0, true
			due = true
		}
		if due || idle { // waking for nothing may mean a new size
			view_draw()
		}
		if unpack_follow() { // what a drawing may have learned
			view_draw()
		}
		if lacks_follow() {
			view_draw()
		}
		if panes_follow() {
			view_draw()
		}
		counted, counts := info_follow()
		if counted {
			view_draw()
		}
		looked, look_us := look_follow()
		found, places_us := places_follow()
		if looked || found {
			view_draw()
		}
		woke = false
		if counts || looked || found { // look at the keys first
			continue
		}
		if thumbs_follow() {
			view_draw()
			continue
		}
		app.wait(min(look_us - 1, places_us - 1) + 1) // 0 is never, so the largest that there is
		woke = true
	}
}

// Text goes into the line that is being typed. Files are held by us, and pasted by a key of our own.
paste_take :: proc "contextless" (text: []u8) {
	switch g_mode {
	case .Filter:
		ui.field_paste(&g.filter, text)
		filter_apply()
	case .Make_File, .Make_Folder, .Rename, .Path: ui.field_paste(&g_input, text)
	case .Rename_Many:
		if !g_rule_done {
			ui.field_paste(&g_rule[g_rule_part], text)
			rename_check(g_plan, g.entries[:g.count], &g_rule)
		}
	case .List:
		if g_choose.on && g_choose.typing && !g_side_on && !g_choose.done {
			ui.field_paste(&g_choose.name, text)
		}
	case .Remove, .Empty, .Unpack, .Sort, .Open_With, .Info, .Replace, .Give:
	}
}

// The preview is moved by its own keys. False if it is none of them.
look_key_take :: proc "contextless" (key: keys.Key) -> bool {
	switch key {
	case 'J': look_scroll(1)
	case 'K': look_scroll(-1)
	case keys.SHIFT | keys.PAGE_DOWN: look_scroll(max(g_look.rows / 2, 1))
	case keys.SHIFT | keys.PAGE_UP:   look_scroll(-max(g_look.rows / 2, 1))
	case: return false
	}
	return true
}

// Moving about in what is on show. False if the key does something else.
move_key :: proc "contextless" (key: keys.Key) -> bool {
	switch {
	case g_archive_memory != nil: return ui.list_key(&g_archive_list, key)
	case key == 'g':              return false
	case tiled():                 return ui.tiles_key(&g.list, key)
	}
	return ui.list_key(&g.list, key)
}

// The folders at the top have nothing to show but their names.
tiled :: proc "contextless" () -> bool {
	return g.tiles && g.at != TOP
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
	g_message_count, g_told.count = 0, 0
	if g_mode != .List {
		line_key(key)
		return
	}
	if g_side_on {
		side_key(key)
		return
	}
	if move_key(key) || look_key_take(key) {
		return
	}
	switch key { // these are about the window, also while an archive is on show
	case 'p':
		look_toggle()
		return
	case 'b':
		g_side_on, g_side_list.plain = true, false
		return
	case keys.CONTROL | 'b':
		side_toggle()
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
	case 'g':                            g.tiles = !g.tiles
	case keys.HOME:                      g.list.picked = 0
	case keys.END:                       ui.list_move(&g.list, g.list.count)
	case keys.TAB:                       pane_next()
	case 'c', 'm':                       picks_across(cut = key == 'm')
	case keys.CONTROL | 'l':             path_ask()
	case keys.CONTROL | 'w':             pane_close()
	case 'P':                            picked_play()
	case 'B':                            picked_pin()
	case 's':                            sort_ask()
	case 'o':                            with_ask()
	case 'i':                            info_open()
	case 'R':                            rename_many_ask()
	case 'x':                            picked_inspect()
	case 'v':                            picked_read()
	case 'e':                            picked_edit()
	case keys.CONTROL | 'r':             folder_reread()
	case 'n', 'N':
		if change_allowed() {
			g_mode = .Make_File if key == 'n' else .Make_Folder
			g_input.count = 0
		}
	case ' ':
		mark_toggle(g.list.picked)
		ui.list_move(&g.list, 1)
	case keys.CONTROL | 'a':     marks_all()
	case keys.CONTROL | 'c':     held_take(cut = false)
	case keys.CONTROL | 'x':     held_take(cut = true)
	case keys.CONTROL | 'v':     held_paste()
	case 'Z':                    picks_pack()
	case 'T':                    trash_open()
	case 'E':
		if trash_shown() {
			g_mode = .Empty
		}
	case 'r':
		if trash_shown() {
			picks_restore()
		} else if change_allowed() && g.list.count > 0 {
			g_mode = .Rename
			g_input = name_of(picked_entry().name)
		}
	case 'd', keys.DELETE:
		if change_allowed() && g.list.count > 0 {
			if trash_there() {
				picks_trash()
			} else {
				g_mode = .Remove
			}
		}
	case 'D', keys.SHIFT | keys.DELETE:
		if change_allowed() && g.list.count > 0 {
			g_mode = .Remove
		}
	case keys.ESCAPE:
		if g.mark_count > 0 {
			marks_clear()
			return
		}
		if g.filter.count == 0 {
			ipc.exit()
		}
		g.filter.count = 0
		filter_apply()
	case 'q': ipc.exit()
	}
}

line_key :: proc "contextless" (key: keys.Key) {
	#partial switch g_mode {
	case .Remove, .Empty, .Unpack, .Replace, .Give:
		dialog_answer(ui.dialog_key(key))
		return
	case .Rename_Many:
		rename_many_key(key)
		return
	case .Sort:
		sort_key(key)
		return
	case .Open_With:
		with_key(key)
		return
	case .Info:
		info_key(key)
		return
	}
	line := &g.filter if g_mode == .Filter else &g_input
	switch key {
	case '\n':
		mode := g_mode
		g_mode = .List
		#partial switch mode {
		case .Make_File:   file_make()
		case .Make_Folder: folder_make()
		case .Rename:      picked_rename()
		case .Path:        path_go()
		}
		return
	case keys.ESCAPE:
		if g_mode == .Filter {
			g.filter.count = 0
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
		#partial switch mode {
		case .Unpack: unpack_begin()
		case .Empty:  trash_empty()
		case .Remove: picks_delete()
		case .Replace: choose_save_take()
		case .Give: folder_give()
		}
	}
}
