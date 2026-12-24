#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:keys"
import "lib:theme"

// A List whose entries are tiles, as many side by side as there is room for. All else is as in list.odin.

Tiles :: struct {
	c:    ^Context,
	list: ^List,
	area: draw.Rect,
	size: [2]int, // of a tile
	at:   int, // the next one, from the first in sight
}

// Moves by the arrows, h j k l, and what else moves in a list. False if the key is none of them.
tiles_key :: proc "contextless" (l: ^List, key: keys.Key) -> bool {
	page := max(l.rows / 2 / max(l.across, 1), 1) * l.across
	switch key {
	case 'h', keys.LEFT:                         list_move(l, -1)
	case 'l', keys.RIGHT:                        list_move(l, 1)
	case 'k', keys.UP:                           list_move(l, -l.across if l.picked >= l.across else 0)
	case 'j', keys.DOWN:                         list_move(l, l.across)
	case keys.PAGE_UP, keys.CONTROL | 'u':       list_move(l, -page)
	case keys.PAGE_DOWN, keys.CONTROL | 'd':     list_move(l, page)
	case keys.HOME:                              list_move(l, -l.count)
	case keys.END, 'G':                          list_move(l, l.count)
	case:                                        return false
	}
	return true
}

tiles :: proc "contextless" (c: ^Context, r: draw.Rect, l: ^List, size: [2]int) -> (t: Tiles, click: Click) {
	area := r
	bar := draw.split_right(&area, theme.GAP_OUT)
	if l.top != l.shown[0].top || l.rows != l.shown[0].rows || l.across != l.shown[0].across {
		l.shown = {{l.top, l.rows, l.across, c.shown_event}, l.shown[0]}
	}
	for &old in l.shown {
		old.event = min(old.event, c.shown_event) // as in `list`
	}
	l.across = max(area.w / size.x, 1)
	lines := max(r.h / size.y, 1)
	l.rows = lines * l.across
	last := max((l.count + l.across - 1) / l.across - lines, 0) // the highest line that can be the first

	pressed := -1
	if c.pressed && draw.contains(area, c.pressed_at) {
		for old in l.shown {
			if c.pressed_event < old.event {
				continue
			}
			column, line := (c.pressed_at.x - area.x) / size.x, (c.pressed_at.y - area.y) / size.y
			index := old.top + line * old.across + column
			if column < old.across && line * old.across < old.rows && index < l.count {
				pressed = index
				click = .Again if pressed == l.picked else .Picked
			}
			break
		}
	}
	top := l.top / l.across
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		top = clamp(top - c.wheel, 0, last)
		l.picked = clamp(l.picked, top * l.across, (top + lines) * l.across - 1)
	}
	l.picked = clamp(pressed if click != .None else l.picked, 0, max(l.count - 1, 0))
	line := l.picked / l.across
	top = clamp(clamp(top, line - lines + 1, line), 0, last)
	l.top = top * l.across

	if last > 0 {
		length := max(r.h * lines / (last + lines), size.y / 4)
		draw.rounded_rect(c.surface, {bar.x + bar.w - theme.GAP_IN, r.y + (r.h - length) * top / last, theme.GAP_IN, length}, theme.GAP_IN / 2, theme.MUTED)
	}
	return {c, l, area, size, 0}, click
}

// The next entry in sight and its place, whose ground is drawn.
tile_next :: proc "contextless" (t: ^Tiles) -> (r: draw.Rect, index: int, ok: bool) {
	l := t.list
	index = l.top + t.at
	if t.at >= l.rows || index >= l.count {
		return
	}
	r = {t.area.x + t.at % l.across * t.size.x, t.area.y + t.at / l.across * t.size.y, t.size.x, t.size.y}
	t.at += 1
	r = draw.inset(r, theme.GAP_IN / 2)
	if index == l.picked {
		draw.rounded_rect(t.c.surface, r, theme.RADIUS, theme.SELECTED)
	}
	return draw.inset(r, theme.GAP_IN), index, true
}