package read

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

// The files of the folder that the launcher gives, to choose one from.

PICKS_MOST   :: 1024 // our choice
ENTRIES_MOST :: 4096 // our choice: looked at, as a damaged folder may have no end

g_picks: bool // we were given a folder
g_picker: ui.List
g_pick: [PICKS_MOST]ui.Field

is_picking :: proc "contextless" () -> bool {
	return g_picks && g_name == ""
}

picker_show :: proc "contextless" () {
	if !g_picks {
		g_message = "There is only this one file"
		return
	}
	state_end()
	document_drop(document())
	tiles_drop()
	g_overview, g_awaits = false, .Nothing
	g_name = ""
	ipc.window_title("read")
	picker_read()
}

picker_read :: proc "contextless" () {
	files := &app.g_folders[0].files
	g_seen = ipc.fs_watch(files)
	g_picker.count = 0
	if ipc.fs_call(files, .Open) != .None {
		return
	}
	for _ in 0 ..< ENTRIES_MOST {
		if ipc.fs_call(files, .Next) != .None || g_picker.count == PICKS_MOST {
			break
		}
		c := files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		is_known := false
		for ending in ([11]string{".pdf", ".md", ".markdown", ".txt", ".epub", ".docx", ".docm", ".xlsx", ".xlsm", ".log", ".ini"}) {
			is_known ||= fmt.ends_fold(name, ending)
		}
		if c.is_directory || !is_known || len(name) > ui.FIELD_BYTES {
			continue
		}
		at := g_picker.count
		for at > 0 && fmt.before_fold(name, ui.field_text(&g_pick[at - 1])) {
			g_pick[at] = g_pick[at - 1]
			at -= 1
		}
		g_pick[at].count = copy(g_pick[at].bytes[:], name)
		g_picker.count += 1
	}
	g_picker.picked = clamp(g_picker.picked, 0, max(g_picker.count - 1, 0))
}

picker_open :: proc "contextless" () {
	if g_picker.count > 0 {
		file_open(ui.field_text(&g_pick[g_picker.picked]))
	}
}

picker_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_picker, key) {
		return
	}
	switch key {
	case '\n', 'l':        picker_open()
	case 'q', keys.ESCAPE: ipc.exit()
	}
}

// True if one was clicked.
picker_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	area := r
	ui.label(c, ui.status_bar(c, &area), "Enter read it  q quit" if g_picker.count > 0 else "q quit", theme.MUTED_HI)
	inside := ui.panel(c, area)
	if g_picker.count == 0 {
		ui.label(c, ui.line_take(c, &inside), "Put PDF, Markdown, text, EPUB, .docx, and .xlsx files into the folder documents", theme.MUTED_HI)
		return false
	}
	rows, click := ui.list(c, inside, &g_picker)
	for row, index in ui.list_row(&rows) {
		ui.label(c, row, ui.field_text(&g_pick[index]), theme.FG)
	}
	return click == .Again
}