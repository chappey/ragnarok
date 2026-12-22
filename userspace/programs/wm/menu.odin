package wm

import "lib:draw"
import "lib:keys"
import "lib:proto"
import "lib:theme"

// What the window manager shows itself above everything: a list to pick from, or to read.

Menu :: enum {
	None,
	Power,
	Clipboard,
	Keybinds,
}

MENU_COLUMNS :: 64
MENU_ROWS    :: 24

g_menu: Menu
g_menu_at: int // the row that Enter picks
g_menu_rect: Rect
g_menu_buffer: proto.Buffer

@(rodata)
g_keybinds := [?]string{
	"Super+Q                terminal",
	"Super+E                files",
	"Super+R                launcher",
	"Super+W                wallpaper",
	"Super+S                save a picture of the screen",
	"Super+`                scratchpad (Shift: send there)",
	"Super+M                minimize (Shift: show those)",
	"Super+C                close the window",
	"Super+Shift+C          end its program",
	"Super+F                full screen",
	"Super+Shift+F          maximize",
	"Super+O                turn the split",
	"Super+H J K L          move the focus",
	"Super+Shift+H J K L    swap windows",
	"Super+Ctrl+H J K L     resize",
	"Super+1..0             go to a workspace",
	"Super+Shift+1..0       move the window there",
	"Super+Tab              the workspace before",
	"Super+[ ]              the next one to a side",
	"Super+Shift+V          clipboard",
	"Super+Escape           power",
	"Super+/                this list",
}

@(rodata)
g_power := [2]string{"Restart", "Power off"}

menu_fit :: proc "contextless" () {
	menu_close()
	proto.buffer_fit(&g_menu_buffer, menu_width() * menu_height(MENU_ROWS))
}

menu_width :: proc "contextless" () -> int {
	return min(MENU_COLUMNS * g_text.width, g_screen.w - 4 * theme.GAP_OUT)
}

menu_height :: proc "contextless" (rows: int) -> int {
	return rows * (g_text.height + theme.GAP_IN) + 4 * theme.PADDING
}

menu_rows :: proc "contextless" () -> int {
	switch g_menu {
	case .None:
	case .Power:     return len(g_power)
	case .Clipboard: return g_clip_count
	case .Keybinds:  return len(g_keybinds)
	}
	return 0
}

menu_show :: proc "contextless" (menu: Menu) {
	g_menu, g_menu_at = menu, 0
	h := menu_height(max(menu_rows(), 1) + 1)
	g_menu_rect = {(g_screen.w - menu_width()) / 2, max((g_screen.h - h) / 2, 0), menu_width(), min(h, g_screen.h)}
	menu_draw()
}

menu_close :: proc "contextless" () {
	if g_menu != .None {
		g_menu = .None
		dirty_add(g_menu_rect)
	}
}

menu_key :: proc "contextless" (c: u8) {
	rows := menu_rows()
	switch c {
	case 'j', keys.DOWN, '\t': g_menu_at = min(g_menu_at + 1, max(rows - 1, 0))
	case 'k', keys.UP:         g_menu_at = max(g_menu_at - 1, 0)
	case keys.ESCAPE, 'q':
		menu_close()
		return
	case '\n':
		menu, at := g_menu, g_menu_at
		menu_close()
		#partial switch menu {
		case .Power:     request_add({op = .Reboot if at == 0 else .Halt})
		case .Clipboard: clip_paste(at)
		}
		return
	case:
		return
	}
	menu_draw()
}

menu_draw :: proc "contextless" () {
	r := g_menu_rect
	to := draw.surface(g_menu_buffer.pixels, r.w, r.w, r.h)
	draw.fill(to, to.clip, theme.ACCENT)
	draw.rounded_rect(to, draw.inset(to.clip, BORDER), theme.RADIUS - BORDER, theme.SURFACE)
	line := g_text.height + theme.GAP_IN
	x, y := 2 * theme.PADDING, 2 * theme.PADDING
	@(static, rodata) titles := [Menu]string{.None = "", .Power = "Power", .Clipboard = "Clipboard", .Keybinds = "Keybinds"}
	text_draw(to, x, y, titles[g_menu], theme.ACCENT, theme.SURFACE)
	if g_menu == .Clipboard && g_clip_count == 0 {
		text_draw(to, x, y + line, "Nothing was copied yet", theme.MUTED_HI, theme.SURFACE)
	}
	for i in 0 ..< menu_rows() {
		y += line
		ground := theme.SURFACE
		if i == g_menu_at && g_menu != .Keybinds {
			ground = theme.SELECTED
			draw.fill(to, {theme.PADDING, y - theme.GAP_IN / 2, r.w - 2 * theme.PADDING, line}, ground)
		}
		text: string
		switch g_menu {
		case .None:
		case .Power:     text = g_power[i]
		case .Keybinds:  text = g_keybinds[i]
		case .Clipboard: text = clip_line(i)
		}
		text_draw(to, x, y, text[:min(len(text), max((r.w - 2 * x) / g_text.width, 0))], theme.FG_HI, ground)
	}
	dirty_add(r)
}

// The start of a clip in one line.
clip_line :: proc "contextless" (number: int) -> string {
	@(static) line: [MENU_COLUMNS]u8
	count := copy(line[:], g_clips[number].bytes[:g_clips[number].count])
	for &c in line[:count] {
		c = ' ' if c < ' ' else c
	}
	return string(line[:count])
}
