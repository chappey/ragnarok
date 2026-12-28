package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:ui/theme"

// Drawing: any part of the screen, row by row, each finished in memory before the screen gets it.

g_line: [LINE_MOST]u32

compose :: proc "contextless" (part: Rect) {
	r := draw.intersect(g_screen, part)
	if g_lock.on {
		compose_rows(r)
		return
	}
	c := draw.intersect(g_corner_rect, r)
	if draw.is_empty(c) {
		compose_part(r)
		return
	}
	// Only what is behind the corner needs more than a copy, though something is always there.
	compose_part({r.x, r.y, r.w, c.y - r.y})
	compose_part({r.x, c.y + c.h, r.w, r.y + r.h - c.y - c.h})
	compose_part({r.x, c.y, c.x - r.x, c.h})
	compose_part({c.x + c.w, c.y, r.x + r.w - c.x - c.w, c.h})
	compose_rows(c)
}

@(private = "file")
compose_part :: proc "contextless" (r: Rect) {
	if draw.is_empty(r) {
		return
	}
	if g_overlay < 0 && g_menu == .None && g_snip == .Off && !toasts_cover(r) && !tip_covers(r) && !brightness_covers(r) && g_carry.from == 0 && g_drag.snap == .None && g_workspace_under == g_workspace && !g_known.direct && !g_known.red_first {
		if compose_window(r) {
			return
		}
	}
	compose_rows(r)
}

@(private = "file")
compose_rows :: proc "contextless" (r: Rect) {
	row := draw.Surface{&g_line[0], 0, g_screen.w, g_screen.h, r} // whichever row is asked for
	line := g_line[r.x:][:r.w]
	for y in r.y ..< r.y + r.h {
		row.clip = {r.x, y, r.w, 1}
		screen_draw(row)
		snip_draw(row)
		if g_known.direct {
			pointer_draw(row)
		}
		brightness_dim(line)
		if g_known.red_first {
			for &pixel in line {
				pixel = pixel & 0x00FF00 | pixel >> 16 | (pixel & 0xFF) << 16
			}
		}
		sys.pixels_copy(g_pixels[y * int(g_known.pitch) + r.x:], raw_data(line), r.w)
	}
}

// Copies the picture of a window if all of `r` is in it and nothing is above. The rows with its round corners go the
// usual way.
@(private = "file")
compose_window :: proc "contextless" (r: Rect) -> bool {
	for wr, w in g_rect {
		if draw.is_empty(r) || draw.intersect(wr, r) != r {
			continue
		}
		if floats_cover(w, r) {
			return false
		}
		t := g_windows[w].shared
		if t == nil {
			continue
		}
		width := int(min(intrinsics.atomic_load_explicit(&t.drawn_width, .Acquire), u32(g_screen.w)))
		height := int(min(intrinsics.volatile_load(&t.drawn_height), u32(g_screen.h)))
		if width * height > g_windows[w].pixels || width < r.x - wr.x + r.w || height < r.y - wr.y + r.h {
			return false
		}
		src := ipc.pixels(t)
		round := window_radius(w)
		first := clamp(wr.y + round, r.y, r.y + r.h)
		end := clamp(wr.y + wr.h - round, first, r.y + r.h)
		compose_rows({r.x, r.y, r.w, first - r.y})
		compose_rows({r.x, end, r.w, r.y + r.h - end})
		line := g_line[r.x:][:r.w]
		for y in first ..< end {
			from := src[(y - wr.y) * width + r.x - wr.x:]
			if g_brightness.percent < 100 {
				sys.pixels_copy(raw_data(line), from, r.w)
				brightness_dim(line)
				from = raw_data(line)
			}
			sys.pixels_copy(g_pixels[y * int(g_known.pitch) + r.x:], from, r.w)
		}
		return true
	}
	return false
}

// Draws what is in the clip of a surface as large as the screen, all but the pointer.
screen_draw :: proc "contextless" (to: draw.Surface) {
	if g_lock.on {
		lock_draw(to)
		return
	}
	wallpaper_draw(to)
	bar_show(to)
	for m in g_monitors[:g_monitor_count] { // all of the tiles first, as what floats can reach over to the next one
		tiles_draw(to, m.workspace)
	}
	floats_draw(to, above = false)
	if g_workspace_under != g_workspace {
		tiles_draw(to, g_workspace)
		floats_draw(to, above = true)
	}
	corner_draw(to)
	if g_overlay >= 0 {
		shadow_draw(to, draw.inset(g_rect[g_overlay], -BORDER))
		window_draw(to, g_overlay)
	}
	tip_draw(to)
	if g_menu != .None {
		shadow_draw(to, g_menu_rect)
		picture := draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h)
		if g_menu == .Sound || g_menu == .Month {
			draw.blit_glass(to, g_menu_rect.x, g_menu_rect.y, picture, picture.clip, theme.RADIUS_HIGH)
		} else {
			draw.blit(to, g_menu_rect.x, g_menu_rect.y, picture, picture.clip, theme.RADIUS_HIGH)
		}
	}
	toasts_draw(to)
	carry_draw(to)
	brightness_draw(to)
}

tiles_draw :: proc "contextless" (to: draw.Surface, workspace: int) {
	for _, w in g_rect {
		if w != g_overlay && !g_floats[w] && g_where[w] == workspace {
			window_draw(to, w)
		}
	}
}

// Those of the workspaces, or of the one that is above them.
floats_draw :: proc "contextless" (to: draw.Surface, above: bool) {
	for w in g_stack[:g_stack_count] {
		if w == g_drag.window && (g_where[w] >= WORKSPACES) == above {
			snap_draw(to)
		}
		if (g_where[w] >= WORKSPACES) == above && !draw.is_empty(g_rect[w]) {
			shadow_draw(to, draw.inset(g_rect[w], -BORDER))
			window_draw(to, w)
		}
	}
}

// How round the picture of a window is.
window_radius :: proc "contextless" (w: int) -> int {
	return theme.RADIUS_HIGH - BORDER if w == g_overlay || g_full[g_where[w]] != .Fullscreen else 0
}

// A window and the border around it, which is thin unless it has the keys.
window_draw :: proc "contextless" (to: draw.Surface, w: int) {
	r := g_rect[w]
	around := draw.inset(r, -BORDER)
	if draw.is_empty(r) || draw.is_empty(draw.intersect(around, to.clip)) {
		return
	}
	radius := window_radius(w)
	switch {
	case radius == 0:
	case w == g_overlay:   draw.rounded_rect(to, draw.inset(r, -1), radius + 1, theme.LINE)
	case w == key_window(): draw.rounded_rect(to, around, radius + BORDER, theme.ACCENT)
	case:                  draw.rounded_rect(to, draw.inset(r, -1), radius + 1, theme.BORDER_LO)
	}
	picture := window_picture(w)
	if picture.clip.w < r.w || picture.clip.h < r.h { // it has not drawn at this size yet
		draw.rounded_rect(to, r, radius, theme.BG)
	}
	draw.blit(to, r.x, r.y, picture, {0, 0, r.w, r.h}, radius)
}

// The ground of what we show above the windows ourselves. Its corners are cut when it is copied to the screen.
card_draw :: proc "contextless" (to: draw.Surface, r: Rect, line := theme.LINE) {
	draw.fill(to, r, line)
	draw.rounded_rect(to, draw.inset(r, 1), theme.RADIUS_HIGH - 1, theme.SURFACE)
}
