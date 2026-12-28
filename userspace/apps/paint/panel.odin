package paint

import "lib:draw"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The side of the window: any color, the recent ones, and the layers. Where there is no room beside the canvas, it
// takes the place of that, and if it is too low for both halves, it shows one of them at a time.

PANEL_COLUMNS :: 26 // our choice

g_panel_beside := true // the canvas, if there is room
g_panel_over: bool // it is in the place of the canvas, if not
g_panel_covers: bool // there was no room in the last picture
g_panel_colors: bool // of the halves, the one with the colors, if there is no room for both
g_fading: bool // the slider of the opacity is held

panel_width :: proc "contextless" (c: ^ui.Context) -> int {
	return ui.columns(c, PANEL_COLUMNS) + 2 * theme.PADDING
}

panel_fits :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> bool {
	return area.w >= 3 * panel_width(c)
}

panel_toggle :: proc "contextless" () {
	if g_panel_covers {
		g_panel_over = !g_panel_over
	} else {
		g_panel_beside = !g_panel_beside
	}
}

// True if something is different now.
panel_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, key: ^keys.Key) -> (chosen: bool) {
	area := ui.panel(c, r, theme.SURFACE)
	line := ui.line_height(c)
	COLORS_LINES :: 11 // the least that the colors look good in
	layers := (g_layers_most + 4) * (line + theme.GAP_IN)
	if area.h >= layers + COLORS_LINES * line {
		low := draw.split_bottom(&area, layers)
		draw.split_bottom(&area, theme.GAP_OUT)
		chosen = picker_draw(c, area)
		return layers_draw(c, low, key) || chosen
	}
	if area.h >= 3 * line {
		tabs := ui.line_take(c, &area)
		draw.split_top(&area, theme.GAP_IN)
		half := draw.split_left(&tabs, tabs.w / 2)
		if ui.button(c, half, "Layers", !g_panel_colors) {
			g_panel_colors, chosen = false, true
		}
		if ui.button(c, tabs, "Colors", g_panel_colors) {
			g_panel_colors, chosen = true, true
		}
	}
	if g_panel_colors {
		return picker_draw(c, area) || chosen
	}
	return layers_draw(c, area, key) || chosen
}

// -- Any color --

// Where the button is held in a part that is pulled in, both from 0 to 255. As ui.slider does it
@(private)
pulled :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (at: [2]int, ok: bool) {
	if draw.is_empty(r) || !(c.pressed || c.down || c.released) || !draw.contains(r, c.pressed_at) {
		return
	}
	c.held = c.down
	at.x = clamp(c.pointer.x - r.x, 0, r.w - 1) * 255 / max(r.w - 1, 1)
	at.y = clamp(c.pointer.y - r.y, 0, r.h - 1) * 255 / max(r.h - 1, 1)
	return at, true
}

picker_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (chosen: bool) {
	hsv_follow()
	was := g_hsv // a button that is only held chooses nothing new, or this would be drawn again for ever
	area, line := r, ui.line_height(c)
	recent := draw.split_bottom(&area, line)
	draw.split_bottom(&area, theme.GAP_IN)
	sliders := draw.split_bottom(&area, 3 * line)
	draw.split_bottom(&area, theme.GAP_IN)
	hues := draw.split_bottom(&area, line * 2 / 3)
	draw.split_bottom(&area, theme.GAP_IN)

	// All that a hue can be: more of it to the right, and brighter to the top
	if at, ok := pulled(c, area); ok {
		hsv_choose({g_hsv.hue, at.x, 255 - at.y})
	}
	if at, ok := pulled(c, hues); ok {
		hsv_choose({at.x * (HUES - 1) / 255, g_hsv.saturation, g_hsv.value})
	}
	chosen = g_hsv != was
	for y in area.y ..< area.y + area.h {
		value := 255 - (y - area.y) * 255 / max(area.h - 1, 1)
		for &pixel, x in c.surface.pixels[y * c.surface.pitch + area.x:][:max(area.w, 0)] {
			pixel = hsv_color({g_hsv.hue, x * 255 / max(area.w - 1, 1), value})
		}
	}
	for x in 0 ..< hues.w {
		draw.fill(c.surface, {hues.x + x, hues.y, 1, hues.h}, hsv_color({x * (HUES - 1) / max(hues.w - 1, 1), 255, 255}))
	}
	if !draw.is_empty(area) {
		x, y := area.x + g_hsv.saturation * (area.w - 1) / 255, area.y + (255 - g_hsv.value) * (area.h - 1) / 255
		inside := draw.clipped(c.surface, area)
		draw.stroke(inside, {x - 5, y - 5, 11, 11}, 1, 0)
		draw.stroke(inside, {x - 4, y - 4, 9, 9}, 1, 0xFFFFFF)
	}
	if !draw.is_empty(hues) {
		x := hues.x + g_hsv.hue * (hues.w - 1) / (HUES - 1)
		inside := draw.clipped(c.surface, hues)
		draw.stroke(inside, {x - 3, hues.y, 7, hues.h}, 1, 0)
		draw.stroke(inside, {x - 2, hues.y + 1, 5, hues.h - 2}, 1, 0xFFFFFF)
	}

	@(static, rodata) NAMES := [3]string{"R", "G", "B"}
	for name, i in NAMES {
		row := draw.split_top(&sliders, line)
		shift := u32(16 - 8 * i)
		value := g_color >> shift & 255
		ui.label(c, draw.split_left(&row, ui.columns(c, 2)), name, theme.MUTED_HI)
		ui.number(c, draw.split_right(&row, ui.columns(c, 4)), u64(value))
		if new, slide := ui.slider(c, row, u64(value), 255); slide != .None && u32(new) != value {
			g_color = g_color &~ (255 << shift) | u32(new) << shift
			chosen = true
		}
	}

	side := min(recent.w / RECENT_MOST, recent.h)
	for color, i in g_recent[:g_recent_count] {
		place := draw.Rect{recent.x + i * side, recent.y + (recent.h - side) / 2, side, side}
		if draw.is_empty(place) {
			break
		}
		swatch_draw(c, draw.inset(place, 1), color)
		if ui.clicked(c, place) {
			g_color, chosen = color, true
			break
		}
	}
	return
}

