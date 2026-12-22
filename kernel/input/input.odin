/*
What people do with keyboards and mice, whichever driver saw it. Drivers push
events; one reader takes them with pop. Others call init before any driver starts. Drivers 3
*/
package input

import "kernel:klib"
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

Event :: union {
	Key,
	Button,
	Motion,
	Wheel,
}

@(private)
g_events: klib.Ring(Event)

g_arrived: ^thread.Event // raised for the one reader

init :: proc "contextless" (arrived: ^thread.Event) {
	g_arrived = arrived
	g_events.items = memory.boot_push(Event, EVENTS_MOST)
}

push :: proc "contextless" (event: Event) {
	klib.ring_push(&g_events, event)
	thread.raise(g_arrived)
}

pop :: proc "contextless" () -> (event: Event, ok: bool) {
	return klib.ring_pop(&g_events)
}
