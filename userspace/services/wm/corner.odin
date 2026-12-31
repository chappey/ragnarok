package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:system/settings"

/*
The corner of the screen, where `guide` stands above the windows. It is none of them: it gets no keys, no tile and no
place in any list, and a click on it takes the focus from nobody. What it leaves clear can be seen and clicked
through. [doc:services/75-guide#75]
*/

CORNER_AGAIN_US :: u64(3_000_000) // our choice: for one that was asked for to come
CORNER_GAP      :: 6 // our choice, pixels: to the edge of where windows go
CORNER_SOLID    :: 128 // of 255: what can be clicked

g_corner: Window // shared is nil: nobody is there
g_corner_rect: Rect // of its picture, at the bottom right of where windows go. Empty: it is not shown
g_corner_over: bool // the pointer was there last
g_corner_press: bool // a button went down there, and all goes there until it is up
g_corner_touched: bool // the user has clicked there since its last wish
g_corner_wishes: u32 // of these we know
g_corner_begun: bool // the one of the start was asked for
g_corner_next_us: u64 // no other is asked for before
g_deeds: [ipc.Deed]u32

deed_know :: proc "contextless" (deed: ipc.Deed) {
	g_deeds[deed] += 1
}

// It keeps in the settings that it was sent away or called.
corner_toggle :: proc "contextless" () {
	if g_corner.shared != nil {
		send_to(&g_corner, {kind = .Close})
	} else {
		corner_open()
	}
}

@(private = "file")
corner_open :: proc "contextless" () {
	g_corner_begun = true
	if now := ipc.now_us(); now >= g_corner_next_us {
		g_corner_next_us = now + CORNER_AGAIN_US
		app_open(.Guide)
	}
}

// The program, or larger memory for the one that is there.
corner_add :: proc "contextless" (m: ^ipc.Message) {
	g_corner_begun = true // maybe before we have started again
	c := &g_corner
	if c.shared != nil && c.id != m.id {
		request_add({op = .Stop, id = m.id})
		ipc.connection_drop(m)
		return
	}
	shared := ipc.connect(ipc.Window, m)
	if shared == nil {
		ipc.connection_drop(m)
		return
	}
	if c.shared != nil {
		ipc.connection_close(c.shared, c.pages, c.region, c.peer)
	}
	c^ = {shared = shared, id = m.id, region = m.region, peer = m.peer, pages = u64(m.pages), pixels = window_pixels(m)}
	g_corner_wishes = shared.corner.wishes
	corner_arrange()
}

corner_left :: proc "contextless" (id: u32) {
	c := &g_corner
	if c.shared == nil || c.id != id {
		return
	}
	ipc.connection_close(c.shared, c.pages, c.region, c.peer)
	c^ = {}
	dirty_add(g_corner_rect)
	g_corner_rect, g_corner_over, g_corner_press, g_corner_touched, g_corner_next_us = {}, false, false, false, 0
}

@(private = "file")
corner_area :: proc "contextless" () -> Rect {
	return draw.inset(area(g_monitors[0].workspace), CORNER_GAP)
}

// Whether a window has all of a monitor, where nothing should be in its way.
@(private = "file")
corner_hides :: proc "contextless" () -> bool {
	for m in g_monitors[:g_monitor_count] {
		if g_full[m.workspace] == .Fullscreen {
			return true
		}
	}
	return g_full[g_workspace] == .Fullscreen
}

// Tells it how large it can be, or 0 while it is not shown: so it has nothing to draw then.
corner_arrange :: proc "contextless" () {
	t := g_corner.shared
	if t == nil {
		return
	}
	a := corner_area()
	if corner_hides() {
		a.w, a.h = 0, 0
	}
	wanted := settings.preferences(&g_settings)
	if t.width == u32(a.w) && t.height == u32(a.h) && t.text_size == u32(g_text.size) && t.preferences == wanted {
		return
	}
	t.preferences = wanted
	t.text_size, t.width, t.height = u32(g_text.size), u32(a.w), u32(a.h)
	sys.event_raise(g_corner.peer)
}

corner_look :: proc "contextless" (now: u64) {
	t := g_corner.shared
	if t == nil {
		if !g_corner_begun && g_settings_there && g_settings.guide.visible {
			corner_open()
		}
		return
	}
	motion_send(&g_corner, MOTION_KEEP)
	corner_follow()
	corner_tell()
	if wishes := intrinsics.atomic_load(&t.corner.wishes); wishes != g_corner_wishes {
		g_corner_wishes = wishes
		wish := intrinsics.volatile_load(&t.corner.wish)
		if g_corner_touched && wish <= max(ipc.Deed) {
			g_corner_touched = false
			corner_grant(wish)
		}
	}
}

