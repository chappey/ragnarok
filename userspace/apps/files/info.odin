package files

import "lib:draw"
import "lib:fs/walk"
import "lib:ipc"
import "lib:system/settings"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// What there is to know about the picked entry, or about all that are marked. What is in folders is counted in short
// slices, so the window stays awake. [doc:services/23-files#23] (23.16)

// Our choices
INFO_WALK_BYTES :: 1 << 20
INFO_SLICE_US   :: u64(8_000)
INFO_DRAW_US    :: u64(100_000)

g_info: struct {
	entry:          Entry, // the only one, if there is one
	name:           Name, // that it has, as the list can be read again meanwhile
	count:          int, // that are asked about
	files, folders: u64, // in them, and they themselves
	bytes:          u64,
	at:             int, // the next one of g_picks
	base:           Path_Text, // of the one that is counted now
	walks:          bool,
	walk:           walk.Walk,
	memory:         []u8,
	draw_us:        u64,
	is_done:        bool,
	is_short:       bool, // something could not be read
}

info_open :: proc "contextless" () {
	i := &g_info
	if !picks_take(&g_picks) {
		return
	}
	if i.memory == nil {
		i.memory = ipc.memory_new(INFO_WALK_BYTES)[:INFO_WALK_BYTES]
	}
	i.entry = picked_entry()^
	i.count = max(g.mark_count, 1)
	if g.mark_count == 1 {
		for entry in g.order[:g.count] {
			if g.marks[entry] {
				i.entry = g.entries[entry]
			}
		}
	}
	i.name = name_of(i.entry.name)
	i.entry.name = ui.field_text(&i.name)
	i.files, i.folders, i.bytes, i.at = 0, 0, 0, 0
	i.walks, i.is_done, i.is_short, i.draw_us = false, false, false, 0
	g_mode = .Info
}

// Counts for a while. `busy`: there is more to count, so do not sleep.
info_follow :: proc "contextless" () -> (new, busy: bool) {
	i := &g_info
	if g_mode != .Info || i.is_done {
		return
	}
	was := g_wait.what
	g_wait.what = .Look
	defer g_wait.what = was
	files := &app.g_folders[g_picks.at].files
	until := ipc.now_us() + INFO_SLICE_US
	for ipc.now_us() < until {
		if i.walks {
			if entry, ok := walk.next(&i.walk); ok {
				i.files += 0 if entry.is_folder else 1
				i.folders += 1 if entry.is_folder else 0
				i.bytes += 0 if entry.is_folder else entry.size
			} else {
				i.walks = false
				i.is_short ||= i.walk.failed > 0 || i.walk.is_cut
			}
			continue
		}
		name, ok := picks_next(&g_picks, &i.at)
		if !ok {
			i.is_done = true
			return true, false
		}
		if len(name) + 1 + g_picks.folder_count > PATH_MOST {
			i.is_short = true
			continue
		}
		picks_path(&g_picks, name, &i.base)
		if ipc.fs_call(files, .Open, path_text(&i.base)) != .None {
			i.is_short = true
		} else if files.channel.is_directory {
			i.folders += 1
			i.walks = true
			walk.begin(&i.walk, files, path_text(&i.base), i.memory, hidden = true)
		} else {
			i.files += 1
			i.bytes += files.channel.size
		}
	}
	now := ipc.now_us()
	if new = now >= i.draw_us + INFO_DRAW_US; new {
		i.draw_us = now
	}
	return new, true
}

info_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'i', 'q', '\n', keys.ESCAPE: g_mode = .List
	}
}

// Returns whether it is to be closed.
info_draw :: proc "contextless" () -> bool {
	i := &g_info
	area := popup_begin(64, 9)
	line := proc "contextless" (area: ^draw.Rect, title, text: string, align := ui.Align.Left) {
		row := ui.line_take(&g_ui, area)
		ui.label(&g_ui, draw.split_left(&row, ui.columns(&g_ui, 10)), title, theme.MUTED_HI)
		ui.label(&g_ui, row, text, theme.FG, align)
	}
	text: ui.Phrase
	name := i.entry.name
	if i.count == 1 {
		line(&area, "Name", name, .Tail)
		line(&area, "Kind", kind_text(name, i.entry.is_folder))
	} else {
		ui.phrase_number(&text, u64(i.count))
		ui.phrase_add(&text, " marked")
		line(&area, "Name", ui.phrase_text(&text))
	}
	line(&area, "Where", path_full(g_picks.at, picks_folder(&g_picks)), .Tail)
	text.count = 0
	size_add(&text, i.bytes)
	if i.bytes >= 1024 {
		ui.phrase_add(&text, " (")
		ui.phrase_number(&text, i.bytes)
		ui.phrase_add(&text, " bytes)")
	}
	line(&area, "Size", ui.phrase_text(&text))
	if i.count > 1 || i.entry.is_folder {
		text.count = 0
		ui.phrase_number(&text, i.files)
		ui.phrase_add(&text, " file, " if i.files == 1 else " files, ")
		folders := i.folders - (1 if i.count == 1 && i.folders > 0 else 0) // it is not in itself
		ui.phrase_number(&text, folders)
		ui.phrase_add(&text, " folder" if folders == 1 else " folders")
		line(&area, "In it" if i.count == 1 else "Together", ui.phrase_text(&text))
	}
	if i.count == 1 {
		text.count = 0
		date_add(&text, i.entry.modified)
		line(&area, "Changed", ui.phrase_text(&text))
	}
	bottom := draw.split_bottom(&area, ui.line_height(&g_ui) + theme.GAP_IN)
	closes := popup_button(&bottom, "Close (i)")
	if !i.is_done {
		ui.label(&g_ui, bottom, "Counting ...", theme.ACCENT)
	} else if i.is_short {
		ui.label(&g_ui, bottom, "Not all of it could be read", theme.WARN)
	}
	return closes
}

date_add :: proc "contextless" (p: ^ui.Phrase, modified: i64) {
	if modified == 0 {
		ui.phrase_add(p, "not known")
		return
	}
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, moment_text(text[:], modified))
}

// As the clock of the user had it
moment_text :: proc "contextless" (buffer: []u8, unix: i64, aligned := false) -> string {
	wish := ipc.window_preferences()
	return time.moment_text(buffer, settings.date_here(unix), bool(wish.hour_24), aligned = aligned)
}
