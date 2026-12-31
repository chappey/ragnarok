package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:ui/theme"

// Pictures from and for programs that init starts: what is behind the windows, and what is on the screen.
// [doc:services/17-image#17]

Shared_Picture :: struct {
	picture:       ^ipc.Picture, // nil: none
	id:            u32,
	region, peer:  sys.Handle,
	pages:         u32,
	width, height: int, // once it is ready
	clipboard:     bool, // a screenshot that the user has asked for goes there too
}

g_wallpaper, g_wallpaper_next: Shared_Picture // on show, and still being drawn

picture_open :: proc "contextless" (m: ^ipc.Message) -> (s: Shared_Picture) {
	picture := ipc.connect(ipc.Picture, m)
	if picture == nil {
		ipc.connection_drop(m)
		return
	}
	return {picture = picture, id = m.id, region = m.region, peer = m.peer, pages = m.pages, clipboard = bool(m.clipboard)}
}

picture_close :: proc "contextless" (s: ^Shared_Picture) {
	if s.picture != nil {
		ipc.connection_close(s.picture, u64(s.pages), s.region, s.peer)
	}
	s^ = {}
}

wallpaper_coming :: proc "contextless" (m: ^ipc.Message) {
	picture_close(&g_wallpaper_next)
	g_wallpaper_next = picture_open(m)
}

// Shows the next one if it is there. The program that drew it is no longer needed then.
wallpaper_look :: proc "contextless" () {
	next := &g_wallpaper_next
	if next.picture == nil || !intrinsics.atomic_load(&next.picture.ready) {
		return
	}
	next.width, next.height = int(intrinsics.volatile_load(&next.picture.width)), int(intrinsics.volatile_load(&next.picture.height))
	if !ipc.picture_fits(next.width, next.height, next.pages) {
		picture_close(next)
		return
	}
	picture_close(&g_wallpaper)
	g_wallpaper, g_wallpaper_next = next^, {}
	dirty_add(g_screen)
}

// The program has ended. What it finished stays.
wallpaper_left :: proc "contextless" (id: u32) {
	if g_wallpaper_next.id == id {
		wallpaper_look()
		if g_wallpaper_next.id == id {
			picture_close(&g_wallpaper_next)
		}
	}
}

// What is behind everything, or a plain color.
wallpaper_draw :: proc "contextless" (to: draw.Surface) {
	w := g_wallpaper
	for m in g_monitors[:g_monitor_count] {
		r := m.rect
		if w.picture == nil || w.width < r.w || w.height < r.h {
			draw.fill(to, r, theme.BG)
		}
		if w.picture != nil { // it suits the largest one, and the others show the middle of it
			x, y := max(w.width - r.w, 0) / 2, max(w.height - r.h, 0) / 2
			draw.blit(to, r.x, r.y, draw.surface(ipc.picture_pixels(w.picture), w.width, w.width, w.height), {x, y, min(r.w, w.width), min(r.h, w.height)})
		}
		if m.rect.h < g_screen.h { // nobody sees that, but a picture of the screen has it
			draw.fill(to, {r.x, r.h, r.w, g_screen.h - r.h}, 0)
		}
	}
}

SCREENSHOTS :: 4 // our choice: programs that want a picture of the screen at the same time

g_screenshots: [SCREENSHOTS]Shared_Picture

screenshot_coming :: proc "contextless" (m: ^ipc.Message) {
	for &s in g_screenshots {
		if s.picture == nil {
			s = picture_open(m)
			return
		}
	}
	ipc.connection_drop(m)
}

screenshot_left :: proc "contextless" (id: u32) {
	for &s in g_screenshots {
		if s.picture != nil && s.id == id {
			picture_close(&s)
		}
	}
}

// Draws the part of the screen that each of them has asked for, without the pointer, and is done with it.
screenshots_look :: proc "contextless" () {
	for &s in g_screenshots {
		if s.picture == nil || !intrinsics.atomic_load(&s.picture.wished) {
			continue
		}
		wish := intrinsics.volatile_load(&s.picture.part)
		part := g_screen
		if wish != {} {
			part = draw.intersect(g_screen, {int(wish[0]), int(wish[1]), int(min(wish[2], LINE_MOST)), int(min(wish[3], LINE_MOST))})
		}
		if !draw.is_empty(part) && ipc.picture_fits(part.w, part.h, s.pages) {
			// As if the memory began at the top left of the screen: only what is in the clip is ever touched.
			pixels := ipc.picture_pixels(s.picture)[-(part.y * part.w + part.x):]
			screen_draw({pixels, part.w, g_screen.w, g_screen.h, part})
			s.picture.width, s.picture.height = u32(part.w), u32(part.h)
			if s.clipboard {
				image_keep(ipc.picture_pixels(s.picture), part.w, part.h, opaque = true)
			}
		} else {
			s.picture.width, s.picture.height = 0, 0
		}
		intrinsics.atomic_store(&s.picture.ready, true)
		sys.event_raise(s.peer)
		picture_close(&s)
	}
}
