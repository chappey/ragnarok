package storage

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:theme"
import "lib:time"
import "lib:ui"

// Characters
LABEL_WIDTH :: 10
DATE_WIDTH  :: 18

@(private = "file")
Button :: struct {
	action: Backup_Action,
	name:   string,
}

backup_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	b := g_backup
	if b.asks != .No {
		ui.dialog_begin(&g_ui)
	}
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	action, click := Backup_Action.None, ui.Click.None
	switch b.page {
	case .Runs:     action, click = runs_draw(&area)
	case .Contents: action, click = contents_draw(&area)
	case .Where:    action, click = places_draw(&area)
	case .Report:   action = report_draw(&area)
	}
	answer: ui.Answer
	switch b.asks {
	case .No:
	case .Over:
		@(static) text: Spot_Text
		more: [32]u8
		text_set(&text, text_of(&b.first_different), "" if b.different == 1 else fmt.bprintf(more[:], " and %i more", b.different - 1))
		answer = ui.dialog(&g_ui, "Replace what is different there, and lose it?", text_of(&text), "Replace (y)")
	case .Other:
		answer = ui.dialog(&g_ui, "Go on with the backup of another folder?", text_of(&b.made_of), "Go on (y)")
	}
	app.frame_end(&g_ui)
	if click == .Again && action == .None {
		action = .Open
	}
	if answer == .None && action == .None {
		return
	}
	backup_answer(answer)
	backup_do(action)
	view_draw() // there is nothing clicked in this one
}

@(private = "file")
head_panel :: proc "contextless" (area: ^draw.Rect, lines: int) -> draw.Rect {
	inner := ui.panel(&g_ui, draw.split_top(area, lines * ui.line_height(&g_ui) + 2 * theme.PADDING), theme.SURFACE)
	draw.split_top(area, theme.GAP_OUT)
	return inner
}

// A button at the right end of the line.
@(private = "file")
button_right :: proc "contextless" (r: ^draw.Rect, name: string, on := false) -> bool {
	return ui.button(&g_ui, draw.split_right(r, ui.columns(&g_ui, len(name) + 2)), name, on)
}

