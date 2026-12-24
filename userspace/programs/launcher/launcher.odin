// A chooser for the programs, the open windows and the power actions, filtered by typing.
// What begins with = is a sum, with / a file, and with @ a note: search.odin.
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

HEADER       :: ITEMS_MOST
ABOUT_COLUMN :: 12 // characters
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
	tab:      Tab,
	folder:   int, // of an app, in app.g_folders. The window manager opens those of the first, the system's
	number:   u32, // of a window
	ending:   string, // of the name of the file
	about:    string, // what an app of the system says it does
	category: tool.Category,
	name:     [NAME_MOST]u8,
	length:   int,
}

g_items: [ITEMS_MOST]Item
g_item_count: int
g_matches: [ITEMS_MOST + len(tool.Category)]int // items, or for the title of a category HEADER and its number
g_found: int // matches without those titles
g_query: ui.Field
g_tab: Tab
g_list := ui.List{bright = true} // of the matches
g_ui: ui.Context
g_wrong: string // why the last choice did not start
g_wallpapers: bool

@(rodata)
PROGRAM_ENDINGS := [1]string{".exe"}
@(rodata)
PICTURE_ENDINGS := [6]string{".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg"}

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
		due |= files_step()
		looks := g_walking && search() == .Files
		if due || (idle && !looks) { // waking for nothing may mean a new size
			view_draw()
		}
		app.wait(ipc.now_us() if looks else 0)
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
		if folder.root_count == 0 { // the one that is looked through for files
			continue
		}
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
			if len(name) > NAME_MOST {
				continue
			}
			item := Item{tab = .Apps, folder = index, ending = ending, category = .Programs}
			if index == 0 && !g_wallpapers {
				app := app_alone(name)
				if app == nil {
					continue
				}
				item.about, item.category = app.about, app.category
			}
			item_add(item, name)
		}
	}
}

// The program of the system with that name, if it makes sense when it is started by itself.
app_alone :: proc "contextless" (name: string) -> ^tool.App {
	for &app in tool.apps {
		if app.alone && fmt.equal_fold(name, app.name) {
			return &app
		}
	}
	return nil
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
	g_list, g_found = {bright = true}, 0
	if search() != .None {
		search_find()
		return
	}
	if has_sections() {
		for category in tool.Category {
			titled := false
			for item, index in g_items[:g_item_count] {
				if item.tab != .Apps || item.category != category {
					continue
				}
				if !titled {
					match_add(HEADER + int(category))
					titled = true
				}
				match_add(index)
				g_found += 1
			}
		}
		header_leave(1)
		return
	}
	for rank in Rank {
		for &item, index in g_items[:g_item_count] {
			if item.tab == g_tab && rank != .None && item_rank(&item, query) == rank {
				match_add(index)
				g_found += 1
			}
		}
	}
}

match_add :: proc "contextless" (match: int) {
	g_matches[g_list.count] = match
	g_list.count += 1
}

// How well an item fits what was typed, the best first.
Rank :: enum {
	Name_Begins,
	Other_Begins, // what kind it is, or what it does
	Name_Has,
	Other_Has,
	Name_Spread, // its letters are in the name, in that order
	None,
}

item_rank :: proc "contextless" (item: ^Item, query: string) -> Rank {
	name := fmt.find_fold(item_name(item), query)
	category, about := -1, -1
	if item.tab == .Apps && !g_wallpapers {
		category = fmt.find_fold(tool.category_names[item.category], query)
		about = fmt.find_fold(item.about, query)
	}
	switch {
	case name == 0:                   return .Name_Begins
	case category == 0 || about == 0: return .Other_Begins
	case name > 0:                    return .Name_Has
	case category > 0 || about > 0:   return .Other_Has
	}
	at := 0
	for c in transmute([]u8)item_name(item) {
		if at < len(query) && fmt.lower(c) == fmt.lower(query[at]) {
			at += 1
		}
	}
	if at == len(query) && item.tab == .Apps {
		return .Name_Spread
	}
	return .None
}

// Whether the list is in categories: as long as nothing is typed.
has_sections :: proc "contextless" () -> bool {
	return g_tab == .Apps && !g_wallpapers && g_query.count == 0
}

