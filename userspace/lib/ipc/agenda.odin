#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
The channel between the window manager and `remind`, which has no window. `remind` reads the calendar, and passes on
notifications, alarms, and the days with events for the month view below the clock. Services 91
*/
// [doc:services/91#91]

AGENDA_LINES       :: 5 // our choice
AGENDA_LINE_BYTES  :: 64 // our choice
AGENDA_SOUND       :: max(u32) // Audio_Stream.window of `remind`, so that the volume control can name it

Agenda :: struct #align (4096) {
	// By the window manager
	preferences: Preferences, // valid once `known` is set
	known:       b32,
	quiet:       b32, // do not disturb: only alarms and timers may sound
	year, month: u32, // the month on show
	hushes:      u32, // rises when the user silences what rings
	// By `remind`
	version:     u64, // a sequence lock: odd while `now` is being written
	now:         Agenda_State,
	notes:       u32, // the notifications so far. The next goes to `note` at this count modulo NOTES
	note:        [NOTES]Agenda_Note,
	rings:       b32, // an alarm or timer is ringing
}

Agenda_State :: struct {
	year, month: u32, // of `days`
	days:        u32, // a bit for each day with events: bit 0 is the 1st
	count:       u32, // events of today
	lines:       [AGENDA_LINES]Agenda_Line, // the next events of today
	line_count:  u32,
}

Agenda_Line :: struct {
	begin: i32, // minutes from midnight. -1: all day
	count: u32,
	text:  [AGENDA_LINE_BYTES]u8, // ASCII
}

Agenda_Note :: struct {
	kind: Agenda_Kind,
	note: Note,
}

Agenda_Kind :: enum u32 {
	Event, // of the calendar
	Rings, // an alarm or a timer: shown until the user dismisses it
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

// Not ok while `now` is being written. agenda_write then raises the event again, so just return to the main loop.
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