package wm

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// What the window manager shows itself above everything: a list to pick from, or to read.

Menu :: enum {
	None,
	Switch, // see switcher_step
	Power,
	Clipboard,
	Notes,
	Keybinds,
	Wifi, // see wifi_draw
	Sound, // see mixer_draw
	Month, // see month_draw
	Leave, // see leave_draw
	Lead, // see lead_draw
}

MENU_COLUMNS :: 64
MENU_ROWS    :: 32

g_menu: Menu
g_menu_list: ui.List
g_menu_ui: ui.Context
g_menu_shown: u64 // the first event in g_events after it was on the screen
g_menu_rect: Rect
g_menu_buffer: ipc.Buffer

@(rodata)
g_keybinds := [?]string{
	"Super+Q                terminal",
	"Super+E                files",
	"Super+R                launcher",
	"Super+W                wallpaper",
	"Super+S                save a picture of the screen",
	"Super+Shift+S          save a picture of a part of it",
	"Super+Alt+R            record, or stop that",
	"Super+Shift+R          save the last seconds",
	"Super+`                scratchpad (Shift: send there)",
	"Super+C                close the window",
	"Super+Shift+C          end its program",
	"Super+M                minimize: away, but it runs on",
	"Super+Shift+M          show those (Super+M: bring back)",
	"Super+Shift+F          maximize: all but the bar, or back",
	"Super+F                full screen: no bar either, or back",
	"Super+V                float above the tiles, or back",
	"Super+left drag        move a floating window (to an edge: half)",
	"Super+right drag       resize it, or pull its border",
	"Super+O                turn the split",
	"Alt+Tab                switch windows (Shift: back)",
	"Super+H J K L          move the focus",
	"Super+Shift+H J K L    swap tiles, or move one that floats",
	"Super+Ctrl+H J K L     resize, also one that floats",
	"Super+1..0             go to a workspace",
	"Super+Shift+1..0       move the window there",
	"Super+, .              the monitor to the left or right",
	"Super+Shift+, .        move the window there",
	"Super+Tab              the workspace before",
	"Super+[ ]              the next one to a side",
	"Super+Shift+V          clipboard",
	"Super+N                notices (Shift: do not disturb)",
	"Super+I                wireless networks, or the network",
	"Super+F5 F6            make the screen darker, or brighter",
	"Super+Alt+L            lock the screen",
	"Super+Escape           lock, restart or switch off",
	"Super+/                this list",
	"Super+Shift+/          the guide in the corner, or away",
}

@(rodata)
g_power := [3]string{"Lock", "Restart", "Power off"}

menu_fit :: proc "contextless" () {
	leaves := g_leave
	menu_close()
	ipc.buffer_fit(&g_menu_buffer, menu_width() * menu_height(MENU_ROWS))
	if leaves.op != .None { // on another screen
		g_leave = leaves
		menu_show(.Leave)
	}
}

menu_width :: proc "contextless" () -> int {
	return min(MENU_COLUMNS * g_text.width, monitor_rect().w - 4 * theme.GAP_OUT)
}

menu_height :: proc "contextless" (rows: int) -> int {
	return rows * (g_text.height + theme.GAP_IN) + 4 * theme.PADDING
}

menu_rows :: proc "contextless" () -> int {
	switch g_menu {
	case .None, .Switch, .Sound, .Month, .Lead:
	case .Power:     return len(g_power)
	case .Clipboard: return g_clip_count
	case .Notes:     return g_told_count
	case .Keybinds:  return len(g_keybinds)
	case .Wifi:      return int(g_air.info.count)
	case .Leave:     return g_leave.count
	}
	return 0
}

