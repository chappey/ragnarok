package calc

import "lib:app"
import "lib:draw"
import "lib:font"
import "lib:ipc"
import "lib:theme"
import "lib:ui"

LINES_LEAST    :: 2 // our choice: of the history, before the pad gets any room
PAD_ROWS       :: 5
PAD_COLUMNS    :: 7
PAD_KEY_HEIGHT :: 56 // pixels, our choice: they grow up to that
WIDE_COLUMNS   :: 110 // our choice: from here on the history stands beside the rest
PAD_ENTER      :: "\n"
PAD_CLEAR      :: "\x1B"

Click :: struct {
	kind:   enum u8 {None, Type, Mode, Width, Signed, Base, Recall, Copy},
	number: int,
	text:   string, // Type
}

Look :: enum u8 {
	Digit,
	Operator,
	Name,
	Enter,
}

Pad_Key :: struct {
	name, types: string,
	look:        Look,
}

@(rodata)
PADS := [Mode][PAD_ROWS][PAD_COLUMNS]Pad_Key {
	.Standard = {
		{{"sin", "sin(", .Name}, {"sqrt", "sqrt(", .Name}, {"(", "(", .Operator}, {")", ")", .Operator}, {"%", "%", .Operator}, {"del", "\b", .Operator}, {"clear", PAD_CLEAR, .Operator}},
		{{"cos", "cos(", .Name}, {"exp", "exp(", .Name}, {"7", "7", .Digit}, {"8", "8", .Digit}, {"9", "9", .Digit}, {"/", "/", .Operator}, {"^", "^", .Operator}},
		{{"tan", "tan(", .Name}, {"ln", "ln(", .Name}, {"4", "4", .Digit}, {"5", "5", .Digit}, {"6", "6", .Digit}, {"*", "*", .Operator}, {"pi", "pi", .Name}},
		{{"floor", "floor(", .Name}, {"log", "log(", .Name}, {"1", "1", .Digit}, {"2", "2", .Digit}, {"3", "3", .Digit}, {"-", "-", .Operator}, {"e", "e", .Name}},
		{{"ceil", "ceil(", .Name}, {"abs", "abs(", .Name}, {"0", "0", .Digit}, {".", ".", .Digit}, {"ans", "ans", .Name}, {"+", "+", .Operator}, {"=", PAD_ENTER, .Enter}},
	},
	.Programmer = {
		{{"0x", "0x", .Name}, {"0b", "0b", .Name}, {"(", "(", .Operator}, {")", ")", .Operator}, {"%", "%", .Operator}, {"del", "\b", .Operator}, {"clear", PAD_CLEAR, .Operator}},
		{{"a", "a", .Digit}, {"b", "b", .Digit}, {"7", "7", .Digit}, {"8", "8", .Digit}, {"9", "9", .Digit}, {"/", "/", .Operator}, {"<<", "<<", .Operator}},
		{{"c", "c", .Digit}, {"d", "d", .Digit}, {"4", "4", .Digit}, {"5", "5", .Digit}, {"6", "6", .Digit}, {"*", "*", .Operator}, {">>", ">>", .Operator}},
		{{"e", "e", .Digit}, {"f", "f", .Digit}, {"1", "1", .Digit}, {"2", "2", .Digit}, {"3", "3", .Digit}, {"-", "-", .Operator}, {"&", "&", .Operator}},
		{{"~", "~", .Operator}, {"^", "^", .Operator}, {"0", "0", .Digit}, {"ans", "ans", .Name}, {"|", "|", .Operator}, {"+", "+", .Operator}, {"=", PAD_ENTER, .Enter}},
	},
}

g_large: font.Renderer // the result

