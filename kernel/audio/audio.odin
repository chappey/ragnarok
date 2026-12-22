/*
The sound output: 48 kHz 16 bit stereo, from a ring that a program fills and one driver empties. The
driver: open, wait_readable, read, close. Others: ring. Drivers 9
*/
package audio

import "base:intrinsics"
import "kernel:memory"
import "kernel:thread"
import "lib:proto"

RATE :: proto.AUDIO_RATE // Drivers 9.1

Frame :: proto.Frame

@(private)
g_ring: ^proto.Audio_Ring // nil until there is an output
@(private)
g_read: u64 // our count, as a program can write what it likes to the shared one

g_writable: thread.Event // room in the ring
g_queued:   thread.Event // raised by whoever has written to it

// For a driver that has an output, during boot and once.
open :: proc "contextless" () {
	#assert(size_of(proto.Audio_Ring) % memory.PAGE_SIZE == 0)
	g_ring = (^proto.Audio_Ring)(uintptr(memory.boot_push_pages(size_of(proto.Audio_Ring) / memory.PAGE_SIZE)))
}

// For the driver whose device stopped working: from now on everything is taken and nothing heard.
close :: proc "contextless" () -> ! {
	silence: [1024]Frame
	for {
		wait_readable()
		for read(silence[:]) > 0 {}
	}
}

// The memory of the ring, or nil without an output.
ring :: proc "contextless" () -> ^proto.Audio_Ring {
	return g_ring
}

// For the driver that has stopped: returns when there is something to read. While it runs it does
// not wait here, so a write wakes nobody and does not take the writer's core from it.
wait_readable :: proc "contextless" () {
	for intrinsics.atomic_load_explicit(&g_ring.written.count, .Acquire) == g_read {
		thread.wait(&g_queued)
	}
}

// For the driver: fills the start of `into` and returns how far.
read :: proc "contextless" (into: []Frame) -> (count: int) {
	ready := intrinsics.atomic_load_explicit(&g_ring.written.count, .Acquire) - g_read
	if ready > proto.AUDIO_FRAMES { // that cannot be: begin anew from there
		g_read += ready
		ready = 0
	}
	for count < min(len(into), int(ready)) {
		into[count] = g_ring.frames[g_read % proto.AUDIO_FRAMES]
		g_read += 1
		count += 1
	}
	intrinsics.atomic_store_explicit(&g_ring.read.count, g_read, .Release)
	if count > 0 {
		thread.raise(&g_writable)
	}
	return
}
