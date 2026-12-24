package paint

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"
import "lib:ui"

// The window. A button stands for a key, which is pressed once the picture is shown.

ICON         :: 16 // pixels, each way
WIDE_COLUMNS :: 84 // our choice: from here on the tools have names
NAME_COLUMNS :: 12 // our choice: the name of the picture gets that before any button does
SAMPLES_MOST :: 4 // each way, of the block that one pixel of the window shows
COLORS       :: 24

// How many pixels of the window show how many of the canvas.
@(rodata)
ZOOMS := [15][2]int{
	{1, 8}, {1, 6}, {1, 4}, {1, 3}, {1, 2}, {1, 1}, {2, 1}, {3, 1}, {4, 1}, {6, 1}, {8, 1}, {12, 1}, {16, 1}, {24, 1}, {32, 1},
}
ZOOM_ONE :: 5

g_view: draw.Rect // where the canvas can be seen, as of the last picture
g_place: draw.Rect // all of the canvas, which can reach out of that
g_zoom := ZOOM_ONE
g_fitted: bool // all of it stays in sight, but no larger than it is

// -- The canvas in the window --

canvas_at :: proc "contextless" (p: [2]int) -> [2]int {
	zoom := ZOOMS[g_zoom]
	at := p - {g_place.x, g_place.y}
	// A pointer far outside is as good as one a bit outside, and the numbers of an ellipse stay small.
	return {
		clamp(math.floor_div(at.x * zoom[1] + zoom[1] / 2, zoom[0]), -SIDE_MOST, 2 * SIDE_MOST),
		clamp(math.floor_div(at.y * zoom[1] + zoom[1] / 2, zoom[0]), -SIDE_MOST, 2 * SIDE_MOST),
	}
}

view_middle :: proc "contextless" () -> [2]int {
	return {g_view.x + g_view.w / 2, g_view.y + g_view.h / 2}
}

view_pan :: proc "contextless" (by: [2]int) {
	g_place.x += by.x
	g_place.y += by.y
	g_fitted = false
	view_settle()
}

// The pixel of the canvas at `around` stays there.
zoom_step :: proc "contextless" (by: int, around: [2]int) {
	was := ZOOMS[g_zoom]
	g_zoom = clamp(g_zoom + by, 0, len(ZOOMS) - 1)
	now := ZOOMS[g_zoom]
	g_place.x = around.x - (around.x - g_place.x) * was[1] * now[0] / (was[0] * now[1])
	g_place.y = around.y - (around.y - g_place.y) * was[1] * now[0] / (was[0] * now[1])
	g_fitted = false
	view_settle()
}

// The largest up to `most` that shows all of the canvas.
zoom_fit :: proc "contextless" (most: int) {
	g_zoom = 0
	for i in 1 ..= most {
		up, down := ZOOMS[i][0], ZOOMS[i][1]
		if g_canvas.width * up <= g_view.w * down && g_canvas.height * up <= g_view.h * down {
			g_zoom = i
		}
	}
	g_fitted = false
	view_settle()
}

// Puts a canvas with room around it in the middle, and lets no other leave a gap.
view_settle :: proc "contextless" () {
	zoom := ZOOMS[g_zoom]
	w, h := max(g_canvas.width * zoom[0] / zoom[1], 1), max(g_canvas.height * zoom[0] / zoom[1], 1)
	x := g_view.x + (g_view.w - w) / 2 if w <= g_view.w else clamp(g_place.x, g_view.x + g_view.w - w, g_view.x)
	y := g_view.y + (g_view.h - h) / 2 if h <= g_view.h else clamp(g_place.y, g_view.y + g_view.h - h, g_view.y)
	g_place = {x, y, w, h}
}

canvas_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g_view = r
	if g_fitted {
		zoom_fit(ZOOM_ONE)
		g_fitted = true
	}
	view_settle()
	to := draw.clipped(c.surface, draw.inset(r, -1))
	draw.stroke(to, draw.inset(g_place, -1), 1, theme.BORDER_HI)
	to = draw.clipped(c.surface, r)
	if g_zoom >= ZOOM_ONE {
		draw.stretch(to, g_place, g_canvas, g_canvas.clip)
	} else {
		canvas_shrink(to)
	}
	if g_mode == .Paint && draw.contains(r, g_pointer) {
		brush_draw(to)
	}
}

