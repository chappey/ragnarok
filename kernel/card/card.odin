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
	interrupt_ack: proc "contextless" (),

	// Stops it, so that it writes nothing and interrupts nobody any more. Or nil. One with a cable can still be
	// heard after that, and tells whether it is connected.
	close:   proc "contextless" (),

	// Starts it again, without any slots. False if it does not work any more. Or nil.
	reopen:  proc "contextless" () -> bool,

	radio:   ^Radio, // or nil: the card has a cable
}

RADIO_FRAME_BYTES_MOST :: SLOT_BYTES - HEADER_BYTES // which are frames of 802.11, not of Ethernet

Radio_State :: enum u32 {
	None,
	Waiting, // for its firmware
	Starting,
	Ready,
	Blocked, // by a switch of the machine
	Failed,
}

Radio_Op :: enum u32 {
	None,
	Scan, // listen on every channel, and with a name ask for that. scans rises at the end
	Join, // go to a channel and listen to one access point there
	Associated, // it has taken us in, as number id
	Leave,
}

Radio_Request :: struct {
	op:             Radio_Op,
	bssid:          [6]u8,
	channel:        u8,
	dtim:           u8, // beacons
	interval:       u16, // from one beacon to the next, in units of 1024 us
	rates:          u16, // bit 0 is 1 Mbit/s, bit 11 54, in the order of 802.11b and then of 802.11g
	rates_basic:    u16,
	id:             u16,
	short_preamble: bool,
	short_slot:     bool,
	name_count:     u8,
	name:           [32]u8, // to ask for in a Scan, as it may hide
}

// What a card without a cable has beyond the others. Whoever uses it speaks 802.11 itself.
Radio :: struct {
	state:         Radio_State,
	mac:           [6]u8, // once it is ready
	starts:        u32, // how often it became ready. It knows nothing of what was asked before
	scans:         u32, // how many have ended
	losses:        u32, // how often the access point fell silent
	heard:         [SLOTS]Heard, // of the frame in each slot
	firmware_most: int, // bytes that its file may have
	firmware_take: proc "contextless" (file: []u8) -> bool, // which stays where it is
	ask:           proc "contextless" (r: ^Radio_Request) -> bool,
}

Heard :: struct {
	channel: u8,
	signal:  i8, // dBm
}