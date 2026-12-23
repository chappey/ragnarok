/*
A map from tiles in a folder, as OpenStreetMap and others have them, without any network. Services 51

  atlas.odin     what is on show, and the keys and the mouse
  mercator.odin  where places are on the map
  cache.odin     which tiles stay in memory
  pins.odin      the lines of the file with the pins
  folder.odin    the files
  view.odin      the window
*/
package atlas

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

PAN_PIXELS :: 64 // our choice: a key moves by that much
PIN_REACH  :: 14 // our choice: pixels around the head of a pin that a click takes it at

Drag :: struct {
	point: Point, // that was below the pointer, and stays there
	from:  [2]int,
	on:    bool,
	moved: bool,
}

g_ui: ui.Context
g_view: View
g_map: draw.Rect // where that is in the window
g_started: bool // there is a view
g_drag: Drag
g_pointing: bool // the mouse was used last, so what is meant is below the pointer, and else in the middle
g_pin := -1 // the chosen one
// And nothing has moved since `p`. Near the ends of a low level it cannot be in the middle, but zooming in leads there.
g_at_pin: bool
g_typing: bool // the name of a new pin
g_typed: ui.Field
g_new: Point // where that will be
g_message: string // until the next key
g_message_good: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "atlas")
	folder_reload()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				g_message = ""
				if g_typing {
					typing_key(key)
				} else {
					look_key(key)
				}
				stale = true
			}
			#partial switch event.kind {
			case .Button:
				button_take(event)
				window_draw()
			case .Motion: stale |= pointer_move()
			case .Wheel:
				g_pointing = true
				zoom(1 if event.y > 0 else -1)
			case .Blur:
				g_drag = {}
				stale = true
			case .Focus: // it may have been changed in `edit`, or there may be tiles now
				folder_reload()
				stale = true
			case .Paste:
				if g_typing {
					paste_take(ipc.clip_pasted())
					stale = true
				}
			}
		}
		if stale || idle { // waking for nothing may mean a new size, and there are new tiles after a step
			window_draw()
		}
		if !g_started || !tiles_step(g_view) {
			app.wait()
		}
	}
}

// Where the pointer is on the map, or its middle if that is what counts.
place_meant :: proc "contextless" () -> (at: [2]int, by_pointer: bool) {
	if g_pointing && draw.contains(g_map, g_ui.pointer) {
		return g_ui.pointer - {g_map.x, g_map.y}, true
	}
	return g_view.size / 2, false
}

folder_reload :: proc "contextless" () {
	folder_load()
	if g_pin >= g_pin_count {
		g_pin = -1
	}
	g_at_pin = false // it may be another one now
	if !g_levels[g_view.z] { // for example, they were deleted
		g_started = false
	}
	if g_pins_error != .None && g_pins_error != .No_Folder {
		g_message, g_message_good = pins_error_text(g_pins_error), false
	}
}

// The first level that fills the window from top to bottom, or the last one, and the middle of what there is.
view_start :: proc "contextless" () {
	first := level_next(-1, 1)
	if first < 0 {
		return
	}
	g_view.center = level_middle(first)
	g_view.z = first
	for level_side(g_view.z) < g_view.size.y {
		next := level_next(g_view.z, 1)
		if next < 0 {
			break
		}
		g_view.z = next
	}
	view_fit(&g_view)
	g_started = true
}

pan :: proc "contextless" (x, y: int) {
	g_pointing, g_at_pin = false, false
	view_hold(&g_view, view_point(g_view, g_view.size / 2 + {x, y}), g_view.size / 2)
}

// To the next level that is there.
zoom :: proc "contextless" (by: int) {
	if z := level_next(g_view.z, by); g_started && z >= 0 {
		at, by_pointer := place_meant()
		view_zoom(&g_view, z, at)
		if g_at_pin && !by_pointer {
			view_hold(&g_view, point_of(g_pins[g_pin].place), g_view.size / 2)
		}
		g_at_pin &&= !by_pointer
		g_drag.on = false
	}
}

pin_go :: proc "contextless" (by: int) {
	if g_pin_count == 0 {
		g_message, g_message_good = "There are no pins yet: a adds one", false
		return
	}
	if g_pin < 0 && by < 0 {
		g_pin = 0
	}
	g_pin = (g_pin + by + g_pin_count) % g_pin_count
	g_pointing, g_at_pin = false, true
	view_hold(&g_view, point_of(g_pins[g_pin].place), g_view.size / 2)
}

