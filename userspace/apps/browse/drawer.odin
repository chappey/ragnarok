package browse

import "lib:strconv"
import "lib:ui/app"
import "lib:draw"
import "lib:ipc"
import "lib:ui/keys"
import "lib:system/launch"
import "lib:ui/theme"
import lib_time "lib:time"
import "lib:ui"

/*
What lies over the right of the page if one asks for it: the bookmarks, where the user was, and what was saved. It is open
for as long as it has the keys, which go to its search. Titles, addresses and names of files are the words of others, and
here they are only text. [doc:services/65-browse#65] (65.17)
*/

Drawer :: enum u8 {
	Bookmarks,
	History,
	Downloads,
	Keys,
}

@(private = "file")
COLUMNS :: 58 // our choice
@(private = "file")
SURE_ALL :: max(u64)

@(private = "file")
Row :: struct {
	kind:   enum u16 {
		Bookmark,
		Visit,
		Day, // a line above the visits of one
		Saving,
		Loss,
		File,
		Key,
	},
	number: u16,
}

g_drawer: struct {
	kind:    Drawer,
	find:    Typing,
	bytes:   [128]u8,
	list:    ui.List,
	rows:    [2 * VISITS_MOST]Row, // at most a day for each visit
	area:    draw.Rect,
	inside:  draw.Rect, // of the rows
	line:    int,
	sure:    u64, // what goes if the user says so again: SURE_ALL, or 1 and the number of a file
	is_old:  bool, // downloads/ is to be read again
	is_more: bool, // than are listed
	error:   ipc.Fs_Error,
}

@(private = "file", rodata)
g_keys_table := [?][2]string {
	{"Ctrl+L  F6  o", "Type an address, or words to find"},
	{"Ctrl+K", "Type words to find"},
	{"Alt+Enter", "Open what was typed in a new tab"},
	{"Ctrl+Enter", "Put www. and .com around a word"},
	{"f  F", "Follow a link, here or in a tab"},
	{"Ctrl+click", "Open a link behind this tab"},
	{"Ctrl+T  Ctrl+W", "Open or close a tab"},
	{"Ctrl+N", "Another window"},
	{"Ctrl+Shift+T", "Open the last closed tab again"},
	{"Ctrl+Tab", "The next tab, or with Shift back"},
	{"Ctrl+1  Ctrl+9", "The first tab, up to 8, or the end"},
	{"Ctrl+Shift+PgUp", "Move the tab left. PgDn: right"},
	{"Drag a tab", "Move it, or give it a window"},
	{"Alt+Left  Alt+Right", "Back and on"},
	{"Alt+Home", "The start page"},
	{"j  k  Space", "Move down and up"},
	{"g  G", "Start and end"},
	{"Shift+wheel", "Move across"},
	{"Ctrl+F  /", "Find in the page"},
	{"F3  n  N", "The next one found, or one back"},
	{"+  -  0", "Larger, smaller, as it was"},
	{"F9  R", "Only the text, to read"},
	{"J", "Run the scripts of this site, or not"},
	{"F5  r  Esc", "Load again, or stop"},
	{"Ctrl+F5", "Load all of its parts again too"},
	{"Ctrl+D  Ctrl+B", "Keep this page, show those kept"},
	{"Ctrl+Shift+B", "Show or hide the bookmarks bar"},
	{"Ctrl+H  Ctrl+J", "Where you were, and what was saved"},
	{"Ctrl+S  Ctrl+U", "Save this page, or show its source"},
	{"y", "Copy the address of a link or page"},
	{"Tab", "The next field of a form"},
	{"x", "Open the last file that was saved"},
}

// Opens it, or closes it if it shows that already.
drawer_flip :: proc "contextless" (kind: Drawer) {
	if g_keys == .Drawer && g_drawer.kind == kind {
		g_keys = .Page
		return
	}
	focus_set(0)
	hints_end()
	g_keys = .Drawer
	d := &g_drawer
	d.kind, d.list, d.sure = kind, {}, 0
	d.find.bytes = d.bytes[:]
	typing_set(&d.find, "")
	if kind == .Downloads {
		d.is_old, g_saves_news = true, .None
	}
	drawer_rows()
}

drawer_covers :: proc "contextless" (at: [2]int) -> bool {
	return g_keys == .Drawer && draw.contains(g_drawer.area, at)
}