// Each pixel is the average of some of its block, so that no thin line is lost. Red and blue are added up in one word.
canvas_shrink :: proc "contextless" (to: draw.Surface) {
	block := ZOOMS[g_zoom][1]
	samples := min(block, SAMPLES_MOST)
	across, down: [SAMPLES_MOST]int // from the start of a block. Only a canvas smaller than one has less
	for i in 0 ..< samples {
		across[i], down[i] = min(i * block / samples, g_canvas.width - 1), min(i * block / samples, g_canvas.height - 1)
	}
	part := u32(1 << 16 / (samples * samples) + 1) // of a sum, in 16.16. Exact for all that these can be
	seen := draw.intersect(g_place, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		rows: [SAMPLES_MOST][^]u32
		for j in 0 ..< samples {
			rows[j] = g_canvas.pixels[((y - g_place.y) * block + down[j]) * g_canvas.pitch + (seen.x - g_place.x) * block:]
		}
		for &pixel, x in to.pixels[y * to.pitch + seen.x:][:seen.w] {
			red_blue, green: u32
			for row in rows[:samples] {
				at := row[x * block:]
				for i in across[:samples] {
					red_blue += at[i] & 0xFF00FF
					green += at[i] >> 8 & 0xFF
				}
			}
			pixel = (red_blue >> 16) * part >> 16 << 16 | green * part >> 16 << 8 | (red_blue & 0xFFFF) * part >> 16
		}
	}
}
// The outline of what one click would paint, if it is large enough to be seen.
brush_draw :: proc "contextless" (to: draw.Surface) {
	zoom, at := ZOOMS[g_zoom], canvas_at(g_pointer)
	if (2 * g_radii[g_tool] + 1) * zoom[0] < 4 * zoom[1] {
		return
	}
	brush_set(g_radii[g_tool])
	edge :: proc "contextless" (start, at: int, zoom: [2]int) -> int {
		return start + math.floor_div(at * zoom[0], zoom[1])
	}
	for y in -g_radius ..= g_radius {
		half := g_disc[abs(y)]
		top, end := edge(g_place.y, at.y + y, zoom), edge(g_place.y, at.y + y + 1, zoom)
		left, right := edge(g_place.x, at.x - half, zoom), edge(g_place.x, at.x + half + 1, zoom)
		contrast_put(to, {left, top, 1, end - top})
		contrast_put(to, {right - 1, top, 1, end - top})
		// The steps to the next row further out, or all of the last one. No pixel twice, or it is what it was.
		inner_left, inner_right := right - 1, right - 1
		if abs(y) < g_radius {
			out := g_disc[abs(y) + 1]
			inner_left, inner_right = edge(g_place.x, at.x - out, zoom), edge(g_place.x, at.x + out + 1, zoom)
		}
		for line in ([2]int{top if y <= 0 else -1, end - 1 if y >= 0 else -1}) {
			if line >= 0 {
				contrast_put(to, {left + 1, line, inner_left - left - 1, 1})
				contrast_put(to, {inner_right, line, right - 1 - inner_right, 1})
			}
		}
	}
}

// Black on what is light, and white on the rest.
contrast_put :: proc "contextless" (to: draw.Surface, r: draw.Rect) {
	seen := draw.intersect(r, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		for &pixel in to.pixels[y * to.pitch + seen.x:][:seen.w] {
			light := 2 * (pixel >> 16) + 5 * (pixel >> 8 & 0xFF) + pixel & 0xFF // roughly how bright each looks
			pixel = 0 if light > 8 * 110 else 0xFFFFFF
		}
	}
}

// -- The colors to choose from --

// The 16 of VGA in two rows, first the dark ones, and then some of the theme, which can change.
color_number :: proc "contextless" (number: int) -> u32 {
	@(static, rodata)
	STANDARD := [16]u32{
		0x000000, 0x808080, 0x800000, 0x808000, 0x008000, 0x008080, 0x000080, 0x800080,
		0xFFFFFF, 0xC0C0C0, 0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0xFF00FF,
	}
	switch number {
	case 0 ..< 16: return STANDARD[number]
	case 16:       return theme.ERR
	case 17:       return theme.CODE_KEYWORD
	case 18:       return theme.WARN
	case 19:       return theme.OK
	case 20:       return theme.CODE_NUMBER
	case 21:       return theme.ACCENT
	case 22:       return theme.CODE_CONSTANT
	}
	return theme.MUTED
}

