/*
Audio output: a ring of 48 kHz 16-bit stereo frames that a program fills and one driver reads. For the
driver: open, wait_readable, read, close. For the rest of the kernel: ring. Drivers 9
*/
// [doc:drivers#9]
package audio

import "base:intrinsics"
import "kernel:memory"
import "kernel:thread"
import "lib:ipc"

Frame :: ipc.Frame // [doc:drivers#9] (9.1)

@(private)
g_ring: ^ipc.Audio_Ring // nil without an output
@(private)
g_read: u64 // the private read count, as the program can overwrite the shared one

g_writable: thread.Event // raised when the driver has read from the ring
g_queued:   thread.Event // raised after a write to the ring

// Allocates the ring. A driver with an output calls it once, during boot.
open :: proc "contextless" () {
	#assert(size_of(ipc.Audio_Ring) % memory.PAGE_SIZE == 0)
	g_ring = (^ipc.Audio_Ring)(uintptr(memory.boot_push_pages(size_of(ipc.Audio_Ring) / memory.PAGE_SIZE)))
}

// Discards all samples from now on. For a driver whose device has failed.
close :: proc "contextless" () -> ! {
	silence: [1024]Frame
	for {
		wait_readable()
		for read(silence[:]) > 0 {}
	}
}

// The memory of the ring, or nil without an output.
ring :: proc "contextless" () -> ^ipc.Audio_Ring {
	return g_ring
}

// Waits until there are samples. The driver only calls it while its stream is stopped. While the stream runs, a write
// wakes no thread.
wait_readable :: proc "contextless" () {
	for intrinsics.atomic_load_explicit(&g_ring.written.count, .Acquire) == g_read {
		thread.wait(&g_queued)
	}
}

// Reads up to len(into) frames and returns the count.
read :: proc "contextless" (into: []Frame) -> (count: int) {
	ready := intrinsics.atomic_load_explicit(&g_ring.written.count, .Acquire) - g_read
	if ready > ipc.AUDIO_FRAMES { // invalid count: skip to it
		g_read += ready
		ready = 0
	}
	for count < min(len(into), int(ready)) {
		into[count] = g_ring.frames[g_read % ipc.AUDIO_FRAMES]
		g_read += 1
		count += 1
	}
	intrinsics.atomic_store_explicit(&g_ring.read.count, g_read, .Release)
	if count > 0 {
		thread.raise(&g_writable)
	}
	return
}