// -- The layers --

layers_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, key: ^keys.Key) -> (chosen: bool) {
	area, height := r, ui.line_height(c) + theme.GAP_IN
	if area.h >= 2 * height {
		// Six buttons in two rows, or as many rows as leave some for the layers
		@(static, rodata)
		BUTTONS := [2][3]Button {
			{{"Add", 'N', 0}, {"Copy", 'D', 0}, {"Delete", keys.SHIFT | keys.DELETE, 0}},
			{{"Up", keys.SHIFT | keys.PAGE_UP, 0}, {"Down", keys.SHIFT | keys.PAGE_DOWN, 0}, {"Merge", 'M', 0}},
		}
		for buttons in BUTTONS {
			if area.h < 2 * height {
				break
			}
			row := draw.split_bottom(&area, height)
			width := row.w / len(buttons)
			for button in buttons {
				if ui.button(c, draw.split_left(&row, width), button.text) {
					key^ = button.key
				}
			}
		}
	}
	if area.h >= 2 * height {
		chosen |= opacity_draw(c, draw.split_top(&area, height))
	}
	rows := area.h / height
	if rows <= 0 {
		return
	}
	// The one at the top comes first. If not all have room, the active one is among those that do.
	top := g_state.count - 1
	if g_state.count > rows {
		top = clamp(g_state.active + rows / 2, rows - 1, g_state.count - 1)
	}
	picked, toggled := -1, -1
	for i := top; i >= 0 && i > top - rows; i -= 1 {
		row := draw.split_top(&area, height)
		layer := g_state.layers[i]
		eye := draw.split_left(&row, height)
		if ui.button(c, eye, "") {
			toggled = i
		}
		eye_draw(c, eye, layer.hidden)
		on := i == g_state.active
		if ui.button(c, row, "", on) {
			picked = i
		}
		color := theme.ON_ACCENT if on else theme.MUTED if layer.hidden else theme.FG
		row = draw.inset(row, theme.GAP_IN / 2)
		text: ui.Phrase
		ui.phrase_number(&text, (u64(layer.opacity) * 100 + 127) / 255)
		ui.phrase_add(&text, "%")
		ui.label(c, draw.split_right(&row, ui.columns(c, 5)), ui.phrase_text(&text), color, .Right)
		name: ui.Phrase
		ui.phrase_add(&name, " Layer ")
		ui.phrase_number(&name, u64(layer.number))
		ui.label(c, row, ui.phrase_text(&name), color)
	}
	if picked >= 0 || toggled >= 0 {
		text_end(keep = true)
		float_drop()
		g_state.active = picked if picked >= 0 else g_state.active
		if toggled >= 0 {
			layer_hide(toggled)
		}
		chosen = true
	}
	return
}

// One pull of the slider is one change.
opacity_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (chosen: bool) {
	row := r
	ui.label(c, draw.split_left(&row, ui.columns(c, 8)), "Opacity", theme.MUTED_HI)
	if g_layers_most == 1 { // showing it faded would take a second picture of the same size
		ui.label(c, row, "too large to fade", theme.MUTED)
		return
	}
	opacity := int(g_state.layers[g_state.active].opacity)
	value, slide := ui.slider(c, draw.inset(row, theme.GAP_IN / 2), u64(opacity), 255)
	if slide != .None && !g_fading && int(value) != opacity {
		text_end(keep = true)
		float_drop()
		change_begin()
		g_fading = true
	}
	if g_fading && g_is_open {
		layer_fade(int(value) if slide != .None else opacity)
		chosen = int(value) != opacity
	}
	if g_fading && slide != .Held {
		change_end()
		g_fading = false
	}
	return
}

eye_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, hidden: bool) {
	@(static, rodata)
	EYES := [2][ICON]u16 {
		{0x0000, 0x0000, 0x0000, 0x07E0, 0x1818, 0x2004, 0x43C2, 0x87E1, 0x87E1, 0x43C2, 0x2004, 0x1818, 0x07E0, 0x0000, 0x0000, 0x0000},
		{0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x8001, 0x4002, 0x300C, 0x4FF2, 0x1248, 0x2244, 0x0000, 0x0000, 0x0000},
	}
	bits_draw(c.surface, r, EYES[1 if hidden else 0], theme.MUTED if hidden else theme.FG)
}
