#+vet !unused-procedures
package game

import "lib:ipc"
import "lib:math"
import "lib:ui/app"

// Places on a US keyboard, not letters. HID Usage Tables, Keyboard/Keypad Page
Key :: enum u8 {
	A = 0x04, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
	One = 0x1E, Two, Three, Four, Five, Six, Seven, Eight, Nine, Zero,
	Enter = 0x28, Escape, Backspace, Tab, Space, Minus, Equals, Bracket_Left, Bracket_Right,
	Comma = 0x36, Period, Slash,
	F1 = 0x3A, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	Right = 0x4F, Left, Down, Up,
	Control = 0xE0, Shift, Alt, // the left one. The right one is RIGHT further, and counts as the same
}

@(private)
RIGHT :: 4
@(private)
BUTTONS_AT :: 0xF0 // among the keys, where that page has none
@(private)
PADS_AT :: 256 // behind them
@(private)
INPUTS :: PADS_AT + len(Pad)

// What a game pad has, by place: South is A on one, and a cross on another. The triggers count as buttons.
Pad :: ipc.Pad_Button

Side :: enum u8 {
	Left, // the numbers of ipc.Event
	Right,
}

Button :: enum u8 {
	Left = 1, // the numbers of ipc.Event
	Right,
	Middle,
}

// What the last tick took
@(private)
g_input: struct {
	down, pressed, released: [INPUTS]bool,
	sticks:                  [Side]math.Vector2,
	pointer:                 [2]int, // in the window
	motion:                  [2]int,
	wheel:                   int,
}

// What has come since then
@(private)
g_coming: struct {
	down, pressed: [INPUTS]bool,
	sticks:        [Side]math.Vector2,
	pointer:       [2]int,
	motion:        [2]int,
	wheel:         int,
}

// All of these stay the same during a tick. A press is seen by exactly one, however short it was, and the key is
// then down for that tick at least.
is_down :: proc {
	key_is_down,
	button_is_down,
	pad_is_down,
}

was_pressed :: proc {
	key_was_pressed,
	button_was_pressed,
	pad_was_pressed,
}

was_released :: proc {
	key_was_released,
	button_was_released,
	pad_was_released,
}

key_is_down :: proc "contextless" (key: Key) -> bool {
	return has(&g_input.down, key)
}

key_was_pressed :: proc "contextless" (key: Key) -> bool {
	return has(&g_input.pressed, key)
}

key_was_released :: proc "contextless" (key: Key) -> bool {
	return has(&g_input.released, key)
}

button_is_down :: proc "contextless" (button: Button) -> bool {
	return g_input.down[BUTTONS_AT + u8(button)]
}

button_was_pressed :: proc "contextless" (button: Button) -> bool {
	return g_input.pressed[BUTTONS_AT + u8(button)]
}

button_was_released :: proc "contextless" (button: Button) -> bool {
	return g_input.released[BUTTONS_AT + u8(button)]
}

pad_is_down :: proc "contextless" (button: Pad) -> bool {
	return g_input.down[PADS_AT + int(button)]
}

pad_was_pressed :: proc "contextless" (button: Pad) -> bool {
	return g_input.pressed[PADS_AT + int(button)]
}

pad_was_released :: proc "contextless" (button: Pad) -> bool {
	return g_input.released[PADS_AT + int(button)]
}

// Where a stick of the game pad is: right and down, and no longer than 1. It is zero around the middle, where sticks
// do not come to rest at one place.
stick :: proc "contextless" (side: Side) -> math.Vector2 {
	return g_input.sticks[side]
}

// -1, 0 or 1: `walk := game.axis(.S, .W)`
axis :: proc "contextless" (less, more: Key) -> f32 {
	return f32(int(key_is_down(more)) - int(key_is_down(less)))
}

// On the canvas, in its pixels. Outside of it when the mouse is beside the picture.
pointer :: proc "contextless" () -> math.Vector2 {
	if g_canvas.pixels == nil {
		return {}
	}
	place := canvas_place()
	at := math.Vector2{f32(g_input.pointer.x - place.x) + 0.5, f32(g_input.pointer.y - place.y) + 0.5}
	return at * {f32(g_canvas.width) / f32(place.w), f32(g_canvas.height) / f32(place.h)}
}

// Asks to hold the mouse, for a game that looks around with it, or lets go of it. Call it as often as you like. The
// user can always take the mouse back with Super, and gives it by a key or a click in the window (Services 5.15
// [doc:services/05#5]).
mouse_capture :: proc "contextless" (wish: bool) {
	if ipc.g_window != nil {
		ipc.mouse_capture(wish)
	}
}

// How far the mouse moved in this tick, right and down, in its own steps. Only while the window holds it.
motion :: proc "contextless" () -> [2]int {
	return g_input.motion
}

// Lines in this tick, up is positive
wheel :: proc "contextless" () -> int {
	return g_input.wheel
}

@(private)
has :: proc "contextless" (keys: ^[INPUTS]bool, key: Key) -> bool {
	return keys[key] || key >= .Control && keys[u8(key) + RIGHT]
}

@(private)
events_take :: proc "contextless" () {
	for event in app.next() {
		#partial switch event.kind {
		case .Key: input_set(int(event.code), event.down)
		case .Pad:
			if int(event.code) < len(Pad) {
				input_set(PADS_AT + int(event.code), event.down)
			}
		case .Stick:
			if event.code < len(Side) {
				g_coming.sticks[Side(event.code)] = stick_place({f32(event.x), f32(event.y)} / STICK_FAR)
			}
		case .Button:
			if event.code < 256 - BUTTONS_AT {
				input_set(BUTTONS_AT + int(event.code), event.down)
			}
			g_coming.pointer = {int(event.x), int(event.y)}
		case .Motion:          g_coming.pointer = {int(event.x), int(event.y)}
		case .Motion_Relative: g_coming.motion += {int(event.x), int(event.y)}
		case .Wheel:           g_coming.wheel += int(event.y)
		case .Focus:
			if is_paused() { // the time meanwhile does not count
				g_from_us, g_passed = ipc.now_us(), 0
			}
			g_focused, g_due = true, true
		case .Blur:
			g_coming = {pointer = g_coming.pointer}
			g_focused, g_due = false, true
			if is_paused() {
				g_left = 0
			}
		}
	}
}

@(private)
STICK_FAR :: 32704 // see ipc.Event_Kind

@(private)
stick_place :: proc "contextless" (at: math.Vector2) -> math.Vector2 {
	STILL :: 0.2 // our choice
	length := math.length(at)
	if length <= STILL {
		return {}
	}
	return at / length * min((length - STILL) / (0.95 - STILL), 1)
}

@(private)
input_set :: proc "contextless" (code: int, down: bool) {
	g_coming.pressed[code] |= down
	g_coming.down[code] = down
}

@(private)
input_take :: proc "contextless" () {
	for &down, code in g_input.down {
		was := down
		down = g_coming.down[code] || g_coming.pressed[code]
		g_input.pressed[code] = g_coming.pressed[code]
		g_input.released[code] = was && !down
	}
	g_input.sticks = g_coming.sticks
	g_input.pointer, g_input.motion, g_input.wheel = g_coming.pointer, g_coming.motion, g_coming.wheel
	g_coming.pressed, g_coming.motion, g_coming.wheel = {}, {}, 0
}
