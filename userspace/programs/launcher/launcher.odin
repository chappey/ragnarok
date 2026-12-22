// A chooser for the programs, the open windows and the power actions, filtered by typing.
// It starts what is in the folders it was given. For all else its exit status says what was chosen.
// With the argument "wallpapers" those folders have pictures instead, and one of them goes behind the windows.
package launcher

import "lib:app"
import "lib:font"
import "lib:keys"
import "lib:proto"
import "lib:theme"

QUERY_MOST   :: 60
NAME_MOST    :: 64
ITEMS_MOST   :: 512
VOLUME_WIDTH :: 12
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
g_match_count: int
g_query: [QUERY_MOST]u8
g_query_length: int
g_tab: Tab
g_picked: int
g_top: int // the first match in sight
g_wrong: string // why the last choice did not start
g_list_rows: int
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
		for event, key in app.next() {
			if key != 0 {
				g_wrong = ""
			}
			key_handle(key)
			if event.kind == .Button && event.down && event.code == 1 {
				_, row := app.cell_at(event)
				click_handle(row)
			}
		}
		draw()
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
	query := string(g_query[:g_query_length])
	g_match_count = 0
	for begins in ([2]bool{true, false}) {
		for &item, index in g_items[:g_item_count] {
			found := text_find(item_name(&item), query)
			if item.tab == g_tab && found >= 0 && (found == 0) == begins {
				g_matches[g_match_count] = index
				g_match_count += 1
			}
		}
	}
	g_picked = 0
	g_top = 0
}

key_handle :: proc "contextless" (key: u8) {
	switch key {
	case keys.ESCAPE:
		proto.exit()
	case '\n':
		choose()
	case '\t':
		if g_wallpapers {
			break
		}
		g_tab = Tab((int(g_tab) + 1) % len(Tab))
		matches_find()
	case keys.UP:
		g_picked = max(g_picked - 1, 0)
	case keys.DOWN:
		g_picked = max(min(g_picked + 1, g_match_count - 1), 0)
	case keys.BACKSPACE:
		if g_query_length > 0 {
			g_query_length -= 1
			matches_find()
		}
	case keys.CONTROL_U:
		g_query_length = 0
		matches_find()
	case ' ' ..= '~':
		if g_query_length < len(g_query) {
			g_query[g_query_length] = key
			g_query_length += 1
			matches_find()
		}
	}
}

click_handle :: proc "contextless" (row: int) {
	line := row - 1
	if line >= 0 && line < g_list_rows && g_top + line < g_match_count {
		g_picked = g_top + line
		choose()
	}
}

choose :: proc "contextless" () {
	if g_picked >= g_match_count {
		return
	}
	item := &g_items[g_matches[g_picked]]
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

draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	defer app.end()
	width, height := app.g_grid.columns, app.g_grid.rows
	g_list_rows = max(height - 2, 0)
	g_top = clamp(g_top, max(g_picked - g_list_rows + 1, 0), g_picked)

	prompt := app.row(0)
	column := app.put(prompt, 1, "> ", theme.ACCENT)
	// The end of what was typed stays in sight.
	shown := max(width - column - 1, 0)
	column = app.put(prompt, column, string(g_query[max(g_query_length - shown, 0):g_query_length]), theme.FG_HI)
	if column < len(prompt) {
		prompt[column].cursor = .Bar
	}

	if g_match_count == 0 && g_list_rows > 0 {
		app.put(app.row(1), 3, "No PNG pictures in /wallpapers" if g_wallpapers && g_query_length == 0 else "No matches", theme.MUTED)
	}
	for line in 0 ..< min(g_list_rows, g_match_count - g_top) {
		match := g_top + line
		cells := app.row(line + 1, theme.SELECTED if match == g_picked else theme.BG)
		item_draw(cells, &g_items[g_matches[match]])
	}
	if height >= 2 {
		status_draw(app.row(height - 1, theme.SURFACE))
	}
}

item_draw :: proc "contextless" (cells: []font.Cell, item: ^Item) {
	// The volume keeps its place, however long the name is.
	end := len(cells)
	if item.folder != 0 && end > VOLUME_WIDTH {
		end -= VOLUME_WIDTH
		column := app.put(cells, end + 1, "volume ", theme.MUTED)
		app.put_number(cells, column, u64(app.g_folders[item.folder].volume), 0, theme.MUTED)
	}
	name := item_name(item)
	text: [NAME_MOST]u8
	for i in 0 ..< len(name) {
		text[i] = lower(name[i]) if item.tab == .Apps && !g_wallpapers else name[i]
	}
	// Put as a whole, so that characters of more than one byte stay together.
	app.put(cells[:max(end - 1, 0)], 3, string(text[:len(name)]), theme.FG)
}

status_draw :: proc "contextless" (cells: []font.Cell) {
	if wrong := g_wrong if g_wrong != "" else string(app.g_trouble[:app.g_trouble_count]); wrong != "" {
		app.put(cells, 1, wrong, theme.ERR)
		return
	}
	column := 1
	for title, tab in ([Tab]string{.Apps = "Apps", .Windows = "Windows", .Power = "Power"}) {
		if g_wallpapers {
			column = app.put(cells, 1, "Wallpapers", theme.ACCENT)
			break
		}
		column = app.put(cells, column, title, theme.ACCENT if tab == g_tab else theme.MUTED_HI) + 2
	}
	column = max(len(cells) - 13, column)
	column = app.put_number(cells, column, u64(g_match_count), 4, theme.FG)
	app.put(cells, column, " match" if g_match_count == 1 else " matches", theme.MUTED_HI)
}