drawer_paste :: proc "contextless" (text: string) {
	typing_add(&g_drawer.find, text, false)
	g_drawer.list = {}
	drawer_rows()
}

@(private = "file")
row_add :: proc "contextless" (row: Row) {
	if g_drawer.list.count < len(g_drawer.rows) {
		g_drawer.rows[g_drawer.list.count] = row
		g_drawer.list.count += 1
	}
}

// Finds what there is to show, which can change at any time.
@(private = "file")
drawer_rows :: proc "contextless" () {
	d := &g_drawer
	d.list.count = 0
	words := words_of(typing_text(&d.find))
	fits :: proc "contextless" (words: ^Words, address, title: string) -> bool {
		return words.count == 0 || match_quality(words, address, title, loosely = false) > 0
	}
	switch d.kind {
	case .Bookmarks:
		for i in 0 ..< g_bookmark_count {
			b := &g_bookmarks[i]
			if fits(&words, address_text(&b.address), string(b.title[:b.title_count])) {
				row_add({.Bookmark, u16(i)})
			}
		}
	case .History:
		offset, _ := clock()
		day := min(i64)
		for i in 0 ..< g_visit_count {
			v := &g_visits[i]
			if !fits(&words, visit_address(v), visit_title(v)) {
				continue
			}
			if its := day_of(v.last, offset); its != day {
				day = its
				row_add({.Day, u16(i)})
			}
			row_add({.Visit, u16(i)})
		}
	case .Downloads:
		if g_saves == nil {
			return
		}
		if d.is_old {
			d.is_old = false
			d.is_more, d.error = saves_list()
		}
		if g_saving.is_on && fits(&words, "", saving_name()) {
			row_add({.Saving, 0})
		}
		for i in 0 ..< min(g_loss_count, LOSSES_MOST) {
			number := (g_loss_count - 1 - i) % LOSSES_MOST
			if one := &g_losses[number]; fits(&words, "", string(one.name[:one.name_count])) {
				row_add({.Loss, u16(number)})
			}
		}
		for i in 0 ..< g_listed_count {
			if f := &g_listed[i]; fits(&words, "", string(f.name[:f.name_count])) {
				row_add({.File, u16(i)})
			}
		}
	case .Keys:
		for pair, i in g_keys_table {
			if fits(&words, pair[0], pair[1]) {
				row_add({.Key, u16(i)})
			}
		}
	}
	if d.list.count > 0 && d.rows[min(d.list.picked, d.list.count - 1)].kind == .Day {
		d.list.picked = min(d.list.picked + 1, d.list.count - 1)
	}
}

@(private = "file")
clock :: proc "contextless" () -> (offset_min: int, hour_24: bool) {
	preferences := ipc.window_preferences()
	return int(clamp(preferences.utc_offset_min, -24 * 60, 24 * 60)), bool(preferences.hour_24)
}

@(private = "file")
day_of :: proc "contextless" (unix: i64, offset_min: int) -> i64 {
	local := unix + i64(offset_min) * 60
	return local / lib_time.DAY - (1 if local % lib_time.DAY < 0 else 0)
}

// -- What the user does --

drawer_key :: proc "contextless" (key: keys.Key) {
	d := &g_drawer
	drawer_rows()
	sure := d.sure
	d.sure = 0
	switch key {
	case keys.ESCAPE:
		if sure != 0 {
			return
		}
		if d.find.count > 0 {
			typing_set(&d.find, "")
			d.list = {}
		} else {
			g_keys = .Page
		}
		return
	case keys.ENTER, keys.CONTROL | keys.ENTER:
		if sure != 0 {
			sure_do(sure)
		} else {
			drawer_go(d.list.picked, new_tab = key != keys.ENTER)
		}
		return
	case keys.DELETE:
		if d.find.caret == d.find.count && !d.find.all {
			drawer_drop(d.list.picked)
			return
		}
	}
	was := d.list.picked
	if ui.list_key(&d.list, key, letters = false) {
		if d.list.picked < d.list.count && d.rows[d.list.picked].kind == .Day { // those are only read
			ui.list_move(&d.list, 1 if d.list.picked > was || d.list.picked == 0 else -1)
		}
		return
	}
	before := address_hash(typing_text(&d.find))
	typing_key(&d.find, key)
	if address_hash(typing_text(&d.find)) != before {
		d.list = {}
	}
}

