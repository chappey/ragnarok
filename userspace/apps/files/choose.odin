package files

import "lib:draw"
import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:system/launch"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
Choosing a file or folder for another program, which the window manager starts this one for. It looks the same but for the line at
the top that says for whom, and the one at the bottom with the name. Nothing can be deleted, moved or opened. What is
chosen goes to the window manager as files do that are dragged, and all else here stays unknown to who asks.

What that program says comes from anywhere: the endings and the name are made harmless first.
[doc:services/23-files#23] (23.20), [doc:security#3] (3.32)
*/

// Our choices
SETTLE_US       :: u64(400_000) // keys count once none has come for that long: those before were for the other window
SUGGESTION_MOST :: 100 // bytes of a name, but for its ending
BUTTON_MOST     :: 24 // bytes of the name of a folder, on the button that gives it
CHOSEN_MOST     :: 16 // programs whose last folder is kept

g_choose: struct {
	on:       bool,
	saves:    bool,
	many:     bool,
	writes:   bool,
	folder:   bool, // it gets the one on show, with all below it
	reason:   string, // why the user is asked once more before that
	done:     bool, // it is chosen, and the window manager closes the window
	typing:   bool, // the keys go to the name
	moved:    bool, // the user has picked something in this folder
	shown_us: u64, // when what is asked was first to be seen, or the last key that came too early. 0: not yet
	who:      Name,
	name:     Name, // to save as
	endings:  [ipc.ENDINGS_BYTES]u8, // each with a space behind it
	count:    int, // bytes of those
	all:      bool, // files with other endings are shown too
}

// Where each program has chosen last, in VIEW_FILE.
g_chosen: [CHOSEN_MOST]struct {
	who, path: Name,
}
g_chosen_count: int

// -- What is asked --

// Takes the words of the window manager. False if this is a window like others.
choose_open :: proc "contextless" () -> bool {
	c, at := &g_choose, 0
	first, _ := ipc.arg_next(&at)
	if _, asks := ipc.arg_next(&at); first != "choose" || !asks { // one word alone is a folder of that name
		return false
	}
	at = 0
	c.on = true
	for word in ipc.arg_next(&at) {
		switch {
		case word == "save":                    c.saves, c.typing = true, true
		case word == "many":                    c.many = true
		case word == "writes":                  c.writes = true
		case word == "folder":                  c.folder = true
		case strings.starts_fold(word, "for="):     c.who = name_clean(word[len("for="):])
		case strings.starts_fold(word, "endings="): endings_clean(word[len("endings="):])
		case strings.starts_fold(word, "name="):    c.name = name_clean(word[len("name="):])
		}
	}
	if c.folder {
		c.count = 0
	}
	if c.name.count > 0 {
		ending_add(&c.name)
	}
	return true
}

// Goes to where that program has chosen last, or else to where such files usually are.
choose_begin :: proc "contextless" () {
	c := &g_choose
	are_pictures, usual := false, "documents"
	at := 0
	for ending in ending_next(&at) {
		name := fmt.bprintf(g_ending[:], "a%s", ending)
		are_pictures ||= picture_named(name)
		usual = "music" if launch.app_for(name) == "play" else usual
	}
	g.tiles = are_pictures
	for &last in g_chosen[:g_chosen_count] {
		if ui.field_text(&last.who) == ui.field_text(&c.who) {
			path_show(ui.field_text(&last.path))
		}
	}
	if g.at == TOP {
		if _, i := app.volume_first(); app.g_folder_count > 0 {
			path_show(path_full(i, "" if c.folder else "pictures" if are_pictures else usual))
			if g.at == TOP {
				path_show(path_full(i, ""))
			}
		}
	}
	g_message_count = 0
}

@(private = "file")
g_ending: [ipc.ENDINGS_BYTES + 8]u8

// A name as it can be shown and saved: without characters that nobody sees or that turn the text around, with no more
// than one space in a row, so that none pushes the ending out of sight, and with nothing that means a folder.
name_clean :: proc "contextless" (text: string) -> (name: Name) {
	kept: Name
	for r, at in text {
		end := at + 1
		for end < len(text) && text[end] & 0xC0 == 0x80 {
			end += 1
		}
		switch r {
		case 0 ..< ' ', 0x7F ..< 0xA0, 0xAD, 0x61C, 0x180E, 0x200B ..= 0x200F, 0x2028 ..= 0x202E, 0x2060 ..= 0x206F, 0xFE00 ..= 0xFE0F, 0xFEFF, 0xFFF0 ..= 0xFFFF, 0xE0000 ..= 0xE0FFF:
		case ' ', 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x202F, 0x205F, 0x3000:
			if kept.count > 0 && kept.bytes[kept.count - 1] != ' ' {
				ui.field_put(&kept, " ")
			}
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|': ui.field_put(&kept, "-")
		case '.':
			if kept.count > 0 { // none that is hidden
				ui.field_put(&kept, ".")
			}
		case: ui.field_put(&kept, text[at:end])
		}
	}
	whole := ui.field_text(&kept)
	for whole != "" && (whole[len(whole) - 1] == ' ' || whole[len(whole) - 1] == '.') {
		whole = whole[:len(whole) - 1]
	}
	if len(whole) <= SUGGESTION_MOST {
		return name_of(whole)
	}
	ending := whole[ending_at(whole):]
	stem := SUGGESTION_MOST
	for stem > 0 && whole[stem] & 0xC0 == 0x80 {
		stem -= 1
	}
	name = name_of(whole[:stem])
	if len(ending) <= 16 {
		ui.field_put(&name, ending)
	}
	return
}

// Only those that begin with a point, with letters and digits behind it.
@(private = "file")
endings_clean :: proc "contextless" (text: string) {
	c := &g_choose
	for start, end := 0, 0; end <= len(text); end += 1 {
		if end < len(text) && text[end] != ' ' {
			continue
		}
		word := text[start:end]
		start = end + 1
		good := len(word) >= 2 && word[0] == '.' && c.count + len(word) < len(c.endings)
		for i in 1 ..< len(word) {
			switch word[i] {
			case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
			case: good = false
			}
		}
		if good {
			c.count += copy(c.endings[c.count:], word)
			c.count += copy(c.endings[c.count:], " ")
		}
	}
}

@(private = "file")
ending_next :: proc "contextless" (at: ^int) -> (ending: string, ok: bool) {
	c := &g_choose
	start := at^
	for i in start ..< c.count {
		if c.endings[i] == ' ' {
			at^ = i + 1
			return string(c.endings[start:i]), true
		}
	}
	return
}

// Whether the program that asks can do something with a file of that name.
@(private = "file")
ending_fits :: proc "contextless" (name: string) -> bool {
	at := 0
	for ending in ending_next(&at) {
		if strings.ends_fold(name, ending) {
			return true
		}
	}
	return g_choose.count == 0
}

@(private = "file")
ending_add :: proc "contextless" (name: ^Name) {
	if !ending_fits(ui.field_text(name)) {
		at := 0
		first, _ := ending_next(&at)
		name.after = 0
		if !ui.field_put(name, first) {
			message_set("The name is too long")
		}
	}
}

choose_shows :: proc "contextless" (entry: ^Entry) -> bool {
	return !g_choose.on || entry.is_folder || !g_choose.folder && (g_choose.all || ending_fits(entry.name))
}

// -- The keys --

// Whether a key or a button counts by now. Until then it was for the window that asks, or for the picture before.
choose_is_settled :: proc "contextless" () -> bool {
	c := &g_choose
	now := ipc.now_us()
	if !c.on || c.shown_us != 0 && now - c.shown_us >= SETTLE_US {
		if c.on {
			c.shown_us = 1 // from now on all of them
		}
		return true
	}
	if c.shown_us != 0 {
		c.shown_us = now
	}
	return false
}

choose_key :: proc "contextless" (key: keys.Key) {
	c := &g_choose
	if key == 0 || c.done {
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
	if c.typing {
		switch key {
		case '\n':                         choose_save()
		case keys.TAB, keys.DOWN, keys.UP: c.typing = false
		case keys.ESCAPE:                  ipc.exit()
		case:                              ui.field_key(&c.name, key)
		}
		return
	}
	if move_key(key) || look_key_take(key) {
		c.moved = true
		return
	}
	switch key {
	case 'h', keys.LEFT, keys.BACKSPACE: folder_leave()
	case 'l', keys.RIGHT:
		if g.list.count > 0 && picked_entry().is_folder {
			picked_open()
		}
	case '\n':                  choose_picked()
	case keys.CONTROL | '\n':   folder_ask()
	case '/':                   g_mode = .Filter
	case 'g':                   g.tiles = !g.tiles
	case keys.HOME:             g.list.picked = 0
	case keys.END:              ui.list_move(&g.list, g.list.count)
	case keys.TAB:              c.typing = c.saves
	case 'p':                   look_toggle()
	case 'b':                   g_side_on, g_side_list.plain = true, false
	case keys.CONTROL | 'b':    side_toggle()
	case keys.CONTROL | 'l':    path_ask()
	case 's':                   sort_ask()
	case 'a':                   choose_all()
	case ' ':
		if c.many {
			mark_toggle(g.list.picked)
			ui.list_move(&g.list, 1)
		}
	case 'N':
		if (c.saves || c.folder && c.writes) && change_allowed() {
			g_mode, g_input.count = .Make_Folder, 0
		}
	case 'q': ipc.exit()
	case keys.ESCAPE:
		switch {
		case g.mark_count > 0:   marks_clear()
		case g.filter.count > 0:
			g.filter.count = 0
			filter_apply()
		case: ipc.exit()
		}
	}
}

@(private = "file")
choose_all :: proc "contextless" () {
	if g_choose.count > 0 {
		g_choose.all = !g_choose.all
		marks_clear()
		filter_apply()
	}
}

// Enter, or its button, on the list: goes into a folder, or takes the file or all that are marked.
choose_picked :: proc "contextless" () {
	if g.list.count == 0 {
		return
	}
	if g.mark_count > 0 {
		choose_give(marked = true)
	} else {
		picked_open()
	}
}

// The picked entry is a file, and the user wants it.
choose_file :: proc "contextless" (path: string) {
	if g_choose.saves {
		choose_name()
		g_choose.typing = true
	} else {
		choose_give(path)
	}
}

// Puts the name of the picked file into the line, to save over it or beside it.
choose_name :: proc "contextless" () {
	if g_choose.saves && g.at != TOP && g.list.count > 0 && !picked_entry().is_folder {
		ui.field_set(&g_choose.name, picked_entry().name)
	}
}

@(private = "file")
choose_save :: proc "contextless" () {
	c := &g_choose
	if !change_allowed() || !name_usable(ui.field_text(&c.name)) {
		return
	}
	ending_add(&c.name)
	path, ok := path_join(ui.field_text(&c.name))
	if !ok || g_message_count > 0 {
		return
	}
	files := &app.g_folders[g.at].files
	#partial switch error := ipc.fs_call(files, .Open, path); error {
	case .None:
		if files.channel.is_directory {
			message_set("There is a folder with that name")
		} else {
			g_mode, c.shown_us = .Replace, 0
		}
	case .Not_Found: choose_save_take()
	case:            message_set("Cannot save there: ", ipc.fs_error_text(error))
	}
}

// Tries first whether a file can have that name there, which changes nothing.
choose_save_take :: proc "contextless" () {
	path := path_join(ui.field_text(&g_choose.name)) or_else ""
	files := &app.g_folders[g.at].files
	error := ipc.fs_call(files, .Create, path)
	if error == .None {
		error = ipc.fs_call(files, .Forget)
	}
	if error != .None {
		message_set("Cannot save there: ", ipc.fs_error_text(error))
		return
	}
	choose_give(path)
}

// The user wants to give the folder on show. That is a lot more than a file, so we look first at what goes with it, as it
// is now and not as it was when it was read. If keys can be in it, or it lets a program decide what runs, we ask once more.
@(private = "file")
folder_ask :: proc "contextless" () {
	c := &g_choose
	if !c.folder {
		return
	}
	if g.at == TOP {
		message_set("Go into a volume first")
		return
	}
	folder := &app.g_folders[g.at]
	if c.writes && !folder.writable {
		message_set("This volume can only be read")
		return
	}
	is_top := folder.root_count == 0 && g.path_count == 0
	hides := false
	for part in ([2]string{string(folder.root[:folder.root_count]), path_now()}) {
		rest := part
		for name in ipc.path_next(&rest) {
			hides |= name[0] == '.'
		}
		if c.writes && ipc.is_started_from(part) {
			message_set("Programs are started from here, so no other one gets this folder to change it")
			return
		}
	}
	if error := ipc.fs_call(&folder.files, .Open, path_now()); error != .None {
		message_set("Cannot read the folder: ", error_text(error))
		return
	}
	error: ipc.Fs_Error
	for _ in 0 ..< ENTRIES_MOST {
		if error = ipc.fs_call(&folder.files, .Next); error != .None {
			break
		}
		name := folder.channel.name[:min(folder.channel.name_count, NAME_MOST)]
		hides |= len(name) > 0 && name[0] == '.' && string(name) != "." && string(name) != ".."
	}
	if error != .None && error != .Not_Found { // that is its end
		message_set("Cannot read the folder: ", error_text(error))
		return
	}
	hides |= error == .None // there are more than we look at
	switch {
	case is_top && c.writes: c.reason = "It could change your programs and settings too"
	case hides && c.writes:  c.reason = "It could change your keys and passphrases too"
	case is_top || hides:    c.reason = "Your keys and passphrases can be in it too"
	case:
		folder_give()
		return
	}
	g_mode, c.shown_us = .Give, 0
}

folder_give :: proc "contextless" () {
	choose_give(path_now(), is_folder = true)
}

// What the button gives: "documents (12 files)" if that is all, or else that it is more than there is to see.
@(private = "file")
folder_phrase :: proc "contextless" (text: ^ui.Phrase) {
	if g.at == TOP {
		return
	}
	path := path_full(g.at, path_now())
	if g.path_count == 0 && app.g_folders[g.at].root_count == 0 {
		ui.phrase_add(text, "Give all of ", path)
		return
	}
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	name := name_clean(path[start:])
	shown := ui.field_text(&name)
	end := min(len(shown), BUTTON_MOST)
	for end < len(shown) && shown[end] & 0xC0 == 0x80 {
		end -= 1
	}
	ui.phrase_add(text, "Give ", "." if path[start] == '.' else "", shown[:end], "..." if end < len(shown) else "")
	folders := 0
	for &entry in g.entries[:g.count] {
		folders += 1 if entry.is_folder else 0
	}
	if folders > 0 || g.more || g.reads || g.waits || g.error != .None { // or we do not know
		ui.phrase_add(text, " and all below")
		return
	}
	ui.phrase_add(text, " (")
	ui.phrase_number(text, u64(g.count))
	ui.phrase_add(text, " file)" if g.count == 1 else " files)")
}

// Tells the window manager what it is.
@(private = "file")
choose_give :: proc "contextless" (path := "", marked := false, is_folder := false) {
	files := &app.g_folders[g.at].files
	ipc.drag_begin("")
	count, fits := 0, true
	if marked {
		for entry in g.order[:g.count] {
			if !g.marks[entry] {
				continue
			}
			if g.entries[entry].is_folder {
				message_set("Only files can be opened, and there is a folder among them")
				return
			}
			if count += 1; count > ipc.DROPS_MOST {
				message_set("No more than 8 files can be opened at once")
				return
			}
			one := path_join(g.entries[entry].name) or_else ""
			fits &&= ipc.drag_give(files, one, false)
		}
	} else {
		fits = ipc.drag_give(files, path, is_folder)
	}
	if !fits {
		message_set("The path is too long")
		return
	}
	chosen_keep()
	g_choose.done = true
	ipc.picks_show()
}

// Remembers the folder for the next time, on the first volume.
@(private = "file")
chosen_keep :: proc "contextless" () {
	c := &g_choose
	path := path_full(g.at, path_now())
	probe: [2 * NAME_MOST + 64]u8
	w := ini.Writer{into = probe[:]}
	if len(path) > NAME_MOST || ini.put(&w, "chosen", ui.field_text(&c.who), path) != .None {
		return
	}
	kept := name_of(path)
	view_keep(proc "contextless" (data: rawptr) {
		who, at := g_choose.who, 0
		for at < g_chosen_count && ui.field_text(&g_chosen[at].who) != ui.field_text(&who) {
			at += 1
		}
		at = min(at, CHOSEN_MOST - 1)
		copy(g_chosen[1:at + 1], g_chosen[:at]) // the last one is first
		g_chosen[0] = {who, (^Name)(data)^}
		g_chosen_count = max(g_chosen_count, at + 1)
	}, &kept)
}

// -- The picture --

// Who asks, at the top.
choose_head_draw :: proc "contextless" (area: ^draw.Rect) {
	c := &g_choose
	r := ui.panel(&g_ui, draw.split_top(area, ui.line_height(&g_ui) + 2 * theme.PADDING), theme.SURFACE, theme.ACCENT)
	draw.split_top(area, theme.GAP_OUT)
	hint := "It gets what you choose here, and learns of nothing else"
	if r.w >= ui.columns(&g_ui, len(hint) + 56) {
		ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, len(hint))), hint, theme.MUTED_HI, .Right)
	}
	ui.label_next(&g_ui, &r, ui.field_text(&c.who) if c.who.count > 0 else "A program", theme.ACCENT)
	switch {
	case c.folder && c.writes: ui.label(&g_ui, r, " wants a folder, to read and change", theme.FG_HI)
	case c.folder:            ui.label(&g_ui, r, " wants a folder, only to read", theme.FG_HI)
	case c.saves:             ui.label(&g_ui, r, " wants to save a file", theme.FG_HI)
	case c.many && c.writes:  ui.label(&g_ui, r, " wants to open files, and change them", theme.FG_HI)
	case c.many:              ui.label(&g_ui, r, " wants to open files", theme.FG_HI)
	case c.writes:            ui.label(&g_ui, r, " wants to open a file, and change it", theme.FG_HI)
	case:                     ui.label(&g_ui, r, " wants to open a file", theme.FG_HI)
	}
}

