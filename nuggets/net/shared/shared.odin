/*
What the network nugget and the kernel tell each other, in memory both can write at any time: frames,
by two rings, and questions, by turns. Nuggets 8
*/
package net_shared

// Handles of the nugget
WORK     :: 1 // to it: frames or a question
CARD     :: 2 // from it: frames to send, or slots given back
ANSWERED :: 3

SLOTS      :: 64
SLOT_BYTES :: 2048
FRAME_AT   :: 12 // where in a slot the frame starts
FRAME_BYTES_MOST :: 1514

Step :: enum u32 {
	None,
	Status, // from the kernel: describe the network
	Ping, // the host in `text`
	Get, // the page at the URL in `text`
	More, // go on after an answer
	Done, // from the nugget
}

// What `data` holds. After a Note or a Body the kernel may ask for More, or anything else.
Answer :: enum u32 {
	End, // nothing: that was all
	Note, // a line for whoever reads along
	Body, // a part of the page
	Failed, // a line saying why. Nothing follows
}

TEXT_BYTES_MOST :: 2048 // our choice
DATA_BYTES      :: 64 * 1024

// The counts only rise, and an item is at its count modulo SLOTS. Each has one writer.
Count :: struct #align (64) {
	count: u64,
}

Received :: struct {
	slot:   u32,
	length: u32,
}

Shared :: struct #align (4096) {
	received:      Count, // by the kernel
	received_read: Count, // by the nugget, which gives the slots back in the order it got them
	sent:          Count, // by the nugget; the slot is the count modulo SLOTS
	sent_read:     Count, // by the kernel, once the card is done with them
	received_list: [SLOTS]Received,
	sent_lengths:  [SLOTS]u32,

	// Set before the start
	mac:           [6]u8,
	clock_start:   u64, // the TSC at 0
	clock_khz:     u64,
	unix_start:    i64, // seconds from 1970 to 0 of that clock

	step:          Step,
	answer:        Answer,
	text_count:    u32,
	data_count:    u32,
	text:          [TEXT_BYTES_MOST]u8,
	data:          [DATA_BYTES]u8,

	received_data: Slots,
	sent_data:     Slots,
}

Slots :: struct #align (4096) {
	slots: [SLOTS][SLOT_BYTES]u8,
}
