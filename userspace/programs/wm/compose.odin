package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:theme"

// Drawing: any part of the screen, row by row, each finished in memory before the screen gets it.

g_line: [LINE_MOST]u32

compose :: proc "contextless" (part: Rect) {
	r := draw.intersect(g_screen, part)
	if g_overlay < 0 && g_menu == .None && g_snip == .Off && !toasts_cover(r) && g_carry.from == 0 && g_workspace_under == g_workspace && !g_known.direct && !g_known.red_first {
		if compose_tile_only(r) {
			return
		}
	}
	row := draw.Surface{&g_line[0], 0, g_screen.w, g_screen.h, r} // whichever row is asked for
	line := g_line[r.x:][:r.w]
	for y in r.y ..< r.y + r.h {
		row.clip = {r.x, y, r.w, 1}
		screen_draw(row)
		snip_draw(row)
		if g_known.direct {
			pointer_draw(row)
		}
		if g_known.red_first {
			for &pixel in line {
				pixel = pixel & 0x00FF00 | pixel >> 16 | (pixel & 0xFF) << 16
			}
		}
		sys.pixels_copy(g_pixels[y * int(g_known.pitch) + r.x:], raw_data(line), r.w)
	}
}

// Fast path when a dirty rect lies entirely inside one opaque tiled window, or on the border of one.
compose_tile_only :: proc "contextless" (r: Rect) -> bool {
	for wr, w in g_rect {
		if g_where[w] != g_workspace || draw.is_empty(wr) || draw.intersect(draw.inset(wr, -BORDER), r) != r {
			continue
		}
		if floats_cover(w, r) {
			return false
		}
		if draw.is_empty(draw.intersect(wr, r)) {
			draw.fill(draw.surface(g_pixels, int(g_known.pitch), g_screen.w, g_screen.h), r, border_color(w))
			return true
		}
		if draw.intersect(wr, r) != r {
			return false
		}
		t := g_windows[w].shared
		if t == nil {
			continue
		}
		width := int(min(intrinsics.volatile_load(&t.drawn_width), u32(g_screen.w)))
		height := int(min(intrinsics.volatile_load(&t.drawn_height), u32(g_screen.h)))
		if width * height > g_windows[w].pixels || width < r.x - wr.x + r.w || height < r.y - wr.y + r.h {
			return false
		}
		src := ipc.pixels(t)
		for y in r.y ..< r.y + r.h {
			sys.pixels_copy(g_pixels[y * int(g_known.pitch) + r.x:], src[(y - wr.y) * width + r.x - wr.x:], r.w)
		}
		return true
	}
	return false
}

// Draws what is in the clip of a surface as large as the screen, all but the pointer.
screen_draw :: proc "contextless" (to: draw.Surface) {
	wallpaper_draw(to)
	bar_show(to)
	if g_workspace_under != g_workspace {
		workspace_draw(to, g_workspace_under)
	}
	workspace_draw(to, g_workspace)
	if g_overlay >= 0 {
		window_draw(to, g_overlay, theme.RADIUS)
	}
	if g_menu != .None {
		draw.blit(to, g_menu_rect.x, g_menu_rect.y, draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h), {0, 0, g_menu_rect.w, g_menu_rect.h}, theme.RADIUS)
	}
	toasts_draw(to)
	carry_draw(to)
}

workspace_draw :: proc "contextless" (to: draw.Surface, workspace: int) {
	for _, w in g_rect {
		if w != g_overlay && !g_floats[w] && g_where[w] == workspace {
			window_draw(to, w, 0)
		}
	}
	for w in g_stack[:g_stack_count] {
		if g_where[w] == workspace && !draw.is_empty(g_rect[w]) {
			shadow_draw(to, draw.inset(g_rect[w], -BORDER))
			window_draw(to, w, 0)
		}
	}
}

border_color :: proc "contextless" (w: int) -> u32 {
	return theme.ACCENT if w == key_window() else theme.BORDER
}

// A window and the border around it.
window_draw :: proc "contextless" (to: draw.Surface, w, radius: int) {
	r := g_rect[w]
	around := draw.inset(r, -BORDER)
	if draw.is_empty(r) || draw.is_empty(draw.intersect(around, to.clip)) {
		return
	}
	color := border_color(w)
	if radius > 0 {
		draw.rounded_rect(to, around, radius, color)
	} else {
		draw.stroke(to, around, BORDER, color)
	}
	picture := window_picture(w)
	if picture.clip.w < r.w || picture.clip.h < r.h { // it has not drawn at this size yet
		draw.rounded_rect(to, r, radius - BORDER, theme.BG)
	}
	draw.blit(to, r.x, r.y, picture, {0, 0, r.w, r.h}, radius - BORDER)
}
