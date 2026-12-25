#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:theme"

// Parts beside those that nearly every window has.

// Where one is in something longer, at the right of `r`: `shown` of `all` can be seen, from `first` on. Nothing if that is
// all of it. It gets wider and brighter below the pointer.
scrollbar :: proc "contextless" (c: ^Context, r: draw.Rect, first, shown, all: int) {
	if all <= shown || shown <= 0 || draw.is_empty(r) {
		return
	}
	spot_add(c, r, r.h)
	over := draw.contains(r, c.pointer)
	width := min(theme.GAP_IN + 2 if over else theme.GAP_IN, r.w)
	length := clamp(r.h * shown / all, min(line_height(c), r.h), r.h)
	y := r.y + (r.h - length) * clamp(first, 0, all - shown) / (all - shown)
	draw.rounded_rect(c.surface, {r.x + r.w - width, y, width, length}, width / 2, theme.MUTED_HI if over else theme.BORDER_HI)
}

// The box of a task, as large as `r`, on whatever is there already. Only drawn, as some can be clicked and others not.
task_box :: proc "contextless" (to: draw.Surface, r: draw.Rect, done: bool) {
	box := draw.intersect(r, to.clip)
	if draw.is_empty(box) {
		return
	}
	if done {
		draw.rounded_rect(to, r, theme.GAP_IN, theme.OK)
		low := [2]int{r.x + r.w * 2 / 5, r.y + r.h * 7 / 10}
		for i in 0 ..< 2 { // two pixels thick
			draw.line(to, {r.x + r.w / 5, r.y + r.h / 2 + i - 1}, low + {0, i - 1}, theme.BG)
			draw.line(to, low + {0, i - 1}, {r.x + r.w * 4 / 5, r.y + r.h / 4 + i - 1}, theme.BG)
		}
		return
	}
	ground := to.pixels[(box.y + box.h / 2) * to.pitch + box.x + box.w / 2]
	draw.rounded_rect(to, r, theme.GAP_IN, theme.MUTED_HI)
	draw.rounded_rect(to, draw.inset(r, 2), theme.GAP_IN - 2, ground)
}

// Says what `about` is while the pointer rests on it: below it, or above if there is no room. Call it last, as it lies on
// top of what is there.
tooltip :: proc "contextless" (c: ^Context, about: draw.Rect, text: string) {
	spot_add(c, about, about.h)
	if text == "" || c.down || !draw.contains(draw.intersect(about, c.surface.clip), c.pointer) {
		return
	}
	area := c.surface.clip
	r := draw.Rect{h = min(line_height(c) + theme.GAP_IN, area.h)}
	r.w = min(columns(c, text_columns(text)) + 2 * theme.PADDING, area.w)
	r.x = clamp(about.x + (about.w - r.w) / 2, area.x, area.x + area.w - r.w)
	r.y = about.y + about.h + theme.GAP_IN
	if r.y + r.h > area.y + area.h {
		r.y = about.y - theme.GAP_IN - r.h
	}
	r.y = clamp(r.y, area.y, area.y + area.h - r.h)
	draw.shadow(c.surface, r, theme.RADIUS, theme.GAP_OUT, 90, 2)
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.LINE)
	label(c, {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}, text, theme.FG_HI)
}

// -- Scrolling that glides --

Scroll :: struct {
	at:  f64, // where it is
	us:  u64, // of the last step, or 0 while it rests
	set: bool, // it has been anywhere yet
}
