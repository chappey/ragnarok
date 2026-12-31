package wm

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

// Alt+Tab: small pictures of the windows of the workspace, the last used first. Letting go of Alt goes to the marked
// one. It is a menu of its own kind. [doc:services/05-wm#5] (5.19)

SWITCH_COLUMNS :: 24 // our choice: characters below each picture

g_switch: [WINDOWS]int // windows
g_switch_count: int // that have room
g_switch_at: int
g_switch_across: int // in a row

// Opens it at the window before this one, or goes on.
switcher_step :: proc "contextless" (back: bool) {
	if g_menu != .Switch {
		menu_close()
		snip_end()
		switcher_open()
	}
	if g_switch_count > 0 {
		g_switch_at = (g_switch_at + (g_switch_count - 1 if back else 1)) % g_switch_count
	}
	switcher_draw()
}

@(private = "file")
card_size :: proc "contextless" () -> [2]int {
	width := SWITCH_COLUMNS * g_text.width
	return {width + 2 * theme.PADDING, width * 5 / 8 + g_text.height + 3 * theme.PADDING}
}

@(private = "file")
switcher_open :: proc "contextless" () {
	g_switch_count, g_switch_at = 0, 0
	for w, i in g_windows {
		if w.shared == nil || i == g_overlay || g_where[i] != g_workspace {
			continue
		}
		at := g_switch_count
		for at > 0 && g_used[g_switch[at - 1]] < g_used[i] {
			g_switch[at] = g_switch[at - 1]
			at -= 1
		}
		g_switch[at] = i
		g_switch_count += 1
	}
	card, pad, on := card_size(), 2 * theme.PADDING, monitor_rect()
	g_switch_across = clamp((on.w - 4 * pad) / card.x, 1, max(g_switch_count, 1))
	down := min((g_switch_count + g_switch_across - 1) / g_switch_across, max((on.h - 4 * pad) / card.y, 1))
	g_switch_count = min(g_switch_count, down * g_switch_across)
	w, h := g_switch_across * card.x + 2 * pad, max(down, 1) * card.y + 2 * pad
	focus_leave()
	g_menu, g_menu_shown = .Switch, max(u64)
	g_menu_rect = {on.x + (on.w - w) / 2, on.y + (on.h - h) / 2, w, h}
	if !ipc.buffer_try(&g_menu_buffer, w * h) { // the keys go from one to the next all the same
		g_menu_rect = {}
	}
	g_menu_ui = {pointer = g_pointer - {g_menu_rect.x, g_menu_rect.y}}
}

switcher_choose :: proc "contextless" () {
	chosen := g_switch[g_switch_at] if g_switch_count > 0 else -1
	menu_close()
	if chosen >= 0 && g_windows[chosen].shared != nil {
		focus_go(chosen)
	}
}

// Returns whether one was clicked.
switcher_draw :: proc "contextless" () -> (chosen: bool) {
	c := &g_menu_ui
	ui.begin(c, draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h), &g_text)
	defer ui.end(c)
	all := c.surface.clip
	card_draw(c.surface, all)
	area := draw.inset(all, 2 * theme.PADDING)
	if g_switch_count == 0 {
		ui.label(c, area, "No windows", theme.MUTED_HI, .Center)
	}
	card := card_size()
	for w, i in g_switch[:g_switch_count] {
		if g_windows[w].shared == nil { // it has ended meanwhile
			continue
		}
		r := Rect{area.x + i % g_switch_across * card.x, area.y + i / g_switch_across * card.y, card.x, card.y}
		if ui.clicked(c, r) {
			g_switch_at, chosen = i, true
		}
		if i == g_switch_at {
			draw.rounded_rect(c.surface, r, theme.RADIUS, theme.ACCENT)
		}
		r = draw.inset(r, theme.PADDING)
		line := r
		line.y, line.h = r.y + r.h - g_text.height, g_text.height
		r.h -= g_text.height + theme.PADDING
		if from := window_picture(w); from.clip.w > 0 && from.clip.h > 0 {
			size := [2]int{r.w, from.clip.h * r.w / from.clip.w}
			if size.y > r.h {
				size = {from.clip.w * r.h / from.clip.h, r.h}
			}
			draw.stretch(c.surface, {r.x + (r.w - size.x) / 2, r.y + (r.h - size.y) / 2, size.x, size.y}, from, from.clip)
		}
		t := g_windows[w].shared
		title := t.title
		ascii_keep(title[:])
		ui.label(c, line, string(title[:min(int(t.title_count), len(title))]), theme.ON_ACCENT if i == g_switch_at else theme.FG, .Center)
	}
	card_dirty(g_menu_rect)
	return
}
