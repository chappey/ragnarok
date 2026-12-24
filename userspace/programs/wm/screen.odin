package wm

import "base:intrinsics"
import "lib:draw"
import "lib:font"
import "lib:ipc"
import "lib:sys"
import "lib:theme"

// The screen: its size, which can change, and how what was drawn gets there. Kernel ABI 6.3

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
	g_pointer = pointer_place(g_pointer)
	pointer_shape()
	bar_fit()
	menu_fit()
	toasts_fit()
	snip_end()
	arrange()
}

dirty_add :: proc "contextless" (part: Rect) {
	r := draw.intersect(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	for old in g_dirty[:g_dirty_count] {
		if draw.intersect(old, r) == r {
			return
		}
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

// -- The pointer: the card draws it above everything, or else we do --

g_pointer_hidden: bool // a window holds the mouse

@(rodata)
g_arrow := [?]string{
	"#",
	"##",
	"#.#",
	"#..#",
	"#...#",
	"#....#",
	"#.....#",
	"#......#",
	"#.......#",
	"#....####",
	"#..#..#",
	"#.# #..#",
	"##  #..#",
	"#    ##",
}
ARROW_WIDTH :: 9

pointer_scale :: proc "contextless" () -> int {
	return clamp(g_screen.h / 800, 1, ipc.POINTER_SIZE / len(g_arrow))
}

pointer_rect :: proc "contextless" (at: [2]int) -> Rect {
	return {at.x, at.y, ARROW_WIDTH * pointer_scale(), len(g_arrow) * pointer_scale()}
}

// Hides the pointer as a window begins to hold the mouse, and shows it again in the same place.
pointer_look :: proc "contextless" () {
	if hidden := captor() >= 0; hidden != g_pointer_hidden {
		g_pointer_hidden = hidden
		dirty_add(pointer_rect(g_pointer)) // for where we draw it
		pointer_shape()
	}
}

// A pixel of the pointer, from its top left.
pointer_pixel :: proc "contextless" (x, y: int) -> (color: u32, there: bool) {
	row := y / pointer_scale()
	column := x / pointer_scale()
	if row >= len(g_arrow) || column >= len(g_arrow[row]) || g_arrow[row][column] == ' ' {
		return
	}
	return theme.WHITE if g_arrow[row][column] == '.' else 0, true
}

// Gives the card its image, which is as large as suits the screen.
pointer_shape :: proc "contextless" () {
	if g_known.direct {
		return
	}
	d := g_display
	for &pixel, i in d.pointer_image.pixels {
		color, there := pointer_pixel(i % ipc.POINTER_SIZE, i / ipc.POINTER_SIZE)
		pixel = color | 0xFF00_0000 if there else 0
	}
	pointer_move(g_pointer)
	intrinsics.volatile_store(&d.pointer_hidden, b32(g_pointer_hidden))
	intrinsics.atomic_add(&d.pointer_shapes, 1)
	sys.event_raise(g_display_peer)
}

// The nearest place that some monitor shows
pointer_place :: proc "contextless" (to: [2]int) -> [2]int {
	x := clamp(to.x, 0, g_screen.w - 1)
	r := g_monitors[monitor_at({x, 0})].rect
	return {clamp(x, r.x, r.x + r.w - 1), clamp(to.y, r.y, r.y + r.h - 1)}
}

pointer_move :: proc "contextless" (to: [2]int) {
	was := g_pointer
	g_pointer = pointer_place(to)
	if g_pointer != was {
		capture_know(pointer_rect(was), pointer = true)
		capture_know(pointer_rect(g_pointer), pointer = true)
	}
	if g_known.direct {
		dirty_add(pointer_rect(was))
		dirty_add(pointer_rect(g_pointer))
		return
	}
	intrinsics.atomic_store((^u32)(&g_display.pointer), transmute(u32)[2]u16{u16(g_pointer.x), u16(g_pointer.y)})
	sys.event_raise(g_display_peer)
}

pointer_draw :: proc "contextless" (to: draw.Surface) {
	if g_pointer_hidden {
		return
	}
	r := draw.intersect(to.clip, pointer_rect(g_pointer))
	for y in r.y ..< r.y + r.h {
		for x in r.x ..< r.x + r.w {
			if color, there := pointer_pixel(x - g_pointer.x, y - g_pointer.y); there {
				draw.fill(to, {x, y, 1, 1}, color)
			}
		}
	}
}
