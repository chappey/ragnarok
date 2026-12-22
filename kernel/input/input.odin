/*
What people do with keyboards and mice, whichever driver saw it. Drivers push
events; one reader takes them with pop. Others call init before any driver starts. Drivers 3
*/
package input

import "../base"
import "../memory"
import "../thread"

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

Event :: union {
	Key,
	Button,
	Motion,
	Wheel,
}

@(private)
g_events: base.Ring(Event)

g_arrived: thread.Signal // for the one reader, who may raise it for other sources too

init :: proc "contextless" () {
	g_events.items = memory.boot_push(Event, EVENTS_MOST)
}

push :: proc "contextless" (event: Event) {
	base.ring_push(&g_events, event)
	thread.raise(&g_arrived)
}

pop :: proc "contextless" () -> (event: Event, ok: bool) {
	return base.ring_pop(&g_events)
}
