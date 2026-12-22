/*
What programs, the desktop and the kernel tell each other. Each program shares one block of memory
with the desktop: a Window, and behind it its picture. Either side may write anything there at any
time, so neither believes it. Nuggets 10
*/
package window

import "base:intrinsics"

WINDOWS :: 5 // our choice: the monitor, then four programs

// Handles of a program
ASKED   :: 0 // to it: an event, another size, or something else that it takes part in
CHANGED :: 1 // from it: something of the window is new

// Handles of the desktop, before one for each window that raises ASKED
WAKE   :: 0
KERNEL :: 1 // from it: a size, or a window to end
ASK    :: 2

Kind :: enum u8 {
	None,
	Key, // `code` is a HID usage
	Button, // `code` is its number, x and y where the pointer is
	Motion, // to where the pointer is now; from the kernel, by how much it moved
	Wheel, // y lines up
	Blur, // the keys go elsewhere now, so none is down any more
	Close, // the user asks for the end
}

Event :: struct {
	kind: Kind,
	code: u8,
	down: bool,
	x, y: i16,
}

EVENTS_MOST :: 256

Events :: struct {
	pushed: u64,
	popped: u64,
	items:  [EVENTS_MOST]Event,
}

Window :: struct #align (4096) {
	// By the desktop
	events:        Events,
	width, height: u32, // the size it should have
	text_size:     u32, // pixels for one em
	// By the program
	drawn_width:   u32, // the size of the picture, whose rows follow each other without gaps
	drawn_height:  u32,
	changed:       u64, // rows, see change
	title_count:   u32,
	title:         [64]u8, // ASCII
}

// The kernel and the desktop. Behind it, at these offsets: the windows, the font, the screen.
Desktop :: struct #align (4096) {
	events:        Events, // by the kernel
	open:          [WINDOWS]b32, // by the kernel
	end:           [WINDOWS]b32, // by the desktop: end that program, whatever it does
	// Set before the start
	windows_at:    u64,
	window_bytes:  u64,
	font_at:       u64,
	font_bytes:    u64,
	screen_at:     u64,
	width, height: u32,
	pitch:         u32, // pixels from one row to the next
	red_first:     b32,
	clock_start:   u64, // the TSC at 0
	clock_khz:     u64,
	unix_start:    i64, // seconds from 1970 to 0 of that clock
}

pixels :: proc "contextless" (w: ^Window) -> [^]u32 { // 0x00RRGGBB
	return ([^]u32)(uintptr(w) + size_of(Window))
}

// False if the other side is far behind.
push :: proc "contextless" (e: ^Events, event: Event) -> bool {
	at := e.pushed
	if at - intrinsics.atomic_load(&e.popped) >= EVENTS_MOST {
		return false
	}
	e.items[at % EVENTS_MOST] = event
	intrinsics.atomic_store(&e.pushed, at + 1)
	return true
}

pop :: proc "contextless" (e: ^Events) -> (event: Event, ok: bool) {
	at := e.popped
	if at == intrinsics.atomic_load(&e.pushed) {
		return
	}
	event = e.items[at % EVENTS_MOST]
	intrinsics.atomic_store(&e.popped, at + 1)
	return event, true
}

// Says that rows of the picture are new, which adds to what the desktop has not taken yet.
change :: proc "contextless" (w: ^Window, top, end: int) {
	old := intrinsics.atomic_load(&w.changed)
	for {
		new := u64(top) << 32 | u64(end)
		if old != 0 {
			new = min(new >> 32, old >> 32) << 32 | max(new & 0xFFFF_FFFF, old & 0xFFFF_FFFF)
		}
		seen, ok := intrinsics.atomic_compare_exchange_strong(&w.changed, old, new)
		if ok {
			return
		}
		old = seen
	}
}

change_take :: proc "contextless" (w: ^Window) -> (top, end: int) {
	rows := intrinsics.atomic_exchange(&w.changed, 0)
	return int(rows >> 32), int(rows & 0xFFFF_FFFF)
}
