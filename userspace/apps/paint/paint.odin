/*
A painting program for small pictures, with layers. tiles.odin has the pixels, canvas.odin paints and history.odin
remembers, all without a window. picture.odin has the files and view.odin the window; here is what the user does.
Services 49
*/
package paint

import "lib:draw"
import "lib:draw/font"
import "lib:fmt"
import "lib:ipc"
import "lib:system/settings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

Mode :: enum u8 {
	List, // of the pictures in the folder
	Paint,
	Text, // typing on the canvas
	Color, // typing a color
	Quit, // asking whether to
	Leave, // the same, for the list
	Take, // the same, for what was dropped here or chosen
}

Tool :: enum u8 { // in the order of the keys 1 to 9, and then those with only a letter
	Pencil,
	Brush,
	Eraser,
	Line,
	Rectangle,
	Circle,
	Fill,
	Picker,
	Gradient,
	Rounded,
	Arrow,
	Text,
	Select,
}

// What the left button is doing while it is down, or the right one for Pick
Drag :: enum u8 {
	None,
	Paint, // a change that is not over
	Pick, // the color below the pointer
	Pan,
	Marquee, // a new selection
	Move, // the selection, which is taken off its layer at the first step
	Text, // the text that is being typed
}

SEEDS_MOST    :: 65536 // our choice: a fill that needs more takes longer
PAPER         :: 0xFFFFFF // what a new picture and a JPEG are on
BUTTON_LEFT   :: 1
BUTTON_RIGHT  :: 2
BUTTON_MIDDLE :: 3
KEY_SPACE     :: 0x2C // HID Usage Tables 1.7, 10

g_mode: Mode
g_tool := Tool.Brush
g_radii := [Tool]int {
	.Pencil    = 0,
	.Brush     = 3,
	.Eraser    = 8,
	.Line      = 1,
	.Rectangle = 1,
	.Circle    = 1,
	.Fill      = 0,
	.Picker    = 0,
	.Gradient  = 0,
	.Rounded   = 1,
	.Arrow     = 2,
	.Text      = 0,
	.Select    = 0,
}
g_softness: int // of the brush and the eraser, in percent
g_tolerance := 32 // of a fill, up to 255. The smooth edge of a line does not stop there
g_corner := 16 // of a rounded rectangle, in pixels
g_filled: bool // shapes that have an inside. For a gradient: circles
g_smooth := true // edges, but those of the pencil
g_grid := true // between the pixels, if they are large
g_drag: Drag
g_from, g_last: [2]int // where that began on the canvas, and where it is
g_moved: Placement // the selection, when it began to move
g_pan_last: [2]int // in the window
g_space: bool // it is down
g_pointer: [2]int // in the window
g_input: ui.Field
g_note: ui.Phrase // in the status line until the next key or click
g_note_bad: bool
g_list: ui.List // a new picture, and g_entries
g_typing: keys.State
g_ui: ui.Context
g_seeds: [SEEDS_MOST]Seed
g_offered: int // of app.g_dropped, those that are there since the last drop

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "paint")
	ipc.drop_accept(.Writes)
	if why := pictures_open(); why != "" {
		ipc.exit(why)
	}
	view_draw()
	for {
		due := settings.follow(&g_typing)
		idle := true
		for event in ipc.event_pop(&ipc.g_window.events) {
			idle = false
			due |= ui.event(&g_ui, event)
			due |= event_take(event)
			if event.kind == .Button {
				view_draw()
			}
		}
		if key := keys.take_repeat(&g_typing, ipc.now_us()); key != 0 {
			due = true
			key_take(key)
		}
		if g_short {
			g_short = false
			note_set(true, refusal_text(.Memory_Short))
		}
		if due || idle || app.is_picture_due() {
			view_draw()
		}
		ipc.wake_wait(g_typing.repeat_us)
	}
}

// Says something in the status line. Returns false, for whoever has failed.
note_set :: proc "contextless" (bad: bool, parts: ..string) -> bool {
	g_note, g_note_bad = {}, bad
	ui.phrase_add(&g_note, ..parts)
	return false
}

refuse :: proc "contextless" (refusal: Refusal) {
	if refusal != .None {
		note_set(true, refusal_text(refusal))
	}
}