// What a row leads to.
drawer_go :: proc "contextless" (at: int, new_tab: bool) {
	d := &g_drawer
	if at < 0 || at >= d.list.count {
		return
	}
	row := d.rows[at]
	number := int(row.number)
	#partial switch row.kind {
	case .Bookmark: bookmark_go(number, new_tab)
	case .Visit:
		if number < g_visit_count {
			address: Address
			address_set(&address, visit_address(&g_visits[number]))
			g_keys = .Drawer if new_tab else .Page
			address_go(address_text(&address), visit_title(&g_visits[number]), new_tab)
		}
	case .File:
		if number < g_listed_count {
			f := &g_listed[number]
			file_open(string(f.name[:f.name_count]))
		}
	}
	if new_tab && row.kind != .File { // there may be more to open
		g_keys = .Drawer
	}
}

// Takes a row away. A file is gone for good then, so that takes one more click.
drawer_drop :: proc "contextless" (at: int) {
	d := &g_drawer
	if at < 0 || at >= d.list.count {
		return
	}
	row := d.rows[at]
	number := int(row.number)
	#partial switch row.kind {
	case .Bookmark: bookmark_remove(number)
	case .Visit:
		if number < g_visit_count {
			history_forget(g_visits[number].hash)
		}
	case .Saving: save_cancel()
	case .File:   d.sure = u64(number) + 1
	}
}

drawer_sure :: proc "contextless" (all: bool) {
	d := &g_drawer
	if d.sure == 0 {
		d.sure = SURE_ALL if all else 0
		return
	}
	sure := d.sure
	d.sure = 0
	sure_do(sure)
}

@(private = "file")
sure_do :: proc "contextless" (what: u64) {
	d := &g_drawer
	if what == SURE_ALL {
		history_forget_all()
		return
	}
	if number := int(what - 1); number < g_listed_count {
		f := &g_listed[number]
		name := string(f.name[:f.name_count])
		if error := ipc.fs_call(&g_saves.files, .Remove, name); error != .None {
			note_set(name, " cannot be deleted: ", ipc.fs_error_text(error))
		}
		d.is_old = true
	}
}

// Shows downloads/ in the program that is for folders.
drawer_folder :: proc "contextless" () {
	if g_saves == nil {
		return
	}
	if wrong := launch.start("files", &g_saves.files, "", folder = true); wrong != "" {
		note_set(wrong)
	}
}

// The wheel of the mouse goes down on it, as a button: that opens another tab.
drawer_press :: proc "contextless" (at: [2]int) {
	d := &g_drawer
	if draw.contains(d.inside, at) && d.line > 0 {
		drawer_go(d.list.top + (at.y - d.inside.y) / d.line, new_tab = true)
	}
}

// -- How it looks --

