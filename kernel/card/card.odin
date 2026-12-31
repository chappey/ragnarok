// The interface of network card drivers: whole frames in slots of memory, which are submitted to the card and reaped from
// it. No logic. [doc:drivers#11]
package card

SLOTS :: 64 // our choice, for each direction
HEADER_BYTES :: 12 // space before each frame, only used by virtio
SLOT_BYTES :: 2048 // HEADER_BYTES, which the card may write, then the frame
FRAME_BYTES_LEAST :: 14 // the Ethernet header
FRAME_BYTES_MOST :: 1514 // the header and 1500 bytes of data. [spec:rfc-894]

Slot :: [SLOT_BYTES]u8
Slots :: [SLOTS]Slot

Direction :: enum u16 { // the values are the queue numbers of virtio
	Receive,
	Send,
}

// All procedures must be called by one thread.
Card :: struct {
	mac:     [6]u8,
	link:    ^bool, // whether the link is up; nil if the card cannot report it
	poll_us: u64, // polling interval for a card without interrupts, or 0

	// Gives a slot to the card, to receive into or to send a frame of `bytes`. Takes effect at the next notify.
	submit:  proc "contextless" (direction: Direction, slot: u32, bytes: u32 = 0),
	notify:  proc "contextless" (direction: Direction),

	// Returns a completed slot and the length of its frame, 0 for an invalid frame.
	reap:    proc "contextless" (direction: Direction) -> (slot: u32, bytes: u32, ok: bool),

	// Acknowledges the interrupt and updates `link`. Call it before reap. May be nil.
	interrupt_ack: proc "contextless" (),

	// Stops all DMA and interrupts. A wired card still updates `link` in interrupt_ack after that. May be nil.
	close:   proc "contextless" (),

	// Restarts a closed card, with no slots submitted. False if it fails. May be nil.
	reopen:  proc "contextless" () -> bool,

	radio:   ^Radio, // nil for a wired card
}

RADIO_FRAME_BYTES_MOST :: SLOT_BYTES - HEADER_BYTES // frames are 802.11 here, not Ethernet

Radio_State :: enum u32 {
	None,
	Waiting, // for its firmware
	Starting,
	Ready,
	Blocked, // by a hardware switch
	Failed,
}

Radio_Op :: enum u32 {
	None,
	Scan, // scan all channels, and probe for `name` if it is set. Increments `scans` when done
	Join, // tune to the channel of an access point and receive its frames
	Associated, // the access point has accepted the association, with `id`
	Leave,
}

Radio_Request :: struct {
	op:             Radio_Op,
	bssid:          [6]u8,
	channel:        u8,
	dtim:           u8, // DTIM period, in beacons
	interval:       u16, // beacon interval, in units of 1024 us
	rates:          u16, // bit 0 is 1 Mbit/s, bit 11 54, in the order of 802.11b and then of 802.11g
	rates_basic:    u16,
	id:             u16,
	short_preamble: bool,
	short_slot:     bool,
	name_count:     u8,
	name:           [32]u8, // for Scan, to find a hidden network
}

// The additional interface of a Wi-Fi card. The user of the card implements 802.11.
Radio :: struct {
	state:         Radio_State,
	mac:           [6]u8, // valid once the state is Ready
	starts:        u32, // how often it became ready. Each start loses all earlier requests
	scans:         u32, // completed scans
	losses:        u32, // how often the access point was lost
	rx_info:         [SLOTS]Rx_Info, // reception data for the frame in each slot
	firmware_most: int, // maximum size of the firmware file
	firmware_load: proc "contextless" (file: []u8) -> bool, // the file must stay in memory
	request:           proc "contextless" (r: ^Radio_Request) -> bool,
}

Rx_Info :: struct {
	channel: u8,
	signal:  i8, // dBm
}