// True if the window looks different then.
event_take :: proc "contextless" (event: ipc.Event) -> bool {
	#partial switch event.kind {
	case .Key:
		if event.code == KEY_SPACE {
			g_space = event.down
		}
		if key := keys.take(&g_typing, event.code, event.down, ipc.now_us()); key != 0 {
			g_note.count = 0
			key_take(key)
		}
		if g_drag == .Paint || g_drag == .Marquee { // Shift may have changed
			drag_to(g_last)
			return true
		}
	case .Focus: keys.locks_set(&g_typing, event.code)
	case .Blur:
		keys.release(&g_typing)
		drag_end()
		g_space, g_pointer = false, -1
	case .Close: leave(.Quit)
	case .Paste:
		#partial switch g_mode {
		case .Text:
			ui.field_paste(&g_text, ipc.clip_pasted(), lines = true)
			text_show()
			return true
		case .Color:
			text := ipc.clip_pasted()
			ui.field_paste(&g_input, text[1:] if g_input.count == 0 && len(text) > 0 && text[0] == '#' else text)
			return true
		}
	case .Drop:
		app.messages_read() // it is there by now
		if app.g_dropped_count == 0 {
			break
		}
		if g_mode == .Quit || g_mode == .Leave { // one question at a time
			app.dropped_forget()
			break
		}
		if g_mode == .Take { // what comes last is what the user wants
			app.dropped_forget(g_offered)
			app.chosen_forget()
		}
		g_offered = app.g_dropped_count
		g_note.count = 0
		leave(.Take)
		return true
	case .Chosen:
		if !app.chosen_counts(event) {
			return false
		}
		if app.g_choosing == .Save {
			if file, ok := app.chosen_take(); ok {
				save_chosen(file)
			}
		} else if g_mode == .Quit || g_mode == .Leave {
			app.chosen_forget()
		} else if app.g_chosen_count > 0 {
			app.dropped_forget()
			leave(.Take)
		}
		return true
	case .Button:
		g_pointer = {int(event.x), int(event.y)}
		if !event.down {
			if g_drag != .None && event.code == g_drag_button {
				drag_end()
			}
		} else if g_drag == .None && (g_mode == .Paint || g_mode == .Text) {
			g_note.count = 0
			g_drag_button = event.code
			button_take(event.code)
		}
	case .Motion:
		g_pointer = {int(event.x), int(event.y)}
		#partial switch g_drag {
		case .None:
		case .Pan:
			view_pan(g_pointer - g_pan_last)
			g_pan_last = g_pointer
		case .Pick: color_pick()
		case:       drag_to(canvas_at(g_pointer))
		}
		return g_mode == .Paint || g_mode == .Text // the place in the status line, and the brush
	case .Wheel:
		if (g_mode == .Paint || g_mode == .Text) && g_drag == .None && draw.contains(g_view, g_pointer) {
			zoom_step(clamp(int(event.y), -len(ZOOMS), len(ZOOMS)), g_pointer)
		}
	}
	return false
}

g_drag_button: u8 // that has to go up for the end

// -- Painting with the pointer --

// A button goes down, and nothing else is going on.
button_take :: proc "contextless" (code: u8) {
	if code == BUTTON_RIGHT {
		if color, ok := swatch_at(g_pointer); ok {
			g_color_back = color
			return
		}
	}
	if !draw.contains(g_view, g_pointer) {
		return
	}
	switch code {
	case BUTTON_MIDDLE: g_drag, g_pan_last = .Pan, g_pointer
	case BUTTON_RIGHT:
		g_drag = .Pick
		color_pick()
	case BUTTON_LEFT:
		switch {
		case g_space && g_mode == .Paint: g_drag, g_pan_last = .Pan, g_pointer
		case g_mode == .Text:
			g_drag, g_from, g_last = .Text, canvas_at(g_pointer) - g_text_at, canvas_at(g_pointer)
		case g_tool == .Picker:
			g_drag = .Pick
			color_pick()
		case: paint_begin()
		}
	}
}

// Whether the active layer can be painted on. If not, it says why.
is_layer_ready :: proc "contextless" () -> bool {
	return !g_state.layers[g_state.active].hidden || note_set(true, "This layer is hidden: v shows it")
}

