#+vet !unused-procedures
package ipc

import "base:intrinsics"

/*
Recording what is to be seen and heard. One program, `record`, gets both: a Capture from the window manager and an
Audio_Tap from the mixer. Nobody waits for it. Services 54
*/

// -- What is heard --

TAP_FRAMES   :: 131072 // our choice: 2.7 s
TAP_LATE_US  :: 100_000 // our choice: what was due that long ago is there, or was silence

// All that programs play, after the volume of all. Frame n is due at n / AUDIO_RATE seconds of the kernel's clock,
// so silence needs nobody to write it: whatever is not there was silent.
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

// -- What is seen --

CAPTURE_WIDTH  :: 1920 // our choice, as is the next: larger ones are made smaller
CAPTURE_HEIGHT :: 1080

Record_Op :: enum u32 {
	Status,
	Start, // recording, to a new file
	Stop,
	Toggle, // one or the other
	Replay_On, // keeps the last seconds in memory
	Replay_Off,
	Save, // those to a file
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

// One picture after another, each when it is wished for and something has changed since the one before. The pixels
// follow, without a gap between two rows.
Capture :: struct #align (4096) {
	// By the program that records
	part:         [4]i32, // of the screen: x, y, width and height. Zeroes: all of it
	rows_most:    u32,
	pointer:      b32, // with it
	wished:       u32, // rises with every wish
	known:        u64, // the `number` of the picture it has. 0: any will do
	picks:        u32, // rises when the user is to choose a part
	window:       u32, // its own
	done:         u32, // orders that it has carried out
	answer_count: u32, // why the last one failed
	answer:       [STATUS_BYTES_MOST]u8,
	status:       Record_Status,
	// By the window manager
	given:        u32, // as `wished`, once that picture is there
	width:        u32,
	height:       u32,
	number:       u64, // rises with what is on the screen
	at_us:        u64, // when it was so
	picked:       u32, // as `picks`, once that is over
	picked_part:  [4]i32, // zeroes: the user did not want to
	hidden:       b32, // nobody sees that window now
	ordered:      u32, // rises with every order
	order:        Record_Op,
	order_name:   Record_Name, // for Save, if somebody wants another than the usual one
}

CAPTURE_BYTES :: size_of(Capture) + CAPTURE_WIDTH * CAPTURE_HEIGHT * size_of(u32)

capture_pixels :: proc "contextless" (c: ^Capture) -> [^]u32 {
	return ([^]u32)(uintptr(c) + size_of(Capture))
}

// Orders from a program without a window, such as `rec`. The window manager hands them on, and starts `record` if it
// is not there and has something to do.
Recorder :: struct #align (4096) {
	turn:         Turn,
	op:           Record_Op,
	name:         Record_Name,
	answer_count: u32, // the response: why it failed
	answer:       [STATUS_BYTES_MOST]u8,
	status:       Record_Status,
}