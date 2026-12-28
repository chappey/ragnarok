package storage

import "lib:draw"
import "lib:fmt"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// Characters
SIZE_WIDTH  :: 12
SHARE_WIDTH :: 8
FILES_WIDTH :: 10
NAME_LEAST  :: 14 // the others give way to it
BAR_LEAST   :: 6
BAR_MOST    :: 32

Action :: enum {
	None,
	Check, // only if there is a reason
	Up,
	Map,
	Files,
	Backup,
	Delete,
	Rescan,
}

view_draw :: proc "contextless" () {
	if g_backup != nil {
		backup_draw()
		return
	}
	if !app.frame_begin(&g_ui) {
		return
	}
	if g_asks != .None {
		ui.dialog_begin(&g_ui)
	}
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	title_draw(ui.panel(&g_ui, draw.split_top(&area, ui.line_height(&g_ui) + 2 * theme.PADDING), theme.SURFACE))
	draw.split_top(&area, theme.GAP_OUT)
	action := status_draw(ui.status_bar(&g_ui, &area))
	head := ui.line_take(&g_ui, &area)
	click, tile := ui.Click.None, NONE
	if g_as_map {
		if area.w >= ui.columns(&g_ui, legend_width()) && area.h >= 8 * ui.line_height(&g_ui) {
			legend_draw(draw.split_bottom(&area, ui.line_height(&g_ui)))
			draw.split_bottom(&area, theme.GAP_IN)
		}
		tile = map_draw(area)
		map_head_draw(head)
	} else {
		click = list_draw(area, head)
	}
	if g_list.count == 0 && !work_is_left() && app.g_folder_count > 0 && missed_folders() == 0 {
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "Nothing is in this folder", theme.MUTED_HI, .Center)
	}
	answer: ui.Answer
	if g_asks == .Repair {
		answer = ui.dialog(&g_ui, "Put right what a cut change has left?", ui.phrase_text(&g_look.plan), "Repair (y)")
	} else if g_asks != .None {
		row := g_rows[g_list.picked]
		question := "Move this folder to the trash?" if row < FOLDERS_MOST else "Move this file to the trash?"
		if g_asks == .Delete {
			question = "Delete this empty folder for good?" if row < FOLDERS_MOST else "Delete this file for good?"
		}
		answer = ui.dialog(&g_ui, question, row_name(row), "Trash (y)" if g_asks == .Trash else "Delete (y)")
	}
	app.frame_end(&g_ui)

	if answer == .None && action == .None && click == .None && tile == NONE {
		return
	}
	if g_look.on {
		return
	}
	g_message_count = 0
	answer_take(answer)
	if tile != NONE && answer == .None && action == .None {
		tile_open(tile)
	}
	if click == .Again && g_rows[g_list.picked] < FOLDERS_MOST {
		row_open()
	}
	switch action {
	case .None:
	case .Up:     folder_leave()
	case .Map:    g_as_map = !g_as_map
	case .Files:  folder_start()
	case .Backup: backup_open()
	case .Rescan: scan_begin()
	case .Check:  look_begin()
	case .Delete: g_asks = row_removable()
	}
	view_draw() // there is nothing clicked in this one
}

list_draw :: proc "contextless" (area, head: draw.Rect) -> (click: ui.Click) {
	was := g_list.picked
	rows: ui.Rows
	rows, click = ui.list(&g_ui, area, &g_list)
	if g_list.picked != was { // the wheel moves it as well
		row_follow()
	}
	whole := whole_size()
	for r, i in ui.list_row(&rows) {
		row_draw(r, g_rows[i], whole)
	}
	// As wide as the rows, which may have a bar at their side
	head_draw({rows.area.x + theme.PADDING, head.y, max(rows.area.w - 2 * theme.PADDING, 0), head.h})
	return
}

whole_size :: proc "contextless" () -> (size: u64) {
	if g_open != NONE {
		return g_folders[g_open].size
	}
	for &f in g_folders[:app.g_folder_count] {
		size = size_add(size, f.size)
	}
	return
}

missed_folders :: proc "contextless" () -> (count: int) {
	if g_open != NONE {
		return g_folders[g_open].missed
	}
	for &f in g_folders[:app.g_folder_count] {
		count += f.missed
	}
	return
}

// As other programs name it, such as 1:/notes.
path_full :: proc "contextless" (folder: int) -> string {
	@(static) full: [2 * PATH_MOST + 32]u8
	path: [PATH_MOST]u8
	below := folder_path(folder, &path)
	given := &app.g_folders[g_folders[folder].given]
	root := string(given.root[:given.root_count])
	return fmt.bprintf(full[:], "%i:/%s%s%s", given.files.volume, root, "/" if root != "" && below != "" else "", below)
}

