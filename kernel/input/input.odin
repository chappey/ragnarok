/*
The queue of input events from all keyboards, mice and game pads. Drivers push, and one reader pops.
Call init before any driver starts. Drivers 3
*/
// [doc:drivers#3]
package input

import "kernel:dsa"
import "kernel:memory"
import "kernel:thread"

@(private)
EVENTS_MOST :: 256 // our choice: two seconds of a mouse at 125 Hz

Key :: struct {
	usage: u8, // [spec:hid-usage-1.7#p90] (10)
	down:  bool,
}

Button :: struct {
	number: u8, // 1 is the primary button. [spec:hid-usage-1.7#p111] (12)
	down:   bool,
}

Motion :: struct {
	x, y: i16, // right and down
}

Wheel :: struct {
	lines: i16, // up, away from the user. [spec:hid-usage-1.7#p40] (4.3)
}

// Game pad buttons by position, as the labels differ between makers
Pad_Button :: enum u8 {
	None,
	South, East, West, North, // the four under the right thumb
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
	number: u8, // 0 left, 1 right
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
