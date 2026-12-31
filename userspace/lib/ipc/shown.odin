#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Reads the text that a window shows, for the bridge: it asks the window manager, which asks the program. Only the bridge can
ask, as nobody else has a Remote. The answer reuses the clipboard buffer Window.copied, to save memory. Services 24.15
*/
// [doc:services/24#24]

SHOWN_LOST :: max(u32) // instead of a count: `copied` still holds text that the clipboard has not taken

// Between the window manager and a program, in a Window
Shown :: struct {
	// By the window manager
	asks:   u32, // rises with each
	copies: u32, // how often it has taken `copied` for the clipboard
	// By the program
	told:   u32, // the last of `asks` that it has answered
	count:  u32, // bytes of the answer in `copied`, or SHOWN_LOST
	cut:    b32, // there was more
}

Shown_State :: enum u32 {
	Told,
	Not_There, // no such window
	Not_Seen, // it is minimized, or on another workspace, or the screen is locked
}

// Between the bridge and the window manager, in a Remote
Remote_Shown :: struct {
	// By the bridge
	wishes: u32, // rises with each
	window: u32, // of which. 0: of none, and what was asked for is not wanted any more
	// By the window manager
	told:   u32, // the last of `wishes` that it has answered
	state:  Shown_State,
	cut:    b32,
	text:   Clip,
}

// The header of one run of text in the answer, followed by its bytes. A line consists of one or more runs.
Shown_Piece :: struct #packed {
	new_line:      b8,
	count:         u16, // bytes
	x, y:          i16, // of its place in the picture
	width, height: u16,
}

shown_is_asked :: proc "contextless" () -> bool {
	w := g_window
	return w != nil && intrinsics.atomic_load(&w.shown.asks) != w.shown.told
}

// The buffer for the answer, or nil while the clipboard still needs it: then answer with SHOWN_LOST.
shown_room :: proc "contextless" () -> []u8 {
	w := g_window
	return w.copied.bytes[:] if w.shown.copies == w.copies else nil
}

shown_tell :: proc "contextless" (count: u32, cut: bool) {
	s := &g_window.shown
	s.count, s.cut = count, b32(cut)
	intrinsics.atomic_store(&s.told, intrinsics.atomic_load(&s.asks))
	sys.event_raise(g_window_peer)
}