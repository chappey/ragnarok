package wm

import "lib:ipc"
import "lib:ui/keys"

// Keys and the mouse. HID Usage Tables 1.7, 10

KEY_C             :: 0x06
KEY_E             :: 0x08
KEY_F             :: 0x09
KEY_H             :: 0x0B
KEY_I             :: 0x0C
KEY_J             :: 0x0D
KEY_K             :: 0x0E
KEY_L             :: 0x0F
KEY_O             :: 0x12
KEY_Q             :: 0x14
KEY_R             :: 0x15
KEY_M             :: 0x10
KEY_N             :: 0x11
KEY_S             :: 0x16
KEY_V             :: 0x19
KEY_W             :: 0x1A
KEY_1             :: 0x1E // up to 9, then 0
KEY_ESCAPE        :: 0x29
KEY_TAB           :: 0x2B
KEY_BRACKET_LEFT  :: 0x2F
KEY_BRACKET_RIGHT :: 0x30
KEY_GRAVE         :: 0x35
KEY_F5            :: 0x3E
KEY_F6            :: 0x3F
KEY_COMMA         :: 0x36
KEY_PERIOD        :: 0x37
KEY_SLASH         :: 0x38
KEY_POWER         :: 0x66 // that of a keyboard, or the button of the machine
KEY_MODIFIERS     :: 0xE0 // control, shift, alt and GUI, first left, then right
CONTROL :: u8(0x11)
SHIFT   :: u8(0x22)
ALT     :: u8(0x44)
SUPER   :: u8(0x88)

g_events: ^ipc.Events
g_repeat_key: u8 // a keybind that is held down
g_repeat_us: u64 // when it works again; 0: never

