/*
A map from tiles in a folder, as OpenStreetMap and others have them, and from the server of OpenStreetMap. Services 51

  maps.odin      what is on show, and the keys and the mouse
  mercator.odin  where places are on the map
  sphere.odin    distances over the earth
  goal.odin      coordinates as people write them
  cache.odin     which tiles stay in memory
  pins.odin      the lines of the file with the pins
  folder.odin    the files
  fetch.odin     tiles from the server
  store.odin     which of them are kept in the folder
  ruler.odin     the line that measures
  view.odin      the window
*/
package maps

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:ui"

PAN_PIXELS :: 64 // our choice: a key moves by that much
START_PLACE :: Place{40, 10} // our choice: Europe, with the north of it in sight
PIN_REACH  :: 14 // our choice: pixels around the head of a pin that a click takes it at

Drag :: struct {
	point: Point, // that was below the pointer, and stays there
	from:  [2]int,
	on:    bool,
	moved: bool,
}

Typing :: enum {
	None,
	Pin, // its name
	Goal, // where to go: coordinates, or a part of the name of a pin
}

g_ui: ui.Context
g_view: View
g_map: draw.Rect // where that is in the window
g_started: bool // there is a view
g_drag: Drag
g_pointing: bool // the mouse was used last, so what is meant is below the pointer, and else in the middle
g_pin := -1 // the chosen one
// Where `p` or `/` went, if nothing has moved since. Near the ends of a low level that cannot be in the middle, but it is
// what the keys mean, and zooming in leads there.
g_goal: Point
g_at_goal: bool
g_typing: Typing
g_asks: bool // if the chosen pin shall go
g_quiet: bool // what was loaded last is not in sight
g_typed: ui.Field
g_new: Point // where that will be
g_message: string // until the next key
g_message_good: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "maps")
	stream_open()
	if f := folder(); f != nil {
		store_open(f, string(app.g_folders[0].root[:app.g_folders[0].root_count]))
	}
	folder_reload()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				g_message = ""
				if g_asks {
					answer_take(ui.dialog_key(key))
				} else if g_typing != .None {
					typing_key(key)
				} else if !ruler_key(key) {
					look_key(key)
				}
				stale = true
			}
			if g_asks { // the mouse is for the question
				if event.kind == .Button {
					window_draw()
				}
				continue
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
				if g_typing != .None {
					paste_take(ipc.clip_pasted())
					stale = true
				}
			}
		}
		if stale || idle && !g_quiet { // waking for nothing may mean a new size, and there are new tiles after a step
			window_draw()
		}
		if !g_started {
			g_quiet = false
			app.wait()
			continue
		}
		more, seen := tiles_step(g_view)
		news := fetch_step(g_view)
		g_quiet = more && !seen && !news
		if more || news {
			continue
		}
		due := fetch_due(g_view)
		if g_waiting { // the dots move
			due = min(due if due != 0 else max(u64), ipc.now_us() + DOTS_US)
		}
		app.wait(due)
	}
}

// Where the pointer is on the map, or its middle if that is what counts.
place_meant :: proc "contextless" () -> (at: [2]int, by_pointer: bool) {
	if g_pointing && draw.contains(g_map, g_ui.pointer) {
		return g_ui.pointer - {g_map.x, g_map.y}, true
	}
	at = g_view.size / 2
	if g_at_goal { // to the sides the map goes on, so there it is in the middle
		at.y = clamp(int(math.round(g_goal.y * f64(level_side(g_view.z)))) - view_origin(g_view).y, 0, max(g_view.size.y - 1, 0))
	}
	return at, false
}

// The same as a point, which is exactly what was typed after `/`.
point_meant :: proc "contextless" () -> Point {
	at, by_pointer := place_meant()
	return g_goal if g_at_goal && !by_pointer else view_point(g_view, at)
}

goal_show :: proc "contextless" (goal: Point) {
	g_goal, g_at_goal, g_pointing = goal, true, false
	view_hold(&g_view, goal, g_view.size / 2)
}