@(private = "file")
runs_draw :: proc "contextless" (area: ^draw.Rect) -> (action: Backup_Action, click: ui.Click) {
	b, text := g_backup, Spot_Text{}
	inner := head_panel(area, 5)
	line := ui.line_take(&g_ui, &inner)
	if button_right(&line, "Change (f)") {
		action = .Change_Source
	}
	ui.label(&g_ui, draw.split_left(&line, ui.columns(&g_ui, LABEL_WIDTH)), "Folder", theme.MUTED_HI)
	ui.label(&g_ui, line, spot_text(&b.source, &text), theme.ACCENT, .Tail)

	line = ui.line_take(&g_ui, &inner)
	if button_right(&line, "Change (t)") {
		action = .Change_Target
	}
	ui.label(&g_ui, draw.split_left(&line, ui.columns(&g_ui, LABEL_WIDTH)), "Saved in", theme.MUTED_HI)
	target := b.target
	if spot_enter(&target, BACKUP_FOLDER) {
		ui.label(&g_ui, line, spot_text(&target, &text), theme.ACCENT, .Tail)
	}

	line = ui.line_take(&g_ui, &inner)
	if b.task == .None && b.target.given != NONE && button_right(&line, "Back up now (b)", on = true) {
		action = .Save
	}
	ui.label(&g_ui, draw.split_left(&line, ui.columns(&g_ui, LABEL_WIDTH)), "Last run", theme.MUTED_HI)
	if b.run_count == 0 {
		ui.label(&g_ui, line, "Reading" if b.task == .List else "It cannot be read" if b.runs_unread else "Never", theme.MUTED_HI if b.task == .List else theme.WARN)
	} else {
		run := &b.runs[b.run_count - 1]
		about := run_state(run)
		if run.state != .Cut && run.date > 0 {
			when_text := date_phrase(run.date)
			ui.label_next(&g_ui, &line, ui.phrase_text(&when_text), theme.FG_HI)
			ui.label_next(&g_ui, &line, "  ")
		}
		ui.label(&g_ui, line, ui.phrase_text(&about), theme.OK if run_is_complete(run) else theme.WARN)
	}

	line = ui.line_take(&g_ui, &inner)
	if is_one_volume() {
		ui.label(&g_ui, line, "Same volume: if that disk fails, the backup is lost too", theme.WARN)
	} else if b.target.given != NONE {
		ui.label(&g_ui, line, "On another volume. It has to be another disk to help if one fails", theme.MUTED_HI)
	}
	ui.label(&g_ui, ui.line_take(&g_ui, &inner), "Not encrypted: whoever has that disk can read all that is saved", theme.WARN)

	run := run_picked()
	missed := run != nil && run_lacks(run)
	buttons := [?]Button{{.Leave, "Back (q)"}, {.Open, "Look into (l)" if run != nil else ""}, {.Missed, "Not saved (m)" if missed else ""}}
	if chosen := backup_status(area, buttons[:]); chosen != .None {
		action = chosen
	}
	head := ui.line_take(&g_ui, area)
	rows: ui.Rows
	rows, click = ui.list(&g_ui, area^, &b.runs_list)
	head = {rows.area.x + theme.PADDING, head.y, max(rows.area.w - 2 * theme.PADDING, 0), head.h}
	c := run_columns(head)
	ui.label(&g_ui, c.date, "Run", theme.MUTED_HI)
	ui.label(&g_ui, c.files, "Files", theme.MUTED_HI, .Right)
	ui.label(&g_ui, c.size, "Size", theme.MUTED_HI, .Right)
	for r, i in ui.list_row(&rows) {
		row, at := &b.runs[b.run_count - 1 - i], run_columns(r)
		state := run_state(row)
		if row.state == .Whole {
			date, size := date_phrase(row.date), size_text(row.bytes, false)
			ui.label(&g_ui, at.date, ui.phrase_text(&date))
			ui.number(&g_ui, at.files, row.files)
			ui.label(&g_ui, at.size, ui.phrase_text(&size), theme.FG, .Right)
		} else {
			number: ui.Phrase
			ui.phrase_add(&number, "Run ")
			ui.phrase_number(&number, row.number)
			ui.label(&g_ui, at.date, ui.phrase_text(&number), theme.MUTED_HI)
		}
		ui.label(&g_ui, at.state, ui.phrase_text(&state), theme.MUTED_HI if run_is_complete(row) else theme.WARN)
	}
	return
}

@(private = "file")
Run_Columns :: struct {
	date, files, size, state: draw.Rect,
}

@(private = "file")
run_columns :: proc "contextless" (r: draw.Rect) -> (c: Run_Columns) {
	r := r
	c.date = draw.split_left(&r, ui.columns(&g_ui, DATE_WIDTH))
	c.files = draw.split_left(&r, ui.columns(&g_ui, FILES_WIDTH))
	c.size = draw.split_left(&r, ui.columns(&g_ui, SIZE_WIDTH))
	draw.split_left(&r, ui.columns(&g_ui, 2))
	c.state = r
	return
}

// Only what a run says of itself.
@(private = "file")
run_is_complete :: proc "contextless" (run: ^Backup_Run) -> bool {
	return run.state == .Whole && !run.is_old && !run_lacks(run)
}

@(private = "file")
run_state :: proc "contextless" (run: ^Backup_Run) -> (text: ui.Phrase) {
	switch run.state {
	case .Cut:     ui.phrase_add(&text, "Cut off")
	case .Damaged: ui.phrase_add(&text, "Its list is damaged")
	case .Whole:
		switch {
		case run.is_old:
			ui.phrase_add(&text, "Older: may lack something")
		case !run_lacks(run):
			ui.phrase_add(&text, "Complete")
		case run.missed == 0:
			ui.phrase_add(&text, "Incomplete: there was more")
		case:
			ui.phrase_add(&text, "Incomplete: ")
			ui.phrase_number(&text, run.missed)
			ui.phrase_add(&text, " and more" if run.is_cut else "", " not saved")
		}
	}
	return
}

