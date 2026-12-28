package record

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
Three seconds between the wish and the recording. Nothing is recorded meanwhile, and the bar shows no light. Only the
button and the key in the window wait: whoever gives an order does not see the count, so an order starts at once.
*/

COUNT_SECONDS :: 3 // our choice
COUNT_REST_US :: u64(200_000) // our choice: from when the count is gone from the window until the first picture

g_begin_us: u64 // when the recording begins. 0: it does not count

// Whether the user wants it
counts_toggle :: proc "contextless" () {
	g_options.capture.countdown = !g_options.capture.countdown
	options_save()
}

counting :: proc "contextless" () -> bool {
	return g_begin_us != 0
}

count_begin :: proc "contextless" () {
	g_begin_us = ipc.now_us() + COUNT_SECONDS * 1_000_000 + COUNT_REST_US
}

count_cancel :: proc "contextless" () {
	if counting() {
		g_begin_us = 0
		g_note = {}
		ui.phrase_add(&g_note, "Nothing was recorded")
	}
}

// The seconds that are left. 0: the window does not show it, or not any more.
count_left :: proc "contextless" (now: u64) -> u64 {
	shown_until := g_begin_us - min(g_begin_us, COUNT_REST_US)
	return (shown_until - now + 999_999) / 1_000_000 if now < shown_until else 0
}

// Begins when it is time. True if the window looks different now.
count_step :: proc "contextless" (now: u64) -> bool {
	@(static) shown: u64
	if counting() && now >= g_begin_us {
		g_begin_us = 0
		if wrong := recording_start(); wrong != "" {
			g_message = wrong
		}
		return true
	}
	left := count_left(now)
	defer shown = left
	return left != shown
}

// A light for each second, on top of the picture.
count_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	left := int(count_left(ipc.now_us()))
	radius := min(r.w / 12, r.h / 5, 32) // our choice
	if left == 0 || radius < 4 {
		return
	}
	middle := [2]int{r.x + r.w / 2, r.y + r.h / 2}
	box := draw.Rect{middle.x - 5 * radius, middle.y - 2 * radius, 10 * radius, 4 * radius}
	draw.rounded_rect(c.surface, box, theme.RADIUS, theme.SURFACE)
	for i in 0 ..< COUNT_SECONDS {
		draw.circle(c.surface, {middle.x + (i - 1) * 3 * radius, middle.y}, radius, theme.WARN if i < left else theme.BORDER)
	}
}
