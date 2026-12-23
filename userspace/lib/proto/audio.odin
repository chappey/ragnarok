#+vet !unused-procedures
package proto

import "base:intrinsics"
import "lib:sys"

/*
Sound: each program that plays has a stream of its own, and the service adds them all up. Services 6
*/

STREAM_FRAMES :: 65536 // our choice: 1.4 s, in which a program can get the memory for a large window
MIX_FRAMES    :: 4096 // our choice: what the mixer takes at most at once, 85 ms

Audio_Stream :: struct #align (4096) {
	written: Count, // by the program
	read:    Count, // by the service
	volume:  u32, // of everything, in percent plus 1; 0: no wish. Not every program is heard
	softer:  u32, // how much is taken away from this stream, of 1 << 16. That is heard within MIX_FRAMES
	frames:  [STREAM_FRAMES]Frame,
}

// Adds what there is room for, and returns how much that was. Not more than `most` wait there then.
audio_write :: proc "contextless" (s: ^Audio_Stream, peer: sys.Handle, frames: []Frame, most := STREAM_FRAMES) -> (count: int) {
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