drawer_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	d := &g_drawer
	if g_keys != .Drawer {
		return
	}
	drawer_rows()
	whole := g_view
	width := min(ui.columns(c, COLUMNS) + 2 * theme.PADDING, whole.w - 2 * theme.GAP_OUT)
	d.area = {whole.x + whole.w - width - theme.GAP_OUT, whole.y + theme.GAP_OUT, width, whole.h - 2 * theme.GAP_OUT}
	if d.area.h < 6 * ui.line_height(c) {
		d.area.y, d.area.h = whole.y, whole.h
	}
	float_draw(c, d.area)
	rest := draw.inset(d.area, theme.GAP_OUT)
	size := sign_size(c)

	// What it can show, and the cross
	top := draw.split_top(&rest, ui.line_height(c) + theme.GAP_OUT)
	close := draw.split_right(&top, top.h)
	if quiet_button(c, close, ground = theme.SURFACE) {
		wish^ = {.Drawer, int(d.kind)}
	}
	draw.icon(c.surface, inset_square(close, size), .Close, theme.MUTED_HI)
	names := [Drawer]string{.Bookmarks = "Bookmarks", .History = "History", .Downloads = "Downloads", .Keys = "Keys"}
	signs := [Drawer]Sign{.Bookmarks = .Ribbon, .History = .Clock, .Downloads = .Download, .Keys = .Keys}
	is_wide := top.w >= ui.columns(c, 9 + 7 + 9 + 4) + 4 * (size + 6 * theme.GAP_IN)
	for name, kind in names {
		is_on := kind == d.kind
		if !is_wide && !is_on {
			at := draw.split_left(&top, size + 3 * theme.GAP_IN)
			if quiet_button(c, at, ground = theme.SURFACE) {
				wish^ = {.Drawer, int(kind)}
			}
			sign_draw(c.surface, at, signs[kind], size, theme.MUTED_HI)
			continue
		}
		at := draw.split_left(&top, ui.columns(c, len(name)) + size + 5 * theme.GAP_IN)
		draw.split_left(&top, theme.GAP_IN)
		if quiet_button(c, at, ground = theme.SURFACE) && !is_on {
			wish^ = {.Drawer, int(kind)}
		}
		if is_on {
			draw.rounded_rect(c.surface, at, theme.RADIUS, theme.SELECTED)
		}
		draw.split_left(&at, 2 * theme.GAP_IN)
		sign_draw(c.surface, draw.split_left(&at, size), signs[kind], size, theme.FG_HI if is_on else theme.MUTED_HI)
		draw.split_left(&at, theme.GAP_IN)
		ui.label(c, at, name, theme.FG_HI if is_on else theme.MUTED_HI)
	}

	draw.split_top(&rest, theme.GAP_OUT)
	field := draw.split_top(&rest, ui.line_height(c) + theme.GAP_OUT)
	draw.rounded_box(c.surface, field, theme.RADIUS, 1, theme.BG, theme.ACCENT)
	inside := draw.Rect{field.x + theme.PADDING, field.y, field.w - 2 * theme.PADDING, field.h}
	draw.icon(c.surface, inset_square(draw.split_left(&inside, size), size - 2), .Search, theme.MUTED_HI)
	draw.split_left(&inside, theme.PADDING)
	if d.find.count == 0 {
		ui.label(c, {inside.x + theme.GAP_IN, inside.y, inside.w - theme.GAP_IN, inside.h}, "Words to look for", theme.MUTED)
	}
	typing_draw(c, inside, &d.find)
	draw.split_top(&rest, theme.GAP_OUT)

	if d.kind != .Keys {
		foot_draw(c, draw.split_bottom(&rest, ui.line_height(c) + theme.GAP_OUT), wish)
		draw.split_bottom(&rest, theme.GAP_IN)
	}
	d.inside, d.line = rest, ui.line_height(c)
	d.list.plain = d.kind == .Keys
	if d.list.count == 0 {
		ui.label(c, draw.split_top(&rest, 3 * d.line), empty_text(), theme.MUTED_HI, .Center)
		return
	}
	rows, _ := ui.list(c, rest, &d.list)
	for r, i in ui.list_row(&rows) {
		row_draw(c, r, i, wish)
	}
}

@(private = "file")
empty_text :: proc "contextless" () -> string {
	d := &g_drawer
	if d.kind == .Downloads && g_saves == nil {
		return "Saving files needs browse to be opened with Super+R"
	}
	if d.kind == .Downloads && d.error != .None {
		return ipc.fs_error_text(d.error)
	}
	if d.find.count > 0 {
		return "Nothing fits"
	}
	switch d.kind {
	case .Bookmarks: return "Ctrl+D or the star keeps a page here"
	case .History:   return "No page is known"
	case .Downloads: return "Nothing was saved yet"
	case .Keys:
	}
	return ""
}

// What can be done with all of it
@(private = "file")
foot_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, wish: ^Wish) {
	d := &g_drawer
	r := r
	draw.fill(c.surface, {r.x, r.y - theme.GAP_IN / 2, r.w, 1}, theme.LINE)
	p: ui.Phrase
	#partial switch d.kind {
	case .Bookmarks:
		ui.phrase_number(&p, u64(g_bookmark_count))
		ui.phrase_add(&p, " kept" if bookmarks_last() else " kept until this window is closed")
	case .History:
		if g_visit_count > 0 {
			is_sure := d.sure == SURE_ALL
			text := "Forget all of it?" if is_sure else "Clear all"
			if ui.button(c, draw.split_right(&r, ui.columns(c, len(text) + 2)), text, color = theme.ERR) {
				wish.what = .Drawer_Sure
			}
		}
		ui.phrase_number(&p, u64(g_visit_count))
		ui.phrase_add(&p, " page" if g_visit_count == 1 else " pages", "" if history_lasts() else ", until this window is closed")
	case .Downloads:
		if g_saves != nil {
			at := draw.split_right(&r, ui.columns(c, 13) + sign_size(c) + 3 * theme.GAP_IN)
			if ui.button(c, at, "") {
				wish.what = .Drawer_Folder
			}
			draw.split_left(&at, 2 * theme.GAP_IN)
			draw.icon(c.surface, inset_square(draw.split_left(&at, sign_size(c)), sign_size(c)), .Folder, theme.ACCENT)
			draw.split_left(&at, theme.GAP_IN)
			ui.label(c, at, "Open in Files", theme.ACCENT)
		}
		ui.phrase_number(&p, u64(g_listed_count))
		ui.phrase_add(&p, " and more in " if d.is_more else " in ", SAVES_FOLDER, "/")
	}
	ui.label(c, {r.x + theme.GAP_IN, r.y, r.w - theme.GAP_IN, r.h}, ui.phrase_text(&p), theme.MUTED_HI)
}

