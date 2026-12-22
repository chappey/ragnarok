package wm

import "base:intrinsics"
import "lib:proto"
import "lib:theme"

// Drawing: any part of the screen, row by row, each finished in memory before the screen gets it.

g_line: [LINE_MOST]u32

compose :: proc "contextless" (part: Rect) {
	r := cut(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	line := g_line[r.x:][:r.w]
	for y in r.y ..< r.y + r.h {
		line_draw(y, r)
		if g_known.direct {
			pointer_line(y, r)
		}
		if g_known.red_first {
			for &pixel in line {
				pixel = pixel & 0x00FF00 | pixel >> 16 | (pixel & 0xFF) << 16
			}
		}
		intrinsics.mem_copy_non_overlapping(&g_pixels[y * int(g_known.pitch) + r.x], raw_data(line), r.w * size_of(u32))
	}
}

// Draws what row `y` shows between the sides of `part`, all but the pointer.
line_draw :: proc "contextless" (y: int, part: Rect) {
	wallpaper_line(y, part)
	bar_line(y, part)
	for workspace in ([2]int{g_workspace_under, g_workspace}) {
		for _, w in g_rect {
			if w != g_overlay && g_where[w] == workspace {
				window_line(w, y, part)
			}
		}
	}
	if g_overlay >= 0 {
		window_line(g_overlay, y, part)
	}
	if g_menu != .None {
		picture_line(g_menu_buffer.pixels, g_menu_rect, y, part)
	}
}

// What row `y` has of a picture of our own at `at`.
picture_line :: proc "contextless" (pixels: [^]u32, at: Rect, y: int, part: Rect) {
	r := cut(at, part)
	if y >= r.y && y < r.y + r.h && r.w > 0 {
		copy(g_line[r.x:][:r.w], pixels[(y - at.y) * at.w + r.x - at.x:][:r.w])
	}
}

// What row `y` has of a window and its border, between the sides of `part`.
window_line :: proc "contextless" (w, y: int, part: Rect) {
	r := g_rect[w]
	if r.w <= 0 || y < r.y - BORDER || y >= r.y + r.h + BORDER {
		return
	}
	color := theme.ACCENT if w == key_window() else theme.BORDER
	inside := y >= r.y && y < r.y + r.h
	for x in max(r.x - BORDER, part.x) ..< min(r.x + r.w + BORDER, part.x + part.w) {
		if inside && x == max(r.x, part.x) {
			break
		}
		g_line[x] = color
	}
	if !inside {
		return
	}
	for x in max(r.x + r.w, part.x) ..< min(r.x + r.w + BORDER, part.x + part.w) {
		g_line[x] = color
	}
	t := g_windows[w].shared
	width := int(min(intrinsics.volatile_load(&t.drawn_width), u32(g_screen.w)))
	height := int(min(intrinsics.volatile_load(&t.drawn_height), u32(g_screen.h)))
	if width * height > g_windows[w].pixels {
		width = 0 // that is a lie
	}
	from, end := max(r.x, part.x), min(r.x + r.w, part.x + part.w)
	have := r.x + width if y - r.y < height else r.x
	if n := min(end, have) - from; n > 0 {
		intrinsics.mem_copy_non_overlapping(&g_line[from], &proto.pixels(t)[(y - r.y) * width + from - r.x], n * size_of(u32))
	}
	for x in max(from, have) ..< end { // it has not drawn at this size yet
		g_line[x] = theme.BG
	}
}