menu_show :: proc "contextless" (menu: Menu) {
	if g_lock.on { // it draws where menus do, and what was asked for before it came can still arrive
		return
	}
	hold_end(spent = menu == .Lead || menu == .Leave) // those can come by themselves
	focus_leave()
	if menu != .Leave {
		g_leave = {}
	}
	g_menu, g_menu_shown = menu, max(u64)
	g_menu_list = {count = menu_rows(), plain = menu == .Keybinds, bright = true}
	room, on := area(g_workspace_under), monitor_rect()
	h := min(menu_height(max(menu_rows(), 1) + 1), room.h)
	ipc.buffer_fit(&g_menu_buffer, menu_width() * h)
	g_menu_rect = {on.x + (on.w - menu_width()) / 2, max(on.y + (on.h - h) / 2, room.y), menu_width(), h}
	if menu == .Notes { // at the side, from top to bottom, and in place of the toasts
		toasts_clear()
		g_told_unread = false
		h = min(menu_height(MENU_ROWS), room.h)
		ipc.buffer_fit(&g_menu_buffer, menu_width() * h)
		g_menu_rect = {on.x + on.w - theme.GAP_OUT - menu_width(), room.y, menu_width(), h}
	}
	if menu == .Wifi { // where the icon is
		h = min(menu_height(WIFI_ROWS + 4), room.h)
		ipc.buffer_fit(&g_menu_buffer, menu_width() * h)
		y := room.y + room.h - h if g_settings.bar_bottom else room.y
		g_menu_rect = {on.x + on.w - theme.GAP_OUT - menu_width(), y, menu_width(), h}
		toasts_fit()
	}
	g_menu_ui = {pointer = g_pointer - {g_menu_rect.x, g_menu_rect.y}}
	#partial switch menu {
	case .Sound: mixer_open()
	case .Month: month_open()
	}
	menu_draw()
}

// -- What hangs below a part of the bar, or stands above it. The bar shows through its ground as well --

popover_place :: proc "contextless" (part: Part, width, height: int) {
	room, on, at := area(g_workspace_under), monitor_rect(), g_strips[g_monitor].parts[part]
	w, h := min(width, room.w), min(height, room.h)
	card_dirty(g_menu_rect)
	g_menu_rect = {
		clamp(at.x + (at.w - w) / 2, on.x + theme.GAP_OUT, on.x + on.w - theme.GAP_OUT - w),
		room.y + room.h - h if g_settings.bar_bottom else room.y,
		w, h,
	}
	g_menu_ui.pointer = g_pointer - {g_menu_rect.x, g_menu_rect.y}
	ipc.buffer_fit(&g_menu_buffer, w * h)
	toasts_fit()
}

popover_begin :: proc "contextless" (c: ^ui.Context) -> Rect {
	ui.begin(c, draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h), &g_text)
	card_draw(c.surface, c.surface.clip)
	return draw.inset(c.surface.clip, 2 * theme.PADDING)
}

popover_end :: proc "contextless" (c: ^ui.Context) {
	for &pixel in g_menu_buffer.pixels[:g_menu_rect.w * g_menu_rect.h] {
		pixel |= (theme.GLASS_HIGH if pixel == theme.SURFACE else 255) << 24
	}
	ui.end(c)
	card_dirty(g_menu_rect)
}

menu_close :: proc "contextless" () {
	if g_menu != .None {
		g_menu, g_leave = .None, {}
		card_dirty(g_menu_rect)
		toasts_fit()
		focus_enter()
	}
}

menu_key :: proc "contextless" (key: keys.Key) {
	#partial switch g_menu {
	case .Wifi:
		wifi_key(key)
		return
	case .Sound:
		mixer_key(key)
		return
	case .Month:
		month_key(key)
		return
	case .Leave:
		leave_key(key)
		return
	case .Lead:
		lead_key(key)
		return
	}
	if g_menu == .Switch {
		switch key {
		case keys.ESCAPE, keys.ALT | keys.ESCAPE: menu_close()
		case '\n':                                switcher_choose()
		case keys.LEFT, keys.ALT | keys.LEFT:     switcher_step(true)
		case keys.RIGHT, keys.ALT | keys.RIGHT:   switcher_step(false)
		}
		return
	}
	switch key {
	case keys.ESCAPE, 'q': menu_close()
	case 'c', 'd':
		if g_menu == .Notes {
			if key == 'c' {
				told_clear()
				g_menu_list = {bright = true}
			} else {
				quiet_toggle()
			}
			menu_draw()
		}
	case '\n':             menu_choose()
	case:
		if ui.list_key(&g_menu_list, keys.DOWN if key == '\t' else key) {
			menu_draw()
		}
	}
}

