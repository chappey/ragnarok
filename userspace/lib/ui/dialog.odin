#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:keys"
import "lib:theme"

// A question that lies on top of the window, and is all that the pointer reaches until it is answered.
// While there is one: dialog_begin, everything else, dialog.

Answer :: enum {
	None, // not yet
	Yes,
	No,
}

DIALOG_COLUMNS :: 56 // our choice

// What is drawn from here on is behind the dialog: no click, no wheel and no pointer gets there.
dialog_begin :: proc "contextless" (c: ^Context) {
	c.input = {pointer = -1, pressed_at = -1}
}

// Asks, in the middle of the window. `about` is what it is about, of which the end matters; `yes` is on the
// button that does it.
dialog :: proc "contextless" (c: ^Context, question, about, yes: string) -> (answer: Answer) {
	c.input, c.spot_count, c.asks = c.kept, 0, true
	press_keep(c, c.asked)
	r, line := c.surface.clip, line_height(c)
	w := min(columns(c, DIALOG_COLUMNS), r.w - 2 * theme.GAP_OUT)
	h := min(3 * line + 6 * theme.PADDING, r.h)
	area := panel(c, {r.x + (r.w - w) / 2, r.y + (r.h - h) / 2, w, h}, theme.SURFACE, theme.ACCENT)
	area = draw.inset(area, theme.PADDING)
	label(c, line_take(c, &area), question, theme.FG_HI)
	label(c, line_take(c, &area), about, theme.WARN, .Tail)
	buttons := draw.split_bottom(&area, line + theme.GAP_IN)
	each := (buttons.w - theme.GAP_OUT) / 2
	for text, i in ([2]string{yes, "Cancel (n)"}) {
		place := draw.split_left(&buttons, each)
		draw.split_left(&buttons, theme.GAP_OUT)
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.BG)
		if button(c, place, text, color = theme.ERR if i == 0 else theme.FG) {
			answer = .Yes if i == 0 else .No
		}
	}
	return
}

// No key but these answers it, so nothing that was typed ahead does.
dialog_key :: proc "contextless" (key: keys.Key) -> Answer {
	switch key {
	case 'y':              return .Yes
	case 'n', keys.ESCAPE: return .No
	}
	return .None
}
