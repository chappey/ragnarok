/*
A painting program for small pictures. canvas.odin paints and history.odin remembers, both without a window,
picture.odin has the files and view.odin the window; here is what the user does. Services 49
*/
package paint

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:settings"
import "lib:ui"

Mode :: enum u8 {
	List, // of the pictures in the folder
	Paint,
	Save_As, // typing a name
	Color, // typing a color
	Quit, // asking whether to
	Leave, // the same, for the list
}

Tool :: enum u8 { // in the order of the keys 1 to 8
	Pencil,
	Brush,
	Eraser,
	Line,
	Rectangle,
	Circle,
	Fill,
	Picker,
}

SEEDS_MOST   :: 65536 // our choice: a fill that needs more takes longer
SHIFT_BITS   :: 0x22 // both of them in keys.State.modifiers
BUTTON_LEFT  :: 1
BUTTON_RIGHT :: 2

g_mode: Mode
g_tool := Tool.Brush
g_radii := [Tool]int{.Pencil = 0, .Brush = 3, .Eraser = 8, .Line = 1, .Rectangle = 1, .Circle = 1, .Fill = 0, .Picker = 0}
g_filled: bool // rectangles and circles
g_color: u32 // black
g_painting: bool // the button is down, for a change that is not over
g_picking: bool // the same, for the color below the pointer
g_from, g_last: [2]int // where that change began, and where it is
g_pointer: [2]int // in the window
g_input: ui.Field
g_note: ui.Phrase // in the status line until the next key or click
g_note_bad: bool
g_list: ui.List // a new picture, and g_entries
g_typing: keys.State
g_ui: ui.Context
g_seeds: [SEEDS_MOST]Seed
g_has_clipboard: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "paint")
	for &m in start.messages.items { // lib:app has taken them, but they are still there
		g_has_clipboard |= m.kind == .Connect && m.service == .Window && bool(m.clipboard)
	}
	pictures_open()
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
		if due || idle { // waking for nothing may mean a new size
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

// True if the window looks different then.
event_take :: proc "contextless" (event: ipc.Event) -> bool {
	#partial switch event.kind {
	case .Key:
		if key := keys.take(&g_typing, event.code, event.down, ipc.now_us()); key != 0 {
			g_note.count = 0
			key_take(key)
		}
		if g_painting { // Shift may have changed
			paint_to(g_last)
			return true
		}
	case .Blur:
		keys.release(&g_typing)
		paint_end()
		g_picking, g_pointer = false, -1
	case .Close: leave(.Quit)
	case .Button:
		g_pointer = {int(event.x), int(event.y)}
		if !event.down {
			if event.code == BUTTON_LEFT {
				paint_end()
			}
			g_picking = false
		} else if g_mode == .Paint && !g_painting {
			g_note.count = 0
			if draw.contains(g_view, g_pointer) {
				if event.code == BUTTON_RIGHT || (event.code == BUTTON_LEFT && g_tool == .Picker) {
					g_picking = true
					color_pick()
				} else if event.code == BUTTON_LEFT {
					paint_begin()
				}
			}
		}
	case .Motion:
		g_pointer = {int(event.x), int(event.y)}
		if g_painting {
			paint_to(canvas_at(g_pointer))
		} else if g_picking {
			color_pick()
		}
		return g_mode == .Paint // the place in the status line, and the brush
	case .Wheel:
		if g_mode == .Paint && !g_painting && draw.contains(g_view, g_pointer) {
			zoom_step(clamp(int(event.y), -len(ZOOMS), len(ZOOMS)), g_pointer)
		}
	}
	return false
}

// -- Painting with the pointer --

paint_begin :: proc "contextless" () {
	at := canvas_at(g_pointer)
	brush_set(g_radii[g_tool])
	change_begin()
	if g_tool == .Fill {
		flood_fill(at, g_color, g_seeds[:])
		return
	}
	g_painting, g_from, g_last = true, at, at
	paint_to(at)
}

// The pointer comes in steps, so a line leads to it from the last place.
paint_to :: proc "contextless" (to: [2]int) {
	#partial switch g_tool {
	case .Pencil, .Brush: line_put(g_last, to, g_color)
	case .Eraser:         line_put(g_last, to, PAPER)
	case:
		// A shape is painted as it would be if this were the end, and then taken back for the next one.
		change_restart()
		end := to
		if g_typing.modifiers & SHIFT_BITS != 0 {
			end = place_straighten(g_from, to, eighths = g_tool == .Line)
		}
		#partial switch g_tool {
		case .Line:      line_put(g_from, end, g_color)
		case .Rectangle: rectangle_put(box_between(g_from, end), g_filled, g_color)
		case .Circle:    ellipse_put(box_between(g_from, end), g_filled, g_color)
		}
	}
	g_last = to
}

