package files

import "lib:ipc"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"

// Two folders side by side, what others change in them, and going to a path that is typed.
// [doc:services/23-files#23] (23.10, 23.12)

pane_show :: proc "contextless" (index: int) {
	if g_archive_memory == nil { // that covers the one that it is in
		g_pane = index
		g = &g_panes[index]
	}
}

// Splits the window, or goes to the other side. That begins where this one is.
pane_next :: proc "contextless" () {
	if g_split {
		pane_show(1 - g_pane)
		return
	}
	other := &g_panes[1 - g_pane]
	if other.entries == nil {
		other.entries = entries_new()
	}
	other.at, other.path, other.path_count, other.tiles = g.at, g.path, g.path_count, g.tiles
	other.sort, other.descending = g.sort, g.descending
	picked := g.list.picked
	g_split = true
	pane_show(1 - g_pane)
	folder_show("", picked)
}

pane_close :: proc "contextless" () {
	if g_split {
		g_split = false
		pane_show(1 - g_pane)
	} else {
		ipc.exit()
	}
}

// Copies or moves what is marked, or picked, to the folder on the other side.
picks_across :: proc "contextless" (cut: bool) {
	if !g_split {
		message_set("Tab opens another folder beside this one, to copy to")
		return
	}
	if cut && !change_allowed() || !picks_take(&g_held) {
		return
	}
	g_held_cut = cut
	g = &g_panes[1 - g_pane]
	held_paste()
	g = &g_panes[g_pane]
	g_held.count = 0
	folder_reread()
}

// Reads the folders again that somebody has changed, unless the user is at something there. True if one was.
panes_follow :: proc "contextless" () -> (new: bool) {
	if g_mode != .List || g_unpacks || g_archive_memory != nil || g_press.on {
		return false
	}
	for i in 0 ..< (2 if g_split else 1) {
		g = &g_panes[i if g_split else g_pane]
		if g.at == TOP || g.mark_count > 0 {
			continue
		}
		files := &app.g_folders[g.at].files
		if !volume_hangs(files) && (g.waits || ipc.fs_changed(files, &g.seen)) {
			was := g_wait.what
			g_wait.what = .Aside
			folder_reread()
			g_wait.what = was
			new = true
		}
	}
	g = &g_panes[g_pane]
	return
}

// Begins to type a path, from the one on show.
path_ask :: proc "contextless" () {
	g_mode = .Path
	g_input.count = 0
	if g.at != TOP {
		if path := path_full(g.at, path_now()); len(path) <= len(g_input.bytes) {
			g_input = name_of(path)
		}
	}
}

// Goes to a path: a whole one, such as 1:/notes, or one from here. For a file, to its folder.
path_go :: proc "contextless" () {
	path_show(ui.field_text(&g_input))
}

path_show :: proc "contextless" (whole: string) {
	typed := name_of(whole)
	text := ui.field_text(&typed)
	for len(text) > 1 && text[len(text) - 1] == '/' && text[len(text) - 2] != ':' {
		text = text[:len(text) - 1]
	}
	if text == "" {
		return
	}
	at := g.at
	below: Path_Text
	if strings.contains_byte(text, ':') {
		at = TOP
		if text[len(text) - 1] == ':' { // 1: is 1:/
			typed.count, typed.after = len(text), 0
			if !ui.field_key(&typed, '/') {
				return
			}
			text = ui.field_text(&typed)
		}
		longest := -1
		for i in 0 ..< app.g_folder_count {
			root := path_full(i, "")
			if len(root) <= longest || !strings.starts_fold(text, root) {
				continue
			}
			rest := text[len(root):]
			if rest != "" && root[len(root) - 1] != '/' {
				if rest[0] != '/' {
					continue
				}
				rest = rest[1:]
			}
			at, longest = i, len(root)
			below.count = copy(below.bytes[:], rest)
		}
		if at == TOP {
			message_set("That is in no folder that was given: ", text)
			return
		}
	} else if at == TOP {
		message_set("A path begins with its volume here, such as 1:/notes")
		return
	} else if !path_make(&below, path_now(), text) {
		return
	}
	files := &app.g_folders[at].files
	path := path_text(&below)
	error := ipc.Fs_Error.Refused
	if ipc.path_is_below(path) {
		error = ipc.fs_call(files, .Open, path)
	}
	if error != .None {
		message_set("Cannot go there: ", error_text(error))
		return
	}
	folder, name := path, ""
	if !files.channel.is_directory {
		slash := len(path)
		for slash > 0 && path[slash - 1] != '/' {
			slash -= 1
		}
		folder, name = path[:max(slash - 1, 0)], path[slash:]
	}
	g.at = at
	g.path_count = copy(g.path[:], folder)
	folder_show(name)
}