view_open :: proc "contextless" () {
	if !font.text_open(&g_large, ipc.font_map(), ipc.window_text_size()) {
		ipc.exit("There is no font")
	}
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:           return ""
	case .Too_Long:       return "Too long"
	case .Too_Deep:       return "Too many inside of each other"
	case .Unfinished:     return "Something is missing here"
	case .Unexpected:     return "This cannot stand here"
	case .Unclosed:       return "This is never closed"
	case .Unknown_Name:   return "Unknown name"
	case .No_Argument:    return "A ( has to follow"
	case .Fraction:       return "Only whole numbers here"
	case .Too_Large:      return "Too large"
	case .Zero_Division:  return "Division by zero"
	case .Not_Real:       return "No real number"
	case .Negative_Shift: return "Shift by less than 0"
	}
	return ""
}

// Returns what was clicked, which is done once the picture is shown.
view_draw :: proc "contextless" () -> (click: Click) {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	c := &g_ui
	area := draw.inset(c.surface.clip, theme.PADDING)
	status_draw(c, ui.status_bar(c, &area), &click)
	head_draw(c, &area, &click)

	line := ui.line_height(c)
	pad_least := PAD_ROWS * (line + theme.GAP_IN) - theme.GAP_IN
	pad_most := PAD_ROWS * (PAD_KEY_HEIGHT + theme.GAP_IN) - theme.GAP_IN
	if area.w >= ui.columns(c, WIDE_COLUMNS) && area.h >= input_height(c, area.w / 2) + theme.GAP_OUT + pad_least {
		right := draw.split_right(&area, (area.w - theme.GAP_OUT) / 2)
		draw.split_right(&area, theme.GAP_OUT)
		input_draw(c, draw.split_top(&right, input_height(c, right.w)), &click)
		draw.split_top(&right, theme.GAP_OUT)
		pad_draw(c, right, &click)
	} else {
		spare := area.h - input_height(c, area.w) - 2 * theme.GAP_OUT - LINES_LEAST * line - 2 * theme.PADDING
		if spare >= pad_least {
			pad_draw(c, draw.split_bottom(&area, min(spare, pad_most)), &click)
			draw.split_bottom(&area, theme.GAP_OUT)
		}
		input_draw(c, draw.split_bottom(&area, input_height(c, area.w)), &click)
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	if area.h >= line + 2 * theme.PADDING {
		history_draw(c, ui.panel(c, area), &click)
	}
	return
}

// The first of some texts that has room, or nothing
fitting :: proc "contextless" (c: ^ui.Context, width: int, texts: ..string) -> string {
	for text in texts {
		if ui.columns(c, len(text)) <= width {
			return text
		}
	}
	return ""
}

status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, click: ^Click) {
	r := r
	if ui.button(c, draw.split_right(&r, ui.columns(c, 6)), "Copy", color = theme.ACCENT) {
		click^ = {kind = .Copy}
	}
	draw.split_right(&r, theme.GAP_OUT)
	if g_note.count > 0 {
		ui.label(c, r, ui.phrase_text(&g_note))
		return
	}
	text: string
	switch g_mode {
	case .Standard:
		text = fitting(c, r.w,
			"Enter result  Up/Down recall  Tab programmer  Ctrl+Y copy  Esc clear, quit",
			"Up/Down recall  Tab mode  Ctrl+Y copy  Esc quit", "Tab mode  Ctrl+Y copy  Esc quit", "Tab mode")
	case .Programmer:
		text = fitting(c, r.w,
			"Up/Down recall  Tab standard  Ctrl+W width  Ctrl+T sign  Ctrl+B base  Ctrl+Y copy  Esc clear, quit",
			"Tab mode  Ctrl+W width  Ctrl+T sign  Ctrl+B base  Ctrl+Y copy", "Ctrl+W width  Ctrl+T sign  Ctrl+B base", "Tab mode")
	}
	ui.label(c, r, text, theme.MUTED_HI)
}