@(private = "file")
row_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, at: int, wish: ^Wish) {
	d := &g_drawer
	row := d.rows[at]
	number := int(row.number)
	whole := draw.Rect{r.x - theme.PADDING, r.y, r.w + 2 * theme.PADDING, r.h}
	over := draw.contains(whole, c.pointer)
	inside := r
	bytes: [80]u8
	w := Text_Writer{into = bytes[:]}
	offset, hour_24 := clock()
	size := min(sign_size(c), r.h)

	if row.kind == .Day {
		draw.fill(c.surface, whole, theme.SURFACE) // no ground of a row that one can pick
		put_day(&w, lib_time.date_with_offset(g_visits[number].last, offset), lib_time.date_with_offset(ipc.now_unix(), offset))
		ui.label(c, {whole.x + theme.GAP_IN, r.y, r.w, r.h}, string(bytes[:w.count]), theme.ACCENT)
		return
	}
	if row.kind == .Key {
		ui.label(c, draw.split_left(&inside, min(ui.columns(c, 21), inside.w / 2)), g_keys_table[number][0], theme.ACCENT)
		ui.label(c, inside, g_keys_table[number][1], theme.FG)
		return
	}
	if row.kind == .File && d.sure == u64(number) + 1 {
		if ui.button(c, draw.split_right(&inside, ui.columns(c, 8)), "Delete", color = theme.ERR) {
			wish.what = .Drawer_Sure
		} else if ui.button(c, draw.split_right(&inside, ui.columns(c, 6)), "Keep") {
			wish.what = .Drawer_Unsure
		}
		f := &g_listed[number]
		ui.label_next(c, &inside, "For good? ", theme.ERR)
		ui.label(c, inside, string(f.name[:f.name_count]), theme.FG_HI)
		return
	}
	is_dropped := false
	if (over || at == d.list.picked) && row.kind != .Loss {
		cross := draw.split_right(&inside, size + theme.GAP_IN)
		is_dropped = ui.clicked(c, cross)
		hot := draw.contains(cross, c.pointer)
		if row.kind == .File {
			sign_draw(c.surface, cross, .Trash, size, theme.ERR if hot else theme.MUTED_HI)
		} else {
			draw.icon(c.surface, inset_square(cross, size - 2), .Close, theme.ERR if hot else theme.MUTED_HI)
		}
		draw.split_right(&inside, theme.GAP_IN)
	}
	if is_dropped {
		wish^ = {.Drawer_Drop, at}
	} else if ui.clicked(c, whole) {
		wish^ = {.Drawer_Behind if app.control_held() else .Drawer_Go, at}
	}
	title, about := "", ""
	color := theme.FG_HI
	#partial switch row.kind {
	case .Bookmark:
		b := &g_bookmarks[number]
		site_draw(c, &inside, address_text(&b.address), string(b.title[:b.title_count]))
		about = address_host(address_text(&b.address)) if address_text(&b.address) != LOCAL else "from the disk"
		title = string(b.title[:b.title_count]) if b.title_count > 0 else address_plain(address_text(&b.address))
	case .Visit:
		v := &g_visits[number]
		put_time(&w, lib_time.date_with_offset(v.last, offset), hour_24)
		ui.label(c, draw.split_left(&inside, ui.columns(c, 6 if hour_24 else 9)), string(bytes[:w.count]), theme.MUTED_HI)
		site_draw(c, &inside, visit_address(v), visit_title(v))
		about = address_host(visit_address(v))
		title = visit_title(v) if v.title_count > 0 else address_plain(visit_address(v))
	case .Saving:
		sign_draw(c.surface, draw.split_left(&inside, size), .Download, size, theme.ACCENT)
		draw.split_left(&inside, theme.GAP_OUT)
		put_size(&w, u64(max(g_saving.count, 0)))
		if g_saving.whole > 0 {
			put(&w, " of ")
			put_size(&w, u64(g_saving.whole))
			ui.meter(c, {inside.x, r.y + r.h - 3, inside.w, 2}, u64(max(g_saving.count, 0)), u64(g_saving.whole), theme.ACCENT)
		}
		title, about = saving_name(), string(bytes[:w.count])
	case .Loss:
		one := &g_losses[number]
		draw.icon(c.surface, inset_square(draw.split_left(&inside, size), size), .Close, theme.ERR)
		draw.split_left(&inside, theme.GAP_OUT)
		title, about, color = string(one.name[:one.name_count]), string(one.why[:one.why_count]), theme.ERR
	case .File:
		f := &g_listed[number]
		sign_draw(c.surface, draw.split_left(&inside, size), .Save, size, theme.OK if is_saved_now(f) else theme.MUTED_HI)
		draw.split_left(&inside, theme.GAP_OUT)
		put_size(&w, f.size)
		if f.modified > 0 {
			put(&w, "  ")
			put_date(&w, lib_time.date_with_offset(f.modified, offset))
		}
		title, about = string(f.name[:f.name_count]), string(bytes[:w.count])
	}
	// What it is called has the room first, but never all of it.
	wide := min(ui.columns(c, ui.text_columns(about)), inside.w * 2 / 5 if row.kind != .Loss else inside.w * 3 / 5)
	ui.label(c, draw.split_right(&inside, wide), about, theme.MUTED_HI, .Right)
	draw.split_right(&inside, theme.GAP_OUT)
	ui.label(c, inside, title, color)
}