// -- The parts of the window --

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	asks := g_mode == .Quit || g_mode == .Leave
	if asks {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	key: keys.Key
	again := false // something was chosen that is already drawn otherwise
	status_draw(c, ui.status_bar(c, &area))
	if g_canvas.pixels == nil {
		key = list_draw(c, area)
	} else {
		head: draw.Rect
		if area.h >= 7 * ui.line_height(c) {
			head = draw.split_top(&area, ui.line_height(c) + theme.GAP_IN)
			draw.split_top(&area, theme.GAP_OUT)
			again = colors_draw(c, &area, &key)
		}
		tools_draw(c, &area, &key)
		canvas_draw(c, ui.panel(c, area, theme.SURFACE))
		head_draw(c, head, &key) // last, as the canvas may have got another zoom
	}
	answer: ui.Answer
	if asks {
		question := "Quit and lose the changes?" if g_mode == .Quit else "Go to the list and lose the changes?"
		answer = ui.dialog(c, question, ui.field_text(&g_name), "Lose them (y)")
	}
	app.frame_end(c)
	title: [64]u8
	name := ui.field_text(&g_name) if g_canvas.pixels != nil else "paint"
	ipc.window_title(fmt.bprintf(title[:], "%s%s", name, " [+]" if is_modified() else ""))
	if answer != .None {
		answer_take(answer)
	}
	if key != 0 {
		if g_mode == .Save_As || g_mode == .Color { // or it would be typed there
			g_mode = .Paint
		}
		g_note.count = 0
		key_take(key)
	}
	if answer != .None || key != 0 || again {
		view_draw()
	}
}

list_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> (key: keys.Key) {
	area := area
	title := ui.panel(c, draw.split_top(&area, ui.line_height(c) + 2 * theme.PADDING), theme.SURFACE)
	draw.split_top(&area, theme.GAP_OUT)
	ui.label(c, title, "Pictures", theme.MUTED_HI)
	rows, click := ui.list(c, area, &g_list)
	for row, i in ui.list_row(&rows) {
		if i == 0 {
			ui.label(c, row, "New picture", theme.ACCENT)
		} else {
			ui.label(c, row, entry_name(&g_entries[i - 1]))
		}
	}
	return '\n' if click == .Again else 0
}

// The first of some texts that has room, or nothing
fitting :: proc "contextless" (c: ^ui.Context, width: int, texts: ..string) -> string {
	for text in texts {
		if text != "" && ui.columns(c, ui.text_columns(text)) <= width {
			return text
		}
	}
	return ""
}

status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	#partial switch g_mode {
	case .Save_As:
		ui.text_input(c, r, "Save as: ", &g_input)
		return
	case .Color:
		ui.text_input(c, r, "Color: #", &g_input)
		return
	}
	if g_note.count > 0 {
		ui.label(c, r, ui.phrase_text(&g_note), theme.ERR if g_note_bad else theme.FG)
		return
	}
	if g_canvas.pixels == nil {
		ui.label(c, r, fitting(c, r.w, "j/k choose  Enter open  q quit", "Enter open  q quit"), theme.MUTED_HI)
		return
	}
	place: ui.Phrase
	if at := canvas_at(g_pointer); draw.contains(g_view, g_pointer) && draw.contains(g_canvas.clip, at) {
		ui.phrase_number(&place, u64(at.x))
		ui.phrase_add(&place, ", ")
		ui.phrase_number(&place, u64(at.y))
		ui.phrase_add(&place, "   ")
	}
	ui.phrase_number(&place, u64(g_canvas.width))
	ui.phrase_add(&place, " x ")
	ui.phrase_number(&place, u64(g_canvas.height))
	text := ui.phrase_text(&place)
	ui.label(c, r, text, theme.FG, .Right)
	draw.split_right(&r, ui.columns(c, 25)) // with room for the largest, so that nothing else moves
	ui.label(c, r, fitting(c, r.w,
		"1-8 tools  [ ] size  f filled  , . color  # any color  +/- zoom  u undo  Ctrl+S save  S save as  ^C ^V picture  o list  q quit" if has_folder() else "",
		"1-8 tools  [ ] size  f filled  , . color  # any color  +/- zoom  u undo  U redo  Ctrl+S save  q quit",
		"1-8 tools  [ ] size  , . color  +/- zoom  u undo  Ctrl+S save  q quit",
		"1-8 tools  u undo  Ctrl+S save  q quit", "Ctrl+S save  q quit"), theme.MUTED_HI)
}

Button :: struct {
	text: string,
	key:  keys.Key,
	rank: int, // the lowest ones get room first
}

