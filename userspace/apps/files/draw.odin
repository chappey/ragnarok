package files

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// Characters
SIZE_WIDTH :: 13
DATE_WIDTH :: 21
NAME_LEAST :: 20 // the others give way to it
SIDE_LEAST :: 24 // our choice: with less for each side only one is shown

SIDE_ROOM  :: 72 // our choice: in a narrower window the places only come when they are asked for

g_head: Maybe(Sort) // the title of a column that was clicked in this picture

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	g_drawing = true
	if g_mode in MODES_ON_TOP {
		ui.dialog_begin(&g_ui)
	}
	g_pictures += 1
	wants_forget()
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	status_draw(ui.status_bar(&g_ui, &area))
	button: Choose_Button
	if g_choose.on {
		choose_head_draw(&area)
		button = choose_foot_draw(&area)
	}
	click: ui.Click
	before: int
	keep := g // a job draws while it has the other one
	pressed := -1
	whole := area
	place := -1
	side_width := ui.columns(&g_ui, SIDE_COLUMNS) + 2 * theme.PADDING
	if g_side_on || (!g_view.no_side && area.w >= ui.columns(&g_ui, SIDE_ROOM)) {
		g = &g_panes[g_pane]
		place = side_draw(draw.split_left(&area, side_width))
		draw.split_left(&area, theme.GAP_OUT)
		g = keep
	}
	look := draw.split_right(&area, look_width(area.w))
	if !draw.is_empty(look) {
		draw.split_right(&area, theme.GAP_OUT)
	}
	both := g_split && area.w >= ui.columns(&g_ui, 2 * SIDE_LEAST)
	for i in 0 ..< 2 {
		if !both && i != g_pane {
			g_panes[i].area = {}
			continue
		}
		part := area
		if both {
			part = draw.split_left(&area, (area.w - theme.GAP_OUT) / 2) if i == 0 else area
			if i == 0 {
				draw.split_left(&area, theme.GAP_OUT)
			}
		}
		g = &g_panes[i]
		g.area = part
		was := g.list.picked
		found := pane_draw(part, i == g_pane)
		if found != .None {
			click, before, pressed = found, was, i
		} else if g_ui.pressed && draw.contains(part, g_ui.pressed_at) && g_mode == .List {
			pressed = i
		}
	}
	if !draw.is_empty(look) {
		g = &g_panes[g_pane]
		look_draw(look)
	}
	g = keep
	switch {
	case g_job.what != "": job_draw(whole)
	case g_unpacks:        unpack_draw(whole)
	}
	moved := pressed >= 0 && pressed != g_pane && g_job.what == ""
	if moved {
		pane_show(pressed)
	}
	answer: ui.Answer
	done: keys.Key
	#partial switch g_mode {
	case .Remove:
		about: ui.Phrase
		picks_text(&about)
		answer = ui.dialog(&g_ui, "Delete this folder and all in it for good?" if g.mark_count == 0 && picked_entry().is_folder else "Delete this for good?", ui.phrase_text(&about), "Delete (y)")
	case .Empty:
		answer = ui.dialog(&g_ui, "Delete all in the trash for good?", "", "Empty it (y)")
	case .Unpack:
		answer = ui.dialog(&g_ui, "Unpack all into a new folder?", ui.field_text(&g_unpack_name), "Unpack (y)")
	case .Rename_Many:
		does, closes := rename_many_draw()
		done = '\n' if does else keys.ESCAPE if closes else 0
	case .Sort:
		if sort, ok := sort_draw(); ok {
			g_sort_list.picked = int(sort)
			done = '\n'
		}
	case .Open_With: done = with_draw()
	case .Info: done = keys.ESCAPE if info_draw() else 0
	case .Replace:
		answer = ui.dialog(&g_ui, "Replace the file that is there?", ui.field_text(&g_choose.name), "Replace (y)")
	case .Give:
		about: [PATH_MOST + 64]u8
		answer = ui.dialog(&g_ui, g_choose.reason, fmt.bprintf(about[:], "Give all of %s?", path_full(g.at, path_now())), "Give it (y)")
	}
	app.frame_end(&g_ui)
	g_drawing = false
	if g_wait.on { // what a click asks for would come in the middle of something
		g_head = nil
		return
	}
	if g_choose.on && g_choose.shown_us == 0 {
		g_choose.shown_us = ipc.now_us()
	}
	if button != .None && g_mode == .List {
		choose_click(button)
		view_draw()
		return
	}
	if done != 0 { // as its key
		line_key(done)
		view_draw()
		return
	}
	if g_head != nil { // that of a list
		sort_set(g_head.?)
		g_head = nil
		view_draw()
		return
	}
	if place >= 0 && g_job.what == "" && !g_unpacks && g_mode == .List {
		g_message_count, g_told.count = 0, 0
		place_open(place)
		view_draw()
		return
	}
	if place < 0 && g_side_on && click != .None {
		g_side_on = false
	}
	if answer != .None {
		dialog_answer(answer)
		view_draw()
	}
	if click != .None && g_job.what == "" {
		g_message_count, g_told.count = 0, 0
		if g_choose.on {
			choose_name()
		}
		if g_choose.on && !g_choose.many || !mark_click(before) {
			marked := g.marks[g.shown[g.list.picked]]
			press_begin(opens = click == .Again && g.mark_count == 0 && (!g_choose.on || g_choose.moved), unmarks = marked)
			g_choose.moved = true
			if !marked {
				marks_clear()
			}
		}
	}
	if click != .None || moved {
		view_draw()
	}
}

