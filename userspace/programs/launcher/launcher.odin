// A chooser for the programs, the open windows and the power actions, filtered by typing.
// It starts what is in the folders it was given. For all else its exit status says what was chosen.
// With the argument "wallpapers" those folders have pictures instead, and one of them goes behind the windows.
package launcher

import "lib:app"
import "lib:draw"
import "lib:keys"
import "lib:proto"
import "lib:theme"
import "lib:ui"

NAME_MOST    :: 64
ITEMS_MOST   :: 512
VOLUME_WIDTH :: 12 // characters
ENTRIES_MOST :: 4096 // looked at in a folder, as a damaged one may have no end
#assert(NAME_MOST + 8 <= proto.STATUS_BYTES_MOST) // "open <name>"

Tab :: enum {
	Apps,
	Windows,
	Power,
}

Item :: struct {
	tab:    Tab,
	folder: int, // of an app, in app.g_folders. The window manager opens those of the first, the system's
	number: u32, // of a window
	name:   [NAME_MOST]u8,
	length: int,
}

// These make no sense when started by themselves.
@(rodata)
HIDDEN := [?]string{"exfat", "fat", "net", "audio", "wm", "tools", "edit", "imgview", "launcher", "wallpaper", "screenshot"}

g_items: [ITEMS_MOST]Item
g_item_count: int
g_matches: [ITEMS_MOST]int
g_query: ui.Field
g_tab: Tab
g_list: ui.List // of the matches
g_ui: ui.Context
g_wrong: string // why the last choice did not start
g_wallpapers: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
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
			if key != 0 || event.kind == .Key && event.down {
				g_wrong = ""
				key_handle(key, event.code)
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
	ending := ".png" if g_wallpapers else ".exe"
	for index in 0 ..< app.g_folder_count {
		folder := &app.g_folders[index]
		if proto.fs_call(&folder.files, .Open) != .None {
			continue
		}
		for _ in 0 ..< ENTRIES_MOST {
			if proto.fs_call(&folder.files, .Next) != .None {
				break
			}
			c := folder.channel
			file := string(c.name[:min(c.name_count, proto.NAME_BYTES_MOST)])
			if c.is_directory || len(file) <= 4 || !text_equal(file[len(file) - 4:], ending) {
				continue
			}
			name := file[:len(file) - 4]
			if len(name) > NAME_MOST || (index == 0 && !g_wallpapers && name_is_hidden(name)) {
				continue
			}
			item_add({tab = .Apps, folder = index}, name)
		}
	}
}

name_is_hidden :: proc "contextless" (name: string) -> bool {
	for hidden in HIDDEN {
		if text_equal(name, hidden) {
			return true
		}
	}
	return false
}

// Windows come as "<number> <title>". The paths of folders begin with a digit too, but have a colon there.
args_read :: proc "contextless" () {
	at := 0
	for arg in proto.arg_next(&at) {
		if arg == "wallpapers" {
			g_wallpapers = true
		}
		number: u64
		digits := 0
		for digits < len(arg) && arg[digits] >= '0' && arg[digits] <= '9' && number <= u64(max(u32)) {
			number = number * 10 + u64(arg[digits] - '0')
			digits += 1
		}
		if digits > 0 && digits < len(arg) && arg[digits] == ' ' && number <= u64(max(u32)) {
			item_add({tab = .Windows, number = u32(number)}, arg[digits + 1:])
		}
	}
}

lower :: proc "contextless" (character: u8) -> u8 {
	return character + 'a' - 'A' if character >= 'A' && character <= 'Z' else character
}

text_equal :: proc "contextless" (a, b: string) -> bool {
	return len(a) == len(b) && text_find(a, b) == 0
}

// Where the part first is in the text, without regard to case, or -1.
text_find :: proc "contextless" (text, part: string) -> int {
	outer: for start in 0 ..= len(text) - len(part) {
		for i in 0 ..< len(part) {
			if lower(text[start + i]) != lower(part[i]) {
				continue outer
			}
		}
		return start
	}
	return -1
}

matches_find :: proc "contextless" () {
	query := ui.field_text(&g_query)
	g_list = {}
	for begins in ([2]bool{true, false}) {
		for &item, index in g_items[:g_item_count] {
			found := text_find(item_name(&item), query)
			if item.tab == g_tab && found >= 0 && (found == 0) == begins {
				g_matches[g_list.count] = index
				g_list.count += 1
			}
		}
	}
}

key_handle :: proc "contextless" (key, usage: u8) {
	switch key {
	case keys.ESCAPE: proto.exit()
	case '\n':        choose()
	case '\t':
		if !g_wallpapers {
			tab_show(Tab((int(g_tab) + 1) % len(Tab)))
		}
	case:
		if !ui.list_key(&g_list, key, usage, letters = false) && ui.field_key(&g_query, key) {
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
				character = lower(character)
			}
			proto.status_set("open ", name)
			break
		}
		file: [NAME_MOST + 4]u8
		count := copy(file[:], name)
		count += copy(file[count:], ".png" if g_wallpapers else ".exe")
		proto.run_begin({.Wallpaper} if g_wallpapers else {})
		if g_wallpapers {
			proto.run_add("wallpaper")
		}
		proto.run_give(&app.g_folders[item.folder].files, string(file[:count]))
		proto.run_end()
		if error := proto.request(.Run); error != .None {
			g_wrong = proto.fs_error_text(error)
			return
		}
		if g_wallpapers {
			app.g_trouble_count = 0
			return // it stays, to try another one
		}
	case .Windows:
		digits: [20]u8
		proto.status_set("window ", proto.format_u64(&digits, u64(item.number)))
	case .Power:
		proto.status_set("restart" if name == "Restart" else "poweroff")
	}
	proto.exit()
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
		ui.label(&g_ui, ui.line_take(&g_ui, &empty), " No PNG pictures in /wallpapers" if g_wallpapers && g_query.count == 0 else " No matches", theme.MUTED)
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
		text[i] = lower(name[i]) if item.tab == .Apps && !g_wallpapers else name[i]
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
