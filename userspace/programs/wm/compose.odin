package wm

import "base:intrinsics"
import "lib:proto"
import "lib:theme"

// Drawing: any part of the screen, row by row, each finished in memory before the screen gets it.

LINE_MOST :: 7680 // the widest screen

g_line: [LINE_MOST]u32

compose :: proc "contextless" (part: Rect) {
	r := cut(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	screen := proto.g_start.screen
	line := g_line[r.x:][:r.w]
	for y in r.y ..< r.y + r.h {
		for &pixel in line {
			pixel = theme.BG
		}
		picture_line(g_bar_pixels, g_bar, y, r)
		for _, w in g_rect {
			if w != g_overlay {
				window_line(w, y, r)
			}
		}
		if g_overlay >= 0 {
			window_line(g_overlay, y, r)
		}
		if g_menu != .None {
			picture_line(g_menu_pixels, g_menu_rect, y, r)
		}
		pointer_line(y, r)
		if screen.red_first {
			for &pixel in line {
				pixel = pixel & 0x00FF00 | pixel >> 16 | (pixel & 0xFF) << 16
			}
		}
		intrinsics.mem_copy_non_overlapping(&g_pixels[y * int(screen.pitch) + r.x], raw_data(line), r.w * size_of(u32))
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
	from, end := max(r.x, part.x), min(r.x + r.w, part.x + part.w)
	have := r.x + width if y - r.y < height else r.x
	if n := min(end, have) - from; n > 0 {
		intrinsics.mem_copy_non_overlapping(&g_line[from], &proto.pixels(t)[(y - r.y) * width + from - r.x], n * size_of(u32))
	}
	for x in max(from, have) ..< end { // it has not drawn at this size yet
		g_line[x] = theme.BG
	}
}

// -- The pointer --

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
	return max(g_screen.h / 800, 1)
}

pointer_rect :: proc "contextless" (at: [2]int) -> Rect {
	return {at.x, at.y, ARROW_WIDTH * pointer_scale(), len(g_arrow) * pointer_scale()}
}

pointer_line :: proc "contextless" (y: int, part: Rect) {
	scale := pointer_scale()
	r := cut(part, pointer_rect(g_pointer))
	if y < r.y || y >= r.y + r.h {
		return
	}
	row := g_arrow[(y - g_pointer.y) / scale]
	for x in r.x ..< r.x + r.w {
		if i := (x - g_pointer.x) / scale; i < len(row) && row[i] != ' ' {
			g_line[x] = theme.WHITE if row[i] == '.' else 0
		}
	}
}
