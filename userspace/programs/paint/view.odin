package paint

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"
import "lib:ui"

// The window. A button stands for a key, which is pressed once the picture is shown. panel.odin has the side.

ICON         :: 16 // pixels, each way
WIDE_COLUMNS :: 110 // our choice: from here on the tools have names
NAME_COLUMNS :: 12 // our choice: the name of the picture gets that before any button does

g_swatches: draw.Rect // where the palette is, for the right button. Each is as wide as high

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	asks := g_mode == .Quit || g_mode == .Leave || g_mode == .Take
	if asks {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	key: keys.Key
	again := false // something was chosen that is already drawn otherwise
	g_swatches = {}
	status_draw(c, ui.status_bar(c, &area))
	if g_width == 0 {
		key = list_draw(c, area)
	} else {
		line := ui.line_height(c)
		is_high := area.h >= 9 * line
		head: draw.Rect
		if is_high {
			head = draw.split_top(&area, line + theme.GAP_IN)
			draw.split_top(&area, theme.GAP_OUT)
		}
		covered := !is_high || !panel_fits(c, area)
		if covered && g_panel_over {
			g_view = {}
			again |= panel_draw(c, area, &key)
		} else {
			if is_high {
				again |= swatches_draw(c, &area)
			}
			if area.h >= 5 * line {
				again |= options_draw(c, &area, &key)
			}
			if !covered && g_panel_beside {
				side := draw.split_right(&area, panel_width(c))
				draw.split_right(&area, theme.GAP_OUT)
				again |= panel_draw(c, side, &key)
			}
			tools_draw(c, &area, &key)
			canvas_draw(c, ui.panel(c, area, theme.SURFACE))
		}
		g_panel_covers = covered
		head_draw(c, head, &key) // last, as the canvas may have got another zoom
	}
	answer: ui.Answer
	if asks {
		question := "Quit and lose the changes?"
		#partial switch g_mode {
		case .Leave: question = "Go to the list and lose the changes?"
		case .Take:  question = "Open what was dropped and lose the changes?"
		}
		answer = ui.dialog(c, question, ui.field_text(&g_name), "Lose them (y)")
	}
	app.frame_end(c)
	title: [64]u8
	name := ui.field_text(&g_name) if g_width > 0 else "paint"
	ipc.window_title(fmt.bprintf(title[:], "%s%s", name, " [+]" if is_modified() else ""))
	if answer != .None {
		answer_take(answer)
	}
	if again && g_mode == .Text { // in another color or size
		text_show()
	}
	if key != 0 {
		if g_mode == .Save_As || g_mode == .Color { // or it would be typed there
			g_mode = .Paint
		}
		g_note.count = 0
		if g_mode == .Text && (key == 'f' || key == 's' || key == 'T') {
			option_take(key)
		} else {
			text_end(keep = true)
			key_take(key)
		}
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
	case .Text:
		hint := "Enter keeps it  Shift+Enter new line  Esc drops it"
		if width := ui.columns(c, len(hint)); r.w > 2 * width {
			ui.label(c, draw.split_right(&r, width), hint, theme.MUTED_HI)
		}
		ui.text_input(c, r, "Text: ", &g_text)
		return
	}
	if g_note.count > 0 {
		ui.label(c, r, ui.phrase_text(&g_note), theme.ERR if g_note_bad else theme.FG)
		return
	}
	if g_width == 0 {
		ui.label(c, r, fitting(c, r.w, "j/k choose  Enter open  q quit", "Enter open  q quit"), theme.MUTED_HI)
		return
	}
	place: ui.Phrase
	if at := canvas_at(g_pointer); draw.contains(g_view, g_pointer) && draw.contains(canvas_rect(), at) {
		ui.phrase_number(&place, u64(at.x))
		ui.phrase_add(&place, ", ")
		ui.phrase_number(&place, u64(at.y))
		ui.phrase_add(&place, "   ")
	}
	size := [2]int{g_width, g_height}
	if s := g_state.selection; !draw.is_empty(s) {
		size = {s.w, s.h}
		ui.phrase_add(&place, "selected ")
	}
	ui.phrase_number(&place, u64(size.x))
	ui.phrase_add(&place, " x ")
	ui.phrase_number(&place, u64(size.y))
	ui.label(c, r, ui.phrase_text(&place), theme.FG, .Right)
	draw.split_right(&r, ui.columns(c, 34 if !draw.is_empty(g_state.selection) else 25)) // with room for the largest, so that nothing else moves
	if g_tool == .Select {
		ui.label(c, r, fitting(c, r.w,
			"drag inside moves  arrows nudge  H V flip  < > turn  ^X ^C ^V  Delete clears  ^D or Esc none  ^A all",
			"drag inside moves  H V flip  < > turn  ^X ^C ^V  Esc none",
			"H V flip  < > turn  Esc none"), theme.MUTED_HI)
		return
	}
	ui.label(c, r, fitting(c, r.w,
		"1-9 a t m tools  [ ] size  , . # color  x swap  +/- zoom  Tab layers  u undo  Ctrl+S save  S save as  o list  q quit" if has_folder() else "",
		"1-9 a t m tools  [ ] size  , . # color  x swap  +/- zoom  Tab layers  u undo  Ctrl+S save  q quit",
		"1-9 a t m tools  [ ] size  +/- zoom  Tab layers  u undo  Ctrl+S save",
		"1-9 a t m tools  Tab layers  Ctrl+S save", "Tab layers  Ctrl+S save"), theme.MUTED_HI)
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
	BUTTONS :: 10
	buttons := [BUTTONS]Button { // from the right
		{"Save", keys.CONTROL | 's', 1}, {"Save as", 'S', 5}, {"List", 'o', 4}, {"Clear", keys.DELETE, 6}, {"Panel", '\t', 2}, {"Redo", 'U', 3},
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

// -- The palette and the options of the tool --

swatch_at :: proc "contextless" (p: [2]int) -> (color: u32, ok: bool) {
	if !draw.contains(g_swatches, p) || g_swatches.h <= 0 {
		return
	}
	number := (p.x - g_swatches.x) / g_swatches.h
	return palette_color(clamp(number, 0, COLORS - 1)), true
}

// A row of its own at the bottom, with the name of the palette if there is room. True if a color was chosen.
swatches_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) -> (chosen: bool) {
	line := ui.line_height(c)
	r := draw.split_bottom(area, line)
	draw.split_bottom(area, theme.GAP_IN)
	if name := ui.columns(c, 10); r.w >= name + COLORS * line / 2 {
		if ui.button(c, draw.split_left(&r, name), palette_name(g_palette), color = theme.MUTED_HI) {
			g_palette = Palette((int(g_palette) + 1) % len(Palette))
			chosen = true
		}
		draw.split_left(&r, theme.GAP_IN)
	}
	side := min(r.w / COLORS, r.h)
	g_swatches = {r.x, r.y + (r.h - side) / 2, COLORS * side, side}
	for i in 0 ..< COLORS {
		place := draw.Rect{g_swatches.x + i * side, g_swatches.y, side, side}
		color := palette_color(i)
		if ui.clicked(c, place) {
			g_color, chosen = color, true
		}
		if color == g_color {
			draw.rounded_rect(c.surface, place, theme.GAP_IN, theme.ACCENT)
		}
		swatch_draw(c, draw.inset(place, 2 if side > 8 else 1), color)
	}
	return
}