paint_begin :: proc "contextless" () {
	at := canvas_at(g_pointer)
	if g_tool == .Select {
		g_drag, g_from, g_last = .Marquee, at, at
		if draw.contains(g_state.selection, at) {
			change_end() // of the arrow keys
			g_drag = .Move
		} else {
			float_drop()
			g_state.selection = {}
		}
		return
	}
	float_drop()
	if !is_layer_ready() {
		return
	}
	brush_set(g_radii[g_tool])
	if g_tool == .Text {
		if font_get() == nil {
			note_set(true, "This font is not there")
			return
		}
		change_begin()
		g_mode, g_text.count, g_text_at = .Text, 0, at
		return
	}
	change_begin()
	if g_tool == .Fill {
		flood_fill(at, g_tolerance, g_seeds[:])
		mask_paint(.Color, g_color)
		color_used(g_color)
		mask_clear()
		change_end()
		return
	}
	g_drag, g_from, g_last = .Paint, at, at
	drag_to(at)
}

// The pointer comes in steps, so a line leads to it from the last place.
drag_to :: proc "contextless" (to: [2]int) {
	#partial switch g_drag {
	case .Paint:   paint_to(to)
	case .Marquee:
		if to != g_from || !draw.is_empty(g_state.selection) {
			end := place_straighten(g_from, to, eighths = false) if shift_held() else to
			r := draw.intersect(box_between(g_from, end), canvas_rect())
			g_state.selection = r if !draw.is_empty(r) else {}
		}
	case .Move:
		if !g_is_open {
			if to == g_from {
				return
			}
			if !is_layer_ready() {
				g_drag = .None
				return
			}
			refusal := float_lift()
			if refusal == .None {
				refusal = float_step()
			}
			if refusal != .None {
				refuse(refusal)
				g_drag = .None
				return
			}
			g_moved = g_float.now
		}
		if to != g_last {
			next := g_moved
			next.rect.x += to.x - g_from.x
			next.rect.y += to.y - g_from.y
			float_show(next)
		}
	case .Text:
		if at := to - g_from; at != g_text_at {
			g_text_at = at
			text_show()
		}
	}
	g_last = to
}

paint_to :: proc "contextless" (to: [2]int) {
	reach := f32(g_radius) + 0.5
	#partial switch g_tool {
	case .Pencil, .Brush, .Eraser:
		if g_tool != .Pencil && g_smooth {
			shape_put({kind = .Segment, a = vector_of(g_last), b = vector_of(to), reach = reach, soft = f32(g_softness) / 100})
		} else {
			line_put(g_last, to)
		}
		mask_paint(.Nothing if g_tool == .Eraser else .Color, g_color)
		return
	}
	// A shape is painted as it would be if this were the end, and then taken back for the next one.
	change_restart()
	mask_clear()
	end := to
	if shift_held() {
		end = place_straighten(g_from, to, eighths = g_tool == .Line || g_tool == .Arrow || g_tool == .Gradient)
	}
	box := box_between(g_from, end)
	#partial switch g_tool {
	case .Line:
		if g_smooth {
			shape_put({kind = .Segment, a = vector_of(g_from), b = vector_of(end), reach = reach})
		} else {
			line_put(g_from, end)
		}
	case .Rectangle: rectangle_put(box, g_filled)
	case .Circle:
		if g_smooth {
			ellipse_smooth_put(box, g_filled)
		} else {
			ellipse_put(box, g_filled)
		}
	case .Rounded:  box_round_put(box, g_corner, g_filled, !g_smooth)
	case .Arrow:    shape_put({kind = .Arrow, a = vector_of(g_from), b = vector_of(end), reach = reach, crisp = !g_smooth})
	case .Gradient: gradient_put(g_from, end, {g_color, g_color_back}, g_filled)
	}
	mask_paint(.Color, g_color)
}

drag_end :: proc "contextless" () {
	#partial switch g_drag {
	case .Paint:
		mask_clear()
		change_end()
		if g_tool != .Eraser {
			color_used(g_color)
		}
	case .Move: change_end()
	}
	g_drag = .None
}

// Takes back what the button was doing.
drag_cancel :: proc "contextless" () {
	#partial switch g_drag {
	case .Paint:
		change_restart()
		mask_clear()
		change_end()
	case .Move:
		if g_is_open {
			float_cancel()
		}
	case .Marquee: g_state.selection = {}
	}
	g_drag = .None
}

shift_held :: proc "contextless" () -> bool {
	return g_typing.modifiers & keys.SHIFT_BITS != 0
}

