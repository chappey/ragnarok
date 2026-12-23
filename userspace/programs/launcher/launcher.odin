// A chooser for the programs, the open windows and the power actions, filtered by typing.
// It starts what is in the folders it was given. For all else its exit status says what was chosen.
// With the argument "wallpapers" those folders have pictures instead, and one of them goes behind the windows.
package launcher

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:tool"
import "lib:ui"

NAME_MOST    :: 64
ITEMS_MOST   :: 512
ENDING_MOST  :: 5 // of the names of files
VOLUME_WIDTH :: 12 // characters
ENTRIES_MOST :: 4096 // looked at in a folder, as a damaged one may have no end
#assert(NAME_MOST + 8 <= ipc.STATUS_BYTES_MOST) // "open <name>"

Tab :: enum {
	Apps,
	Windows,
	Power,
}

Item :: struct {
	tab:    Tab,
	folder: int, // of an app, in app.g_folders. The window manager opens those of the first, the system's
	number: u32, // of a window
	ending: string, // of the name of the file
	name:   [NAME_MOST]u8,
	length: int,
}

g_items: [ITEMS_MOST]Item
g_item_count: int
g_matches: [ITEMS_MOST]int
g_query: ui.Field
g_tab: Tab
g_list: ui.List // of the matches
g_ui: ui.Context
g_wrong: string // why the last choice did not start
g_wallpapers: bool

@(rodata)
PROGRAM_ENDINGS := [1]string{".exe"}
@(rodata)
PICTURE_ENDINGS := [3]string{".png", ".jpg", ".jpeg"}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "launcher")
	args_read()
	if !g_wallpapers {
		item_add({tab = .Power}, "Restart")
		item_add({tab = .Power}, "Power off")
	}
	// Last, so that a flood of programs cannot push out the other lists.
	apps_read()
	matches_find()
	for {
		due, idle := false, true
		for event, key in app.next() {
			idle = false
			due |= ui.event(&g_ui, event)
			if key != 0 {
				g_wrong = ""
				key_handle(key)
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		if due || idle { // waking for nothing may mean a new size
			view_draw()
		}
		app.wait()
	}
}

item_add :: proc "contextless" (item: Item, name: string) {
	if g_item_count == ITEMS_MOST {
		return
	}
	added := &g_items[g_item_count]
	added^ = item
	added.length = copy(added.name[:], name)
	g_item_count += 1
}

item_name :: proc "contextless" (item: ^Item) -> string {
	return string(item.name[:item.length])
}

apps_read :: proc "contextless" () {
	endings := PICTURE_ENDINGS[:] if g_wallpapers else PROGRAM_ENDINGS[:]
	for index in 0 ..< app.g_folder_count {
		folder := &app.g_folders[index]
		if ipc.fs_call(&folder.files, .Open) != .None {
			continue
		}
		for _ in 0 ..< ENTRIES_MOST {
			if ipc.fs_call(&folder.files, .Next) != .None {
				break
			}
			c := folder.channel
			file := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
			ending := ""
			for candidate in endings {
				if fmt.ends_fold(file, candidate) {
					ending = candidate
				}
			}
			if c.is_directory || ending == "" || len(file) == len(ending) {
				continue
			}
			name := file[:len(file) - len(ending)]
			if len(name) > NAME_MOST || (index == 0 && !g_wallpapers && !stands_alone(name)) {
				continue
			}
			item_add({tab = .Apps, folder = index, ending = ending}, name)
		}
	}
}

// Whether a program of the system makes sense when it is started by itself.
stands_alone :: proc "contextless" (name: string) -> bool {
	for app in tool.apps {
		if app.alone && fmt.equal_fold(name, app.name) {
			return true
		}
	}
	return false
}

// Windows come as "<number> <title>". The paths of folders begin with a digit too, but have a colon there.
args_read :: proc "contextless" () {
	at := 0
	for arg in ipc.arg_next(&at) {
		if arg == "wallpapers" {
			g_wallpapers = true
		}
		number, digits := fmt.read_u64(arg)

		if digits > 0 && digits < len(arg) && arg[digits] == ' ' && number <= u64(max(u32)) {
			item_add({tab = .Windows, number = u32(number)}, arg[digits + 1:])
		}
	}
}

matches_find :: proc "contextless" () {
	query := ui.field_text(&g_query)
	g_list = {}
	for begins in ([2]bool{true, false}) {
		for &item, index in g_items[:g_item_count] {
			found := fmt.find_fold(item_name(&item), query)
			if item.tab == g_tab && found >= 0 && (found == 0) == begins {
				g_matches[g_list.count] = index
				g_list.count += 1
			}
		}
	}
}

key_handle :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE: ipc.exit()
	case '\n':        choose()
	case '\t':
		if !g_wallpapers {
			tab_show(Tab((int(g_tab) + 1) % len(Tab)))
		}
	case:
		if !ui.list_key(&g_list, key, letters = false) && ui.field_key(&g_query, key) {
			matches_find()
		}
	}
}