handle :: proc "contextless" (event: ipc.Event) {
	event := event
	#partial switch event.kind {
	case .Key:
		if event.code == KEY_POWER { // no program hears of it. [doc:services/05-wm#5] (5.29)
			if event.down {
				leave_begin(.Halt)
			}
			return
		}
		if g_lock.on { // nothing gets past it, and no keybind works
			lock_key(keys.take(&g_typing, event.code, event.down, ipc.now_us()))
			return
		}
		is_modifier := event.code >= KEY_MODIFIERS && event.code < KEY_MODIFIERS + 8
		if event.down && (g_typing.modifiers & SUPER != 0 || is_modifier && SUPER & (1 << (event.code - KEY_MODIFIERS)) != 0) {
			hold_end(spent = false)
		}
		if is_modifier {
			g_repeat_us = 0
		} else if !event.down && event.code == g_repeat_key {
			g_repeat_us = 0
		} else if event.down && g_typing.modifiers & SUPER != 0 {
			handle_keybind(event.code)
			return
		}
		alt := g_typing.modifiers & ALT != 0
		if event.down && event.code == KEY_TAB && alt && g_overlay < 0 {
			switcher_step(g_typing.modifiers & SHIFT != 0)
			return
		}
		key := keys.take(&g_typing, event.code, event.down, ipc.now_us())
		if g_snip != .Off {
			if key == keys.ESCAPE {
				snip_end()
			}
			return
		}
		if g_typing.modifiers & SUPER != 0 {
			g_engaged = -1
		} else if event.down && g_menu == .None && !holds() {
			g_engaged = key_window()
		}
		if g_menu == .Switch && alt && g_typing.modifiers & ALT == 0 {
			switcher_choose()
			return
		}
		if g_menu != .None {
			menu_key(key)
			return
		}
		g_typing.repeat_us = 0
		if g_carry.from != 0 && event.down && key == keys.ESCAPE {
			carry_end(false)
			return
		}
		key_send(event)
	case .Pad, .Stick:
		if !g_lock.on && !holds() {
			send(key_window(), event)
		}
	case .Motion, .Point:
		if event.kind == .Motion {
			event.x, event.y = mouse_scale(event.x, event.y)
		} else {
			event = {kind = .Motion, x = event.x - i16(g_pointer.x), y = event.y - i16(g_pointer.y)}
		}
		if w := captor(); w >= 0 {
			send(w, {kind = .Motion_Relative, x = event.x, y = event.y})
			return
		}
		pointer_move({g_pointer.x + int(event.x), g_pointer.y + int(event.y)})
		if g_lock.on {
			lock_pointer(event)
			return
		}
		if g_snip != .Off {
			snip_move()
			return
		}
		if g_drag.window >= 0 {
			drag_move()
			return
		}
		if g_carry.from != 0 {
			carry_move()
			return
		}
		if g_menu != .None {
			menu_pointer(event)
			return
		}
		if corner_pointer(event) {
			return
		}
		if g_held == 0 && g_overlay < 0 { // also to one without windows
			monitor_go(monitor_at(g_pointer))
		}
		if w := window_at(g_pointer); w >= 0 && w != focused() && g_held == 0 && g_overlay < 0 {
			if edge, _ := edge_at(g_pointer); edge != focused() { // it is about to pull the border of that one
				focus(w)
			}
		}
		send_pointer(event)
	case .Button:
		g_held = max(g_held + (1 if event.down else -1), 0)
		if g_lock.on {
			lock_pointer(event)
			return
		}
		if event.down {
			hold_end(spent = false)
		}
		if g_snip != .Off {
			snip_button(event)
			return
		}
		if g_drag.window >= 0 {
			if g_held == 0 {
				drag_end(drops = true)
			}
			return
		}
		if g_carry.from != 0 {
			for &w, i in g_windows { // where the button went down
				if w.shared != nil && w.id == g_carry.from {
					event.x, event.y = -1, -1
					send(i, event)
				}
			}
			if g_held == 0 {
				carry_end(true)
			}
			return
		}
		if toast_button(event) {
			return
		}
		if g_menu != .None {
			menu_pointer(event)
			return
		}
		if corner_button(event) {
			return
		}
		if w, sides := edge_at(g_pointer); w >= 0 && event.down && event.code == 1 && g_held == 1 {
			drag_begin(w, event.code, sides)
			return
		}
		if at := window_at(g_pointer); event.down && at >= 0 && g_floats[at] && g_overlay < 0 {
			if g_typing.modifiers & SUPER != 0 {
				if g_full[g_where[at]] == .None {
					drag_begin(at, event.code)
				}
				return
			}
			focus_go(at)
		}
		if event.down && captor() < 0 {
			bar_click(g_pointer, event.code)
			if g_menu != .None { // it was for that
				return
			}
			if w := key_window(); w >= 0 && w == window_at(g_pointer) && g_typing.modifiers & SUPER == 0 {
				g_engaged = w
			}
		}
		send_pointer(event)
	case .Wheel:
		if g_snip != .Off || g_lock.on {
			return
		}
		if part, _ := part_at(g_pointer); part == .Volume && captor() < 0 && (g_menu == .None || g_menu == .Sound) {
			volume_wish(g_volume + 5 * int(event.y))
		} else if g_menu != .None {
			menu_pointer(event)
		} else if captor() >= 0 || !corner_at(g_pointer) {
			send_pointer(event)
		}
	}
}

keys_repeat :: proc "contextless" (now: u64) {
	if g_repeat_us != 0 && now >= g_repeat_us {
		handle_keybind(g_repeat_key)
		g_repeat_us = now + 40_000 // our choice
	}
	if key := keys.take_repeat(&g_typing, now); key != 0 {
		if g_lock.on {
			lock_key(key)
		} else if g_menu != .None {
			menu_key(key)
		}
	}
}