// For Shift: the corner that makes a square, or the nearest end of a line that is level, upright or between both.
place_straighten :: proc "contextless" (from, to: [2]int, eighths: bool) -> [2]int {
	by := to - from
	if eighths && abs(by.x) > 2 * abs(by.y) {
		return {to.x, from.y}
	}
	if eighths && abs(by.y) > 2 * abs(by.x) {
		return {from.x, to.y}
	}
	side := max(abs(by.x), abs(by.y))
	return from + {side if by.x >= 0 else -side, side if by.y >= 0 else -side}
}

// The color that is seen there. Where nothing is, it stays.
color_pick :: proc "contextless" () {
	if at := canvas_at(g_pointer); draw.contains(g_view, g_pointer) && draw.contains(canvas_rect(), at) {
		if color := pixel_get(&g_shown, at.x, at.y); color >> 24 != 0 {
			g_color = color & 0xFF_FFFF
		}
	}
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	switch g_mode {
	case .List:
		if ui.list_key(&g_list, key) {
			return
		}
		switch key {
		case '\n', 'l', keys.RIGHT: entry_open()
		case keys.CONTROL | 'v':    picture_paste(alone = true)
		case 'O', keys.CONTROL | 'o': app.choose_open(ENDINGS_READ, writes = true)
		case 'q', keys.ESCAPE:      leave(.Quit)
		}
	case .Paint:
		if g_drag == .None {
			paint_key(key)
		} else if key == keys.ESCAPE {
			drag_cancel()
		}
	case .Text: text_key(key)
	case .Color:
		switch key {
		case '\n':
			g_mode = .Paint
			color_enter()
		case keys.ESCAPE: g_mode = .Paint
		case:             ui.field_key(&g_input, key)
		}
	case .Quit, .Leave, .Take: answer_take(ui.dialog_key(key))
	}
}

text_key :: proc "contextless" (key: keys.Key) {
	switch {
	case key == '\n' && shift_held():
		ui.field_put(&g_text, "\n")
	case key == '\n': text_end(keep = true)
	case key == keys.ESCAPE: text_end(keep = false)
	case ui.field_key(&g_text, key): text_show()
	case key & keys.CONTROL != 0:
		text_end(keep = true)
		paint_key(key)
	}
}

text_end :: proc "contextless" (keep: bool) {
	if g_mode != .Text {
		return
	}
	if !keep {
		change_restart()
	} else if g_text.count > 0 {
		color_used(g_color)
	}
	mask_clear()
	change_end()
	g_mode, g_drag = .Paint, .None
}

