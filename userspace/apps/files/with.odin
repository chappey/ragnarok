package files

import "lib:draw"
import "lib:system/launch"
import "lib:system/registry"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// Opening a file with another app than the usual one, once or from now on. [doc:services/23-files#23] (23.21)

WITH_MOST :: 24 // our choice

g_with: [WITH_MOST]^registry.App
g_with_list: ui.List

// Another window, or `settings`, may have changed what the user has chosen.
with_look :: proc "contextless" () {
	if first, _ := app.volume_first(); first != nil {
		launch.choices_read(&first.files)
	}
}

with_ask :: proc "contextless" () {
	if g.at == TOP || g.list.count == 0 || picked_entry().is_folder {
		message_set("Pick a file first")
		return
	}
	with_look()
	name := picked_entry().name
	now, usual := launch.app_for(name), launch.usual_for(name)
	g_with_list = {}
	at := 0
	for a in registry.app_next(&at) {
		if g_with_list.count == len(g_with) || (!launch.app_takes_file(a) || a.category == .Games) && a.name != usual {
			continue
		}
		if a.name == now {
			g_with_list.picked = g_with_list.count
		}
		g_with[g_with_list.count] = a
		g_with_list.count += 1
	}
	g_mode = .Open_With
}

with_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case '\n', 'a':
		g_mode = .List
		name := picked_entry().name
		program := g_with[g_with_list.picked].name
		if key == 'a' {
			first, _ := app.volume_first()
			wrong := "There is no volume to remember it on"
			if first != nil {
				error := change_begin(&first.files)
				wrong = launch.choice_keep(&first.files, name, program) if error == .None else error_text(error)
				change_end()
			}
			if wrong != "" {
				message_set(wrong)
				return
			}
		}
		path, ok := path_join(name)
		switch {
		case !ok:
		case program == "files": archive_open(path)
		case:                    program_start(program, path)
		}
	case 'q', keys.ESCAPE: g_mode = .List
	case: ui.list_key(&g_with_list, key)
	}
}

// Returns what a click stands for, as its key, or 0.
with_draw :: proc "contextless" () -> (key: keys.Key) {
	c := &g_ui
	area := popup_begin(60, g_with_list.count + 4)
	name := picked_entry().name
	head := ui.line_take(c, &area)
	ui.label_next(c, &head, "Open with  ", theme.FG_HI)
	ui.label(c, head, name, theme.MUTED_HI, .Tail)
	foot := draw.split_bottom(&area, ui.line_height(c))
	ending := launch.ending_of(name)
	if ending != "" {
		text: ui.Phrase
		ui.phrase_add(&text, "Always for .", ending, " (a)")
		if popup_button(&foot, ui.phrase_text(&text)) {
			key = 'a'
		}
	}
	ui.label(c, foot, "Enter once", theme.MUTED_HI)
	draw.split_bottom(&area, theme.GAP_IN)
	now := launch.app_for(name)
	rows, click := ui.list(c, area, &g_with_list)
	for row, i in ui.list_row(&rows) {
		row, a := row, g_with[i]
		ui.label(c, draw.split_left(&row, ui.columns(c, 10)), a.name, theme.ACCENT if a.name == now else theme.FG_HI)
		ui.label(c, row, a.about, theme.MUTED_HI)
	}
	if click == .Again {
		key = '\n'
	}
	return
}