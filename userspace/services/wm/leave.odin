package wm

import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The way to a restart or to switching off: every window is asked to close, as by Super+C, and the machine goes on once none
is left. After a while a card lists those that stay, and the user decides. No program can stop that.
[doc:services/05-wm#5] (5.29)
*/

LEAVE_US :: u64(3_000_000) // our choice: before windows that stay are listed

g_leave: struct {
	op:       ipc.Init_Op, // None: nobody leaves
	sent:     bool, // no window is left, or the user does not wait for them
	until_us: u64, // when the list comes
	count:    int, // of the windows that stay
	rows:     int, // the most there were in the list: the card does not shrink below the pointer
	open:     [WINDOWS]u32, // their numbers
}

leave_begin :: proc "contextless" (op: ipc.Init_Op) {
	if g_leave.op != .None {
		return
	}
	if g_lock.on { // nobody could go back, or see what stays open
		tell("", "The screen was locked, so the machine did not stop", true)
		return
	}
	menu_close()
	snip_end()
	if g_carry.from != 0 {
		carry_end(false)
	}
	drag_end(drops = false)
	for &w in g_windows {
		w.asked = false
	}
	g_leave = {op = op, until_us = ipc.now_us() + LEAVE_US}
	menu_show(.Leave)
}

leave_look :: proc "contextless" (now: u64) {
	l := &g_leave
	if l.op == .None || l.sent {
		return
	}
	open: [WINDOWS]u32
	count := 0
	for &w in g_windows {
		if w.shared == nil {
			continue
		}
		if !w.asked && ipc.event_push(&w.shared.events, {kind = .Close}) { // one that does not read is asked again
			w.asked = true
			sys.event_raise(w.peer)
		}
		open[count] = w.id
		count += 1
	}
	if count == 0 {
		leave_send()
		return
	}
	listed := l.until_us != 0 && now >= l.until_us
	if listed {
		l.until_us = 0
	}
	if l.until_us == 0 {
		l.rows = max(l.rows, min(count, MENU_ROWS / 2))
	}
	if listed || open != l.open {
		l.open, l.count = open, count
		g_menu_list.count = count
		if l.until_us == 0 {
			leave_draw()
		}
	}
}

@(private = "file")
leave_send :: proc "contextless" () {
	g_leave.sent = true
	request_add({op = g_leave.op})
	leave_draw()
}

leave_key :: proc "contextless" (key: keys.Key) {
	switch {
	case g_leave.sent: // too late
	case key == '\n':
		if g_leave.until_us == 0 {
			leave_return()
		}
	case ui.dialog_key(key) == .Yes: leave_send()
	case ui.dialog_key(key) == .No:  menu_close()
	case ui.list_key(&g_menu_list, key): leave_draw()
	}
}

// Back, and to the window that was picked.
leave_return :: proc "contextless" () {
	id := g_leave.open[g_menu_list.picked] if g_menu_list.picked < g_leave.count else 0
	menu_close()
	window_go(id)
}

// Returns whether a window was clicked.
leave_draw :: proc "contextless" () -> bool {
	l, c := &g_leave, &g_menu_ui
	lists := l.until_us == 0 && !l.sent
	line := g_text.height + theme.GAP_IN
	room, on := area(g_workspace_under), monitor_rect()
	rows := l.rows if lists else 0
	h := min((3 + rows) * line + theme.GAP_IN + 6 * theme.PADDING, room.h)
	r := Rect{on.x + (on.w - menu_width()) / 2, max(on.y + (on.h - h) / 2, room.y), menu_width(), h}
	if r != g_menu_rect {
		card_dirty(g_menu_rect)
		g_menu_rect = r
		g_menu_ui.pointer = g_pointer - {r.x, r.y}
	}
	ipc.buffer_fit(&g_menu_buffer, r.w * r.h)
	ui.begin(c, draw.surface(g_menu_buffer.pixels, r.w, r.w, r.h), &g_text)
	card_draw(c.surface, c.surface.clip)
	inside := draw.inset(c.surface.clip, 2 * theme.PADDING)
	restarts := l.op == .Reboot
	ui.label(c, ui.line_take(c, &inside), "Restart" if restarts else "Power off", theme.ACCENT)
	about := "Every window is closing.."
	if l.sent {
		about = "The machine restarts" if restarts else "The machine switches off"
	} else if lists {
		about = "These stay open, and may have changes that are not saved:"
	}
	ui.label(c, ui.line_take(c, &inside), about, theme.WARN if lists else theme.FG_HI)
	click: ui.Click
	if !l.sent {
		buttons := draw.split_bottom(&inside, line)
		draw.split_bottom(&inside, theme.PADDING)
		back := draw.split_left(&buttons, (buttons.w - theme.GAP_OUT) / 2)
		draw.split_left(&buttons, theme.GAP_OUT)
		for button in ([2]Rect{back, buttons}) {
			draw.rounded_box(c.surface, button, theme.RADIUS, 1, theme.BG, theme.BORDER)
		}
		if ui.button(c, back, "Go back (n)") {
			ui.end(c)
			menu_close()
			return false
		}
		if ui.button(c, buttons, "Restart anyway (y)" if restarts else "Power off anyway (y)", color = theme.ERR) {
			ui.end(c)
			leave_send()
			return false
		}
	}
	if lists {
		inside.x, inside.w = inside.x - theme.PADDING, inside.w + 2 * theme.PADDING
		shown: ui.Rows
		shown, click = ui.list(c, inside, &g_menu_list)
		for row, i in ui.list_row(&shown) {
			ui.label(c, row, leave_line(l.open[i]), theme.ON_ACCENT if i == g_menu_list.picked else theme.FG_HI)
		}
	}
	ui.end(c)
	card_dirty(g_menu_rect)
	return click != .None
}

// The program, and what its window says of itself.
@(private = "file")
leave_line :: proc "contextless" (id: u32) -> string {
	@(static) line: ui.Phrase
	line = {}
	for &w in g_windows {
		if w.shared == nil || w.id != id {
			continue
		}
		title := w.shared.title
		text := title[:min(int(w.shared.title_count), len(title))]
		ascii_keep(text)
		name := ipc.name_text(&w.name)
		ui.phrase_add(&line, name)
		if string(text) != name {
			ui.phrase_add(&line, "  ", string(text))
		}
	}
	return ui.phrase_text(&line)
}
