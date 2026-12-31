package wm

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:net/wifi/typed"
import "lib:sys"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The wireless networks, below the icon for the network: which there are, and joining one. The network service does all of
it. We only ask what is, and pass on what the user wants. [doc:services/04-net#4] (4.18), [doc:services/05-wm#5] (5.25)
*/

WIFI_ROWS       :: 10 // our choice
WIFI_OPEN_US    :: u64(500_000) // our choice: how often to ask how it is, while somebody looks,
WIFI_CLOSED_US  :: u64(5_000_000) // and otherwise

g_air: struct {
	channel: ^ipc.Net_Channel, // nil: there is no network card
	peer:    sys.Handle,
	info:    ipc.Wifi,
	next_us: u64,
	asking:  ipc.Net_Op,
	wish:    ipc.Net_Op, // to ask next
	text:    [typed.NAME_MOST + 1 + typed.PASSPHRASE_MOST]u8, // for it
	count:   int,
	known:   ipc.Wifi_Network, // whose passphrase the service has
	// What is being typed: the name of a network, or the passphrase of the chosen one
	typing:  enum {Nothing, Name, Passphrase},
	chosen:  ipc.Wifi_Network,
	is_new:  bool, // nobody has heard of the chosen one, so it may be open
	field:   ui.Field,
	reads:   bool, // the user wants to see it
	wrong:   string, // with what was typed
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
			// Without a disk network_join has said so already
			if info.save_error != .None && info.save_error != a.info.save_error && g_settings_file.channel != nil {
				text: [ipc.NAME_BYTES_MOST]u8
				tell("Wi-Fi", fmt.bprintf(text[:], "%s%s", typed.NOT_SAVED, ipc.fs_error_text(info.save_error)), true)
			}
			a.info = info
			if info.current.name_count > 0 {
				a.known = info.current
			}
			if is_new && g_menu == .Wifi {
				g_menu_list.count = int(info.count)
				g_menu_list.picked = clamp(g_menu_list.picked, 0, max(int(info.count) - 1, 0))
				menu_draw()
			}
		} else if a.asking == .Wifi_Join && c.response == .Failed {
			tell("Wi-Fi", string(c.data[:min(c.data_count, len(a.info.problem))]), true)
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
	a.count = copy(a.text[:typed.NAME_MOST], name)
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
	typing_end()
	menu_show(.Wifi)
	wifi_wish(.Wifi_Scan)
}

// The networks, or what there is to know about a cable.
network_show :: proc "contextless" () {
	if g_air.info.state == .None {
		request_add({op = .App, id = u32(ipc.App.Settings), about = ipc.SETTINGS_NETWORK})
	} else {
		wifi_show()
	}
}

// All that it takes for this machine to be driven by another one. [doc:services/40-settings#40] (40.8)
setup_show :: proc "contextless" () {
	request_add({op = .App, id = u32(ipc.App.Settings), about = ipc.SETTINGS_NETWORK})
	if g_air.info.state != .None && g_air.info.state != .Connected {
		wifi_show()
	}
}

wifi_key :: proc "contextless" (key: keys.Key) {
	a := &g_air
	if a.typing != .Nothing {
		switch key {
		case keys.ESCAPE: typing_end()
		case '\n':        typed_give()
		case '\t':        a.reads = !a.reads
		case keys.CONTROL | 'v': // nothing is ever copied from here
			if g_clip_count > 0 {
				ui.field_paste(&a.field, g_clips[0].bytes[:g_clips[0].count])
				a.wrong = ""
			}
		case:
			if ui.field_key(&a.field, key) {
				a.wrong = ""
			}
		}
		menu_draw()
		return
	}
	switch key {
	case keys.ESCAPE, 'q':
		menu_close()
		return
	case '\n': network_picked()
	case 'r':  wifi_wish(.Wifi_Scan)
	case 'd':  wifi_wish(.Wifi_Leave)
	case 'n':  a.typing = .Name if a.info.state >= .Idle else .Nothing
	case:      ui.list_key(&g_menu_list, key)
	}
	menu_draw()
}

@(private = "file")
typing_end :: proc "contextless" () {
	a := &g_air
	intrinsics.mem_zero_volatile(&a.field, size_of(ui.Field))
	a.typing, a.chosen, a.is_new, a.reads, a.wrong = .Nothing, {}, false, false, ""
}

// Whether the service has the passphrase of the chosen one, so that nothing has to be typed.
@(private = "file")
is_known :: proc "contextless" (n: ^ipc.Wifi_Network) -> bool {
	return n.name_count > 0 && n.name == g_air.known.name && n.name_count == g_air.known.name_count
}

@(private = "file")
typed_give :: proc "contextless" () {
	a := &g_air
	text := ui.field_text(&a.field)
	if a.typing == .Name {
		if text == "" || len(text) > typed.NAME_MOST {
			a.wrong = "The name of a network has 1 to 32 bytes"
			return
		}
		n := ipc.Wifi_Network{name_count = u8(len(text))}
		copy(n.name[:], text)
		typing_end()
		for &near in a.info.networks[:a.info.count] {
			if near.name == n.name && near.name_count == n.name_count {
				network_choose(&near)
				return
			}
		}
		a.typing, a.chosen, a.is_new = .Passphrase, n, true
		return
	}
	if text == "" ? !a.is_new && !is_known(&a.chosen) : !typed.passphrase_is_good(text) {
		a.wrong = typed.PASSPHRASE_RULE
		return
	}
	network_join(&a.chosen, text)
	typing_end()
}

@(private = "file")
network_join :: proc "contextless" (n: ^ipc.Wifi_Network, passphrase: string) {
	name := string(n.name[:n.name_count])
	wifi_wish(.Wifi_Join, name, passphrase)
	if !typed.is_kept(name, passphrase) {
		tell("Wi-Fi", typed.NOT_KEPT, true)
	} else if g_settings_file.channel == nil {
		tell("Wi-Fi", "There is no disk to keep it on, so it is forgotten at a restart", true)
	}
}

@(private = "file")
network_choose :: proc "contextless" (n: ^ipc.Wifi_Network) {
	a := &g_air
	switch n.security {
	case .Open: network_join(n, "")
	case .Wpa2:
		if is_known(n) && a.info.problem_count == 0 { // or it may be the passphrase that is wrong
			if a.info.state == .Idle {
				network_join(n, "")
			}
			return
		}
		a.typing, a.chosen = .Passphrase, n^
	case .Other:
	}
}

@(private = "file")
network_picked :: proc "contextless" () {
	if at := g_menu_list.picked; at >= 0 && at < int(g_air.info.count) {
		network_choose(&g_air.info.networks[at])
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
	if is_ready && a.typing == .Nothing {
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
	if a.typing != .Nothing {
		typing_draw(c, &area)
	} else if is_ready {
		foot := draw.split_bottom(&area, ui.line_height(c))
		if ui.button(c, draw.split_left(&foot, ui.columns(c, 16)), "Another name n") {
			a.typing = .Name
		}
		draw.split_bottom(&area, theme.GAP_IN)
		networks_draw(c, area)
	}
	card_dirty(g_menu_rect)
}

@(private = "file")
typing_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect) {
	a := &g_air
	text: ui.Phrase
	name := a.chosen
	ascii_keep(name.name[:name.name_count])
	is_name := a.typing == .Name
	if is_name {
		ui.phrase_add(&text, "Name of the network, just as it is written")
	} else {
		ui.phrase_add(&text, "Passphrase of ", string(name.name[:name.name_count]))
	}
	ui.label(c, ui.line_take(c, area), ui.phrase_text(&text), theme.FG_HI)
	shown := a.field
	if !a.reads && !is_name {
		for &b in shown.bytes[:shown.count] {
			b = '*'
		}
	}
	line := draw.split_top(area, ui.line_height(c) + theme.GAP_OUT)
	draw.rounded_rect(c.surface, line, theme.RADIUS, theme.BG)
	ui.text_input(c, {line.x + theme.PADDING, line.y, line.w - 2 * theme.PADDING, line.h}, "", &shown)
	draw.split_top(area, theme.GAP_OUT)
	row := ui.line_take(c, area)
	if ui.button(c, draw.split_left(&row, ui.columns(c, 11)), "Next" if is_name else "Connect", on = a.field.count > 0) {
		typed_give()
	}
	draw.split_left(&row, theme.GAP_IN)
	if ui.button(c, draw.split_left(&row, ui.columns(c, 10)), "Cancel") {
		typing_end()
	}
	draw.split_left(&row, theme.GAP_IN)
	if !is_name && ui.button(c, draw.split_left(&row, ui.columns(c, 10)), "Show", on = a.reads) {
		a.reads = !a.reads
	}
	draw.split_top(area, theme.GAP_IN)
	hint := "Leave it empty if the network is open" if a.is_new else "Leave it empty to try the one from before" if !is_name && is_known(&a.chosen) else ""
	ui.label(c, ui.line_take(c, area), a.wrong if a.wrong != "" else hint, theme.ERR if a.wrong != "" else theme.MUTED_HI)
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
		network_picked()
	}
}