package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:sys"
import "lib:theme"
import "lib:ui"

/*
The wireless networks, below the icon for the network: which there are, and joining one. The network service does all of
it. We only ask what is, and pass on what the user wants. Services 4.18, 5.25
*/

WIFI_ROWS       :: 10 // our choice
WIFI_OPEN_US    :: u64(500_000) // our choice: how often to ask how it is, while somebody looks,
WIFI_CLOSED_US  :: u64(5_000_000) // and otherwise
PASSPHRASE_MOST :: 64

g_air: struct {
	channel: ^ipc.Net_Channel, // nil: there is no network card
	peer:    sys.Handle,
	info:    ipc.Wifi,
	next_us: u64,
	asking:  ipc.Net_Op,
	wish:    ipc.Net_Op, // to ask next
	text:    [32 + 1 + PASSPHRASE_MOST]u8, // for it
	count:   int,
	// The network whose passphrase is being typed; no name: none
	chosen:  ipc.Wifi_Network,
	field:   ui.Field,
	reads:   bool, // the user wants to see it
}

wifi_connect :: proc "contextless" (m: ^ipc.Message) {
	g_air.channel, g_air.peer = ipc.connect(ipc.Net_Channel, m), m.peer
}

// Takes the last answer, and asks again when it is time to. It never waits.
wifi_look :: proc "contextless" (now: u64) {
	a := &g_air
	c := a.channel
	if c == nil {
		return
	}
	if a.asking != .None {
		if intrinsics.atomic_load(&c.turn) != .Responded {
			return
		}
		if a.asking == .Wifi && c.response == .End {
			info := (^ipc.Wifi)(&c.data)^
			info.count = min(info.count, ipc.WIFI_NETWORKS_MOST)
			for &n in info.networks {
				n.name_count = min(n.name_count, len(n.name))
			}
			info.current.name_count = min(info.current.name_count, len(info.current.name))
			info.problem_count = min(info.problem_count, len(info.problem))
			is_new := info != a.info
			a.info = info
			if is_new && g_menu == .Wifi {
				g_menu_list.count = int(info.count)
				g_menu_list.picked = clamp(g_menu_list.picked, 0, max(int(info.count) - 1, 0))
				menu_draw()
			}
		}
		c.turn, a.asking = .Idle, .None
	}
	op := a.wish
	if op == .None {
		if now < a.next_us {
			return
		}
		op = .Wifi
		a.next_us = now + (WIFI_OPEN_US if g_menu == .Wifi else WIFI_CLOSED_US)
	} else {
		a.wish, a.next_us = .None, 0
		c.text_count = u32(copy(c.text[:], a.text[:a.count]))
		intrinsics.mem_zero_volatile(&a.text, len(a.text))
	}
	a.asking, c.op = op, op
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(a.peer)
}

wifi_wish :: proc "contextless" (op: ipc.Net_Op, name := "", passphrase := "") {
	a := &g_air
	a.wish = op
	a.count = copy(a.text[:32], name)
	a.text[a.count] = 0
	a.count += 1
	a.count += copy(a.text[a.count:], passphrase)
	wifi_look(ipc.now_us())
}

// How many arcs the icon has in color; -1: this machine has no wireless card in use.
wifi_arcs :: proc "contextless" () -> int {
	#partial switch g_air.info.state {
	case .None:      return -1
	case .Connected: return arcs_of(g_air.info.current.signal)
	}
	return 0
}

@(private = "file")
arcs_of :: proc "contextless" (signal: i8) -> int { // our choice
	return 3 if signal >= -60 else 2 if signal >= -72 else 1
}

wifi_icon_draw :: proc "contextless" (to: draw.Surface, x, y, size, arcs: int, color, rest: u32) {
	icon_draw(to, .Air_Dot, x, y, size, color, filled = true)
	for icon, i in ([3]Icon{.Air_Low, .Air_Middle, .Air_High}) {
		icon_draw(to, icon, x, y, size, color if i < arcs else rest)
	}
}

wifi_show :: proc "contextless" () {
	menu_show(.Wifi)
	g_air.chosen = {}
	g_air.field = {}
	wifi_wish(.Wifi_Scan)
}

wifi_key :: proc "contextless" (key: keys.Key) {
	a := &g_air
	if a.chosen.name_count > 0 {
		switch key {
		case keys.ESCAPE: passphrase_forget()
		case '\n':        passphrase_give()
		case '\t':        a.reads = !a.reads
		case:             ui.field_key(&a.field, key)
		}
		menu_draw()
		return
	}
	switch key {
	case keys.ESCAPE, 'q':
		menu_close()
		return
	case '\n': network_choose(g_menu_list.picked)
	case 'r':  wifi_wish(.Wifi_Scan)
	case 'd':  wifi_wish(.Wifi_Leave)
	case:      ui.list_key(&g_menu_list, key)
	}
	menu_draw()
}

@(private = "file")
passphrase_forget :: proc "contextless" () {
	intrinsics.mem_zero_volatile(&g_air.field, size_of(ui.Field))
	g_air.chosen, g_air.reads = {}, false
}

@(private = "file")
passphrase_give :: proc "contextless" () {
	a := &g_air
	if a.field.count < 8 || a.field.count > PASSPHRASE_MOST { // IEEE Std 802.11-2020, Annex J.4
		return
	}
	wifi_wish(.Wifi_Join, string(a.chosen.name[:a.chosen.name_count]), ui.field_text(&a.field))
	passphrase_forget()
}

@(private = "file")
network_choose :: proc "contextless" (index: int) {
	a := &g_air
	if index < 0 || index >= int(a.info.count) {
		return
	}
	n := &a.info.networks[index]
	switch n.security {
	case .Open:  wifi_wish(.Wifi_Join, string(n.name[:n.name_count]))
	case .Wpa2:  a.chosen = n^
	case .Other:
	}
}