// One folder with its path above it. The other one is muted, so that it is seen where the keys go.
pane_draw :: proc "contextless" (area: draw.Rect, active: bool) -> (click: ui.Click) {
	area := area
	color := theme.ACCENT if active else theme.MUTED_HI
	title := ui.panel(&g_ui, draw.split_top(&area, ui.line_height(&g_ui) + 2 * theme.PADDING), theme.SURFACE, theme.ACCENT if active && g_split else theme.BORDER)
	if active && g_mode == .Path {
		ui.text_input(&g_ui, title, "Go to ", &g_input)
	} else if g.at == TOP {
		ui.label(&g_ui, title, "Folders", theme.MUTED_HI)
	} else if active && g_archive_memory != nil {
		path, _ := path_join(ui.field_text(&g_archive_name))
		ui.label(&g_ui, title, path_full(g.at, path), color, .Tail)
	} else if trash_shown() {
		ui.label(&g_ui, title, "Trash", color)
	} else {
		if title.w >= ui.columns(&g_ui, 40) && g.error == .None && !g.reads && !g.waits {
			count: ui.Phrase
			number := g.list.count if g_choose.on else g.count // some may not be what is asked for
			ui.phrase_number(&count, u64(number))
			ui.phrase_add(&count, " entry" if number == 1 else " entries")
			ui.label(&g_ui, draw.split_right(&title, ui.columns(&g_ui, count.count + 1)), ui.phrase_text(&count), theme.MUTED, .Right)
		}
		ui.label(&g_ui, title, path_full(g.at, path_now()), color, .Tail)
	}
	draw.split_top(&area, theme.GAP_OUT)
	if active && g_archive_memory != nil {
		archive_draw(&area)
		return
	}
	note := draw.Rect{area.x, area.y + area.h / 3, area.w, ui.line_height(&g_ui)}
	if g.reads {
		ui.label(&g_ui, note, "Reading ...", theme.MUTED_HI, .Center)
		return
	}
	if g.waits && g.count == 0 {
		ui.label(&g_ui, note, "The volume does not respond", theme.WARN, .Center)
		return
	}
	if g.error != .None && g.count == 0 { // an empty list would look like an empty folder
		text: ui.Phrase
		ui.phrase_add(&text, "Cannot read it: ", ipc.fs_error_text(g.error))
		ui.label(&g_ui, note, ui.phrase_text(&text), theme.ERR, .Center)
		return
	}
	if g_choose.on && g.list.count == 0 && g.count > 0 && g.filter.count == 0 {
		ui.label(&g_ui, note, "No folder is in this one" if g_choose.folder else "No such files here: a shows all", theme.MUTED_HI, .Center)
		return
	}
	if !tiled() {
		return folder_draw(&area)
	}
	whole := g_ui.surface
	g_ui.surface = draw.clipped(whole, area) // a tile can be larger than a small window
	click = tiles_draw(area)
	g_ui.surface = whole
	return
}

