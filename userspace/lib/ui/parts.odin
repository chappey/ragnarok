#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:math"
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

// A button with a sign of lib:draw instead of text.
icon_button :: proc "contextless" (c: ^Context, r: draw.Rect, icon: draw.Icon, on := false, color := theme.FG) -> bool {
	place := button_ground(c, r, on)
	size := min(c.text.height, place.w, place.h)
	draw.icon(c.surface, {place.x + (place.w - size) / 2, place.y + (place.h - size) / 2, size, size}, icon, theme.ON_ACCENT if on else color)
	return clicked(c, r)
}

// Something that is on or off, at the left of `r`. A click anywhere in `r` changes it, so that can hold a label as well.
// Returns what it is from now on, and if that is new.
toggle_switch :: proc "contextless" (c: ^Context, r: draw.Rect, on: bool, color := theme.ACCENT) -> (now, changed: bool) {
	now, changed = on, clicked(c, r)
	if changed {
		now = !on
	}
	spot_add(c, r, r.h)
	pill := toggle_place(c, r)
	knob := draw.inset({pill.x + pill.w - pill.h if now else pill.x, pill.y, pill.h, pill.h}, 3)
	over := draw.contains(r, c.pointer)
	if now {
		draw.rounded_rect(c.surface, pill, pill.h / 2, color)
	} else {
		draw.rounded_box(c.surface, pill, pill.h / 2, 1, theme.HOVER, theme.MUTED_HI if over else theme.BORDER_HI)
	}
	draw.rounded_rect(c.surface, knob, knob.h / 2, theme.ON_ACCENT if now else theme.FG_HI if over else theme.MUTED_HI)
	return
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

// What of `r` a toggle_switch takes, so that a label can follow.
toggle_place :: proc "contextless" (c: ^Context, r: draw.Rect) -> draw.Rect {
	height := clamp(c.text.height, 0, max(min(r.h, r.w / 2, 2 * draw.RADIUS_MOST), 0))
	return {r.x, r.y + (r.h - height) / 2, min(2 * height, max(r.w, 0)), height}
}

// Around a part that has the keys, two pixels outside of it.
focus_ring :: proc "contextless" (c: ^Context, r: draw.Rect, radius := theme.RADIUS, color := theme.ACCENT) {
	if !draw.is_empty(r) {
		draw.stroke_rounded(c.surface, draw.inset(r, -2), radius + 2, 1, color)
	}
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

/*
Where to show things now, on the way to `goal`, in pixels or whatever else that is. The way that is left gets shorter by the
same part in the same time, however often it is asked, so it is fast at first and a new goal on the way is no jump. While it
is `moving`, draw again soon: app.wait(now_us + 16_000).
*/
smooth_scroll :: proc "contextless" (s: ^Scroll, goal: int, now_us: u64) -> (at: int, moving: bool) {
	RATE :: 20.0 // our choice: of the way in a second, so 90 % are done after 0.12 s
	STEP :: 0.016 // seconds: the first step is as if there had been one before
	to := f64(goal)
	if !s.set {
		s^ = {at = to, set = true}
	}
	if s.at != to {
		since := STEP if s.us == 0 else clamp(f64(now_us - min(s.us, now_us)) / 1_000_000, 0, 0.1)
		s.at, s.us = math.damp(s.at, to, RATE, since), max(now_us, 1)
		if abs(s.at - to) < 0.5 {
			s.at = to
		}
	}
	moving = s.at != to
	if !moving {
		s.us = 0
	}
	return int(math.round(s.at)), moving
}