folder_reload :: proc "contextless" () {
	folder_load()
	if g_pin >= g_pin_count {
		g_pin = -1
	}
	g_at_goal = false // the pin may be another one now
	if !level_there(g_view.z) { // for example, they were deleted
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
	g_view.center = point_of(START_PLACE) if g_streams else level_middle(first)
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
	g_pointing, g_at_goal = false, false
	view_hold(&g_view, view_point(g_view, g_view.size / 2 + {x, y}), g_view.size / 2)
}

// To the next level that is there.
zoom :: proc "contextless" (by: int) {
	if z := level_next(g_view.z, by); g_started && z >= 0 {
		at, by_pointer := place_meant()
		view_zoom(&g_view, z, at)
		if g_at_goal && !by_pointer {
			view_hold(&g_view, g_goal, g_view.size / 2)
		}
		g_at_goal &&= !by_pointer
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
	goal_show(point_of(g_pins[g_pin].place))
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
		g_pointing, g_at_goal = false, false
		view_start()
	case 'G', keys.END:
		for level_next(g_view.z, 1) >= 0 {
			zoom_middle(1)
		}
	case 'p': pin_go(1)
	case 'P': pin_go(-1)
	case 'a': typing_begin()
	case 'd', keys.DELETE:
		if g_pin >= 0 {
			g_asks, g_drag = true, {}
		} else {
			g_message, g_message_good = "Choose a pin first: click it, or p", false
		}
	case '/':
		if g_started {
			g_typed, g_typing = {}, .Goal
		}
	case 'm': ruler_begin()
	case 'R':
		tiles_forget()
		stream_again()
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
			if at := g_ui.pointer - {g_map.x, g_map.y}; g_ruler.on {
				ruler_add(place_of(view_point(g_view, at)))
			} else {
				pin_click(at)
			}
		}
		g_drag = {}
		return
	}
	g_message = ""
	at := [2]int{int(event.x), int(event.y)}
	if !g_started || !draw.contains(g_map, at) || draw.contains(buttons_rect(), at) {
		return
	}
	if draw.contains(g_credit, at) {
		g_message, g_message_good = STREAM_ABOUT, true
		app.address_open(STREAM_LICENSE)
		return
	}
	if event.code == 1 {
		g_drag = {point = view_point(g_view, at - {g_map.x, g_map.y}), from = at, on = true}
	} else if g_typing == .None {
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
		g_at_goal = false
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
				g_pin = i
				return
			}
		}
	}
	g_pin = -1
}

// -- A new pin --

typing_begin :: proc "contextless" () {
	f := folder()
	if !g_started || f == nil || !f.writable {
		g_message = pins_error_text(.Read_Only) if f != nil && !f.writable else "There is no map to put a pin on"
		g_message_good = false
		return
	}
	g_new, g_typed, g_typing = point_meant(), {}, .Pin
}

typing_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE: g_typing = .None
	case keys.ENTER:
		if g_typing == .Goal {
			goal_go(trim(ui.field_text(&g_typed)))
			return
		}
		name := trim(ui.field_text(&g_typed))
		if name == "" {
			g_message, g_message_good = "A pin needs a name", false
			return
		}
		if g_pins_error = pin_add(place_of(g_new), name); g_pins_error != .None { // what was typed stays
			g_message, g_message_good = pins_error_text(g_pins_error), false
			return
		}
		g_pin, g_typing = g_pin_count - 1, .None
		g_message, g_message_good = "Added to " + PINS_FILE, true
	case: ui.field_key(&g_typed, key)
	}
}

goal_go :: proc "contextless" (text: string) {
	if text == "" {
		g_typing = .None
		return
	}
	if goal, ok := goal_parse(text); ok {
		if goal.level >= 0 { // or the nearest that is there, first one with more in sight
			z := goal.level
			if !level_there(z) {
				below := level_next(z, -1)
				z = below if below >= 0 else level_next(z, 1)
			}
			g_view.z = z if z >= 0 else g_view.z
		}
		g_typing = .None
		goal_show(goal.point)
		return
	}
	for i in 1 ..= g_pin_count { // from the chosen one on, so that the same again goes to the next
		index := (max(g_pin, -1) + i) % g_pin_count
		if text_find(pin_name(g_pins[index]), text) >= 0 {
			g_pin, g_typing = index, .None
			pin_go(0)
			return
		}
	}
	g_message, g_message_good = "No pin has that name, and it is no place: 51.5 -0.12", false
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	if answer == .None {
		return
	}
	g_asks = false
	if answer == .No || g_pin < 0 {
		return
	}
	g_pins_error = pin_remove(g_pins[g_pin])
	g_pin = -1
	if g_pins_error != .None {
		g_message, g_message_good = pins_error_text(g_pins_error), false
	} else {
		g_message, g_message_good = "Deleted", true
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
		if !ui.field_put(f, string(bytes[:count])) {
			return
		}
	}
}