look_key :: proc "contextless" (key: keys.Key) {
	half := g_view.size / 2
	switch key {
	case 'h', keys.LEFT:               pan(-PAN_PIXELS, 0)
	case 'l', keys.RIGHT:              pan(PAN_PIXELS, 0)
	case 'k', keys.UP:                 pan(0, -PAN_PIXELS)
	case 'j', keys.DOWN:               pan(0, PAN_PIXELS)
	case 'H', keys.SHIFT | keys.LEFT:  pan(-half.x, 0)
	case 'L', keys.SHIFT | keys.RIGHT: pan(half.x, 0)
	case 'K', keys.SHIFT | keys.UP:    pan(0, -half.y)
	case 'J', keys.SHIFT | keys.DOWN:  pan(0, half.y)
	case '+', '=', keys.PAGE_UP:       zoom_middle(1)
	case '-', '_', keys.PAGE_DOWN:     zoom_middle(-1)
	case 'g', keys.HOME:
		g_pointing, g_at_pin = false, false
		view_start()
	case 'G', keys.END:
		for level_next(g_view.z, 1) >= 0 {
			zoom_middle(1)
		}
	case 'p': pin_go(1)
	case 'P': pin_go(-1)
	case 'a': typing_begin()
	case 'R':
		tiles_forget()
		folder_reload()
	case 'q', keys.ESCAPE: ipc.exit()
	}
}

zoom_middle :: proc "contextless" (by: int) {
	g_pointing = false
	zoom(by)
}

// -- The mouse --

button_take :: proc "contextless" (event: ipc.Event) {
	g_pointing = true
	if !event.down {
		if g_drag.on && !g_drag.moved {
			pin_click(g_ui.pointer - {g_map.x, g_map.y})
		}
		g_drag = {}
		return
	}
	g_message = ""
	at := [2]int{int(event.x), int(event.y)}
	if !g_started || !draw.contains(g_map, at) || draw.contains(buttons_rect(), at) {
		return
	}
	if event.code == 1 {
		g_drag = {point = view_point(g_view, at - {g_map.x, g_map.y}), from = at, on = true}
	} else if !g_typing {
		g_ui.pointer = at
		typing_begin()
	}
}

// True if there is something new to show for it.
pointer_move :: proc "contextless" () -> bool {
	was := g_pointing && draw.contains(g_map, g_ui.pointer)
	g_pointing = true
	if !g_drag.on {
		return was || draw.contains(g_map, g_ui.pointer)
	}
	STILL :: 3 // pixels: a click may tremble as much
	by := g_ui.pointer - g_drag.from
	g_drag.moved |= max(abs(by.x), abs(by.y)) > STILL
	if g_drag.moved {
		g_at_pin = false
		view_hold(&g_view, g_drag.point, g_ui.pointer - {g_map.x, g_map.y})
	}
	return true
}

// Chooses the pin there, the one drawn last if there are several.
pin_click :: proc "contextless" (at: [2]int) {
	#reverse for pin, i in g_pins[:g_pin_count] {
		for x := pin_first(pin); x < g_view.size.x; x += level_side(g_view.z) {
			by := at - {x, pin_y(pin) - PIN_HEIGHT}
			if max(abs(by.x), abs(by.y)) <= PIN_REACH {
				g_pin, g_at_pin = i, false
				return
			}
		}
	}
	g_pin, g_at_pin = -1, false
}

// -- A new pin --

typing_begin :: proc "contextless" () {
	f := folder()
	if !g_started || f == nil || !f.writable {
		g_message = pins_error_text(.Read_Only) if f != nil && !f.writable else "There is no map to put a pin on"
		g_message_good = false
		return
	}
	at, _ := place_meant()
	g_new, g_typed, g_typing = view_point(g_view, at), {}, true
}

typing_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE: g_typing = false
	case keys.ENTER:
		name := trim(ui.field_text(&g_typed))
		if name == "" {
			g_message, g_message_good = "A pin needs a name", false
			return
		}
		if g_pins_error = pin_add(place_of(g_new), name); g_pins_error != .None { // what was typed stays
			g_message, g_message_good = pins_error_text(g_pins_error), false
			return
		}
		g_pin, g_at_pin, g_typing = g_pin_count - 1, false, false
		g_message, g_message_good = "Added to " + PINS_FILE, true
	case: ui.field_key(&g_typed, key)
	}
}

// What does not fit is left out, but only whole characters.
paste_take :: proc "contextless" (text: []u8) {
	f := &g_typed
	for c in string(text) {
		if c < ' ' || c == 0x7F || c == 0xFFFD {
			continue
		}
		bytes, count := fmt.utf8_put(c)
		if f.count + count > len(f.bytes) {
			return
		}
		f.count += copy(f.bytes[f.count:], bytes[:count])
	}
}
