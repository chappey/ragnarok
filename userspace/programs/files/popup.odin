package files

import "lib:draw"
import "lib:ui"
import "lib:ui/theme"

// A window of our own on top of the list, for more than a yes or no. As with ui.dialog, ui.dialog_begin comes first, then
// all that is behind it, then this. A press from before it was there does not count.
popup_begin :: proc "contextless" (columns, lines: int) -> draw.Rect {
	c := &g_ui
	c.input, c.spot_count, c.asks = c.kept, 0, true
	if !c.asked || c.pressed_event < c.asked_event {
		c.pressed, c.released, c.pressed_at = false, false, -1
	}
	r := c.surface.clip
	w := min(ui.columns(c, columns), r.w - 2 * theme.GAP_IN)
	h := min(lines * ui.line_height(c) + 4 * theme.PADDING, r.h - 2 * theme.GAP_IN)
	area := ui.panel(c, {r.x + (r.w - w) / 2, r.y + (r.h - h) / 2, w, h}, theme.SURFACE, theme.ACCENT)
	return draw.inset(area, theme.PADDING / 2)
}

// Takes a button off the right end of a row. True if it was clicked.
popup_button :: proc "contextless" (row: ^draw.Rect, text: string, color := theme.FG) -> bool {
	r := draw.split_right(row, ui.columns(&g_ui, ui.text_columns(text) + 2))
	draw.rounded_rect(g_ui.surface, r, theme.RADIUS, theme.BG)
	return ui.button(&g_ui, r, text, color = color)
}

// What is being done and how far it is, above the status line. `whole` is 0 if nobody knows the end.
progress_draw :: proc "contextless" (area: draw.Rect, title, name, about: string, part, whole: u64) {
	line := ui.line_height(&g_ui)
	w := min(ui.columns(&g_ui, 60), area.w)
	h := min(3 * line + 2 * theme.PADDING, area.h)
	inside := ui.panel(&g_ui, {area.x + (area.w - w) / 2, area.y + area.h - h, w, h}, theme.SURFACE, theme.ACCENT)
	head := ui.line_take(&g_ui, &inside)
	if whole > 0 {
		percent: ui.Phrase
		ui.phrase_number(&percent, u64(f64(min(part, whole)) * 100 / f64(whole)))
		ui.phrase_add(&percent, "%")
		ui.label(&g_ui, draw.split_right(&head, ui.columns(&g_ui, 5)), ui.phrase_text(&percent), theme.ACCENT, .Right)
	}
	ui.label_next(&g_ui, &head, title, theme.FG_HI)
	draw.split_left(&head, g_ui.text.width)
	ui.label(&g_ui, head, name, theme.FG, .Tail)
	bar := ui.line_take(&g_ui, &inside)
	bar = {bar.x, bar.y + (bar.h - theme.GAP_OUT) / 2, bar.w, min(theme.GAP_OUT, bar.h)}
	ui.meter(&g_ui, bar, min(part, whole) / (whole >> 32 + 1), whole / (whole >> 32 + 1), theme.ACCENT) // it multiplies by the width
	foot := ui.line_take(&g_ui, &inside)
	hint := "Escape stops"
	if foot.w > ui.columns(&g_ui, len(about) + len(hint) + 2) {
		ui.label(&g_ui, foot, hint, theme.MUTED_HI, .Right)
	}
	ui.label(&g_ui, foot, about, theme.MUTED_HI)
}
