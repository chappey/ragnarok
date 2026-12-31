package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
Files that the user takes from one window to another. The program that they come from says what they are and what to
write beside the pointer. Whoever they go to gets them from init, and only once the button is up.
[doc:services/05-wm#5] (5.21)
*/

MARK :: 3 // our choice: pixels, around the window that they would go to

g_carry: struct {
	from:        u32, // the window that they come from. 0: there are none
	over:        int, // the window that they would go to, or -1
	text:        [ipc.DRAG_BYTES]u8,
	text_count:  int,
	label:       [48]u8,
	label_count: int,
	rect:        Rect, // of the label
	buffer:      ipc.Buffer,
}

g_drop: struct { // init is asked to
	is_out, sent: bool,
	from, to:     u32,
	at:           [2]int, // on the screen
	text:         [ipc.DRAG_BYTES]u8,
	text_count:   int,
	reads:        bool,
	how:          ipc.Given,
}

// Has init give the files that one window has named to another.
files_send :: proc "contextless" (from, to: u32, what: ^ipc.Drag, reads: bool, how: ipc.Given) {
	d := &g_drop
	d.from, d.to, d.at, d.reads, d.how = from, to, g_pointer, reads, how
	d.text_count = copy(d.text[:], what.text[:min(intrinsics.volatile_load(&what.text_count), ipc.DRAG_BYTES)])
	d.is_out, d.sent = true, false
	request_add({op = .Choose if how == .Chosen else .Drop, id = from})
}

// Takes a new wish of a window to begin. Only of the one where the button is down.
carry_look :: proc "contextless" (w: ^Window, i: int) {
	drags := intrinsics.atomic_load(&w.shared.drags)
	if drags == w.drags {
		return
	}
	w.drags = drags
	if g_lock.on || i != key_window() || g_held == 0 || g_carry.from != 0 || g_drag.window >= 0 || g_menu != .None || g_snip != .Off {
		return
	}
	d, c := &w.shared.drag, &g_carry
	c.text_count = copy(c.text[:], d.text[:min(intrinsics.volatile_load(&d.text_count), ipc.DRAG_BYTES)])
	c.label_count = copy(c.label[:], d.label[:min(intrinsics.volatile_load(&d.label_count), len(d.label))])
	ascii_keep(c.label[:c.label_count])
	c.from, c.over = w.id, -1
	carry_move()
}

carry_target :: proc "contextless" () -> int {
	w := window_at(g_pointer)
	if w < 0 || g_windows[w].shared == nil || g_windows[w].id == g_carry.from || intrinsics.volatile_load(&g_windows[w].shared.accepts) == .None {
		return -1
	}
	return w
}

carry_move :: proc "contextless" () {
	c := &g_carry
	over := carry_target()
	if over != c.over || draw.is_empty(c.rect) {
		for w in ([2]int{c.over, over}) {
			if w >= 0 {
				dirty_add(g_rect[w])
			}
		}
		c.over = over
		carry_paint()
	}
	dirty_add(c.rect)
	c.rect.x = clamp(g_pointer.x + 16, 0, max(g_screen.w - c.rect.w, 0))
	c.rect.y = clamp(g_pointer.y + 16, 0, max(g_screen.h - c.rect.h, 0))
	dirty_add(c.rect)
}

@(private = "file")
carry_paint :: proc "contextless" () {
	c := &g_carry
	dirty_add(c.rect)
	color := theme.OK if c.over >= 0 else theme.MUTED
	w, h := c.label_count * g_text.width + 4 * theme.PADDING, g_text.height + 2 * theme.PADDING
	c.rect.w, c.rect.h = w, h
	if !ipc.buffer_try(&c.buffer, w * h) { // it is dragged without its label
		c.rect.w, c.rect.h = 0, 0
		return
	}
	@(static) u: ui.Context
	ui.begin(&u, draw.surface(c.buffer.pixels, w, w, h), &g_text)
	card_draw(u.surface, u.surface.clip, color)
	ui.label(&u, draw.inset({0, 0, w, h}, theme.PADDING), string(c.label[:c.label_count]), theme.FG_HI, .Center)
	ui.end(&u)
}

carry_draw :: proc "contextless" (to: draw.Surface) {
	c := &g_carry
	if c.from == 0 {
		return
	}
	if c.over >= 0 {
		r := g_rect[c.over]
		for side in ([4]Rect{{r.x, r.y, r.w, MARK}, {r.x, r.y + r.h - MARK, r.w, MARK}, {r.x, r.y, MARK, r.h}, {r.x + r.w - MARK, r.y, MARK, r.h}}) {
			draw.fill(to, side, theme.OK)
		}
	}
	draw.blit(to, c.rect.x, c.rect.y, draw.surface(c.buffer.pixels, c.rect.w, c.rect.w, c.rect.h), {0, 0, c.rect.w, c.rect.h}, theme.RADIUS_HIGH)
}

// The button is up, or the user does not want to go on.
carry_end :: proc "contextless" (drops: bool) {
	c := &g_carry
	if drops {
		if w := carry_target(); w >= 0 && !g_drop.is_out {
			t := &g_windows[w]
			g_drop.from, g_drop.to, g_drop.at = c.from, t.id, g_pointer
			g_drop.text_count = copy(g_drop.text[:], c.text[:c.text_count])
			g_drop.reads = intrinsics.volatile_load(&t.shared.accepts) != .Writes
			g_drop.is_out, g_drop.sent, g_drop.how = true, false, .Dropped
			request_add({op = .Drop, id = c.from})
			focus_go(w)
		}
	}
	if c.over >= 0 {
		dirty_add(g_rect[c.over])
	}
	dirty_add(c.rect)
	c.from, c.over, c.rect = 0, -1, {}
}

// Puts the request together.
drop_ask :: proc "contextless" () {
	d, r := &g_drop, &ipc.g_start.request
	ipc.run_begin({.Read_Only} if d.reads else {})
	r.stages = d.to
	r.text_count = u32(copy(r.text[:], d.text[:d.text_count]))
	d.sent = true
}

// Tells the window once it has them. Its number is in the response, which the next request takes away.
drop_know :: proc "contextless" () {
	d := &g_drop
	if !d.sent || ipc.request_busy() {
		return
	}
	given, error := ipc.g_start.request.id, ipc.g_start.request.error
	d.is_out, d.sent = false, false
	if error != .None {
		name := ""
		for &w in g_windows {
			name = ipc.name_text(&w.name) if w.shared != nil && w.id == d.to else name
		}
		tell(name, "has too many files open for this" if error == .Full else "cannot get these files", true)
	}
	if d.how == .Chosen {
		choice_end(given)
		return
	}
	if given == 0 {
		return
	}
	for &w, i in g_windows {
		if w.shared != nil && w.id == d.to {
			send(i, {kind = .Drop, x = i16(d.at.x - g_rect[i].x), y = i16(d.at.y - g_rect[i].y)})
		}
	}
}