paint_key :: proc "contextless" (key: keys.Key) {
	PAN :: 64 // our choice: pixels of the window
	NUDGE :: 10 // our choice: pixels of the canvas, with Shift
	switch key {
	case '1' ..= '9':          tool_set(Tool(key - '1'))
	case 'p':                  tool_set(.Pencil)
	case 'b':                  tool_set(.Brush)
	case 'e':                  tool_set(.Eraser)
	case 'n':                  tool_set(.Line)
	case 'r':                  tool_set(.Rectangle)
	case 'R':                  tool_set(.Rounded)
	case 'E':                  tool_set(.Circle)
	case 'g':                  tool_set(.Fill)
	case 'i':                  tool_set(.Picker)
	case 'd':                  tool_set(.Gradient)
	case 'a':                  tool_set(.Arrow)
	case 't':                  tool_set(.Text)
	case 'm':                  tool_set(.Select)
	case '[':                  size_set(size_get() - 1)
	case ']':                  size_set(size_get() + 1)
	case '{':                  g_softness = max(g_softness - 10, 0)
	case '}':                  g_softness = min(g_softness + 10, 100)
	case '+', '=':             zoom_step(1, view_middle())
	case '-':                  zoom_step(-1, view_middle())
	case '0':                  zoom_fit(len(ZOOMS) - 1)
	case 'h':                  view_pan({PAN, 0})
	case 'l':                  view_pan({-PAN, 0})
	case 'k':                  view_pan({0, PAN})
	case 'j':                  view_pan({0, -PAN})
	case keys.LEFT:            arrow_take({-1, 0}, PAN)
	case keys.RIGHT:           arrow_take({1, 0}, PAN)
	case keys.UP:              arrow_take({0, -1}, PAN)
	case keys.DOWN:            arrow_take({0, 1}, PAN)
	case keys.SHIFT | keys.LEFT:  arrow_take({-NUDGE, 0}, PAN / NUDGE)
	case keys.SHIFT | keys.RIGHT: arrow_take({NUDGE, 0}, PAN / NUDGE)
	case keys.SHIFT | keys.UP:    arrow_take({0, -NUDGE}, PAN / NUDGE)
	case keys.SHIFT | keys.DOWN:  arrow_take({0, NUDGE}, PAN / NUDGE)
	case 'f', 's', 'T':        option_take(key)
	case 'G':                  g_grid = !g_grid
	case 'x':                  g_color, g_color_back = g_color_back, g_color
	case 'P':                  g_palette = Palette((int(g_palette) + 1) % len(Palette))
	case ',':                  color_step(-1)
	case '.':                  color_step(1)
	case 'c':                  color_copy()
	case '#':                  g_mode, g_input.count = .Color, 0
	case '\t':                 panel_toggle()
	case keys.CONTROL | 'a':
		float_drop()
		tool_set(.Select)
		g_state.selection = canvas_rect()
	case keys.CONTROL | 'd':
		float_drop()
		g_state.selection = {}
	case '\n': float_drop()
	case 'H':  selection_change(.Flip_Across)
	case 'V':  selection_change(.Flip_Down)
	case '>':  selection_change(.Turn_Right)
	case '<':  selection_change(.Turn_Left)
	case keys.DELETE:
		if is_layer_ready() {
			selection_clear()
		}
	case keys.CONTROL | 'c': picture_copy()
	case keys.CONTROL | 'x':
		if draw.is_empty(g_state.selection) {
			note_set(true, "Select something first, with m")
		} else if is_layer_ready() && picture_copy() {
			selection_clear()
		}
	case keys.CONTROL | 'v':
		if is_layer_ready() {
			picture_paste(alone = false)
		}
	case 'N', 'D', 'M', 'v', keys.PAGE_UP, keys.PAGE_DOWN, keys.SHIFT | keys.PAGE_UP, keys.SHIFT | keys.PAGE_DOWN, keys.SHIFT | keys.DELETE:
		layer_key(key)
	case 'o': leave(.Leave)
	case 'O', keys.CONTROL | 'o': app.choose_open(ENDINGS_READ, writes = true)
	case keys.ESCAPE:
		if draw.is_empty(g_state.selection) {
			leave(.Quit)
			return
		}
		float_drop()
		g_state.selection = {}
	case 'q': leave(.Quit)
	case 'u', keys.CONTROL | 'z':
		if shift_held() && key != 'u' {
			redo_do()
			return
		}
		float_drop()
		if !undo() {
			note_set(false, "Nothing to undo")
		}
	case 'U', keys.CONTROL | 'y', keys.CONTROL | 'r': redo_do()
	case keys.CONTROL | 's':
		saving_show()
		picture_save()
	case 'S': save_ask()
	}
}

redo_do :: proc "contextless" () {
	float_drop()
	if !redo() {
		note_set(false, "Nothing to redo")
	}
}

layer_key :: proc "contextless" (key: keys.Key) {
	float_drop()
	switch key {
	case 'N':                           refuse(layer_add())
	case 'D':                           refuse(layer_add(copies = true))
	case 'M':                           refuse(layer_merge())
	case 'v':                           layer_hide(g_state.active)
	case keys.PAGE_UP:                  g_state.active = min(g_state.active + 1, g_state.count - 1)
	case keys.PAGE_DOWN:                g_state.active = max(g_state.active - 1, 0)
	case keys.SHIFT | keys.PAGE_UP:     refuse(layer_move(1))
	case keys.SHIFT | keys.PAGE_DOWN:   refuse(layer_move(-1))
	case keys.SHIFT | keys.DELETE:      refuse(layer_delete())
	}
}

selection_change :: proc "contextless" (key: Float_Change) {
	if is_layer_ready() {
		refuse(float_change(key))
	}
}

// With the marquee they move what is selected, and otherwise the view, the other way.
arrow_take :: proc "contextless" (by: [2]int, pan: int) {
	if g_tool != .Select || draw.is_empty(g_state.selection) {
		view_pan(-by * pan)
	} else if is_layer_ready() {
		refuse(float_nudge(by))
	}
}

// Those that text which is being typed takes up at once
option_take :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'f': g_filled = !g_filled
	case 's': g_smooth = !g_smooth
	case 'T': g_text_font = .Mono if g_text_font == .Sans else .Sans
	}
	if g_mode == .Text {
		text_show()
	}
}

