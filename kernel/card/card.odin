// What every network card driver offers, and what the kernel uses of it: whole frames, moved between the
// card and slots of memory whose owner decides what is in them. No logic. Drivers 11
package card

SLOTS :: 64 // our choice, for each direction
HEADER_BYTES :: 12 // room before each frame, which only virtio uses
SLOT_BYTES :: 2048 // HEADER_BYTES, which the card may write, and then the frame
FRAME_BYTES_LEAST :: 14 // both addresses and the type
FRAME_BYTES_MOST :: 1514 // and 1500 of data. RFC 894

Slot :: [SLOT_BYTES]u8
Slots :: [SLOTS]Slot

Direction :: enum u16 { // the numbers of the queues of virtio
	Receive,
	Send,
}

// One thread calls all of it.
Card :: struct {
	mac:     [6]u8,
	link:    ^bool, // whether the cable is connected; nil if the card does not say
	poll_us: u64, // how often to look, if the card cannot send an interrupt; or 0

	// Lends a slot to the card: to fill it, or to send the `bytes` of frame in it. The card looks at
	// the next notify.
	submit:  proc "contextless" (direction: Direction, slot: u32, bytes: u32 = 0),
	notify:  proc "contextless" (direction: Direction),

	// Gets a slot back, and how long the frame in it is; 0 if the card made no sense.
	reap:    proc "contextless" (direction: Direction) -> (slot: u32, bytes: u32, ok: bool),

	// Before looking for slots: hears the card out, so that it interrupts again. Or nil.
	hear:    proc "contextless" (),
}