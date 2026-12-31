package wm

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:sys"

// The screen: its size, which can change, and how what was drawn gets there. [doc:abi#6] (6.3)

LINE_MOST :: 7680 // the widest screen

g_known: ipc.Screen // what init said last
g_screen: Rect
g_display: ^ipc.Display
g_display_peer: sys.Handle
g_pixels: [^]u32 // of the screen
g_pixels_most: int
g_dirty: [ipc.PARTS_MOST]Rect // parts of the screen to draw
g_dirty_count: int
g_given_us: u64 // when the card got a picture that it is not done with; 0: there is none

// Takes on the size that init says, if it is another one.
screen_follow :: proc "contextless" () {
	screen := intrinsics.volatile_load(&ipc.g_start.screen)
	if screen == g_known {
		return
	}
	g_known = screen
	g_screen = {0, 0, int(screen.width), int(screen.height)}
	if g_screen.w > LINE_MOST || g_screen.w * g_screen.h > g_pixels_most {
		ipc.exit("The screen is too large")
	}
	if !font.text_resize(&g_text, clamp(clamp(g_screen.h / 54, 14, 48) * g_settings.font_percent / 100, 14, 48)) {
		ipc.exit("The font has no such size")
	}
	monitors_follow(&screen)
	pointer_fit()
	bar_fit()
	menu_fit()
	toasts_reserve()
	toasts_fit()
	brightness_fit()
	snip_end()
	arrange()
	lock_fit()
}

dirty_add :: proc "contextless" (part: Rect) {
	r := draw.intersect(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	// One around two of them if that has fewer pixels than both: a window that is dragged is nearly where it was, and what
	// they share would be drawn twice. Two that only touch stay apart, as one inside of a window is a mere copy.
	for i := 0; i < g_dirty_count; {
		old := g_dirty[i]
		x, y := min(old.x, r.x), min(old.y, r.y)
		both := Rect{x, y, max(old.x + old.w, r.x + r.w) - x, max(old.y + old.h, r.y + r.h) - y}
		if both.w * both.h >= old.w * old.h + r.w * r.h {
			i += 1
			continue
		}
		g_dirty_count -= 1
		g_dirty[i] = g_dirty[g_dirty_count]
		r, i = both, 0 // which can suit one that did not before
	}
	if g_dirty_count == len(g_dirty) || r == g_screen {
		g_dirty[0], g_dirty_count = g_screen, 1
		return
	}
	g_dirty[g_dirty_count] = r
	g_dirty_count += 1
}

// Draws what is new, unless the last picture is still on its way: then it waits for the next.
screen_show :: proc "contextless" () {
	d := g_display
	c := &g_counted
	if g_dirty_count == 0 || (!g_known.direct && intrinsics.atomic_load(&d.shown.count) != d.given.count) {
		return
	}
	if g_known.direct { // from now on the kernel leaves the pixels to us
		intrinsics.atomic_store(&d.given.count, d.given.count + 1)
	}
	began := ipc.now_us()
	for r, i in g_dirty[:g_dirty_count] {
		compose(r)
		capture_know(r)
		c.pixels_flushed += u64(r.w * r.h)
		d.parts[i] = {u32(r.x), u32(r.y), u32(r.w), u32(r.h)}
	}
	now := ipc.now_us()
	c.frames += 1
	c.compose_last_us = u32(now - began)
	c.compose_max_us = max(c.compose_max_us, c.compose_last_us)
	g_counters_new = true
	if !g_known.direct {
		g_given_us = now
		d.width, d.height, d.part_count = u32(g_screen.w), u32(g_screen.h), u32(g_dirty_count)
		intrinsics.atomic_store(&d.given.count, d.given.count + 1)
		sys.event_raise(g_display_peer)
	}
	g_dirty_count = 0
	if g_menu != .None {
		g_menu_shown = min(g_menu_shown, intrinsics.atomic_load(&g_events.pushed))
	}
}

// Counts how long the card took, once it is done.
flush_look :: proc "contextless" () {
	if g_given_us != 0 && intrinsics.atomic_load(&g_display.shown.count) == g_display.given.count {
		g_counted.flush_wait_last_us = u32(ipc.now_us() - g_given_us)
		g_given_us, g_counters_new = 0, true
	}
}