// The modes, and for programmers the width and sign: in the same row, or in one of their own
head_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, click: ^Click) {
	@(static, rodata) MODES := [Mode]string{.Standard = "Standard", .Programmer = "Programmer"}
	@(static, rodata) WIDTHS := [4]string{"8", "16", "32", "64"}
	SETUP_COLUMNS :: 25 // of all widths and the sign
	height := ui.line_height(c) + theme.GAP_IN
	row := draw.split_top(area, height)
	draw.split_top(area, theme.GAP_OUT)
	for name, mode in MODES {
		if ui.button(c, draw.split_left(&row, ui.columns(c, len(name) + 2)), name, on = mode == g_mode) {
			click^ = {kind = .Mode, number = int(mode)}
		}
	}
	if g_mode == .Standard {
		ui.label(c, row, fitting(c, row.w - theme.GAP_OUT, "Angles in radians", "Radians"), theme.MUTED, .Right)
		return
	}
	if row.w < ui.columns(c, SETUP_COLUMNS) + theme.GAP_OUT {
		row = draw.split_top(area, height)
		draw.split_top(area, theme.GAP_OUT)
	} else {
		draw.split_left(&row, row.w - ui.columns(c, SETUP_COLUMNS))
	}
	for name, i in WIDTHS {
		width := 8 << uint(i)
		if ui.button(c, draw.split_left(&row, ui.columns(c, len(name) + 2)), name, on = width == int(g_width)) {
			click^ = {kind = .Width, number = width}
		}
	}
	if ui.button(c, draw.split_left(&row, ui.columns(c, 10)), "signed" if g_signed else "unsigned", color = theme.ACCENT) {
		click^ = {kind = .Signed}
	}
}

// -- The history --

history_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, click: ^Click) {
	page := &g_pages[g_mode]
	if page.list.count == 0 {
		example := "Try 2 * (3 + 4) and Enter" if g_mode == .Standard else "Try 0xff & ~0b1010 and Enter"
		ui.label(c, area, fitting(c, area.w, example), theme.MUTED, .Center)
		return
	}
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		page.list.plain = true // else the wheel could pick another one than the line has
	}
	rows, picked := ui.list(c, area, &page.list)
	if picked != .None {
		click^ = {kind = .Recall, number = page.list.picked}
	}
	for row, index in ui.list_row(&rows) {
		row, entry := row, &page.entries[index]
		result := string(entry.result[:entry.result_count])
		ui.label(c, draw.split_right(&row, ui.columns(c, len(result))), result, theme.FG_HI)
		draw.split_right(&row, ui.columns(c, 2))
		text, room := string(entry.text[:entry.text_count]), row.w / c.text.width
		if len(text) <= room {
			ui.label(c, row, text, theme.MUTED_HI)
		} else if room > 2 {
			ui.label_next(c, &row, text[:room - 2], theme.MUTED_HI)
			ui.label(c, row, "..", theme.MUTED)
		}
	}
}

// -- The line and what it comes to --

BASE_COLUMNS :: 5 // for the name of a base

// The rows that all bits take: 32 in each, or 16 if that is too wide
bits_rows :: proc "contextless" (c: ^ui.Context, width: int) -> int {
	in_row := 32 if width >= ui.columns(c, BASE_COLUMNS + 39) else 16 // 7 gaps
	return max(int(g_width) / in_row, 1)
}

// The panel with the line, a row for errors, and the result or the four bases
input_height :: proc "contextless" (c: ^ui.Context, width: int) -> int {
	rows := 4 if g_mode == .Standard else 5 + bits_rows(c, width - 2 * theme.PADDING)
	return rows * ui.line_height(c) + 2 * theme.PADDING
}

input_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, click: ^Click) {
	area := ui.panel(c, r, border = theme.BORDER_HI)
	line := ui.line_take(c, &area)
	ui.text_input(c, line, PROMPT, &g_field)
	note := ui.line_take(c, &area)
	if g_error != .None {
		error_draw(c, note)
	}
	value, ok := value_shown()
	if g_mode == .Programmer {
		for base in Base {
			height := ui.line_height(c) * (bits_rows(c, area.w) if base == .Bin else 1)
			base_draw(c, draw.split_top(&area, height), base, value.bits, ok, click)
		}
	} else if ok {
		buffer: [FORMAT_BYTES]u8
		text := number_format(&buffer, value.number)
		usual := c.text
		if font.text_resize(&g_large, 2 * int(usual.size)) && len(text) * g_large.width <= area.w {
			c.text = &g_large
		}
		ui.label(c, area, text, theme.FG_HI if g_field.count == 0 else theme.MUTED_HI, .Right) // it is not `ans` yet
		c.text = usual
	}
}