// Its picture is as large as it says, if that can be.
@(private = "file")
corner_follow :: proc "contextless" () {
	t, a := g_corner.shared, corner_area()
	width, height := int(intrinsics.atomic_load_explicit(&t.drawn_width, .Acquire)), int(intrinsics.volatile_load(&t.drawn_height))
	r: Rect
	if !corner_hides() {
		if width == 0 && !draw.is_empty(g_corner_rect) { // it is just drawing at another size
			return
		}
		if width > 0 && height > 0 && width <= a.w && height <= a.h && width * height <= g_corner.pixels {
			r = {a.x + a.w - width, a.y + a.h - height, width, height}
		}
	}
	top, end := ipc.window_change_take(t)
	if r != g_corner_rect {
		dirty_add(g_corner_rect)
		g_corner_rect = r
		dirty_add(r)
	} else if end > top && !draw.is_empty(r) {
		dirty_add(draw.intersect(r, {r.x, r.y + top, r.w, end - top}))
	}
}

// What the user does, as far as a guide needs it: the name of the program with the keys, and how often some things
// were done. No title, no key and no text. [doc:security#3] (3.27)
@(private = "file")
corner_tell :: proc "contextless" () {
	for &w in g_windows {
		if w.shared == nil || ipc.name_text(&w.name) != "read" {
			continue
		}
		title := intrinsics.volatile_load(&w.shared.title)
		text := string(title[:min(w.shared.title_count, len(title))])
		shows := text != "" && text != "read" // as long as it lists files, or loads one
		if shows && !w.shows {
			deed_know(.Read)
		}
		w.shows = shows
	}
	name: ipc.Name
	if w := focused(); w >= 0 {
		name = g_windows[w].name
	}
	if c := &g_corner.shared.corner; c.focus != name || c.deeds != g_deeds {
		c.focus, c.deeds = name, g_deeds
		sys.event_raise(g_corner.peer)
	}
}

// Does for the user what they have clicked on there, which is one of a few things that they can do without it as well.
@(private = "file")
corner_grant :: proc "contextless" (wish: ipc.Deed) {
	switch wish {
	case .Bar:      workspace_switch(1 if g_workspace_under == 0 else 0)
	case .Launcher: app_open(.Launcher)
	case .Terminal: app_open(.Terminal)
	case .Browse:   app_open(.Browse)
	case .Read:     app_open(.Sample)
	case .Picture:  app_open(.Screenshot)
	case .Settings: app_open(.Settings)
	case .Float:
		if w := focused(); w >= 0 {
			float_toggle(w)
		} else {
			app_open(.Calc) // which floats
		}
	}
}

// -- The mouse --

// Whether something of it is there to be seen.
corner_at :: proc "contextless" (p: [2]int) -> bool {
	r := g_corner_rect
	if !draw.contains(r, p) || (g_overlay >= 0 && draw.contains(g_rect[g_overlay], p)) {
		return false
	}
	return ipc.pixels(g_corner.shared)[(p.y - r.y) * r.w + p.x - r.x] >> 24 >= CORNER_SOLID
}

@(private = "file")
corner_send :: proc "contextless" (event: ipc.Event) {
	event := event
	event.x, event.y = i16(g_pointer.x - g_corner_rect.x), i16(g_pointer.y - g_corner_rect.y)
	send_to(&g_corner, event)
}

// True if the pointer is there, so that the window below does not get the focus by it.
corner_pointer :: proc "contextless" (event: ipc.Event) -> bool {
	if g_corner_press || (g_held == 0 && corner_at(g_pointer)) {
		g_corner_over = true
		corner_send(event)
		return true
	}
	if g_corner_over {
		g_corner_over = false
		send_to(&g_corner, {kind = .Motion, x = -1, y = -1})
	}
	return false
}

corner_button :: proc "contextless" (event: ipc.Event) -> bool {
	if !g_corner_press {
		if !event.down || g_held > 1 || g_typing.modifiers & SUPER != 0 || captor() >= 0 || !corner_at(g_pointer) {
			return false
		}
		g_corner_press, g_corner_touched = true, true
	}
	corner_send(event)
	g_corner_press = g_held > 0
	return true
}

// -- Drawing --

corner_draw :: proc "contextless" (to: draw.Surface) {
	r := g_corner_rect
	part := draw.intersect(r, to.clip)
	if draw.is_empty(part) {
		return
	}
	from := ipc.pixels(g_corner.shared)
	for y in part.y ..< part.y + part.h {
		source := from[(y - r.y) * r.w + part.x - r.x:]
		for &pixel, i in to.pixels[y * to.pitch + part.x:][:part.w] {
			switch color := source[i]; color >> 24 {
			case 0:
			case 255: pixel = color & 0xFFFFFF
			case:     pixel = draw.blend_plain(pixel, color & 0xFFFFFF, color >> 24)
			}
		}
	}
}