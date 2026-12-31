/*
A chooser for the programs, the open windows and what the desktop does at a word, filtered by typing. What begins with
> is such a word, with = a sum, with / a file, and with @ a note. It starts what is in the folders it was given. For all
else its exit status says what was chosen. With the argument "wallpapers" those folders have pictures instead, and one
of them goes behind the windows. [doc:services/05-wm#5] (5.10, 5.20)

  launcher.odin  what there is, the keys, and what is chosen
  match.odin     how well a name fits what was typed
  recent.odin    what the user opens often
  commands.odin  the words behind >
  sum.odin       sums, units and bases
  search.odin    files and notes
  view.odin      the picture
  icons.odin     the icons
*/
package launcher

import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/launch"
import "lib:system/registry"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

HEADER       :: ITEMS_MOST
NAME_MOST    :: 64
ITEMS_MOST   :: 512
ENDING_MOST  :: 5 // of the names of files
ENTRIES_MOST :: 4096 // looked at in a folder, as a damaged one may have no end
#assert(NAME_MOST + 8 <= ipc.STATUS_BYTES_MOST) // "open <name>"

Tab :: enum {
	Apps,
	Windows,
	Commands,
}

Item :: struct {
	tab:      Tab,
	folder:   int, // of an app, in app.g_folders. The window manager opens those of the first, the system's
	number:   u32, // of a window, or a Command
	ending:   string, // of the name of the file
	about:    string, // what an app of the system, or a command, does
	icon:     Icon,
	habit:    int, // points for how much it is in use
	category: registry.Category,
	name:     [NAME_MOST]u8,
	length:   int,
}