// The name of the picture, and buttons for all that is no tool, as far as there is room.
head_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, key: ^keys.Key) {
	zoom, buffer := ZOOMS[g_zoom], [8]u8{}
	percent := fmt.bprintf(buffer[:], "%i%%", 100 * zoom[0] / zoom[1])
	BUTTONS :: 9
	buttons := [BUTTONS]Button { // from the right
		{"Save", keys.CONTROL | 's', 1}, {"Save as", 'S', 5}, {"List", 'o', 4}, {"Clear", keys.DELETE, 6}, {"Redo", 'U', 3},
		{"Undo", 'u', 2}, {"+", '+', 0}, {percent, '0', 0}, {"-", '-', 0},
	}
	r := r
	room := r.w / c.text.width - NAME_COLUMNS
	ranks := -1 // up to which one there is room
	for rank in 0 ..= 6 {
		for button in buttons {
			room -= width_of(button) if button.rank == rank else 0
		}
		if room < 0 {
			break
		}
		ranks = rank
	}
	for button in buttons {
		if button.rank > ranks || ((button.key == 'o' || button.key == 'S') && !has_folder()) {
			continue
		}
		color := theme.ACCENT if button.rank == 1 else theme.FG
		if ui.button(c, draw.split_right(&r, ui.columns(c, width_of(button))), button.text, color = color) {
			key^ = button.key
		}
	}
	draw.split_right(&r, theme.GAP_OUT)
	if is_modified() {
		ui.label_next(c, &r, "* ", theme.WARN)
	}
	ui.label(c, r, ui.field_text(&g_name), theme.FG_HI, .Tail)
}

width_of :: proc "contextless" (button: Button) -> int {
	return 6 if button.key == '0' else ui.text_columns(button.text) + 2
}

// The color in use and the size of the brush, and all colors behind them or in a row of their own. True if one was
// chosen.
colors_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, key: ^keys.Key) -> (chosen: bool) {
	OPTIONS_COLUMNS :: 50
	line := ui.line_height(c)
	height, options := line + theme.GAP_IN, ui.columns(c, OPTIONS_COLUMNS) + theme.GAP_OUT
	swatches: draw.Rect
	r: draw.Rect
	if area.w >= options + COLORS * line {
		r = draw.split_bottom(area, height)
		swatches = r
		r = draw.split_left(&swatches, options)
		draw.split_left(&swatches, swatches.w - COLORS * line)
	} else {
		swatches = draw.split_bottom(area, min(area.w / COLORS, line))
		draw.split_bottom(area, theme.GAP_IN)
		r = draw.split_bottom(area, height)
	}
	draw.split_bottom(area, theme.GAP_OUT)

	side := min(swatches.w / COLORS, line)
	for i in 0 ..< COLORS {
		place := draw.Rect{swatches.x + i * side, swatches.y + (swatches.h - side) / 2, side, side}
		color := color_number(i)
		if ui.clicked(c, place) {
			g_color, chosen = color, true
		}
		if color == g_color {
			draw.rounded_rect(c.surface, place, theme.GAP_IN, theme.ACCENT)
		}
		swatch_draw(c, draw.inset(place, 2), color)
	}

	swatch_draw(c, draw.inset(draw.split_left(&r, height), 2), g_color)
	draw.split_left(&r, theme.GAP_IN)
	buffer: [7]u8
	if ui.button(c, draw.split_left(&r, ui.columns(c, 9)), color_text(&buffer, g_color)) {
		key^ = '#'
	}
	if r.w >= ui.columns(c, 34) + 2 * theme.GAP_OUT && g_has_clipboard && ui.button(c, draw.split_left(&r, ui.columns(c, 6)), "Copy") {
		key^ = 'c'
	}
	if !has_size(g_tool) {
		return
	}
	draw.split_left(&r, theme.GAP_OUT)
	radius := g_radii[g_tool]
	size: ui.Phrase
	ui.phrase_add(&size, "Size ")
	ui.phrase_number(&size, u64(2 * radius + 1))
	ui.label(c, draw.split_left(&r, ui.columns(c, 8)), ui.phrase_text(&size), theme.MUTED_HI)
	value, slide := ui.slider(c, draw.split_left(&r, ui.columns(c, 10)), u64(radius), RADIUS_MOST)
	if slide != .None && int(value) != radius {
		size_set(int(value))
		chosen = true
	}
	draw.split_left(&r, theme.GAP_OUT)
	if g_tool == .Rectangle || g_tool == .Circle {
		if ui.button(c, draw.split_left(&r, ui.columns(c, 8)), "Filled", g_filled) {
			key^ = 'f'
		}
	}
	return
}