swatch_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, color: u32) {
	draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.BORDER_HI)
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.GAP_IN - 1, color)
}

// So many characters off the left, or nothing if there is no room for all of them, and then for none that follow.
part_take :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, count: int) -> (part: draw.Rect, ok: bool) {
	width := ui.columns(c, count)
	if r.w < width {
		r.w = 0
		return
	}
	part = draw.split_left(r, width)
	draw.split_left(r, theme.GAP_IN)
	return part, true
}

// A name, a number and a slider for it. True if it was moved.
option_slide :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, name: string, shown, value, most: int, least := 0) -> (new: int, moved: bool) {
	part := part_take(c, r, len(name) + 15) or_return
	text: ui.Phrase
	ui.phrase_add(&text, name, " ")
	ui.phrase_number(&text, u64(max(shown, 0)))
	ui.label(c, draw.split_left(&part, ui.columns(c, len(name) + 5)), ui.phrase_text(&text), theme.MUTED_HI)
	at, slide := ui.slider(c, draw.split_left(&part, ui.columns(c, 9)), u64(max(value, 0)), u64(most))
	new = max(int(at), least)
	return new, slide != .None && new != value
}

option_button :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, name: string, on: bool, stands: keys.Key, key: ^keys.Key) {
	if part, ok := part_take(c, r, ui.text_columns(name) + 2); ok && ui.button(c, part, name, on) {
		key^ = stands
	}
}