// Takes what the mouse did, and closes the menu if that was a click beside it.
menu_pointer :: proc "contextless" (event: ipc.Event) {
	if event.kind == .Button && !g_remote_event && g_events.popped <= g_menu_shown {
		return // it was made before anybody saw the menu
	}
	if g_leave.sent {
		return
	}
	event := event
	if event.kind != .Wheel {
		event.x, event.y = i16(g_pointer.x - g_menu_rect.x), i16(g_pointer.y - g_menu_rect.y)
	}
	if event.kind == .Button && event.down && !draw.contains(g_menu_rect, g_pointer) {
		menu_close()
	} else if ui.event(&g_menu_ui, event) && menu_draw() {
		menu_choose()
	}
}

menu_choose :: proc "contextless" () {
	if g_menu == .Switch {
		switcher_choose()
		return
	}
	if g_menu == .Leave {
		leave_return()
		return
	}
	menu, at := g_menu, g_menu_list.picked
	menu_close()
	#partial switch menu {
	case .Power:
		switch at {
		case 0: lock_begin()
		case 1: leave_begin(.Reboot)
		case 2: leave_begin(.Halt)
		}
	case .Clipboard: clip_paste(at)
	case .Notes:
		if at < g_told_count {
			told_go(g_told[at].kind, g_told[at].window)
		}
	}
}

// Returns whether a row was clicked that stands for something.
menu_draw :: proc "contextless" () -> bool {
	if g_menu == .Switch {
		return switcher_draw()
	}
	#partial switch g_menu {
	case .Wifi:
		wifi_draw()
		return false
	case .Sound:
		mixer_draw()
		return false
	case .Month:
		month_draw()
		return false
	case .Leave: return leave_draw()
	case .Lead:
		lead_draw()
		return false
	}
	c := &g_menu_ui
	ui.begin(c, draw.surface(g_menu_buffer.pixels, g_menu_rect.w, g_menu_rect.w, g_menu_rect.h), &g_text)
	defer ui.end(c)
	area := c.surface.clip
	card_draw(c.surface, area)
	area = draw.inset(area, 2 * theme.PADDING)
	@(static, rodata) titles := [Menu]string{.None = "", .Switch = "", .Power = "Power", .Clipboard = "Clipboard", .Notes = "Notifications", .Keybinds = "Keybinds", .Wifi = "", .Sound = "", .Month = "", .Leave = "", .Lead = ""}
	head := ui.line_take(c, &area)
	if g_menu == .Notes {
		if ui.button(c, draw.split_right(&head, ui.columns(c, 9)), "Clear c", on = false) {
			told_clear()
			g_menu_list = {bright = true}
		}
		draw.split_right(&head, theme.GAP_IN)
		if ui.button(c, draw.split_right(&head, ui.columns(c, 7)), "DND d", on = g_quiet) {
			quiet_toggle()
		}
	}
	ui.label(c, head, titles[g_menu], theme.ACCENT)
	if g_menu == .Notes && g_told_count == 0 {
		ui.label(c, area, "No notifications", theme.MUTED_HI)
	}
	if g_menu == .Clipboard && g_clip_count == 0 {
		ui.label(c, area, "Nothing was copied yet", theme.MUTED_HI)
	}
	// So that the text in the rows begins below the title.
	area.x, area.w = area.x - theme.PADDING, area.w + 2 * theme.PADDING
	rows, click := ui.list(c, area, &g_menu_list)
	for row, i in ui.list_row(&rows) {
		text: string
		told: ui.Phrase
		switch g_menu {
		case .None, .Switch, .Wifi, .Sound, .Month, .Leave, .Lead:
		case .Power:     text = g_power[i]
		case .Keybinds:  text = g_keybinds[i]
		case .Clipboard: text = clip_line(i)
		case .Notes:
			told_line(i, &told)
			text = ui.phrase_text(&told)
		}
		color := theme.ON_ACCENT if i == g_menu_list.picked && !g_menu_list.plain else theme.FG_HI
		ui.label(c, row, text, theme.ERR if g_menu == .Notes && g_told[i].failed && i != g_menu_list.picked else color)
	}
	card_dirty(g_menu_rect)
	return click != .None && g_menu != .Keybinds
}

// The start of a clip in one line.
clip_line :: proc "contextless" (number: int) -> string {
	@(static) line: [MENU_COLUMNS]u8
	count := copy(line[:], g_clips[number].bytes[:g_clips[number].count])
	ascii_keep(line[:count])
	return string(line[:count])
}
