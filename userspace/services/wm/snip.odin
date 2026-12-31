package wm

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
Choosing a part of the screen with the mouse, for a picture of it (Super+Shift+S) or to record it. Until that ends all
else is darker, and the keys and the mouse go nowhere. compose draws this and screen_draw does not know of it, so it is
never in a picture. [doc:services/05-wm#5] (5.16)
*/

Snip :: enum {
	Off,
	Ready, // until the button goes down
	Pulled,
}

SNIP_AWAY :: 18 // our choice: pixels from the tip of the pointer to the text beside it

g_snip: Snip
g_snip_records: bool // it is for the program that records
g_snip_from: [2]int // where the button went down
g_snip_rect: Rect // what is chosen, empty before that
g_snip_label: Rect

snip_begin :: proc "contextless" (records := false) {
	if g_lock.on {
		if records {
			capture_picked({})
		}
		return
	}
	snip_end()
	hold_end(spent = false)
	focus_leave()
	g_snip_records = records
	g_snip, g_snip_rect = .Ready, {}
	g_snip_label = snip_label_place()
	dirty_add(g_screen)
}

snip_end :: proc "contextless" (chosen := Rect{}) {
	if g_snip != .Off {
		g_snip = .Off
		if g_snip_records {
			g_snip_records = false
			capture_picked(chosen)
		}
		dirty_add(g_screen)
		focus_enter()
	}
}

// The pointer has moved.
snip_move :: proc "contextless" () {
	before := g_snip_rect
	if g_snip == .Pulled {
		a, b := g_snip_from, g_pointer
		g_snip_rect = {min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x) + 1, abs(a.y - b.y) + 1}
		// With the border, which is outside.
		x, y := min(before.x, g_snip_rect.x), min(before.y, g_snip_rect.y)
		right := max(before.x + before.w, g_snip_rect.x + g_snip_rect.w)
		bottom := max(before.y + before.h, g_snip_rect.y + g_snip_rect.h)
		dirty_add(draw.inset({x, y, right - x, bottom - y}, -1))
	}
	dirty_add(g_snip_label)
	g_snip_label = snip_label_place()
	dirty_add(g_snip_label)
}

snip_button :: proc "contextless" (event: ipc.Event) {
	switch {
	case event.code != 1:
		if event.down {
			snip_end()
		}
	case event.down:
		g_snip, g_snip_from, g_snip_rect = .Pulled, g_pointer, {g_pointer.x, g_pointer.y, 1, 1}
		snip_move()
	case g_snip == .Pulled:
		chosen, records := g_snip_rect, g_snip_records
		if g_snip_from.x == g_pointer.x || g_snip_from.y == g_pointer.y { // it was a click
			chosen = {}
		}
		snip_end(chosen)
		if !records && !draw.is_empty(chosen) {
			request_add({op = .App, id = u32(ipc.App.Screenshot), part = chosen})
		}
	}
}

snip_text :: proc "contextless" () -> (text: ui.Phrase) {
	if g_snip == .Ready {
		ui.phrase_add(&text, "Drag over a part, Esc cancels")
		return
	}
	ui.phrase_number(&text, u64(g_snip_rect.w))
	ui.phrase_add(&text, " x ")
	ui.phrase_number(&text, u64(g_snip_rect.h))
	return
}

// Right below the pointer, or on the other side of it where there is no room.
snip_label_place :: proc "contextless" () -> Rect {
	text := snip_text()
	r := Rect{g_pointer.x + SNIP_AWAY, g_pointer.y + SNIP_AWAY, text.count * g_text.width + 2 * theme.PADDING, g_text.height + 2 * theme.GAP_IN}
	on := g_monitors[monitor_at(g_pointer)].rect
	if r.x + r.w > on.x + on.w {
		r.x = max(g_pointer.x - SNIP_AWAY - r.w, on.x)
	}
	if r.y + r.h > on.y + on.h {
		r.y = max(g_pointer.y - SNIP_AWAY - r.h, on.y)
	}
	return r
}

// Over what screen_draw has left in one row.
snip_draw :: proc "contextless" (to: draw.Surface) {
	if g_snip == .Off {
		return
	}
	y, chosen := to.clip.y, g_snip_rect
	for x in to.clip.x ..< to.clip.x + to.clip.w {
		if !draw.contains(chosen, {x, y}) {
			pixel := &to.pixels[y * to.pitch + x]
			pixel^ = pixel^ >> 1 & 0x7F7F7F
		}
	}
	if !draw.is_empty(chosen) {
		draw.stroke(to, draw.inset(chosen, -1), 1, theme.ACCENT)
	}
	if !draw.is_empty(draw.intersect(g_snip_label, to.clip)) {
		draw.fill(to, g_snip_label, theme.SURFACE)
		text := snip_text()
		for c, i in ui.phrase_text(&text) {
			at := g_snip_label.x + theme.PADDING + i * g_text.width
			font.ink_put(&g_text, to, at, g_snip_label.y + theme.GAP_IN, c, theme.FG_HI, theme.SURFACE)
		}
	}
}
