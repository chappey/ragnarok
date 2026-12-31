package browse

import "lib:draw"
import "lib:ui"
import "lib:ui/theme"

// Dragging a tab: along the others to another place, or away from them to a window of its own.
// [doc:services/65-browse#65] (65.25)

@(private = "file")
DRAG_REACH   :: 6 // our choice, like the next one: pixels that a click can move
@(private = "file")
DETACH_REACH :: 36 // above or below the tabs, until it leaves them

@(private = "file")
g_drag: struct {
	is_on, moved: bool, // moved: it is no click any more
	number:       int,
	from, at:     [2]int,
}

// The button went down on that tab, which may only be a click.
drag_begin :: proc "contextless" (number: int, at: [2]int) {
	g_drag = {true, false, number, at, at}
}

// Leaves the tab where it is. True if it was on its way.
drag_end :: proc "contextless" () -> (was: bool) {
	was = drag_moves()
	g_drag.is_on = false
	return
}

drag_moves :: proc "contextless" () -> bool {
	return g_drag.is_on && g_drag.moved
}

// The pointer has moved. True if that was for the tab.
drag_move :: proc "contextless" (at: [2]int) -> bool {
	d := &g_drag
	if !d.is_on {
		return false
	}
	d.at = at
	if !d.moved && max(abs(at.x - d.from.x), abs(at.y - d.from.y)) > DRAG_REACH {
		d.moved = true
		g_ui.pressed_at = -1 // so that letting go is no click, wherever that is
	}
	return d.moved
}

// The button went up. True if that was for the tab.
drag_drop :: proc "contextless" (at: [2]int) -> bool {
	drag_move(at)
	if !drag_end() {
		return false
	}
	if is_away() {
		tab_detach(g_drag.number)
	} else {
		to, _ := drag_target()
		tab_move_to(g_drag.number, to)
	}
	return true
}

@(private = "file")
is_away :: proc "contextless" () -> bool {
	return g_drag.at.y < g_strip.y - DETACH_REACH || g_drag.at.y >= g_strip.y + g_strip.h + DETACH_REACH
}

// Where the tab would be, and the middle of the gap that it would go to.
@(private = "file")
drag_target :: proc "contextless" () -> (to, x: int) {
	x = g_tab_places[0].x - 1
	gap := 0
	for place, i in g_tab_places[:g_tab_count] {
		if draw.is_empty(place) || g_drag.at.x < place.x + place.w / 2 {
			break
		}
		gap, x = i + 1, place.x + place.w + 1
	}
	return gap - 1 if gap > g_drag.number else gap, x
}

// A bar where the tab would go, or a word at the pointer once it would leave.
drag_draw :: proc "contextless" (c: ^ui.Context) {
	if !drag_moves() {
		return
	}
	place := g_tab_places[g_drag.number]
	draw.fill(c.surface, {place.x + theme.GAP_IN, place.y + place.h - 2, place.w - 2 * theme.GAP_IN, 2}, theme.ACCENT)
	if !is_away() {
		if to, x := drag_target(); to != g_drag.number {
			draw.rounded_rect(c.surface, {x - 1, g_strip.y + 2, 3, g_strip.h - 4}, 1, theme.ACCENT)
		}
		return
	}
	TEXT :: "Move to new window"
	whole, size := c.surface.clip, sign_size(c)
	r := draw.Rect{w = ui.columns(c, len(TEXT)) + size + 4 * theme.PADDING, h = ui.line_height(c) + 2 * theme.GAP_IN}
	r.x = clamp(g_drag.at.x + 2 * theme.GAP_OUT, whole.x, max(whole.x + whole.w - r.w, whole.x))
	r.y = clamp(g_drag.at.y + 2 * theme.GAP_OUT, whole.y, max(whole.y + whole.h - r.h, whole.y))
	float_draw(c, r)
	inside := draw.Rect{r.x + theme.PADDING, r.y, r.w - 2 * theme.PADDING, r.h}
	sign_draw(c.surface, draw.split_left(&inside, size), .Window, size, theme.ACCENT)
	draw.split_left(&inside, theme.PADDING)
	ui.label(c, inside, TEXT, theme.FG_HI)
}
