#+vet !unused-procedures
package ipc

import "base:intrinsics"

/*
Recording the screen and the sound. The program `record` gets a Capture from the window manager and an Audio_Tap from the
mixer. Neither waits for it, so a slow recording loses frames but never slows down the system. Services 54
*/
// [doc:services/54#54]

// -- Sound --

TAP_FRAMES   :: 131072 // our choice: 2.7 s
TAP_LATE_US  :: 100_000 // our choice: a frame not written this long after it was due is silence

// The mixed sound, after the master volume. Frame n is due at n / AUDIO_RATE seconds of the kernel's clock. The mixer
// writes nothing during silence, so frames past `written` are silent.
Audio_Tap :: struct #align (4096) {
	written: Count, // by the mixer: the frame after the last one that was heard
	frames:  [TAP_FRAMES]Frame,
}

tap_place :: proc "contextless" (us: u64) -> u64 {
	return us * AUDIO_RATE / 1_000_000
}

tap_read :: proc "contextless" (t: ^Audio_Tap, place: u64, into: []Frame) {
	written := intrinsics.atomic_load(&t.written.count)
	for &frame, i in into {
		at := place + u64(i)
		frame = t.frames[at % TAP_FRAMES] if at < written && written - at <= TAP_FRAMES else {}
	}
}

// -- The screen --

CAPTURE_WIDTH  :: 1920 // our choice, as is the next: larger ones are made smaller
CAPTURE_HEIGHT :: 1080

Record_Op :: enum u32 {
	Status,
	Start, // begins a new recording
	Stop,
	Toggle, // Start or Stop
	Replay_On, // keeps the last seconds in memory
	Replay_Off,
	Save, // writes those seconds to a file
}

Record_Name :: struct {
	bytes: [NAME_BYTES_MOST]u8,
	count: u32,
}

Record_Status :: struct {
	runs:                 b32, // the program is there
	recording, replaying: b32,
	recorded_ms:          u64, // of the file that is being written
	buffered_ms:          u64, // in memory
	ring_bytes:           u64,
	frames:               u64, // pictures since it began
	lost:                 u64, // and how many of them there was no room for
	last:                 Record_Name, // the file that was written last
}

// A series of pictures of the screen. `record` asks for each one, and gets it as soon as the screen differs from the one
// before. The pixels follow the struct, with no gaps between rows.
Capture :: struct #align (4096) {
	// By `record`
	part:         [4]i32, // of the screen: x, y, width and height. All 0: the whole screen
	rows_most:    u32, // the greatest height it wants. A larger picture is scaled down
	pointer:      b32, // include the pointer
	wished:       u32, // rises with each request for a picture
	known:        u64, // the `number` of the picture it has. 0: none, so do not wait for a change
	picks:        u32, // rises to let the user select a part of the screen
	window:       u32, // the id of its own window
	done:         u32, // the last of `ordered` that it has carried out
	answer_count: u32, // why the last order failed
	answer:       [STATUS_BYTES_MOST]u8,
	status:       Record_Status,
	// By the window manager
	given:        u32, // set to `wished` once that picture is there
	width:        u32,
	height:       u32,
	number:       u64, // rises when the contents of the screen change
	at_us:        u64, // when the picture was on the screen
	picked:       u32, // set to `picks` once the user has selected or cancelled
	picked_part:  [4]i32, // All 0: cancelled
	hidden:       b32, // the window of `record` is not visible
	ordered:      u32, // rises with each order
	order:        Record_Op,
	order_name:   Record_Name, // for Save. Empty: the default name
}

CAPTURE_BYTES :: size_of(Capture) + CAPTURE_WIDTH * CAPTURE_HEIGHT * size_of(u32)

capture_pixels :: proc "contextless" (c: ^Capture) -> [^]u32 {
	return ([^]u32)(uintptr(c) + size_of(Capture))
}

// Orders for `record` from a program without a window, such as `rec`. They go through the window manager, which starts
// `record` if an order needs it.
Recorder :: struct #align (4096) {
	turn:         Turn,
	op:           Record_Op,
	name:         Record_Name,
	answer_count: u32, // the response: why it failed
	answer:       [STATUS_BYTES_MOST]u8,
	status:       Record_Status,
}