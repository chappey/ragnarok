package wm

import "base:intrinsics"
import "lib:proto"
import "lib:sys"
import "lib:theme"

// Pictures from and for programs that init starts: what is behind the windows, and what is on the screen.
// Services 17

Shared_Picture :: struct {
	picture:       ^proto.Picture, // nil: none
	id:            u32,
	region, peer:  sys.Handle,
	pages:         u32,
	width, height: int, // once it is ready
}

g_wallpaper, g_wallpaper_next: Shared_Picture // on show, and still being drawn

picture_open :: proc "contextless" (m: ^proto.Message) -> (s: Shared_Picture) {
	picture := proto.connect(proto.Picture, m)
	if picture == nil {
		proto.connection_drop(m)
		return
	}
	return {picture = picture, id = m.id, region = m.region, peer = m.peer, pages = m.pages}
}

picture_close :: proc "contextless" (s: ^Shared_Picture) {
	if s.picture != nil {
		sys.region_unmap(s.picture, u64(s.pages))
		sys.handle_close(s.region)
		sys.handle_close(s.peer)
	}
	s^ = {}
}

wallpaper_coming :: proc "contextless" (m: ^proto.Message) {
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
	if !proto.picture_fits(next.width, next.height, next.pages) {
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

// What is behind everything in row `y`, or a plain color.
wallpaper_line :: proc "contextless" (y: int, part: Rect) {
	w := g_wallpaper
	have := part.x
	if w.picture != nil && y < w.height {
		have = clamp(w.width, part.x, part.x + part.w)
		count := have - part.x
		intrinsics.mem_copy_non_overlapping(&g_line[part.x], &proto.picture_pixels(w.picture)[y * w.width + part.x], count * size_of(u32))
	}
	for &pixel in g_line[have:part.x + part.w] {
		pixel = theme.BG
	}
}

// Draws the whole screen, without the pointer, for the program that saves it.
screenshot_give :: proc "contextless" (m: ^proto.Message) {
	s := picture_open(m)
	if s.picture == nil {
		return
	}
	if proto.picture_fits(g_screen.w, g_screen.h, s.pages) {
		pixels := proto.picture_pixels(s.picture)
		for y in 0 ..< g_screen.h {
			line_draw(y, g_screen)
			copy(pixels[y * g_screen.w:][:g_screen.w], g_line[:])
		}
		s.picture.width, s.picture.height = u32(g_screen.w), u32(g_screen.h)
		intrinsics.atomic_store(&s.picture.ready, true)
		sys.event_raise(s.peer)
	}
	picture_close(&s)
}
