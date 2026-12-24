/*
What people do with keyboards, mice and game pads, whichever driver saw it. Drivers push
events; one reader takes them with pop. Others call init before any driver starts. Drivers 3
*/
package input

import "kernel:dsa"
import "kernel:memory"
import "kernel:thread"

@(private)
EVENTS_MOST :: 256 // our choice: two seconds of a mouse at 125 Hz

Key :: struct {
	usage: u8, // HID Usage Tables 1.7, 10
	down:  bool,
}

Button :: struct {
	number: u8, // 1 is the primary one. HID Usage Tables 1.7, 12
	down:   bool,
}

Motion :: struct {
	x, y: i16, // right and down
}

Wheel :: struct {
	lines: i16, // up, away from the user. HID Usage Tables 1.7, 4.3
}

// The buttons of a game pad by where they are, as every maker prints something else on them
Pad_Button :: enum u8 {
	None,
	South, East, West, North, // of the four under the right thumb
	Shoulder_Left, Shoulder_Right,
	Trigger_Left, Trigger_Right,
	Select, Start,
	Stick_Left, Stick_Right, // pressed down
	Home,
	Pad_Up, Pad_Down, Pad_Left, Pad_Right,
}

Pad :: struct {
	button: Pad_Button,
	down:   bool,
}

Stick :: struct {
	number: u8, // 0 the left one, 1 the right one
	x, y:   i16, // right and down
}

Event :: union {
	Key,
	Button,
	Motion,
	Wheel,
	Pad,
	Stick,
}

@(private)
g_events: dsa.Ring(Event)

g_arrived: ^thread.Event // raised for the one reader

init :: proc "contextless" (arrived: ^thread.Event) {
	g_arrived = arrived
	g_events.items = memory.boot_push(Event, EVENTS_MOST)
}

push :: proc "contextless" (event: Event) {
	dsa.ring_push(&g_events, event)
	thread.raise(g_arrived)
}

pop :: proc "contextless" () -> (event: Event, ok: bool) {
	return dsa.ring_pop(&g_events)
}