folder_draw :: proc "contextless" (area: ^draw.Rect) -> ui.Click {
	head := ui.line_take(&g_ui, area) if g.at != TOP else {}
	rows, click := ui.list(&g_ui, area^, &g.list)
	for row, index in ui.list_row(&rows) {
		if g.marks[g.shown[index]] {
			draw.fill(g_ui.surface, {row.x - theme.PADDING, row.y + 1, theme.GAP_IN, row.h - 2}, theme.WARN)
		}
		entry_draw(row, &g.entries[g.shown[index]])
	}
	if g.at != TOP { // as wide as the rows, which may have a bar at their side
		head = {rows.area.x + theme.PADDING, head.y, max(rows.area.w - 2 * theme.PADDING, 0), head.h}
		size, date := columns_split(&head)
		if g.sort == .Extension {
			g_head = .Extension if sort_head_draw(draw.split_right(&head, ui.columns(&g_ui, 11)), "Extension", .Extension, .Right) else g_head
		}
		g_head = .Name if sort_head_draw(head, "Name", .Name) else g_head
		g_head = .Size if sort_head_draw(size, "Size", .Size, .Right) else g_head
		g_head = .Modified if sort_head_draw(date, "Changed", .Modified, .Right) else g_head
	}
	return click
}

// Takes the columns behind the name off a row, as far as there is room.
columns_split :: proc "contextless" (row: ^draw.Rect) -> (size, date: draw.Rect) {
	if row.w >= ui.columns(&g_ui, NAME_LEAST + SIZE_WIDTH + DATE_WIDTH) {
		date = draw.split_right(row, ui.columns(&g_ui, DATE_WIDTH))
	}
	if row.w >= ui.columns(&g_ui, NAME_LEAST + SIZE_WIDTH) {
		size = draw.split_right(row, ui.columns(&g_ui, SIZE_WIDTH))
	}
	return
}

entry_draw :: proc "contextless" (row: draw.Rect, entry: ^Entry) {
	row := row
	name := entry.name
	if g.at != TOP {
		size, date := columns_split(&row)
		if entry.modified != 0 {
			text: [time.TEXT_BYTES]u8
			ui.label(&g_ui, date, moment_text(text[:], entry.modified, aligned = true), theme.MUTED_HI, .Right)
		}
		if !entry.is_folder {
			text: [fmt.SIZE_BYTES]u8
			ui.label(&g_ui, size, fmt.size_text(text[:], entry.size), theme.MUTED_HI, .Right)
		}
	}
	if !entry.is_folder {
		ui.label(&g_ui, row, name)
		return
	}
	// The list of given folders shows them as paths, which have their own slash.
	if g.at != TOP {
		width := ui.columns(&g_ui, ui.text_columns(name) + 1)
		row.w = min(row.w, width)
		ui.label(&g_ui, draw.split_right(&row, g_ui.text.width), "/", theme.ACCENT)
	}
	ui.label(&g_ui, row, name, theme.ACCENT)
}

status_draw :: proc "contextless" (r: draw.Rect) {
	if g_wait.on && (g_wait.what == .User || g_mode == .List) {
		wait_draw(r)
		return
	}
	switch g_mode {
	case .List, .Remove, .Empty, .Unpack, .Path, .Rename_Many, .Sort, .Open_With, .Info, .Replace, .Give: list_status_draw(r)
	case .Filter:      ui.text_input(&g_ui, r, "/", &g.filter)
	case .Make_File:   ui.text_input(&g_ui, r, "New file: ", &g_input)
	case .Make_Folder: ui.text_input(&g_ui, r, "New folder: ", &g_input)
	case .Rename:      ui.text_input(&g_ui, r, "New name: ", &g_input)
	}
}

