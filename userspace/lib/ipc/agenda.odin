#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Between the window manager and `remind`, which has no window: what is to be told when it is time, and which days have
events, for the month below the clock. The window manager never reads the calendar itself. Services 91
*/

AGENDA_LINES       :: 5 // our choice
AGENDA_LINE_BYTES  :: 64 // our choice
AGENDA_SOUND       :: max(u32) // instead of the number of a window, so that the user can tell whose sound it is

Agenda :: struct #align (4096) {
	// By the window manager
	preferences: Preferences, // before anything else, with `known`
	known:       b32,
	quiet:       b32, // the user does not want to be disturbed: only what they have set themselves may be heard
	year, month: u32, // whose days it wants to know
	hushes:      u32, // rises when the user has heard enough of what rings
	// By the program
	version:     u64, // rises with every change of `now`, and is odd meanwhile
	now:         Agenda_State,
	notes:       u32, // rises with each in `note`, which go around
	note:        [NOTES]Agenda_Note,
	rings:       b32,
}

Agenda_State :: struct {
	year, month: u32, // of `days`
	days:        u32, // the bit of each day with events, from bit 0 for the first one on
	count:       u32, // of the events of today
	lines:       [AGENDA_LINES]Agenda_Line, // of the first ones that are not over
	line_count:  u32,
}

Agenda_Line :: struct {
	begin: i32, // minutes from midnight, or -1: all day
	count: u32,
	text:  [AGENDA_LINE_BYTES]u8, // ASCII
}

Agenda_Note :: struct {
	kind: Agenda_Kind,
	note: Note,
}

Agenda_Kind :: enum u32 {
	Event, // of the calendar
	Rings, // an alarm or a timer: it stays until the user takes it away
}

agenda_line_set :: proc "contextless" (line: ^Agenda_Line, begin: int, text: string) {
	line.begin = i32(begin)
	line.count = u32(ascii_put(line.text[:], text))
}

agenda_note :: proc "contextless" (a: ^Agenda, peer: sys.Handle, kind: Agenda_Kind, parts: ..string) {
	n := &a.note[a.notes % NOTES]
	count := 0
	for part in parts {
		count += ascii_put(n.note.text[count:], part)
	}
	n.kind, n.note.count = kind, u32(count)
	intrinsics.atomic_store(&a.notes, a.notes + 1)
	sys.event_raise(peer)
}

agenda_write :: proc "contextless" (a: ^Agenda, peer: sys.Handle, state: ^Agenda_State) {
	version := intrinsics.atomic_load_explicit(&a.version, .Relaxed) | 1
	intrinsics.atomic_store_explicit(&a.version, version, .Relaxed)
	intrinsics.atomic_thread_fence(.Release) // it is odd before anything changes
	a.now = state^
	intrinsics.atomic_store_explicit(&a.version, version + 1, .Release)
	sys.event_raise(peer)
}

// False if it is just being written: then there will be a new version, and the event.
agenda_read :: proc "contextless" (a: ^Agenda, state: ^Agenda_State) -> (version: u64, ok: bool) {
	version = intrinsics.atomic_load_explicit(&a.version, .Acquire)
	if version & 1 != 0 {
		return
	}
	copied := intrinsics.volatile_load(&a.now)
	intrinsics.atomic_thread_fence(.Acquire)
	if intrinsics.atomic_load_explicit(&a.version, .Relaxed) != version {
		return
	}
	state^ = copied
	return version, true
}