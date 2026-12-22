/*
The desktop: a nugget that has the screen, the keyboard and the mouse, and shows the pictures of all
other programs as tiles. It needs nothing of them, and can start again at any time. Nuggets 10
*/
package desktop

import "base:intrinsics"
import "../../userspace/lib/sys"
import "../font"
import "../window"

SPACES :: 9

d: ^window.Desktop
g_screen: Rect
g_text: font.Text

g_modifiers: u8 // a bit for each key from KEY_MODIFIERS on that is down
g_pointer: [2]int
g_held: int // mouse buttons that are down
g_dirty: [8]Rect // parts of the screen to draw
g_dirty_count: int

@(export, link_name="nugget_main")
nugget_main :: proc "c" (memory: ^window.Desktop) -> ! {
	d = memory
	g_screen = {0, 0, int(d.width), int(d.height)}
	file := ([^]u8)(uintptr(d) + uintptr(d.font_at))[:d.font_bytes]
	if !font.text_open(&g_text, file, clamp(g_screen.h / 54, 14, 48)) || g_screen.w > LINE_MOST {
		for {
			sys.event_wait(window.WAKE)
		}
	}
	g_bar.h = g_text.height + 4
	g_pointer = {g_screen.w / 2, g_screen.h / 2}
	arrange()
	for {
		windows_follow()
		for event in window.pop(&d.events) {
			handle(event)
		}
		for w in 0 ..< window.WINDOWS {
			if r := g_rect[w]; r.w > 0 {
				top, end := window.change_take(the_window(w))
				dirty_add(cut(r, {r.x, r.y + top, r.w, end - top}))
			}
		}
		if bar_draw() {
			dirty_add(g_bar)
		}
		for r in g_dirty[:g_dirty_count] {
			compose(r)
		}
		g_dirty_count = 0
		now := (u64(intrinsics.read_cycle_counter()) - d.clock_start) * 1000 / d.clock_khz
		sys.event_wait(window.WAKE, (now / 1_000_000 + 1) * 1_000_000)
	}
}

the_window :: proc "contextless" (w: int) -> ^window.Window {
	return (^window.Window)(uintptr(d) + uintptr(d.windows_at) + uintptr(w) * uintptr(d.window_bytes))
}

// Gives new windows a tile and takes back those of closed ones.
windows_follow :: proc "contextless" () {
	for w in 0 ..< window.WINDOWS {
		open := bool(intrinsics.volatile_load(&d.open[w]))
		if open && g_leaf[w] == 0 {
			tile_add(w, g_space)
			arrange()
		} else if !open && g_leaf[w] != 0 {
			tile_remove(w)
			arrange()
		}
	}
}

dirty_add :: proc "contextless" (r: Rect) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	if g_dirty_count == len(g_dirty) {
		g_dirty_count = 0
		dirty_add(g_screen)
		return
	}
	g_dirty[g_dirty_count] = r
	g_dirty_count += 1
}

// -- Keys and the mouse. HID Usage Tables 1.7, 10 --

KEY_F         :: 0x09
KEY_Q         :: 0x14
KEY_1         :: 0x1E
KEY_RIGHT     :: 0x4F // then left, down and up
KEY_MODIFIERS :: 0xE0 // control, shift, alt and GUI, first left, then right
SHIFT :: u8(0x22)
ALT   :: u8(0x44)
SUPER :: u8(0x88)

handle :: proc "contextless" (event: window.Event) {
	event := event
	switch event.kind {
	case .Key:
		if event.code >= KEY_MODIFIERS && event.code < KEY_MODIFIERS + 8 {
			bit := u8(1) << (event.code - KEY_MODIFIERS)
			g_modifiers = g_modifiers | bit if event.down else g_modifiers &~ bit
		} else if event.down && ours(event.code) {
			return
		}
		send(focused(), event)
	case .Motion:
		was := g_pointer
		g_pointer = {clamp(was.x + int(event.x), 0, g_screen.w - 1), clamp(was.y + int(event.y), 0, g_screen.h - 1)}
		dirty_add(pointer_rect(was))
		dirty_add(pointer_rect(g_pointer))
		if w := window_at(g_pointer); w >= 0 && w != focused() && g_held == 0 {
			focus(w)
		}
		send_pointer(event)
	case .Button:
		g_held = max(g_held + (1 if event.down else -1), 0)
		send_pointer(event)
	case .Wheel:
		send_pointer(event)
	case .None, .Blur, .Close:
	}
}

// Does what a key with Super stands for. Alt works as well, in case the host keeps Super, but not
// for the letters that readline uses with it.
ours :: proc "contextless" (key: u8) -> bool {
	shift := g_modifiers & SHIFT != 0
	letter := key == KEY_F || key == KEY_Q
	if g_modifiers & SUPER == 0 && (g_modifiers & ALT == 0 || (letter && !shift)) {
		return false
	}
	w := focused()
	switch key {
	case KEY_RIGHT ..= KEY_RIGHT + 3:
		@(static, rodata) directions := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
		if to := neighbor(w, directions[key - KEY_RIGHT]); to >= 0 {
			if shift {
				tiles_swap(w, to)
				arrange()
			} else {
				focus(to)
			}
		}
	case KEY_1 ..< KEY_1 + SPACES:
		space := int(key - KEY_1)
		if shift && w >= 0 && space != g_space {
			tile_remove(w)
			tile_add(w, space)
		} else if !shift {
			space_show(space)
		}
		arrange()
	case KEY_F:
		g_full[g_space] = !g_full[g_space]
		arrange()
	case KEY_Q:
		if w >= 0 && shift && g_modifiers & SUPER != 0 {
			d.end[w] = true
			sys.event_raise(window.KERNEL)
		} else {
			send(w, {kind = .Close})
		}
	case:
		return false
	}
	return true
}

send :: proc "contextless" (w: int, event: window.Event) {
	if w >= 0 {
		window.push(&the_window(w).events, event)
		sys.event_raise(sys.Handle(window.ASK + w))
	}
}

// Mouse events go to the focused window if the pointer is in it, or was when a button went down.
send_pointer :: proc "contextless" (event: window.Event) {
	event := event
	w := focused()
	if w < 0 || (g_held == 0 && event.kind != .Button && window_at(g_pointer) != w) {
		return
	}
	if event.kind != .Wheel {
		event.x, event.y = i16(g_pointer.x - g_rect[w].x), i16(g_pointer.y - g_rect[w].y)
	}
	send(w, event)
}

// Moves the keys to another window, which gets those modifiers that are down.
focus :: proc "contextless" (w: int) {
	focus_leave()
	g_focus[g_space] = w
	focus_enter()
	arrange()
}

space_show :: proc "contextless" (space: int) {
	focus_leave()
	g_space = space
	focus_enter()
}

focus_leave :: proc "contextless" () {
	send(focused(), {kind = .Blur})
}

focus_enter :: proc "contextless" () {
	for i in u8(0) ..< 8 {
		if g_modifiers & (1 << i) != 0 {
			send(focused(), {kind = .Key, code = KEY_MODIFIERS + i, down = true})
		}
	}
}