Choose_Button :: enum {
	None,
	Take,
	Leave,
	All,
	Name, // a click where the name is
}

// The name, and the buttons at the bottom. Returns what was clicked, for after the picture.
choose_foot_draw :: proc "contextless" (area: ^draw.Rect) -> (clicked: Choose_Button) {
	c := &g_choose
	r := draw.split_bottom(area, ui.line_height(&g_ui) + 2 * theme.PADDING)
	draw.split_bottom(area, theme.GAP_OUT)
	press :: proc "contextless" (r: ^draw.Rect, text: string, color: u32, border: u32) -> bool {
		one := draw.split_right(r, ui.columns(&g_ui, len(text) + 4))
		draw.split_right(r, theme.GAP_OUT)
		draw.rounded_box(g_ui.surface, one, theme.RADIUS, 1, theme.SURFACE, border)
		return ui.button(&g_ui, one, text, color = color)
	}
	if press(&r, "Cancel", theme.FG, theme.BORDER) {
		clicked = .Leave
	}
	what: ui.Phrase
	if c.folder {
		folder_phrase(&what)
	} else {
		ui.phrase_add(&what, "Save" if c.saves else "Open")
	}
	if what.count > 0 && press(&r, ui.phrase_text(&what), theme.ACCENT, theme.ACCENT) {
		clicked = .Take
	}
	if c.count > 0 && press(&r, "All files" if !c.all else "Fitting files", theme.MUTED_HI, theme.BORDER) {
		clicked = .All
	}
	inside := ui.panel(&g_ui, r, theme.BG, theme.ACCENT if c.typing else theme.BORDER)
	switch {
	case c.saves && c.typing:
		ui.text_input(&g_ui, inside, "Name: ", &c.name)
	case c.saves:
		ui.label_next(&g_ui, &inside, "Name: ", theme.MUTED_HI)
		ui.label(&g_ui, inside, ui.field_text(&c.name), theme.FG, .Tail)
	case c.folder:
		ui.label(&g_ui, inside, path_full(g.at, path_now()) if g.at != TOP else "Go into a volume", theme.FG_HI if g.at != TOP else theme.MUTED_HI, .Tail)
	case g.mark_count > 0:
		text: ui.Phrase
		ui.phrase_number(&text, u64(g.mark_count))
		ui.phrase_add(&text, " marked")
		ui.label(&g_ui, inside, ui.phrase_text(&text), theme.WARN)
	case g.list.count > 0 && g.at != TOP && !picked_entry().is_folder:
		ui.label(&g_ui, inside, picked_entry().name, theme.FG_HI, .Tail)
	}
	if c.saves && ui.clicked(&g_ui, r) {
		clicked = .Name
	}
	return
}