@(private = "file")
is_saved_now :: proc "contextless" (f: ^Listed) -> bool {
	return g_saved_count > 0 && string(f.name[:f.name_count]) == string(g_saved[:g_saved_count])
}

// -- Words for numbers --

@(private = "file")
put_number :: proc "contextless" (w: ^Text_Writer, value: u64, least := 1) {
	digits: [20]u8
	text := strconv.format_u64(&digits, value)
	for _ in len(text) ..< least {
		put(w, "0")
	}
	put(w, text)
}

@(private = "file")
put_time :: proc "contextless" (w: ^Text_Writer, date: [6]u32, hour_24: bool) {
	hour := date[3] if hour_24 else (date[3] + 11) % 12 + 1
	put_number(w, u64(hour), 2 if hour_24 else 1)
	put(w, ":")
	put_number(w, u64(date[4]), 2)
	put(w, "" if hour_24 else " am" if date[3] < 12 else " pm")
}

@(private = "file")
put_date :: proc "contextless" (w: ^Text_Writer, date: [6]u32) {
	put_number(w, u64(date[0]))
	put(w, "-")
	put_number(w, u64(date[1]), 2)
	put(w, "-")
	put_number(w, u64(date[2]), 2)
}

@(private = "file")
put_day :: proc "contextless" (w: ^Text_Writer, date, today: [6]u32) {
	days := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
	months := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
	start_of :: proc "contextless" (d: [6]u32) -> i64 {
		return lib_time.unix_from_date(d[0], d[1], d[2])
	}
	switch start_of(today) - start_of(date) {
	case 0:            put(w, "Today, ")
	case lib_time.DAY: put(w, "Yesterday, ")
	}
	put(w, days[lib_time.weekday(date[0], date[1], date[2]) % 7], ", ")
	put_number(w, u64(date[2]))
	put(w, " ", months[clamp(int(date[1]) - 1, 0, 11)], " ")
	put_number(w, u64(date[0]))
}

@(private = "file")
put_size :: proc "contextless" (w: ^Text_Writer, bytes: u64) {
	switch {
	case bytes < 1024: put_number(w, bytes)
	case bytes < 1 << 20:
		put_number(w, bytes >> 10)
		put(w, " Ki")
	case:
		put_number(w, bytes >> 20)
		put(w, ".")
		put_number(w, (bytes >> 10 & 1023) * 10 / 1024)
		put(w, " Mi")
	}
	put(w, "B" if bytes >= 1024 else " bytes")
}