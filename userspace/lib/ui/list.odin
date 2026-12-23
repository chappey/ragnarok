#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:keys"
import "lib:theme"

// A list of any length, of which one row is picked. The caller has the entries, and draws those in sight.

List :: struct {
	count:  int, // the caller sets it
	picked: int,
	top:    int, // the first in sight
	rows:   int, // in sight, as of the last picture
	plain:  bool, // nothing is picked, one only looks
}

Click :: enum {
	None,
	Picked, // another row than before
	Again, // the one that was picked already
}

list_move :: proc "contextless" (l: ^List, by: int) {
	if l.plain {
		l.top = clamp(l.top + by, 0, max(l.count - l.rows, 0))
	} else {
		l.picked = clamp(l.picked + by, 0, max(l.count - 1, 0))
	}
}

// Moves by the keys of Vim, unless `letters` go elsewhere, and by the others. False if it is none of them.
list_key :: proc "contextless" (l: ^List, key: keys.Key, letters := true) -> bool {
	half := max(l.rows / 2, 1)
	switch key {
	case keys.DOWN, keys.CONTROL | 'n': list_move(l, 1)
	case keys.UP, keys.CONTROL | 'p':   list_move(l, -1)
	case keys.PAGE_DOWN:                list_move(l, half)
	case keys.PAGE_UP:                  list_move(l, -half)
	case:
		if !letters {
			return false
		}
		switch key {
		case 'j':                list_move(l, 1)
		case 'k':                list_move(l, -1)
		case keys.CONTROL | 'd': list_move(l, half)
		case keys.CONTROL | 'u': list_move(l, -half)
		case 'g':                list_move(l, -l.count)
		case 'G':                list_move(l, l.count)
		case:                    return false
		}
	}
	return true
}

Rows :: struct {
	c:      ^Context,
	list:   ^List,
	area:   draw.Rect,
	height: int,
	at:     int, // the next one, from the first in sight
}

// Follows the wheel and the pointer. Then draw the rows that list_row gives, one after another.
list :: proc "contextless" (c: ^Context, r: draw.Rect, l: ^List) -> (rows: Rows, click: Click) {
	area, height := r, line_height(c)
	l.rows = max(r.h / height, 0)
	last := max(l.count - l.rows, 0) // the highest that `top` can be
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		l.top = clamp(l.top - c.wheel, 0, last)
		l.picked = clamp(l.picked, l.top, max(l.top + l.rows - 1, l.top)) // it stays in sight
	}
	l.picked = clamp(l.picked, 0, max(l.count - 1, 0))
	if !l.plain {
		l.top = clamp(l.top, l.picked - max(l.rows, 1) + 1, l.picked)
	}
	l.top = clamp(l.top, 0, last)

	if last > 0 && l.rows > 0 {
		bar := draw.split_right(&area, theme.GAP_OUT)
		length := max(r.h * l.rows / l.count, height)
		draw.rounded_rect(c.surface, {bar.x + bar.w - theme.GAP_IN, r.y + (r.h - length) * l.top / last, theme.GAP_IN, length}, theme.GAP_IN / 2, theme.MUTED)
	}
	if c.pressed && draw.contains(area, c.pressed_at) {
		row := (c.pressed_at.y - area.y) / height
		if index := l.top + row; row < l.rows && index < l.count {
			click = .Again if index == l.picked else .Picked
			l.picked = index
		}
	}
	spot_add(c, area, height)
	return {c, l, area, height, 0}, click
}

// The next entry in sight and its place, whose ground is drawn.
list_row :: proc "contextless" (rows: ^Rows) -> (r: draw.Rect, index: int, ok: bool) {
	l := rows.list
	index = l.top + rows.at
	if rows.at >= l.rows || index >= l.count {
		return
	}
	r = {rows.area.x, rows.area.y + rows.at * rows.height, rows.area.w, rows.height}
	rows.at += 1
	if index == l.picked && !l.plain {
		draw.rounded_rect(rows.c.surface, r, theme.GAP_IN, theme.SELECTED)
	} else if draw.contains(r, rows.c.pointer) {
		draw.rounded_rect(rows.c.surface, r, theme.GAP_IN, theme.HOVER)
	}
	return {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}, index, true
}