g_items: [ITEMS_MOST]Item
g_item_count: int
g_matches: [ITEMS_MOST + len(registry.Category)]int // items, or for the title of a category HEADER and its number
g_found: int // matches without those titles
g_query: ui.Field
g_tab: Tab
g_list: ui.List // of the matches
g_changed: bool // there are others in it since the last picture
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
		commands_add()
	}
	// Last, so that a flood of programs cannot push out the other lists.
	apps_read()
	if !g_wallpapers {
		recent_read()
	}
	matches_find()
	for {
		due, idle := false, true
		for event, key in app.next() {
			idle = false
			due |= ui.event(&g_ui, event) || key != 0
			if key != 0 {
				g_wrong = ""
				key_handle(key)
			}
			if event.kind == .Paste {
				g_strip_at = -1
				ui.field_paste(&g_query, ipc.clip_pasted())
				matches_find()
				due = true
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
				if strings.ends_fold(file, candidate) {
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
			item := Item{tab = .Apps, folder = index, ending = ending, category = .Programs, icon = .View if g_wallpapers else .Program}
			if index == 0 && !g_wallpapers {
				app := app_alone(name)
				if app == nil {
					continue
				}
				item.about, item.category, item.icon = app.about, app.category, app_icon(app.name)
			}
			item_add(item, name)
		}
	}
}

// The program of the system with that name, if it makes sense when it is started by itself.
app_alone :: proc "contextless" (name: string) -> ^registry.App {
	at := 0
	for app in registry.app_next(&at) {
		if app.alone && strings.equal_fold(name, app.name) {
			return app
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
		number, digits := strconv.read_u64(arg)

		if digits > 0 && digits < len(arg) && arg[digits] == ' ' && number <= u64(max(u32)) {
			item_add({tab = .Windows, number = u32(number), icon = .Window}, arg[digits + 1:])
		}
	}
}

// The list on show. A > leads to the commands from any of them.
tab_now :: proc "contextless" () -> Tab {
	return .Commands if !g_wallpapers && g_query.count > 0 && g_query.bytes[0] == '>' else g_tab
}

// What was typed, without a > in front.
item_query :: proc "contextless" () -> string {
	text := ui.field_text(&g_query)
	return strings.trim_controls(text[1:]) if !g_wallpapers && text != "" && text[0] == '>' else strings.trim_controls(text)
}

matches_find :: proc "contextless" () {
	g_list, g_found, g_strip_at = {}, 0, -1
	g_changed = true
	if search() != .None {
		search_find()
		return
	}
	if has_sections() {
		for category in registry.Category {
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
		g_strip_at = 0 if g_strip_count > 0 else -1
		return
	}
	tab, query := tab_now(), item_query()
	scores: [ITEMS_MOST]i16
	for &item, index in g_items[:g_item_count] {
		if item.tab == tab {
			scores[index] = item_score(&item, query)
		}
	}
	g_found = best_find(scores[:g_item_count], g_matches[:ITEMS_MOST])
	g_list.count = g_found
}

match_add :: proc "contextless" (match: int) {
	g_matches[g_list.count] = match
	g_list.count += 1
}

// 0: it does not fit.
item_score :: proc "contextless" (item: ^Item, query: string) -> i16 {
	bonus := min(item.habit, 40) // our choice: it only decides between those that fit equally well
	if query == "" {
		return score_make(.Begins, 0)
	}
	tier := Tier.None
	points, marks, ok := fuzzy(item_name(item), query)
	if ok {
		tier = tier_of(marks, len(query))
	}
	if tier < .Elsewhere && (strings.find_fold(item.about, query) >= 0 || item.tab == .Apps && !g_wallpapers && strings.find_fold(registry.category_names[item.category], query) >= 0) {
		tier, points = .Elsewhere, 0
	}
	return score_make(tier, points + bonus)
}

// Whether the list is in categories: as long as nothing is typed.
has_sections :: proc "contextless" () -> bool {
	return g_tab == .Apps && !g_wallpapers && g_query.count == 0
}

is_header :: proc "contextless" (row: int) -> bool {
	return has_sections() && row < g_list.count && g_matches[row] >= HEADER
}

// Goes on from the title of a category, which cannot be picked. Below each there is an app.
header_leave :: proc "contextless" (way: int) {
	if is_header(g_list.picked) {
		g_list.picked += -1 if way < 0 && g_list.picked > 0 else 1
	}
}

key_handle :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE: ipc.exit()
	case '\n':        choose()
	case '\t':        tab_step(1)
	case keys.SHIFT | '\t': tab_step(-1)
	case:
		key := key
		letters := has_sections() // no app begins with these two
		switch {
		case key == keys.CONTROL | 'j' || letters && key == 'j': key = keys.DOWN
		case key == keys.CONTROL | 'k' && ui.field_at(&g_query) < g_query.count: // there is something to delete behind the cursor
		case key == keys.CONTROL | 'k' || letters && key == 'k': key = keys.UP
		}
		if g_strip_at >= 0 && strip_key(key) {
			return
		}
		before := g_list.picked
		switch {
		case ui.list_key(&g_list, key, letters = false):
			header_leave(g_list.picked - before)
			first := 1 if is_header(0) else 0
			if key == keys.UP && before == first && has_sections() && g_strip_count > 0 {
				g_strip_at = 0 // until the picture says that there is no room for it
			}
		case ui.field_key(&g_query, key): matches_find()
		}
	}
}

@(private = "file")
strip_key :: proc "contextless" (key: keys.Key) -> bool {
	switch key {
	case keys.LEFT:  g_strip_at = max(g_strip_at - 1, 0)
	case keys.RIGHT: g_strip_at = min(g_strip_at + 1, g_strip_shown - 1)
	case keys.UP:
	case keys.DOWN, keys.PAGE_DOWN, keys.CONTROL | 'n': g_strip_at = -1
	case: return false
	}
	return true
}

@(private = "file")
tab_step :: proc "contextless" (by: int) {
	if !g_wallpapers {
		tab_show(Tab((int(tab_now()) + by + len(Tab)) % len(Tab)))
	}
}

// All of a list, whatever was typed for the one before.
tab_show :: proc "contextless" (tab: Tab) {
	if search() != .None || tab_now() != g_tab {
		g_query.count = 0
	}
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
	if g_strip_at >= 0 && g_strip_at < g_strip_count {
		item_open(&g_items[g_strip[g_strip_at]])
	} else if g_list.picked < g_list.count && !is_header(g_list.picked) {
		item_open(&g_items[g_matches[g_list.picked]])
	}
}

// Ends the program, unless it does not work or one may want another one.
@(private = "file")
item_open :: proc "contextless" (item: ^Item) {
	name := item_name(item)
	switch item.tab {
	case .Apps:
		if item.folder == 0 && !g_wallpapers {
			// Volumes may list in capitals, but a program of the system is called in lower case.
			for &character in item.name[:item.length] {
				character = strings.lower(character)
			}
			recent_add(name)
			if entry := registry.app_find(name); entry != nil && entry.direct {
				ipc.run_begin(entry.grants if app.g_sound != nil else entry.grants - {.Audio}) // init refuses what is not there
				ipc.run_add(name)
				ipc.run_end()
				g_wrong = launch.refusal(name, ipc.request(.Run))
				if g_wrong != "" {
					return
				}
				ipc.begins_tell(ipc.g_start.request.id)
				break
			}
			ipc.begins_tell()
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
		g_wrong = launch.refusal(name, ipc.request(.Run))
		if g_wrong != "" {
			return
		}
		if g_wallpapers {
			return // it stays, to try another one
		}
		ipc.begins_tell(ipc.g_start.request.id)
	case .Windows:
		text: [20]u8
		ipc.status_set(fmt.bprintf(text[:], "window %i", item.number))
	case .Commands:
		command_do(Command(item.number))
		return
	}
	ipc.exit()
}
