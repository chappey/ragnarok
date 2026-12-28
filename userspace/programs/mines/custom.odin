package mines

import "lib:draw"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// A board of any size: a panel in place of the board that asks for three numbers.

SIDE_LEAST :: 5 // our choice. The first cell and all around it need nine cells without a mine

g_custom := [3]int{24, 20, 80} // columns, rows and mines, as they stand in the panel
g_custom_at: int // which of them the keys change
g_custom_typed: bool // the next digit goes behind the others
g_asks: bool // the panel is there

custom_ask :: proc "contextless" () {
	g_asks, g_custom_at, g_custom_typed = true, 0, false
	g_pressing = false
}

custom_range :: proc "contextless" (which: int) -> (least, most: int) {
	switch which {
	case 0: return SIDE_LEAST, COLUMNS_MOST
	case 1: return SIDE_LEAST, ROWS_MOST
	}
	cells := clamp(g_custom[0], SIDE_LEAST, COLUMNS_MOST) * clamp(g_custom[1], SIDE_LEAST, ROWS_MOST)
	return 1, cells - 9
}

custom_change :: proc "contextless" (which, by: int) {
	least, most := custom_range(which)
	g_custom[which] = clamp(g_custom[which] + by, least, most)
	g_custom_at, g_custom_typed = which, false
}

custom_begin :: proc "contextless" () {
	for i in 0 ..< len(g_custom) { // the mines last, as their range follows from the others
		custom_change(i, 0)
	}
	g_asks = false
	level_start(CUSTOM)
}

// All keys go here while the panel is there.
custom_key :: proc "contextless" (key: keys.Key) {
	value := &g_custom[g_custom_at]
	switch key {
	case keys.DOWN, keys.TAB, 'j':  g_custom_at, g_custom_typed = (g_custom_at + 1) % 3, false
	case keys.UP, 'k':              g_custom_at, g_custom_typed = (g_custom_at + 2) % 3, false
	case keys.LEFT, 'h', '-':       custom_change(g_custom_at, -1)
	case keys.RIGHT, 'l', '+', '=': custom_change(g_custom_at, 1)
	case keys.PAGE_DOWN:            custom_change(g_custom_at, -10)
	case keys.PAGE_UP:              custom_change(g_custom_at, 10)
	case keys.ENTER, ' ':           custom_begin()
	case keys.ESCAPE, 'q':          g_asks = false
	case keys.BACKSPACE:            value^, g_custom_typed = value^ / 10, true
	case '0' ..= '9': // out of its range for now perhaps: 6 comes before 60
		value^ = (value^ if g_custom_typed && value^ < 1000 else 0) * 10 + int(key - '0')
		g_custom_typed = true
	}
}

custom_draw :: proc "contextless" (area: draw.Rect) {
	c := &g_ui
	@(static, rodata) NAMES := [3]string{"Columns", "Rows", "Mines"}
	@(static, rodata) SHORT := [3]string{"Wide", "High", "Mines"}
	line := ui.line_height(c)
	width := min(ui.columns(c, 44), area.w)
	height := min(5 * line + 4 * theme.PADDING, area.h)
	r := draw.Rect{area.x + (area.w - width) / 2, area.y + (area.h - height) / 2, width, height}
	inside := ui.panel(c, r, theme.SURFACE)
	is_short := inside.w < ui.columns(c, 32)
	buttons := draw.split_bottom(&inside, line)
	if inside.h >= 4 * line {
		ui.label(c, ui.line_take(c, &inside), "Custom board", theme.FG_HI)
	}
	for name, i in NAMES {
		row := ui.line_take(c, &inside)
		least, most := custom_range(i)
		ui.label(c, draw.split_left(&row, ui.columns(c, 6 if is_short else 9)), SHORT[i] if is_short else name, theme.FG_HI if i == g_custom_at else theme.MUTED_HI)
		if ui.button(c, draw.split_left(&row, ui.columns(c, 3)), "-") {
			custom_change(i, -1)
		}
		place := draw.split_left(&row, ui.columns(c, 6))
		is_wrong := g_custom[i] != clamp(g_custom[i], least, most)
		draw.rounded_rect(c.surface, draw.inset(place, 1), theme.GAP_IN, theme.SELECTED if i == g_custom_at else theme.BG)
		ui.number(c, place, u64(max(g_custom[i], 0)), theme.ERR if is_wrong else theme.FG_HI, .Center)
		if ui.clicked(c, place) {
			g_custom_at, g_custom_typed = i, false
		}
		if ui.button(c, draw.split_left(&row, ui.columns(c, 3)), "+") {
			custom_change(i, 1)
		}
		if !is_short {
			range: ui.Phrase
			ui.phrase_add(&range, "  ")
			ui.phrase_number(&range, u64(least))
			ui.phrase_add(&range, " to ")
			ui.phrase_number(&range, u64(most))
			ui.label(c, row, ui.phrase_text(&range), theme.MUTED)
		}
	}
	each := (buttons.w - theme.GAP_OUT) / 2
	start := draw.split_left(&buttons, each)
	draw.split_left(&buttons, theme.GAP_OUT)
	if ui.button(c, start, "Play" if is_short else "Play (Enter)", on = true) {
		custom_begin()
	}
	if ui.button(c, buttons, "Cancel" if is_short else "Cancel (Esc)") {
		g_asks = false
	}
}