// The two colors, and what there is to set for the tool. True if something is different now.
options_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, key: ^keys.Key) -> (chosen: bool) {
	height := ui.line_height(c) + theme.GAP_IN
	r := draw.split_bottom(area, height)
	draw.split_bottom(area, theme.GAP_OUT)

	both := draw.split_left(&r, height + height / 2) // the one behind looks out at the right
	if ui.clicked(c, both) {
		key^ = 'x'
	}
	swatch_draw(c, {both.x + height / 2, both.y + height / 4, height - height / 4, height - height / 4}, g_color_back)
	swatch_draw(c, {both.x, both.y, height - height / 4, height - height / 4}, g_color)
	draw.split_left(&r, theme.GAP_IN)
	buffer: [7]u8
	option_button(c, &r, color_text(&buffer, g_color), false, '#', key)

	if has_size(g_tool) {
		size, least, most := size_get(), 0, RADIUS_MOST
		shown := 2 * size + 1
		if g_tool == .Text {
			shown, least, most = size, TEXT_SIZE_LEAST, font.SIZE_MOST
		}
		if new, moved := option_slide(c, &r, "Size", shown, size, most, least); moved {
			size_set(new)
			chosen = true
		}
	}
	#partial switch g_tool {
	case .Brush, .Eraser:
		if new, moved := option_slide(c, &r, "Soft", g_softness, g_softness, 100); moved {
			g_softness, chosen = new, true
		}
	case .Fill:
		if new, moved := option_slide(c, &r, "Tolerance", g_tolerance, g_tolerance, 255); moved {
			g_tolerance, chosen = new, true
		}
	case .Rectangle, .Circle: option_button(c, &r, "Filled", g_filled, 'f', key)
	case .Rounded:
		if new, moved := option_slide(c, &r, "Corner", g_corner, g_corner, 100); moved {
			g_corner, chosen = new, true
		}
		option_button(c, &r, "Filled", g_filled, 'f', key)
	case .Gradient: option_button(c, &r, "Circles", g_filled, 'f', key)
	case .Text:     option_button(c, &r, "Mono", g_text_font == .Mono, 'T', key)
	case .Select:
		option_button(c, &r, "Flip", false, 'H', key)
		option_button(c, &r, "Flip down", false, 'V', key)
		option_button(c, &r, "Turn left", false, '<', key)
		option_button(c, &r, "Turn right", false, '>', key)
		option_button(c, &r, "Cut", false, keys.CONTROL | 'x', key)
		option_button(c, &r, "Copy", false, keys.CONTROL | 'c', key)
		option_button(c, &r, "Paste", false, keys.CONTROL | 'v', key)
	}
	#partial switch g_tool {
	case .Pencil, .Rectangle, .Fill, .Picker, .Gradient, .Select:
	case: option_button(c, &r, "Smooth", g_smooth, 's', key)
	}
	if g_has_clipboard && g_tool != .Select {
		option_button(c, &r, "Copy color", false, 'c', key)
	}
	return
}

// -- The tools --

// At the left, below each other or, if that is too high, in two columns. If even that is too high, or there is no room
// for two, one column has some of them, and the one in use is always there.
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
		.Gradient  = "Gradient",
		.Rounded   = "Rounded",
		.Arrow     = "Arrow",
		.Text      = "Text",
		.Select    = "Select",
	}
	height := ui.line_height(c) + theme.GAP_IN
	rows := clamp(area.h / height, 1, len(Tool))
	columns := math.ceil_div(len(Tool), rows)
	first := 0
	if columns > 2 || (columns == 2 && area.w < 12 * height) {
		columns = 1
		first = clamp(int(g_tool) - rows / 2, 0, len(Tool) - rows)
	}
	named := area.w >= ui.columns(c, WIDE_COLUMNS) && columns == 1
	width := height + ui.columns(c, 10) if named else height
	left := draw.split_left(area, columns * width)
	draw.split_left(area, theme.GAP_OUT)
	for name, tool in NAMES {
		at := int(tool) - first
		if at < 0 || at >= rows * columns {
			continue
		}
		r := draw.Rect{left.x + at / rows * width, left.y + at % rows * height, width, height}
		on := tool == g_tool
		if ui.button(c, r, "", on) {
			@(static, rodata) LETTERS := "123456789Ratm"
			key^ = keys.Key(LETTERS[int(tool)])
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
		.Gradient  = {0x0000, 0x7FFE, 0x7FFE, 0x7BFE, 0x7FFE, 0x5F7E, 0x7FFE, 0x5B6E, 0x76D6, 0x5B6A, 0x56D6, 0x4B2A, 0x5452, 0x4906, 0x7FFE, 0x0000},
		.Rounded   = {0x0000, 0x0000, 0x0000, 0x1FF8, 0x3FFC, 0x700E, 0x6006, 0x6006, 0x6006, 0x6006, 0x700E, 0x3FFC, 0x1FF8, 0x0000, 0x0000, 0x0000},
		.Arrow     = {0x0000, 0x03FC, 0x03FC, 0x001C, 0x003C, 0x006C, 0x00CC, 0x018C, 0x030C, 0x0600, 0x0C00, 0x1800, 0x3000, 0x6000, 0x4000, 0x0000},
		.Text      = {0x0000, 0x7FFE, 0x7FFE, 0x6186, 0x4182, 0x0180, 0x0180, 0x0180, 0x0180, 0x0180, 0x0180, 0x0180, 0x0180, 0x07E0, 0x07E0, 0x0000},
		.Select    = {0x0000, 0x739E, 0x739E, 0x6006, 0x0000, 0x0000, 0x6006, 0x6006, 0x6006, 0x6006, 0x0000, 0x0000, 0x6006, 0x79CE, 0x79CE, 0x0000},
	}
	bits_draw(to, r, ICONS[tool], color)
}

bits_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, icon: [ICON]u16, color: u32) {
	inside := draw.clipped(to, r)
	size := max((r.h - theme.GAP_IN) / ICON, 1)
	x, y := r.x + (r.w - ICON * size) / 2, r.y + (r.h - ICON * size) / 2
	for bits, row in icon {
		for column in 0 ..< ICON {
			if bits >> uint(ICON - 1 - column) & 1 != 0 {
				draw.fill(inside, {x + column * size, y + row * size, size, size}, color)
			}
		}
	}
}