choose_click :: proc "contextless" (button: Choose_Button) {
	c := &g_choose
	if c.done {
		return
	}
	g_message_count = 0
	switch button {
	case .None:
	case .Take:
		switch {
		case c.folder: folder_ask()
		case c.saves:  choose_save()
		case:          choose_picked()
		}
	case .Leave: ipc.exit()
	case .All:   choose_all()
	case .Name:  c.typing = true
	}
}

// What the keys do, and where a file will be.
choose_status_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_choose
	r := r
	if c.saves && c.typing && g.at != TOP && c.name.count > 0 {
		hint := "  Tab folders"
		ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, len(hint))), hint, theme.MUTED_HI)
		name := c.name
		ending_add(&name)
		ui.label_next(&g_ui, &r, "As ", theme.MUTED_HI)
		if path, ok := path_join(ui.field_text(&name)); ok {
			ui.label(&g_ui, r, path_full(g.at, path), theme.FG, .Tail)
		}
		return
	}
	if c.count > 0 && !c.all {
		ui.label_next(&g_ui, &r, "Only ", theme.MUTED_HI)
		ui.label_next(&g_ui, &r, string(c.endings[:c.count]), theme.FG)
		ui.label(&g_ui, r, " a all  Space mark  Enter take  h back  b places  / find" if c.many else " a all  Enter take  h back  b places  / find  g tiles", theme.MUTED_HI)
		return
	}
	if c.folder {
		ui.label(&g_ui, r, "Ctrl+Enter give  Enter go in  h back  b places  N new folder  / find" if c.writes else "Ctrl+Enter give  Enter go in  h back  b places  / find", theme.MUTED_HI)
		return
	}
	ui.label(&g_ui, r, "Space mark  Enter take  h back  b places  / find  g tiles" if c.many else "Tab name  h back  b places  N new folder  / find" if c.saves else "Enter take  h back  b places  / find  g tiles", theme.MUTED_HI)
}