// What went wrong, or else where in the list the picked entry is.
list_status_draw :: proc "contextless" (r: draw.Rect) {
	if g_message_count > 0 {
		ui.label(&g_ui, r, string(g_message[:g_message_count]), theme.ERR)
		return
	}
	if g_choose.on {
		choose_status_draw(r)
		return
	}
	if g_archive_memory != nil {
		archive_status_draw(r)
		return
	}
	rest := r
	place: ui.Phrase
	if g_job.what != "" {
		ui.phrase_add(&place, g_job.what, " ... ")
		ui.phrase_number(&place, g_job.done)
		ui.label_next(&g_ui, &rest, ui.phrase_text(&place), theme.FG)
		ui.label(&g_ui, rest, "  Escape stops", theme.MUTED_HI)
		return
	}
	if g_told.count > 0 {
		ui.label(&g_ui, r, ui.phrase_text(&g_told), theme.OK)
		return
	}
	if g_side_on {
		ui.label(&g_ui, r, "Enter opens  d unpins  b back", theme.MUTED_HI)
		return
	}
	if g.mark_count > 0 {
		bytes := u64(0)
		for entry in g.order[:g.count] {
			bytes += g.entries[entry].size if g.marks[entry] else 0
		}
		ui.phrase_number(&place, u64(g.mark_count))
		ui.phrase_add(&place, " marked, ")
		size_add(&place, bytes)
		ui.label_next(&g_ui, &rest, ui.phrase_text(&place), theme.WARN)
		ui.label(&g_ui, rest, "  r restore  D delete" if trash_shown() else "  R rename  ^C copy  ^X cut  Z zip  d trash", theme.MUTED_HI, .Right)
		return
	}
	if trash_shown() && g.list.count > 0 {
		ui.label(&g_ui, draw.split_right(&rest, ui.columns(&g_ui, 34)), "  r restore  D delete  E empty", theme.MUTED_HI, .Right)
		if origin := picked_origin(); origin != "" {
			ui.phrase_add(&place, "from ")
			ui.label_next(&g_ui, &rest, "from ", theme.MUTED_HI)
			ui.label(&g_ui, rest, origin, theme.FG, .Tail)
			return
		}
	}
	if g_split && g.filter.count == 0 && rest.w > ui.columns(&g_ui, 56) {
		ui.label(&g_ui, draw.split_right(&rest, ui.columns(&g_ui, 34)), "Tab other  c copy there  m move", theme.MUTED_HI, .Right)
	}
	if g.waits && g.count == 0 {
		ui.label(&g_ui, rest, "It is read once the volume responds", theme.MUTED_HI)
		return
	}
	if g.error != .None {
		ui.label_next(&g_ui, &rest, "Not all could be read  " if g.count > 0 else "It could not be read  Ctrl+R tries again", theme.ERR)
		if g.count == 0 {
			return
		}
	}
	ui.phrase_number(&place, u64(g.list.picked + 1 if g.list.count > 0 else 0))
	ui.phrase_add(&place, "/")
	ui.phrase_number(&place, u64(g.list.count))
	ui.phrase_add(&place, " entries")
	ui.label_next(&g_ui, &rest, ui.phrase_text(&place), theme.MUTED_HI)
	if g.more {
		ui.label_next(&g_ui, &rest, ", and more that are not shown", theme.WARN)
	}
	if g.at != TOP || g.list.count > 0 { // of the folder on show, or of the one that is picked
		room := room_text(g.at if g.at != TOP else int(g.shown[g.list.picked]))
		ui.label_next(&g_ui, &rest, ui.phrase_text(&room), theme.MUTED_HI)
	}
	if g.filter.count > 0 {
		ui.label_next(&g_ui, &rest, ", filter: ", theme.MUTED_HI)
		ui.label(&g_ui, rest, ui.field_text(&g.filter), theme.FG, .Tail)
	}
}