swatch_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, color: u32) {
	draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.BORDER_HI)
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.GAP_IN - 1, color)
}

// At the left, below each other or, if that is too high, in more than one column.
tools_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, key: ^keys.Key) {
	@(static, rodata)
	NAMES := [Tool]string {
		.Pencil    = "Pencil",
		.Brush     = "Brush",
		.Eraser    = "Eraser",
		.Line      = "Line",
		.Rectangle = "Rectangle",
		.Circle    = "Circle",
		.Fill      = "Fill",
		.Picker    = "Picker",
	}
	height := ui.line_height(c) + theme.GAP_IN
	rows := clamp(area.h / height, 1, len(Tool))
	columns := math.ceil_div(len(Tool), rows)
	named := area.w >= ui.columns(c, WIDE_COLUMNS) && columns == 1
	width := height + ui.columns(c, 10) if named else height
	left := draw.split_left(area, columns * width)
	draw.split_left(area, theme.GAP_OUT)
	for name, tool in NAMES {
		at := int(tool)
		r := draw.Rect{left.x + at / rows * width, left.y + at % rows * height, width, height}
		on := tool == g_tool
		if ui.button(c, r, "", on) {
			key^ = keys.Key('1' + at)
		}
		color := theme.ON_ACCENT if on else theme.FG
		icon_draw(c.surface, draw.split_left(&r, height), tool, color)
		if named {
			ui.label(c, r, name, color)
		}
	}
}

icon_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, tool: Tool, color: u32) {
	@(static, rodata)
	ICONS := [Tool][ICON]u16 { // a bit for each pixel, the highest at the left
		.Pencil    = {0x0000, 0x000C, 0x001E, 0x0037, 0x0063, 0x00C6, 0x018C, 0x0318, 0x0630, 0x0C60, 0x18C0, 0x3980, 0x3F00, 0x3C00, 0x3000, 0x0000},
		.Brush     = {0x0000, 0x0003, 0x0007, 0x000E, 0x001C, 0x0038, 0x0070, 0x00E0, 0x07C0, 0x0F80, 0x1F80, 0x1F80, 0x3F00, 0x3E00, 0x7800, 0x0000},
		.Eraser    = {0x0000, 0x0000, 0x0070, 0x00F8, 0x01FC, 0x03FE, 0x07FF, 0x0DFE, 0x18FC, 0x3078, 0x3030, 0x1860, 0x0CC0, 0x0780, 0x7FFE, 0x0000},
		.Line      = {0x0000, 0x0006, 0x0006, 0x000C, 0x0018, 0x0030, 0x0060, 0x00C0, 0x0180, 0x0300, 0x0600, 0x0C00, 0x1800, 0x3000, 0x6000, 0x6000},
		.Rectangle = {0x0000, 0x0000, 0x0000, 0x7FFE, 0x7FFE, 0x6006, 0x6006, 0x6006, 0x6006, 0x6006, 0x6006, 0x7FFE, 0x7FFE, 0x0000, 0x0000, 0x0000},
		.Circle    = {0x0000, 0x07E0, 0x0FF0, 0x1C38, 0x300C, 0x700E, 0x6006, 0x6006, 0x6006, 0x6006, 0x700E, 0x300C, 0x1C38, 0x0FF0, 0x07E0, 0x0000},
		.Fill      = {0x0000, 0x0300, 0x0480, 0x04C0, 0x0760, 0x0C30, 0x1818, 0x300C, 0x7FFE, 0x7FFD, 0x3FF9, 0x1FF3, 0x0FE3, 0x07C3, 0x0380, 0x0000},
		.Picker    = {0x0000, 0x000E, 0x001F, 0x003F, 0x01FE, 0x00FC, 0x0078, 0x00FC, 0x01B4, 0x0330, 0x0660, 0x0CC0, 0x1980, 0x1F00, 0x2E00, 0x4000},
	}
	size := max((r.h - theme.GAP_IN) / ICON, 1)
	x, y := r.x + (r.w - ICON * size) / 2, r.y + (r.h - ICON * size) / 2
	for bits, row in ICONS[tool] {
		for column in 0 ..< ICON {
			if bits >> uint(ICON - 1 - column) & 1 != 0 {
				draw.fill(to, {x + column * size, y + row * size, size, size}, color)
			}
		}
	}
}
