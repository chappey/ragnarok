#+vet !unused-procedures
package proto

import "base:intrinsics"
import "lib:sys"

/*
Sound: each program that plays has a stream of its own, and the service adds them all up. Services 6
*/

STREAM_FRAMES :: 8192 // our choice: 170 ms

Audio_Stream :: struct #align (4096) {
	written: Count, // by the program
	read:    Count, // by the service
	volume:  u32, // of everything, in percent plus 1; 0: no wish. Not every program is heard
	frames:  [STREAM_FRAMES]Frame,
}

// Adds what there is room for, and returns how much that was.
audio_write :: proc "contextless" (s: ^Audio_Stream, peer: sys.Handle, frames: []Frame) -> (count: int) {
	at := s.written.count
	room := STREAM_FRAMES - int(min(at - intrinsics.atomic_load(&s.read.count), STREAM_FRAMES))
	for count < min(room, len(frames)) {
		s.frames[(at + u64(count)) % STREAM_FRAMES] = frames[count]
		count += 1
	}
	intrinsics.atomic_store(&s.written.count, at + u64(count))
	sys.event_raise(peer)
	return
}