paint_end :: proc "contextless" () {
	g_painting = false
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

color_pick :: proc "contextless" () {
	if at := canvas_at(g_pointer); draw.contains(g_view, g_pointer) && draw.contains(g_canvas.clip, at) {
		g_color = g_canvas.pixels[at.y * g_canvas.pitch + at.x]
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
		case 'q', keys.ESCAPE:      leave(.Quit)
		}
	case .Paint:
		if !g_painting {
			paint_key(key)
		} else if key == keys.ESCAPE {
			change_restart()
			paint_end()
		}
	case .Save_As, .Color:
		switch key {
		case '\n':
			mode := g_mode
			g_mode = .Paint
			if mode == .Color {
				color_enter()
			} else {
				save_as()
			}
		case keys.ESCAPE: g_mode = .Paint
		case:             ui.field_key(&g_input, key)
		}
	case .Quit, .Leave: answer_take(ui.dialog_key(key))
	}
}

paint_key :: proc "contextless" (key: keys.Key) {
	PAN :: 64 // our choice: pixels of the window
	switch key {
	case '1' ..= '8':                                g_tool = Tool(key - '1')
	case '[':                                        size_set(g_radii[g_tool] - 1)
	case ']':                                        size_set(g_radii[g_tool] + 1)
	case '+', '=':                                   zoom_step(1, view_middle())
	case '-':                                        zoom_step(-1, view_middle())
	case '0':                                        zoom_fit(len(ZOOMS) - 1)
	case 'h', keys.LEFT:                             view_pan({PAN, 0})
	case 'l', keys.RIGHT:                            view_pan({-PAN, 0})
	case 'k', keys.UP:                               view_pan({0, PAN})
	case 'j', keys.DOWN:                             view_pan({0, -PAN})
	case 'f':                                        g_filled = !g_filled
	case ',':                                        color_step(-1)
	case '.':                                        color_step(1)
	case 'c':                                        color_copy()
	case keys.CONTROL | 'c':                         picture_copy()
	case keys.CONTROL | 'v':                         picture_paste(alone = false)
	case 'o':                                        leave(.Leave)
	case 'q', keys.ESCAPE:                           leave(.Quit)
	case 'u', keys.CONTROL | 'z':
		if !undo() {
			note_set(false, "Nothing to undo")
		}
	case 'U', keys.CONTROL | 'y', keys.CONTROL | 'r':
		if !redo() {
			note_set(false, "Nothing to redo")
		}
	case keys.DELETE:
		change_begin()
		box_put(g_canvas.clip, PAPER)
	case '#':
		g_mode, g_input.count = .Color, 0
	case keys.CONTROL | 's':
		saving_show()
		picture_save()
	case 'S':
		if !has_folder() {
			note_set(true, "There is no folder to save in")
		} else {
			g_mode, g_input = .Save_As, g_name
		}
	}
}

has_size :: proc "contextless" (tool: Tool) -> bool {
	#partial switch tool {
	case .Pencil, .Fill, .Picker: return false
	}
	return true
}

size_set :: proc "contextless" (radius: int) {
	if has_size(g_tool) {
		g_radii[g_tool] = clamp(radius, 0, RADIUS_MOST)
	}
}

// The next color of the palette, or its first if it does not have this one.
color_step :: proc "contextless" (by: int) {
	at := -1 if by > 0 else 0
	for i in 0 ..< COLORS {
		if color_number(i) == g_color {
			at = i
			break
		}
	}
	g_color = color_number((at + by + COLORS) % COLORS)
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
	if !g_has_clipboard { // `files` has none to pass on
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
	paint_end()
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
	case .No:   g_mode = .Paint
	case .Yes:
		if g_mode == .Quit {
			ipc.exit()
		}
		canvas_close()
		g_mode = .List
		folder_read()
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
	note_set(false, "Saving")
	view_draw()
}

save_as :: proc "contextless" () {
	name := g_input
	if !fmt.ends_fold(ui.field_text(&name), ".png") {
		name.count += copy(name.bytes[name.count:], ".png")
	}
	text := ui.field_text(&name)
	if len(text) <= len(".png") || ipc.has(text, '/') || !fmt.ends_fold(text, ".png") {
		note_set(true, "That cannot be the name of a file")
		return
	}
	saving_show()
	was, kept := g_name, g_kept
	if !fmt.equal_fold(text, ui.field_text(&was)) {
		g_name, g_kept = name, false
	}
	if !picture_save() {
		g_name, g_kept = was, kept
	}
}
