#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Sound: each program that plays has a stream of its own, and the service adds them all up. Services 6
*/

STREAM_FRAMES :: 65536 // our choice: 1.4 s, in which a program can get the memory for a large window
MIX_FRAMES    :: 4096 // our choice: what the mixer takes at most at once, 85 ms
CARD_FRAMES   :: 3072 // what the driver takes at most before it is heard: three of its four periods of 21 ms

Audio_Stream :: struct #align (4096) {
	written: Count, // by the program
	read:    Count, // by the service
	volume:  u32, // of everything, in percent plus 1; 0: no wish. Not every program is heard
	softer:  u32, // how much is taken away from this stream, of 1 << 16. That is heard within MIX_FRAMES
	frames:  [STREAM_FRAMES]Frame,
	window:  u32, // by the program, see audio_write: the number of its window, only to give it a name. 0: it has none
	// The rest is only used with a program that can set the volume of all
	wish:    u64, // by it: the Heard `id` in the upper half, and percent plus 1 for that one. 0: no wish
	heard:   [CLIENTS_MOST]Heard, // by the service
}
#assert(size_of(Audio_Stream) == STREAM_FRAMES * size_of(Frame) + sys.PAGE_BYTES) // what follows the frames costs no page

// One stream, for whoever sets how loud each is
Heard :: struct {
	id:      u32, // 0: a free row
	window:  u32, // as its program says, so it is good for a name and for nothing else
	percent: u32, // as the user wants it, on top of what the program does itself
	last_us: u64, // when something of it was last played; 0: never
}

// Adds what there is room for, and returns how much that was. Not more than `most` wait there then.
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

// The frame of the stream that is heard now, or is at most 21 ms away, for a program that shows what is heard. The mixer
// and the driver are ahead of the card. Services 6.3
audio_heard :: proc "contextless" (s: ^Audio_Stream) -> u64 {
	read := intrinsics.atomic_load(&s.read.count)
	return read - min(read, MIX_FRAMES + CARD_FRAMES)
}

// Takes back what waits, so that what is written next is heard soon. The mixer may be taking the first of it
// right now, so that stays, but fades away within 5 ms, as a step would click.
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