wifi_draw :: proc "contextless" () {
	c, a := &g_menu_ui, &g_air
	ui.begin(c, draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h), &g_text)
	defer ui.end(c)
	area := c.surface.clip
	card_draw(c.surface, area)
	area = draw.inset(area, 2 * theme.PADDING)
	head := ui.line_take(c, &area)
	is_ready := a.info.state >= .Idle
	if is_ready && a.chosen.name_count == 0 {
		if ui.button(c, draw.split_right(&head, ui.columns(c, 8)), "Look r", on = bool(a.info.is_scanning)) {
			wifi_wish(.Wifi_Scan)
		}
		if a.info.state > .Idle {
			draw.split_right(&head, theme.GAP_IN)
			if ui.button(c, draw.split_right(&head, ui.columns(c, 14)), "Disconnect d") {
				wifi_wish(.Wifi_Leave)
			}
		}
	}
	ui.label(c, head, "Wi-Fi", theme.ACCENT)

	text: ui.Phrase
	name := a.info.current
	ascii_keep(name.name[:name.name_count])
	color := theme.MUTED_HI
	switch a.info.state {
	case .None:        ui.phrase_add(&text, "There is no wireless card in use")
	case .Starting:    ui.phrase_add(&text, "The card is still starting")
	case .No_Firmware: ui.phrase_add(&text, "The card needs its firmware, which is not on this disk")
	case .Blocked:     ui.phrase_add(&text, "The radio is switched off")
	case .Failed:      ui.phrase_add(&text, "The card does not work")
	case .Idle:        ui.phrase_add(&text, "Not connected")
	case .Connecting:  ui.phrase_add(&text, "Connecting to ", string(name.name[:name.name_count]))
	case .Connected:
		address := ipc.name_text(&ipc.g_start.net_status)
		ui.phrase_add(&text, string(name.name[:name.name_count]), "  ", address if address != "" else "waiting for an address")
		color = theme.FG_HI
	}
	ui.label(c, ui.line_take(c, &area), ui.phrase_text(&text), color)
	if a.info.problem_count > 0 && a.info.state != .Connected {
		ui.label(c, ui.line_take(c, &area), string(a.info.problem[:a.info.problem_count]), theme.ERR)
	}
	draw.split_top(&area, theme.GAP_OUT)
	if a.chosen.name_count > 0 {
		passphrase_draw(c, &area)
	} else if is_ready {
		networks_draw(c, area)
	}
	card_dirty(g_menu_rect)
}

@(private = "file")
passphrase_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect) {
	a := &g_air
	text: ui.Phrase
	name := a.chosen
	ascii_keep(name.name[:name.name_count])
	ui.phrase_add(&text, "Passphrase of ", string(name.name[:name.name_count]))
	ui.label(c, ui.line_take(c, area), ui.phrase_text(&text), theme.FG_HI)
	shown := a.field
	if !a.reads {
		for &b in shown.bytes[:shown.count] {
			b = '*'
		}
	}
	line := draw.split_top(area, ui.line_height(c) + theme.GAP_OUT)
	draw.rounded_rect(c.surface, line, theme.RADIUS, theme.BG)
	ui.text_input(c, {line.x + theme.PADDING, line.y, line.w - 2 * theme.PADDING, line.h}, "", &shown)
	draw.split_top(area, theme.GAP_OUT)
	row := ui.line_take(c, area)
	if ui.button(c, draw.split_left(&row, ui.columns(c, 11)), "Connect", on = a.field.count >= 8 && a.field.count <= PASSPHRASE_MOST) {
		passphrase_give()
	}
	draw.split_left(&row, theme.GAP_IN)
	if ui.button(c, draw.split_left(&row, ui.columns(c, 10)), "Cancel") {
		passphrase_forget()
	}
	draw.split_left(&row, theme.GAP_IN)
	if ui.button(c, draw.split_left(&row, ui.columns(c, 10)), "Show", on = a.reads) {
		a.reads = !a.reads
	}
}

@(private = "file")
networks_draw :: proc "contextless" (c: ^ui.Context, area: Rect) {
	a := &g_air
	if a.info.count == 0 {
		ui.label(c, area, "Looking" if a.info.is_scanning else "Nothing is near", theme.MUTED_HI)
		return
	}
	size, gap := icon_size(), g_text.width
	rows, click := ui.list(c, {area.x - theme.PADDING, area.y, area.w + 2 * theme.PADDING, area.h}, &g_menu_list)
	for row, i in ui.list_row(&rows) {
		n := a.info.networks[i]
		ascii_keep(n.name[:n.name_count])
		is_picked := i == g_menu_list.picked
		is_ours := a.info.state == .Connected && n.name == a.info.current.name
		color := theme.ON_ACCENT if is_picked else theme.MUTED if n.security == .Other else theme.FG_HI
		r := row
		wifi_icon_draw(c.surface, r.x, r.y + (r.h - size) / 2, size, arcs_of(n.signal), color, theme.LINE)
		draw.split_left(&r, size + gap)
		if n.security != .Open {
			at := draw.split_right(&r, size + gap)
			icon_draw(c.surface, .Lock, at.x, at.y + (at.h - size) / 2, size, color)
		}
		if is_ours || n.security == .Other {
			word := "connected" if is_ours else "not possible here"
			ui.label(c, draw.split_right(&r, ui.columns(c, len(word) + 1)), word, color)
		}
		ui.label(c, r, string(n.name[:n.name_count]), color)
	}
	if click != .None {
		network_choose(g_menu_list.picked)
	}
}