is_header :: proc "contextless" (row: int) -> bool {
	return search() == .None && row < g_list.count && g_matches[row] >= HEADER
}

// Goes on from the title of a category, which cannot be picked. Below each there is an app.
header_leave :: proc "contextless" (way: int) {
	if is_header(g_list.picked) {
		g_list.picked += -1 if way < 0 && g_list.picked > 0 else 1
	}
	if g_list.picked == 1 && is_header(0) {
		g_list.top = 0 // the first title is in sight again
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
		before := g_list.picked
		switch {
		case has_sections() && key == 'j': ui.list_move(&g_list, 1)
		case has_sections() && key == 'k': ui.list_move(&g_list, -1)
		case ui.list_key(&g_list, key, letters = false):
		case ui.field_key(&g_query, key):
			matches_find()
			return
		}
		header_leave(g_list.picked - before)
	}
}

tab_show :: proc "contextless" (tab: Tab) {
	g_tab = tab
	matches_find()
}

choose :: proc "contextless" () {
	if search() != .None {
		if search_choose() {
			ipc.exit()
		}
		return
	}
	if g_list.picked >= g_list.count || is_header(g_list.picked) {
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
	draw.fill(g_ui.surface, g_ui.surface.clip, theme.SURFACE)
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	input := draw.split_top(&area, ui.line_height(&g_ui) + 2 * theme.PADDING)
	ui.text_input(&g_ui, ui.panel(&g_ui, input), "> ", &g_query)
	draw.split_top(&area, theme.GAP_OUT)
	status := ui.status_bar(&g_ui, &area)

	if g_list.count == 0 && search() != .None {
		search_empty(area)
	} else if g_list.count == 0 {
		empty := area
		ui.label(&g_ui, ui.line_take(&g_ui, &empty), " No pictures in /wallpapers" if g_wallpapers && g_query.count == 0 else " No matches", theme.MUTED)
	}
	before := g_list.picked
	rows, click := ui.list(&g_ui, area, &g_list)
	if is_header(g_list.picked) {
		if click != .None {
			g_list.picked, click = before, .None
		}
		header_leave(1) // the wheel can lead to one too
	}
	for row, index in ui.list_row(&rows) {
		if search() != .None {
			search_draw(row, index)
		} else if is_header(index) {
			draw.fill(g_ui.surface, {area.x, row.y, row.x + row.w - area.x, row.h}, theme.SURFACE) // no light under the pointer
			ui.label(&g_ui, row, tool.category_names[tool.Category(g_matches[index] - HEADER)], theme.ACCENT)
		} else {
			item_draw(row, &g_items[g_matches[index]], index == g_list.picked)
		}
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

item_draw :: proc "contextless" (row: draw.Rect, item: ^Item, is_picked: bool) {
	row := row
	if item.folder != 0 || g_wallpapers {
		volume: ui.Phrase
		ui.phrase_add(&volume, "volume ")
		ui.phrase_number(&volume, u64(app.g_folders[item.folder].volume))
		ui.label(&g_ui, draw.split_right(&row, ui.columns(&g_ui, VOLUME_WIDTH)), ui.phrase_text(&volume), theme.ON_ACCENT if is_picked else theme.MUTED, .Right)
	}
	name := item_name(item)
	text: [NAME_MOST]u8
	for i in 0 ..< len(name) {
		text[i] = fmt.lower(name[i]) if item.tab == .Apps && !g_wallpapers else name[i]
	}
	if item.about != "" {
		ui.label(&g_ui, draw.split_left(&row, ui.columns(&g_ui, ABOUT_COLUMN)), string(text[:len(name)]), theme.ON_ACCENT if is_picked else theme.FG)
		ui.label(&g_ui, row, item.about, theme.ON_ACCENT if is_picked else theme.MUTED_HI)
		return
	}
	ui.label(&g_ui, row, string(text[:len(name)]), theme.ON_ACCENT if is_picked else theme.FG)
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
	if search() != .None {
		search_status(r)
		return
	}
	count: ui.Phrase
	ui.phrase_number(&count, u64(g_found))
	ui.phrase_add(&count, " match" if g_found == 1 else " matches")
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