tab_show :: proc "contextless" (tab: Tab) {
	g_tab = tab
	matches_find()
}

choose :: proc "contextless" () {
	if g_list.picked >= g_list.count {
		return
	}
	item := &g_items[g_matches[g_list.picked]]
	name := item_name(item)
	switch item.tab {
	case .Apps:
		if item.folder == 0 && !g_wallpapers {
			// Volumes may list in capitals, but a program of the system is called in lower case.
			for &character in item.name[:item.length] {
				character = fmt.lower(character)
			}
			ipc.status_set("open ", name)
			break
		}
		file: [NAME_MOST + ENDING_MOST]u8
		count := copy(file[:], name)
		count += copy(file[count:], item.ending)
		ipc.run_begin({.Wallpaper} if g_wallpapers else {})
		if g_wallpapers {
			ipc.run_add("wallpaper")
		}
		ipc.run_give(&app.g_folders[item.folder].files, string(file[:count]))
		ipc.run_end()
		error := ipc.request(.Run)
		g_wrong = ipc.fs_error_text(error)
		if error != .None {
			return
		}
		if g_wallpapers {
			app.g_trouble_count = 0
			return // it stays, to try another one
		}
	case .Windows:
		text: [20]u8
		ipc.status_set(fmt.bprintf(text[:], "window %i", item.number))
	case .Power:
		ipc.status_set("restart" if name == "Restart" else "poweroff")
	}
	ipc.exit()
}

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	input := draw.split_top(&area, ui.line_height(&g_ui) + 2 * theme.PADDING)
	ui.text_input(&g_ui, ui.panel(&g_ui, input, theme.SURFACE), "> ", &g_query)
	draw.split_top(&area, theme.GAP_OUT)
	status := ui.status_bar(&g_ui, &area)

	if g_list.count == 0 {
		empty := area
		ui.label(&g_ui, ui.line_take(&g_ui, &empty), " No PNG or JPEG pictures in /wallpapers" if g_wallpapers && g_query.count == 0 else " No matches", theme.MUTED)
	}
	rows, click := ui.list(&g_ui, area, &g_list)
	for row, index in ui.list_row(&rows) {
		item_draw(row, &g_items[g_matches[index]])
	}
	tab := status_draw(status)
	app.frame_end(&g_ui)
	if tab != g_tab {
		tab_show(tab)
		view_draw()
	} else if click != .None {
		choose()
	}
}

item_draw :: proc "contextless" (row: draw.Rect, item: ^Item) {
	row := row
	if item.folder != 0 || g_wallpapers {
		volume: ui.Phrase
		ui.phrase_add(&volume, "volume ")
		ui.phrase_number(&volume, u64(app.g_folders[item.folder].volume))
		ui.label(&g_ui, draw.split_right(&row, ui.columns(&g_ui, VOLUME_WIDTH)), ui.phrase_text(&volume), theme.MUTED, .Right)
	}
	name := item_name(item)
	text: [NAME_MOST]u8
	for i in 0 ..< len(name) {
		text[i] = fmt.lower(name[i]) if item.tab == .Apps && !g_wallpapers else name[i]
	}
	ui.label(&g_ui, row, string(text[:len(name)]))
}

// Returns the tab that was clicked, or else the one on show.
status_draw :: proc "contextless" (r: draw.Rect) -> (tab: Tab) {
	r := r
	tab = g_tab
	wrong := g_wrong if g_wrong != "" else string(app.g_trouble[:app.g_trouble_count])
	if wrong != "" {
		ui.label(&g_ui, r, wrong, theme.ERR)
		return
	}
	count: ui.Phrase
	ui.phrase_number(&count, u64(g_list.count))
	ui.phrase_add(&count, " match" if g_list.count == 1 else " matches")
	ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, 12)), ui.phrase_text(&count), theme.MUTED_HI, .Right)
	if g_wallpapers {
		ui.label(&g_ui, r, "Wallpapers", theme.ACCENT)
		return
	}
	for title, i in ([Tab]string{.Apps = "Apps", .Windows = "Windows", .Power = "Power"}) {
		place := draw.split_left(&r, ui.columns(&g_ui, len(title) + 2))
		if ui.button(&g_ui, draw.inset(place, theme.GAP_IN / 2), title, i == g_tab, theme.MUTED_HI) {
			tab = i
		}
	}
	return
}