// Does what a key with Super stands for.
handle_keybind :: proc "contextless" (key: u8) {
	if key == KEY_F5 || key == KEY_F6 { // which leaves menus and all else as they are
		brightness_step(-1 if key == KEY_F5 else 1)
		if g_repeat_us == 0 || g_repeat_key != key {
			g_repeat_key, g_repeat_us = key, ipc.now_us() + 400_000 // our choice
		}
		return
	}
	shift, control := g_typing.modifiers & SHIFT != 0, g_typing.modifiers & CONTROL != 0
	w := focused()
	menu, snip := g_menu, g_snip
	menu_close()
	snip_end()
	switch key {
	case KEY_Q: app_open(.Terminal)
	case KEY_E: app_open(.Files)
	case KEY_R:
		if shift {
			record_order(.Save)
		} else if g_typing.modifiers & ALT != 0 {
			record_order(.Toggle)
		} else if g_overlay >= 0 {
			send(g_overlay, {kind = .Close})
		} else {
			app_open(.Launcher)
		}
	case KEY_S:
		if !shift {
			app_open(.Screenshot)
		} else if snip == .Off {
			snip_begin()
		}
	case KEY_W:
		if g_overlay >= 0 {
			send(g_overlay, {kind = .Close})
		} else {
			app_open(.Wallpapers)
		}
	case KEY_C:
		if to := key_window(); to >= 0 && shift {
			request_add({op = .Stop, id = g_windows[to].id})
		} else {
			send(to, {kind = .Close})
		}
	case KEY_F:
		if w >= 0 {
			want := Full.Maximized if shift else Full.Fullscreen
			g_full[g_workspace] = .None if g_full[g_workspace] == want else want
			arrange()
		}
	case KEY_O:
		if w >= 0 {
			if above := g_nodes[g_leaf[w]].parent; above != 0 {
				g_nodes[above].stacked = !g_nodes[above].stacked
				arrange()
			}
		}
	case KEY_H, KEY_J, KEY_K, KEY_L:
		if key == KEY_L && g_typing.modifiers & ALT != 0 {
			lock_begin()
		} else {
			direction_handle(key, w, shift, control)
		}
	case KEY_1 ..< KEY_1 + WORKSPACES:
		workspace := int(key - KEY_1)
		if !shift {
			workspace_switch(workspace)
		} else {
			window_send(w, workspace)
		}
	case KEY_GRAVE:
		if shift {
			window_send(w, SCRATCH)
		} else {
			scratch_toggle()
		}
	case KEY_M:
		if shift {
			special_toggle(MINIMIZED)
		} else {
			window_send(w, g_workspace_under if g_workspace == MINIMIZED else MINIMIZED)
		}
	case KEY_COMMA, KEY_PERIOD:
		by := -1 if key == KEY_COMMA else 1
		if shift {
			window_carry(w, by)
		} else {
			monitor_step(by)
		}
	case KEY_TAB:           workspace_switch(g_workspace_before)
	case KEY_BRACKET_LEFT:  workspace_switch((g_workspace_under + WORKSPACES - 1) % WORKSPACES)
	case KEY_BRACKET_RIGHT: workspace_switch((g_workspace_under + 1) % WORKSPACES)
	case KEY_V:
		if !shift {
			float_toggle(w)
		} else if menu != .Clipboard {
			menu_show(.Clipboard)
		}
	case KEY_N:
		if shift {
			quiet_toggle()
		} else if menu != .Notes {
			menu_show(.Notes)
		}
	case KEY_I:
		if menu != .Wifi {
			network_show()
		}
	case KEY_ESCAPE:
		if menu != .Power {
			menu_show(.Power)
		}
	case KEY_SLASH:
		if shift {
			corner_toggle()
		} else if menu != .Keybinds {
			menu_show(.Keybinds)
		}
	}
}
#assert(WORKSPACES == 10)

// Resizes the tile, swaps it with the one to that side, or moves the focus there.
direction_handle :: proc "contextless" (key: u8, w: int, shift, control: bool) {
	direction: [2]int
	switch key {
	case KEY_H: direction = {-1, 0}
	case KEY_J: direction = {0, 1}
	case KEY_K: direction = {0, -1}
	case KEY_L: direction = {1, 0}
	}
	if w >= 0 && g_floats[w] && (control || shift) {
		r, by := place_of(w), direction * FLOAT_STEP
		float_place(w, {r.x, r.y, r.w + by.x, r.h + by.y} if control else {r.x + by.x, r.y + by.y, r.w, r.h})
		if g_repeat_us == 0 {
			g_repeat_key, g_repeat_us = key, ipc.now_us() + 400_000 // our choice
		}
		return
	}
	if control {
		tile_resize(w, direction)
		if g_repeat_us == 0 {
			g_repeat_key, g_repeat_us = key, ipc.now_us() + 400_000 // our choice
		}
		return
	}
	to := neighbor(w, direction) if w >= 0 && !g_floats[w] else -1
	if to < 0 && !shift {
		to = window_toward(w, direction)
	}
	if to < 0 {
		return
	}
	if shift {
		tiles_swap(w, to)
		arrange()
	} else {
		focus_go(to)
	}
}
