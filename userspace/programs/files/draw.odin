package files

import "lib:app"
import "lib:draw"
import "lib:theme"
import "lib:ui"

SIZE_WIDTH :: 12 // characters

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	title := ui.panel(&g_ui, draw.split_top(&area, ui.line_height(&g_ui) + 2 * theme.PADDING), theme.SURFACE)
	if g_at == TOP {
		ui.label(&g_ui, title, "Folders", theme.MUTED_HI)
	} else {
		ui.label(&g_ui, title, path_full(g_at, path_now()), theme.ACCENT, .Tail)
	}
	draw.split_top(&area, theme.GAP_OUT)
	status_draw(ui.status_bar(&g_ui, &area))
	rows, click := ui.list(&g_ui, area, &g_list)
	for row, index in ui.list_row(&rows) {
		entry_draw(row, &g_entries[g_shown[index]])
	}
	app.frame_end(&g_ui)
	if click != .None {
		g_message_count = 0
		if click == .Again {
			picked_open()
		}
		view_draw()
	}
}

entry_draw :: proc "contextless" (row: draw.Rect, entry: ^Entry) {
	row := row
	name := ui.field_text(&entry.name)
	if !entry.is_folder {
		ui.number(&g_ui, draw.split_right(&row, ui.columns(&g_ui, SIZE_WIDTH)), entry.size, theme.MUTED_HI)
		ui.label(&g_ui, row, name)
		return
	}
	// The list of given folders shows them as paths, which have their own slash.
	if g_at != TOP {
		width := ui.columns(&g_ui, ui.text_columns(name) + 1)
		row.w = min(row.w, width)
		ui.label(&g_ui, draw.split_right(&row, g_ui.text.width), "/", theme.ACCENT)
	}
	ui.label(&g_ui, row, name, theme.ACCENT)
}

status_draw :: proc "contextless" (r: draw.Rect) {
	switch g_mode {
	case .List:   list_status_draw(r)
	case .Filter: ui.text_input(&g_ui, r, "/", &g_filter)
	case .Make:   ui.text_input(&g_ui, r, "New folder: ", &g_input)
	case .Rename: ui.text_input(&g_ui, r, "New name: ", &g_input)
	case .Remove:
		QUESTION :: "? y/n"
		rest := r
		ui.label_next(&g_ui, &rest, "Remove ", theme.WARN)
		// The name gives way to the question.
		name := ui.field_text(&picked_entry().name)
		room := max(rest.w - ui.columns(&g_ui, len(QUESTION)), 0)
		place := draw.split_left(&rest, min(room, ui.columns(&g_ui, ui.text_columns(name))))
		ui.label(&g_ui, place, name, theme.FG_HI)
		ui.label(&g_ui, rest, QUESTION, theme.WARN)
	}
}

// What went wrong, or else where in the list the picked entry is.
list_status_draw :: proc "contextless" (r: draw.Rect) {
	if g_message_count > 0 {
		ui.label(&g_ui, r, string(g_message[:g_message_count]), theme.ERR)
		return
	}
	rest := r
	place: ui.Phrase
	ui.phrase_number(&place, u64(g_list.picked + 1 if g_list.count > 0 else 0))
	ui.phrase_add(&place, "/")
	ui.phrase_number(&place, u64(g_list.count))
	ui.phrase_add(&place, " entries")
	ui.label_next(&g_ui, &rest, ui.phrase_text(&place), theme.MUTED_HI)
	if g_more {
		ui.label_next(&g_ui, &rest, ", and more that are not shown", theme.WARN)
	}
	if g_filter.count > 0 {
		ui.label_next(&g_ui, &rest, ", filter: ", theme.MUTED_HI)
		ui.label(&g_ui, rest, ui.field_text(&g_filter), theme.FG, .Tail)
	}
}