tool_set :: proc "contextless" (tool: Tool) {
	text_end(keep = true)
	if tool != .Select {
		float_drop()
	}
	g_tool = tool
}

has_size :: proc "contextless" (tool: Tool) -> bool {
	#partial switch tool {
	case .Pencil, .Fill, .Picker, .Gradient, .Select: return false
	}
	return true
}

// For text it is the em, for the rest the radius.
size_get :: proc "contextless" () -> int {
	return g_text_size if g_tool == .Text else g_radii[g_tool]
}

size_set :: proc "contextless" (size: int) {
	if g_tool == .Text {
		g_text_size = clamp(size, TEXT_SIZE_LEAST, font.SIZE_MOST)
		if g_mode == .Text {
			text_show()
		}
	} else if has_size(g_tool) {
		g_radii[g_tool] = clamp(size, 0, RADIUS_MOST)
	}
}

color_enter :: proc "contextless" () {
	text := ui.field_text(&g_input)
	if len(text) > 0 && text[0] == '#' {
		text = text[1:]
	}
	value: u32
	good := len(text) == 6
	for i in 0 ..< len(text) {
		digit := fmt.hex_digit(text[i])
		good &&= digit < 16
		value = value << 4 | u32(digit & 15)
	}
	if !good {
		note_set(true, "A color has six hexadecimal digits, such as 2E436E")
		return
	}
	g_color = value
}

color_text :: proc "contextless" (buffer: ^[7]u8, color: u32) -> string {
	@(static, rodata) DIGITS := "0123456789ABCDEF"
	buffer[0] = '#'
	for i in 0 ..< 6 {
		buffer[1 + i] = DIGITS[color >> uint(20 - 4 * i) & 15]
	}
	return string(buffer[:])
}

color_copy :: proc "contextless" () {
	if !ipc.g_window_clipboard { // whoever has started it had none
		note_set(true, "There is no clipboard here")
		return
	}
	buffer: [7]u8
	text := color_text(&buffer, g_color)
	ipc.clip_copy(transmute([]u8)text)
	note_set(false, "Copied ", text)
}

// -- Leaving, and other pictures --

// Asks first if something would be lost.
leave :: proc "contextless" (to: Mode) {
	if g_mode == to {
		return // it is asked already
	}
	drag_end()
	text_end(keep = true)
	change_end()
	if to == .Leave && !has_folder() {
		note_set(true, "There is no folder with other pictures")
		return
	}
	g_mode = to
	if !is_modified() {
		answer_take(.Yes)
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	switch answer {
	case .None:
	case .No:
		app.dropped_forget()
		app.chosen_forget()
		g_mode = .Paint
	case .Yes:
		if g_mode == .Quit {
			ipc.exit()
		}
		takes := g_mode == .Take
		canvas_close()
		g_mode = .List
		if file, ok := app.chosen_take(); ok {
			chosen_open(file)
		} else if takes {
			dropped_open()
		} else {
			folder_read()
		}
	}
}

// What was dropped takes the place of all that we were given. If it is no picture there is a new one, which can be
// painted but not saved, as nothing is there that it could be saved as.
@(private="file")
dropped_open :: proc "contextless" () {
	app.dropped_take()
	chosen_drop()
	g_folder, g_files, g_single, g_kept, g_told_flat = nil, nil, false, false, false
	if why := pictures_open(); why != "" {
		picture_new()
		note_set(true, "Not opened: ", why)
	}
}

// What the user has chosen takes the place of the picture. The folder stays.
@(private="file")
chosen_open :: proc "contextless" (file: app.Folder) {
	chosen_drop()
	g_chosen, g_kept, g_told_flat = file, false, false
	if why := single_open(&g_chosen); why != "" {
		picture_new()
		note_set(true, "Not opened: ", why)
	}
}

entry_open :: proc "contextless" () {
	if g_list.picked == 0 {
		picture_new()
		return
	}
	name_set(entry_name(&g_entries[g_list.picked - 1]))
	note_set(false, "Loading ", ui.field_text(&g_name))
	view_draw()
	g_note.count = 0
	name := g_name // picture_load may choose another
	if why := picture_load(ui.field_text(&name)); why != "" {
		note_set(true, why)
	}
}

saving_show :: proc "contextless" () {
	change_end()
	note_set(false, "Saving")
	view_draw()
}