PROMPT :: "> "

// Points at the character with a ^, in the row below ui.text_input.
error_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	text := error_text(g_error)
	columns := r.w / c.text.width
	room := columns - len(PROMPT) - 1 // the last one is for the cursor
	at := g_error_at
	if g_field.count > room { // the line shows only its end, behind two points
		at = max(at - g_field.count + room, 0)
	}
	at += len(PROMPT)
	place := r
	draw.split_left(&place, ui.columns(c, at))
	ui.label_next(c, &place, "^ ", theme.ERR)
	if at + 2 + len(text) <= columns {
		ui.label(c, place, text, theme.ERR)
	} else {
		place = r
		ui.label(c, draw.split_left(&place, ui.columns(c, max(at - 1, 0))), text, theme.ERR, .Right)
	}
}

// The number in one base. A click chooses that and copies it.
base_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, base: Base, bits: u64, ok: bool, click: ^Click) {
	@(static, rodata) NAMES := [Base]string{.Dec = "DEC", .Hex = "HEX", .Oct = "OCT", .Bin = "BIN"}
	place := draw.Rect{r.x - theme.GAP_IN, r.y, r.w + 2 * theme.GAP_IN, r.h}
	if base == g_base {
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SELECTED)
	}
	if ui.button(c, place, "") {
		click^ = {kind = .Base, number = int(base)}
	}
	rest := r
	first := ui.line_take(c, &rest)
	ui.label(c, draw.split_left(&first, ui.columns(c, BASE_COLUMNS)), NAMES[base], theme.ACCENT)
	if !ok {
		return
	}
	buffer: [FORMAT_BYTES]u8
	text := bits_format(&buffer, bits, g_width, g_signed, base, grouped = true)
	color := theme.FG_HI if g_field.count == 0 else theme.FG
	#partial switch base {
	case .Bin:
		rows := bits_rows(c, r.w)
		length := (len(text) + 1) / rows // with the gap behind it
		for i in 0 ..< rows {
			ui.label(c, first, text[i * length:min((i + 1) * length, len(text))], color)
			first.y += first.h
		}
	case:
		ui.label_next(c, &first, text, color)
		if base == .Dec && is_negative(bits, g_width, true) { // the other sign has another number
			other: [FORMAT_BYTES]u8
			reading := bits_format(&other, bits, g_width, !g_signed, .Dec)
			name := " unsigned" if g_signed else " signed"
			if ui.columns(c, len(reading) + len(name) + 2) <= first.w {
				at := ui.label(c, {first.x, first.y, first.w - ui.columns(c, len(name)), first.h}, reading, theme.FG, .Right)
				ui.label(c, {at, first.y, first.w, first.h}, name, theme.FG)
			}
		}
	}
}

// -- The pad --

pad_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, click: ^Click) {
	for &keys, y in PADS[g_mode] {
		top, end := (area.h + theme.GAP_IN) * y / PAD_ROWS, (area.h + theme.GAP_IN) * (y + 1) / PAD_ROWS // with a gap below
		for &key, x in keys {
			left, right := (area.w + theme.GAP_IN) * x / PAD_COLUMNS, (area.w + theme.GAP_IN) * (x + 1) / PAD_COLUMNS
			r := draw.Rect{area.x + left, area.y + top, right - left - theme.GAP_IN, end - top - theme.GAP_IN}
			color := theme.FG_HI
			#partial switch key.look {
			case .Operator: color = theme.ACCENT
			case .Name:     color = theme.CODE_CONSTANT
			}
			draw.rounded_rect(c.surface, r, theme.RADIUS, theme.BORDER)
			draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS - 1, theme.SURFACE)
			if ui.button(c, r, key.name, key.look == .Enter, color) {
				click^ = {kind = .Type, text = key.types}
			}
		}
	}
}