@(private = "file")
date_phrase :: proc "contextless" (unix: u64) -> (text: ui.Phrase) {
	d := time.date_with_offset(i64(unix), int(ipc.window_preferences().utc_offset_min))
	ui.phrase_number(&text, u64(d[0]), 4)
	for part, i in d[1:5] {
		ui.phrase_add(&text, " " if i == 2 else ":" if i == 3 else "-")
		ui.phrase_number(&text, u64(part), 2)
	}
	return
}

// Files and folders in columns: a name, a size and a date.
@(private = "file")
items_draw :: proc "contextless" (area: draw.Rect, l: ^Items, empty: string) -> (click: ui.Click) {
	rows: ui.Rows
	rows, click = ui.list(&g_ui, area, &l.list)
	for r, i in ui.list_row(&rows) {
		item, r := &l.items[i], r
		switch item.kind {
		case .Folder:
			ui.label_next(&g_ui, &r, item.name, theme.ACCENT)
			ui.label(&g_ui, r, "/" if item.name[len(item.name) - 1] != '/' else "", theme.ACCENT)
		case .Missing:
			ui.label_next(&g_ui, &r, item.name, theme.WARN)
			ui.label(&g_ui, r, "  not saved: ", theme.WARN)
			draw.split_left(&r, ui.columns(&g_ui, 13))
			ui.label(&g_ui, r, item.why, theme.WARN)
		case .File:
			date, size := date_phrase(item.date), size_text(item.size, false)
			if r.w > ui.columns(&g_ui, NAME_LEAST + DATE_WIDTH + SIZE_WIDTH) {
				ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, DATE_WIDTH)), ui.phrase_text(&date) if item.date > 0 else "No date", theme.MUTED_HI, .Right)
				ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, SIZE_WIDTH)), ui.phrase_text(&size), theme.FG, .Right)
			}
			ui.label(&g_ui, r, item.name)
		}
	}
	if l.list.count == 0 && g_backup.task == .None {
		first := area
		ui.label(&g_ui, ui.line_take(&g_ui, &first), empty, theme.MUTED_HI, .Center)
	}
	return
}

@(private = "file")
left_out_draw :: proc "contextless" (area: ^draw.Rect, l: ^Items) {
	if l.left_out > 0 {
		text: ui.Phrase
		ui.phrase_number(&text, u64(l.left_out))
		ui.phrase_add(&text, " more are not shown")
		ui.label(&g_ui, draw.split_bottom(area, ui.line_height(&g_ui)), ui.phrase_text(&text), theme.WARN)
	}
}

@(private = "file")
contents_draw :: proc "contextless" (area: ^draw.Rect) -> (action: Backup_Action, click: ui.Click) {
	b := g_backup
	inner := head_panel(area, 1)
	text: ui.Phrase
	ui.phrase_add(&text, "Run ")
	ui.phrase_number(&text, b.run)
	ui.phrase_add(&text, "  ")
	ui.label_next(&g_ui, &inner, ui.phrase_text(&text), theme.FG_HI)
	ui.label(&g_ui, inner, text_of(&b.inside) if b.inside.count > 0 else "All that was saved", theme.ACCENT, .Tail)
	buttons := [?]Button {
		{.Leave, "Up (h)" if b.inside.count > 0 else "Runs (h)"},
		{.Restore, "Restore (r)" if b.contents.list.count > 0 else ""},
		{.Restore_All, "Restore all (R)"},
	}
	action = backup_status(area, buttons[:])
	left_out_draw(area, &b.contents)
	click = items_draw(area^, &b.contents, "This folder cannot be read" if b.contents_unread else "Nothing is in this folder")
	return
}

