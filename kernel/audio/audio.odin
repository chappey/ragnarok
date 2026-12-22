/*
The sound output everyone uses: 48 kHz 16 bit stereo, from a ring that one thread fills and one
driver empties. The driver: open, samples_wait, take, close. Others: present, push, room_wait.
*/
package audio

import "base:intrinsics"
import "kernel:klib"
import "kernel:memory"
import "kernel:thread"

RATE :: 48_000 // Drivers 9.1

Frame :: [2]i16 // one sample for the left, one for the right

@(private)
RING_FRAMES :: 8192 // our choice: 170 ms, so that a producer may be late by some time slices

@(private)
g_ring: klib.Ring(Frame)
@(private)
g_present: bool
@(private)
g_room: thread.Event
@(private)
g_queued: thread.Event

// For a driver that has an output, during boot and once.
open :: proc "contextless" () {
	g_ring.items = memory.boot_push(Frame, RING_FRAMES)
	intrinsics.atomic_store(&g_present, true)
}

// For the driver whose device stopped working. Who waits for room is let go.
close :: proc "contextless" () {
	intrinsics.atomic_store(&g_present, false)
	thread.raise(&g_room)
}

present :: proc "contextless" () -> bool {
	return intrinsics.atomic_load(&g_present)
}

// Returns how many of the frames fitted. Only one thread may push.
push :: proc "contextless" (frames: []Frame) -> (count: int) {
	if !present() {
		return
	}
	for count < len(frames) && klib.ring_push(&g_ring, frames[count]) {
		count += 1
	}
	if count > 0 {
		thread.raise(&g_queued) // once for all, so that the driver finds them together
	}
	return
}

// For the producer after a push that did not take everything. False at the deadline.
room_wait :: proc "contextless" (deadline_us: u64) -> bool {
	return thread.wait(&g_room, deadline_us)
}

// For the driver that has stopped: returns when there is something to take. While it runs it does
// not wait here, so a push wakes nobody and does not take the producer's core from it.
samples_wait :: proc "contextless" () {
	for intrinsics.atomic_load_explicit(&g_ring.write.count, .Acquire) == g_ring.read.count {
		thread.wait(&g_queued)
	}
}

// For the driver: fills the start of `into` and returns how far.
take :: proc "contextless" (into: []Frame) -> (count: int) {
	for count < len(into) {
		into[count] = klib.ring_pop(&g_ring) or_break
		count += 1
	}
	if count > 0 {
		thread.raise(&g_room)
	}
	return
}
