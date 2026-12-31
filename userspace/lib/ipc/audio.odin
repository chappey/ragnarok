#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Sound: each program writes to a ring of its own, and the audio service mixes them. Services 6
*/
// [doc:services/06#6]

STREAM_FRAMES :: 65536 // our choice: 1.4 s, so that sound goes on while a program allocates a large window
MIX_FRAMES    :: 4096 // our choice: the most that the mixer takes at once, 85 ms
CARD_FRAMES   :: 3072 // the most that the driver holds unplayed: three of its four periods of 21 ms

Audio_Stream :: struct #align (4096) {
	written: Count, // by the program
	read:    Count, // by the service
	volume:  u32, // by the program: the master volume it wants, in percent plus 1. 0: no wish. Needs Message.writable
	softer:  u32, // by the program: how much to attenuate this stream, in 1/65536. Takes effect within MIX_FRAMES
	frames:  [STREAM_FRAMES]Frame,
	window:  u32, // by the program: the id of its window, by which the volume control names it. 0: none
	// Only for a program that may set the master volume
	wish:    u64, // by the program: a volume for one stream. Its Heard.id in the upper half, percent plus 1 in the lower. 0: no wish
	heard:   [CLIENTS_MOST]Heard, // by the service
}
#assert(size_of(Audio_Stream) == STREAM_FRAMES * size_of(Frame) + sys.PAGE_BYTES) // the other fields share one page

// One stream, as a row of the volume control
Heard :: struct {
	id:      u32, // 0: a free row
	window:  u32, // claimed by its program, so use it only to show a name
	percent: u32, // the user's volume for this stream, applied on top of `softer`
	last_us: u64, // when it last played; 0: never
}

// Writes as many frames as fit, and returns their number. At most `most` are then waiting, for a shorter delay.
audio_write :: proc "contextless" (s: ^Audio_Stream, peer: sys.Handle, frames: []Frame, most := STREAM_FRAMES) -> (count: int) {
	s.window = g_window_id
	at := s.written.count
	room := most - int(min(at - intrinsics.atomic_load(&s.read.count), STREAM_FRAMES))
	for count < min(room, len(frames)) {
		s.frames[(at + u64(count)) % STREAM_FRAMES] = frames[count]
		count += 1
	}
	intrinsics.atomic_store(&s.written.count, at + u64(count))
	sys.event_raise(peer)
	return
}

// The number of the frame being heard now, to within 21 ms, for showing the position. It is behind `read`, because the
// mixer and the driver buffer frames. Services 6.3 [doc:services/06#6]
audio_heard :: proc "contextless" (s: ^Audio_Stream) -> u64 {
	read := intrinsics.atomic_load(&s.read.count)
	return read - min(read, MIX_FRAMES + CARD_FRAMES)
}

// Drops the frames that wait, so that the next ones are heard soon, as after a seek. The first MIX_FRAMES stay, since the
// mixer may be reading them, but fade out within 5 ms: a sudden stop would click.
audio_take_back :: proc "contextless" (s: ^Audio_Stream) {
	FADE :: AUDIO_RATE / 200
	read := intrinsics.atomic_load(&s.read.count)
	keep := min(s.written.count - read, MIX_FRAMES)
	for i in 0 ..< int(keep) {
		frame := &s.frames[(read + u64(i)) % STREAM_FRAMES]
		left := max(FADE - i, 0)
		frame^ = {i16(int(frame.x) * left / FADE), i16(int(frame.y) * left / FADE)}
	}
	intrinsics.atomic_store(&s.written.count, read + keep)
}