@(private = "file")
places_draw :: proc "contextless" (area: ^draw.Rect) -> (action: Backup_Action, click: ui.Click) {
	b, text := g_backup, Spot_Text{}
	inner := head_panel(area, 2)
	question := ui.line_take(&g_ui, &inner)
	switch b.purpose {
	case .Source: ui.label(&g_ui, question, "Which folder is to be saved, with all that is in it?", theme.FG_HI)
	case .Target: ui.label(&g_ui, question, "Where does the backup go? It gets a folder of its own there", theme.FG_HI)
	case .Restore:
		ui.label_next(&g_ui, &question, "Where to restore ", theme.FG_HI)
		ui.label_next(&g_ui, &question, text_of(&b.picked) if b.picked.count > 0 else "all of the run", theme.ACCENT)
		ui.label(&g_ui, question, "? It keeps its place in there", theme.FG_HI)
	}
	line := ui.line_take(&g_ui, &inner)
	if b.names_new {
		ui.text_input(&g_ui, line, "New folder: ", &b.name)
	} else {
		ui.label(&g_ui, line, spot_text(&b.place, &text) if b.place.given != NONE else "All volumes", theme.ACCENT, .Tail)
	}
	here := b.place.given != NONE
	buttons := [?]Button {
		{.Leave, "Cancel (q)"},
		{.Up, "Up (h)" if here else ""},
		{.Choose, "" if !here else "Restore here (c)" if b.purpose == .Restore else "Choose this (c)"},
		{.New_Folder, "New folder (n)" if here && b.purpose != .Source else ""},
	}
	action = backup_status(area, buttons[:])
	left_out_draw(area, &b.places)
	click = items_draw(area^, &b.places, "No folder is in this one")
	return
}

@(private = "file")
report_draw :: proc "contextless" (area: ^draw.Rect) -> Backup_Action {
	b := g_backup
	inner := head_panel(area, 1)
	ui.label(&g_ui, inner, ui.phrase_text(&b.report_title), theme.FG_HI)
	buttons := [?]Button{{.Leave, "Back (q)"}}
	action := backup_status(area, buttons[:])
	rows, _ := ui.list(&g_ui, area^, &b.report_list)
	for r, i in ui.list_row(&rows) {
		ui.label(&g_ui, r, report_line(i))
	}
	return action
}

// How far it is, or what came of it, and the buttons of the page.
@(private = "file")
backup_status :: proc "contextless" (area: ^draw.Rect, buttons: []Button) -> (action: Backup_Action) {
	b := g_backup
	r := ui.status_bar(&g_ui, area)
	if b.task == .Save || b.task == .Restore {
		if button_right(&r, "Stop (Esc)") {
			action = .Stop
		}
		text: ui.Phrase
		ui.phrase_add(&text, ui.phrase_text(&b.doing) if b.doing.count > 0 else "Reading", "  ")
		done := size_text(b.done, false)
		ui.phrase_add(&text, ui.phrase_text(&done))
		if b.all > 0 {
			all := size_text(b.all, false)
			ui.phrase_add(&text, " of ", ui.phrase_text(&all))
		}
		ui.phrase_add(&text, "  ")
		ui.label_next(&g_ui, &r, ui.phrase_text(&text), theme.FG_HI)
		HEIGHT :: 2 * theme.GAP_IN
		draw.split_right(&r, theme.GAP_OUT)
		if b.all > 0 && r.w > 0 {
			ui.meter(&g_ui, {r.x, r.y + (r.h - HEIGHT) / 2, r.w, HEIGHT}, b.done, b.all, theme.ACCENT)
		}
		return
	}
	#reverse for button in buttons {
		if button.name != "" && r.w > ui.columns(&g_ui, len(button.name) + 2) && button_right(&r, button.name) {
			action = button.action
		}
	}
	draw.split_right(&r, g_ui.text.width)
	if b.message.count > 0 {
		ui.label(&g_ui, r, text_of(&b.message), theme.OK if b.is_good else theme.ERR)
	} else if l := backup_list(); b.page != .Report && l.count > 0 {
		text: [48]u8
		ui.label(&g_ui, r, fmt.bprintf(text[:], "%i/%i", l.picked + 1, l.count), theme.MUTED_HI)
	}
	return
}