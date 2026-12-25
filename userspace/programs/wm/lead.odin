package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

/*
A program leads the user to something that it cannot open itself: a place on a disk, which `files` shows, or an address of
the web. What stands in an address reaches whoever it names, so a program without the network could send what it knows
that way. Therefore the user sees all of it, and who asks, before `browse` gets it. Services 5.31, Security 3.35
*/

LEAD_US :: u64(400_000) // our choice, as in `files`: no key may have come for so long before one counts as an answer

g_lead: struct {
	asker:   u32, // a window
	name:    ipc.Name, // of its program, from init
	from_us: u64, // when the card came, or the last key that did not count
	text:    [ipc.LEAD_BYTES]u8, // our copy, so that it cannot change while the user looks
	count:   int,
}

lead_look :: proc "contextless" (w: ^Window) {
	leads := intrinsics.atomic_load(&w.shared.leads)
	if leads == w.leads {
		return
	}
	w.leads = leads
	if !w.touched || ipc.now_us() - w.touched_us > CHOICE_US || !choice_is_above(w.id) || g_choice.step != .None {
		return
	}
	for r in g_requests[:g_request_count] {
		if r.op == .App && raw_data(r.about) == &g_lead.text[0] { // the one before has not gone out
			return
		}
	}
	w.touched = false
	l := &g_lead
	l.asker, l.name = w.id, w.name
	l.count = min(int(intrinsics.volatile_load(&w.shared.lead.count)), len(l.text))
	l.text = intrinsics.volatile_load(&w.shared.lead.text)
	text := string(l.text[:l.count])
	switch intrinsics.volatile_load(&w.shared.lead.kind) {
	case .Address:
		if _, ok := ipc.address_read(text); ok {
			l.from_us = ipc.now_us()
			menu_show(.Lead)
		}
	case .Place:
		for c in l.text[:l.count] {
			if c < ' ' { // it is one word of two, which end with a 0
				return
			}
		}
		if l.count > 0 {
			request_add({op = .App, id = u32(ipc.App.Files), about = text})
		}
	}
}

// Nobody is asked for a program that is gone.
lead_follow :: proc "contextless" () {
	if g_menu != .Lead {
		return
	}
	for w in g_windows {
		if w.shared != nil && w.id == g_lead.asker {
			return
		}
	}
	menu_close()
}

lead_key :: proc "contextless" (key: keys.Key) {
	if now := ipc.now_us(); now - g_lead.from_us < LEAD_US && key != keys.ESCAPE { // it was meant for the program
		g_lead.from_us = now
		return
	}
	#partial switch ui.dialog_key(key) {
	case .Yes: lead_open()
	case .No:  menu_close()
	}
}

@(private = "file")
lead_open :: proc "contextless" () {
	if ipc.now_us() - g_lead.from_us < LEAD_US {
		return
	}
	if columns, room := lead_size(); lead_rows(columns) > room {
		return
	}
	menu_close()
	request_add({op = .App, id = u32(ipc.App.Browse), about = string(g_lead.text[:g_lead.count])})
}

// The characters of a row, and the rows for the address that the screen has room for.
@(private = "file")
lead_size :: proc "contextless" () -> (columns, room: int) {
	line := g_text.height + theme.GAP_IN
	free := area(g_workspace_under).h - 4 * line - 8 * theme.PADDING
	return max((menu_width() - 4 * theme.PADDING) / g_text.width, 1), max(free / line, 0)
}

@(private = "file")
lead_rows :: proc "contextless" (columns: int) -> int {
	return (g_lead.count + columns - 1) / columns
}

lead_draw :: proc "contextless" () {
	l, c := &g_lead, &g_menu_ui
	line := g_text.height + theme.GAP_IN
	room, on := area(g_workspace_under), monitor_rect()
	columns, most := lead_size()
	rows := lead_rows(columns)
	fits := rows <= most
	h := min((4 + (rows if fits else 1)) * line + 8 * theme.PADDING, room.h)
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
	head := ui.line_take(c, &inside)
	ui.label_next(c, &head, ipc.name_text(&l.name), theme.ACCENT)
	ui.label(c, head, " wants to open an address", theme.FG_HI)
	ui.label(c, ui.line_take(c, &inside), "That site gets all that stands in it:", theme.MUTED_HI)
	draw.split_top(&inside, theme.PADDING)
	text := string(l.text[:l.count])
	host, _ := ipc.address_read(text)
	from := int(uintptr(raw_data(host)) - uintptr(raw_data(text)))
	to := from + len(host)
	if fits {
		for at := 0; at < len(text); at += columns {
			end, row := min(at + columns, len(text)), ui.line_take(c, &inside)
			first, last := clamp(from, at, end), clamp(to, at, end)
			ui.label_next(c, &row, text[at:first], theme.FG)
			ui.label_next(c, &row, text[first:last], theme.WARN) // where it goes to
			ui.label_next(c, &row, text[last:end], theme.FG)
		}
	} else {
		ui.label(c, ui.line_take(c, &inside), "It has no room on this screen, so it stays closed", theme.WARN)
	}
	buttons := draw.split_bottom(&inside, line)
	back := draw.split_left(&buttons, (buttons.w - theme.GAP_OUT) / 2)
	draw.split_left(&buttons, theme.GAP_OUT)
	draw.rounded_box(c.surface, back, theme.RADIUS, 1, theme.BG, theme.BORDER)
	leaves := ui.button(c, back, "Cancel (n)")
	opens := false
	if fits {
		draw.rounded_box(c.surface, buttons, theme.RADIUS, 1, theme.BG, theme.BORDER)
		opens = ui.button(c, buttons, "Open in browse (y)")
	}
	ui.end(c)
	card_dirty(g_menu_rect)
	if leaves {
		menu_close()
	} else if opens {
		lead_open()
	}
}