title_draw :: proc "contextless" (r: draw.Rect) {
	r := r
	if text := size_text(whole_size(), missed_folders() > 0); r.w >= ui.columns(&g_ui, NAME_LEAST + SIZE_WIDTH) {
		ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, SIZE_WIDTH)), ui.phrase_text(&text), theme.FG_HI, .Right)
	}
	if g_open == NONE {
		ui.label(&g_ui, r, "All volumes", theme.MUTED_HI)
	} else {
		ui.label(&g_ui, r, path_full(g_open), theme.ACCENT, .Tail)
	}
}

// Such as 1.5 MiB, with a sign in front if it is at least that much.
size_text :: proc "contextless" (size: u64, or_more: bool) -> (text: ui.Phrase) {
	@(static, rodata) units := [7]string{" B", " KiB", " MiB", " GiB", " TiB", " PiB", " EiB"}
	tenths, unit := size_scale(size)
	if or_more {
		ui.phrase_add(&text, "≥")
	}
	ui.phrase_number(&text, tenths / 10)
	if unit > 0 {
		ui.phrase_add(&text, ".")
		ui.phrase_number(&text, tenths % 10)
	}
	ui.phrase_add(&text, units[unit])
	return
}

Columns :: struct {
	name, files, bar, share, size: draw.Rect,
}

// What there is no room for beside the name stays empty: first how many files, then the bar, then the share.
columns_split :: proc "contextless" (row: draw.Rect) -> (c: Columns) {
	c.name = row
	room := row.w - ui.columns(&g_ui, NAME_LEAST)
	place :: proc "contextless" (from: ^draw.Rect, room: ^int, width: int) -> draw.Rect {
		if room^ < width {
			room^ = 0 // nor for the ones that matter less
			return {}
		}
		room^ -= width
		return draw.split_right(from, width)
	}
	c.size = place(&c.name, &room, ui.columns(&g_ui, SIZE_WIDTH))
	c.share = place(&c.name, &room, ui.columns(&g_ui, SHARE_WIDTH))
	c.bar = place(&c.name, &room, clamp(room / 2, ui.columns(&g_ui, BAR_LEAST), ui.columns(&g_ui, BAR_MOST)))
	c.files = place(&c.name, &room, ui.columns(&g_ui, FILES_WIDTH))
	if !draw.is_empty(c.files) { // it stands left of the bar, with a gap
		c.files.w -= g_ui.text.width
	}
	return
}

head_draw :: proc "contextless" (r: draw.Rect) {
	c := columns_split(r)
	ui.label(&g_ui, c.name, "Volume" if g_open == NONE else "Name", theme.MUTED_HI)
	ui.label(&g_ui, c.files, "Files", theme.MUTED_HI, .Right)
	ui.label(&g_ui, c.share, "Share", theme.MUTED_HI, .Right)
	ui.label(&g_ui, c.size, "Size", theme.MUTED_HI, .Right)
}

row_draw :: proc "contextless" (r: draw.Rect, row: Row, whole: u64) {
	c := columns_split(r)
	size, is_folder := row_size(row), row < FOLDERS_MOST
	share := share_of(size, whole)
	if !draw.is_empty(c.bar) {
		HEIGHT :: 2 * theme.GAP_IN
		bar := draw.Rect{c.bar.x, c.bar.y + (c.bar.h - HEIGHT) / 2, c.bar.w, HEIGHT}
		ui.meter(&g_ui, bar, share, 1000, theme.ACCENT if is_folder else theme.MUTED_HI)
	}
	text: ui.Phrase
	ui.phrase_number(&text, share / 10)
	ui.phrase_add(&text, ".")
	ui.phrase_number(&text, share % 10)
	ui.phrase_add(&text, "%")
	ui.label(&g_ui, c.share, ui.phrase_text(&text), theme.FG, .Right)

	name := row_name(row)
	missed := is_folder && g_folders[row].missed > 0
	text = size_text(size, missed)
	ui.label(&g_ui, c.size, ui.phrase_text(&text), theme.WARN if missed else theme.FG, .Right)
	if !is_folder {
		ui.label(&g_ui, c.name, name)
		return
	}
	ui.number(&g_ui, c.files, u64(g_folders[row].files), theme.MUTED_HI)
	if g_open == NONE {
		ui.label(&g_ui, c.name, path_full(int(row)), theme.ACCENT)
		return
	}
	c.name.w = min(c.name.w - g_ui.text.width, ui.columns(&g_ui, ui.text_columns(name) + 1)) // a gap, and the slash
	ui.label(&g_ui, draw.split_right(&c.name, g_ui.text.width), "/", theme.ACCENT)
	ui.label(&g_ui, c.name, name, theme.ACCENT)
}

// What went wrong, or what it reads now, or else where in the list one is and what is not in it. The buttons, which
// also tell their keys, get what is left.
status_draw :: proc "contextless" (r: draw.Rect) -> (action: Action) {
	text, room, bytes, warning: ui.Phrase
	color := theme.MUTED_HI
	reads := work_is_left()
	if g_message_count > 0 {
		ui.phrase_add(&text, string(g_message[:g_message_count]))
		color = theme.OK if g_message_is_good else theme.ERR
	} else if g_look.on {
		ui.phrase_add(&text, "Putting it right: " if g_look.repairs else "Looking over it: ")
		ui.phrase_number(&text, g_look.percent)
		ui.phrase_add(&text, " %" if g_look.repairs else " %, Escape stops it")
	} else if reads {
		files := 0
		for &f in g_folders[:app.g_folder_count] {
			files += f.files
		}
		ui.phrase_add(&text, "Reading: ")
		ui.phrase_number(&text, u64(files))
		ui.phrase_add(&text, " files ")
	} else {
		ui.phrase_number(&text, u64(g_list.picked + 1 if g_list.count > 0 else 0))
		ui.phrase_add(&text, "/")
		ui.phrase_number(&text, u64(g_list.count))
		if g_list.count > 0 {
			ui.phrase_add(&bytes, "  ")
			ui.phrase_number(&bytes, row_size(g_rows[g_list.picked]))
			ui.phrase_add(&bytes, " bytes")
		}
		if given := volume_shown(); given != NONE {
			if r := g_rooms[given]; r.total > 0 { // of the volume, whatever folder of it is shown
				free, total := size_text(r.free, false), size_text(r.total, false)
				ui.phrase_add(&room, "  ", ui.phrase_text(&free), " of ", ui.phrase_text(&total), " free")
			}
		}
	}
	marked := false
	if given := volume_shown(); given != NONE && !reads {
		marked = g_marked[given]
	}
	if g_message_count == 0 && !g_look.on {
		if marked {
			ui.phrase_add(&warning, "  A change was cut short")
		}
		if missed := missed_folders(); missed > 0 {
			ui.phrase_add(&warning, "  ")
			ui.phrase_number(&warning, u64(missed))
			ui.phrase_add(&warning, " folder" if missed == 1 else " folders", " not read")
		}
		if g_others > 0 {
			ui.phrase_add(&warning, "  ")
			ui.phrase_number(&warning, u64(g_others))
			ui.phrase_add(&warning, " smaller files not shown")
		}
	}
	rest := r
	left := r.w - ui.columns(&g_ui, ui.text_columns(ui.phrase_text(&text)) + ui.text_columns(ui.phrase_text(&warning)))
	check := "Check (c)" if marked && !g_look.on else ""
	kept := ui.columns(&g_ui, len(check) + 2) + g_ui.text.width if check != "" else 0 // that button matters more than those
	for more in ([2]^ui.Phrase{&room, &bytes}) {
		if width := ui.columns(&g_ui, more.count); width <= left - kept {
			ui.phrase_add(&text, ui.phrase_text(more))
			left -= width
		}
	}
	left -= g_ui.text.width
	names := [Action]string {
		.None   = "",
		.Check  = check,
		.Up     = "Up (h)",
		.Map    = "List (t)" if g_as_map else "Map (t)",
		.Files  = "Files (o)",
		.Backup = "Backup (b)",
		.Delete = "Delete (d)",
		.Rescan = "Rescan (R)",
	}
	wide := 0 // of the buttons that there is room for, the first ones first
	last := Action.None
	for name, which in names {
		last = which
		if name == "" {
			continue
		}
		width := ui.columns(&g_ui, len(name) + 2)
		if wide + width > left {
			last = Action(int(which) - 1)
			break
		}
		wide += width
	}
	buttons := draw.split_right(&rest, wide)
	for name, which in names {
		if name == "" || which > last {
			continue
		}
		if ui.button(&g_ui, draw.split_left(&buttons, ui.columns(&g_ui, len(name) + 2)), name) {
			action = which
		}
	}
	ui.label_next(&g_ui, &rest, ui.phrase_text(&text), color)
	ui.label_next(&g_ui, &rest, ui.phrase_text(&warning), theme.WARN)
	if reads && g_message_count == 0 && g_listing.folder != NONE {
		ui.label(&g_ui, rest, path_full(g_listing.folder), theme.MUTED, .Tail)
	}
	return
}
