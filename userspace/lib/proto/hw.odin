/*
What two sides of shared memory tell each other: types, limits and the few procedures that keep both
sides honest. Either side may write anything there at any time, so each value is read once and
checked. Services 1
*/
package proto

import "lib:sys"

// -- The six hardware interfaces, which init gets from the kernel. Kernel ABI 6 --

// The first thing init sees. Its own events are raised by the kernel, the others by init.
System :: struct #align (4096) {
	wake:              sys.Handle, // to init: an answer, or disks have come or gone
	notify:            sys.Handle, // from init: a request in this page
	telemetry:         sys.Handle, // a Telemetry
	telemetry_notify:  sys.Handle, // from whoever reads it: make it new
	fat:               sys.Handle, // the program that reads what the machine started from
	fat_pages:         u64,
	block:             [BLOCK_CHANNELS]Interface,
	net:               Interface, // a Net_Card
	input:             Interface, // an Input
	display:           Interface, // the pixels
	audio:             Interface, // an Audio_Ring
	serial:            Interface, // a Serial
	screen:            Screen,
	clock:             Clock,
	// A request, one at a time
	turn:              Turn,
	op:                System_Op,
	channel:           u32, // Bind
	partition:         u32,
	writable:          b32,
	ok:                b32,
}

// No region: the machine has no such thing.
Interface :: struct {
	region:  sys.Handle,
	arrived: sys.Handle, // raised by the kernel
	notify:  sys.Handle, // raised by the other side
	pages:   u64,
}

System_Op :: enum u32 {
	None,
	Bind, // `channel` reads `partition` from now on, and writes it if it may
	Reboot,
	Halt,
}

// Whose turn it is in a page that two sides take turns with.
Turn :: enum u32 {
	Idle, // the client's
	Requested, // the server's
	Answered, // the client's
	Closed, // by init: nobody answers any more
}

Clock :: struct {
	start:      u64, // the TSC at 0 of the kernel's clock
	khz:        u64,
	unix_start: i64, // seconds from 1970 to that
}

Screen :: struct {
	width, height: u32,
	pitch:         u32, // pixels from one row to the next
	red_first:     b32,
}

// -- block --

BLOCK_CHANNELS :: 8 // our choice: volumes in use at one time
BLOCK_BYTES    :: 64 * 1024 + 3 * SECTOR_BYTES_MOST // what a file is read into, and three sectors to keep
SECTOR_BYTES_MOST :: 4096

Block_Op :: enum u32 {
	Read, // into `data`
	Write, // from there. No blocks at all mean: make what was written permanent
}

Block_Channel :: struct #align (4096) {
	turn:       Turn,
	op:         Block_Op,
	first:      u64, // blocks from the start of the partition
	count:      u32,
	at:         u32, // bytes from the start of data
	ok:         b32,
	block_size: u32, // by the kernel, when init binds the channel
	blocks:     u64,
	data:       Block_Data,
}

// Aligned, so that a disk can write straight into it.
Block_Data :: struct #align (4096) {
	bytes: [BLOCK_BYTES]u8,
}
#assert(offset_of(Block_Channel, data) == 4096)

// -- net --

SLOTS      :: 64
SLOT_BYTES :: 2048
FRAME_AT   :: 12 // where in a slot the frame starts
FRAME_BYTES_MOST :: 1514

// The counts only rise, and an item is at its count modulo SLOTS. Each has one writer.
Count :: struct #align (64) {
	count: u64,
}

Net_Card :: struct #align (4096) {
	received:      Count, // by the kernel
	received_read: Count, // by the service, which gives the slots back in the order it got them
	sent:          Count, // by the service; the slot is the count modulo SLOTS
	sent_seen:     Count, // by the kernel: how many of those it has taken
	sent_read:     Count, // by the kernel, once the card is done with them
	received_list: [SLOTS]Received,
	sent_lengths:  [SLOTS]u32,
	mac:           [6]u8,
	received_data: Slots,
	sent_data:     Slots,
}

Received :: struct {
	slot:   u32,
	length: u32,
}

Slots :: struct #align (4096) {
	slots: [SLOTS][SLOT_BYTES]u8,
}

// -- input: `Motion` tells by how much the mouse moved --

Input :: struct #align (4096) {
	events: Events,
}

// -- audio: 48 kHz, 16 bit, stereo --

AUDIO_RATE   :: 48_000
AUDIO_FRAMES :: 8192 // our choice: 170 ms

Frame :: [2]i16 // one sample for the left, one for the right

Audio_Ring :: struct #align (4096) {
	written: Count, // by the service
	read:    Count, // by the kernel
	frames:  [AUDIO_FRAMES]Frame,
}

// -- system: COM1, and what the kernel knows of the machine --

SERIAL_BYTES :: 4096

Serial :: struct #align (4096) {
	typed, typed_read:   Count, // from COM1
	put, put_read:       Count, // to it
	typed_bytes:         [SERIAL_BYTES]u8,
	put_bytes:           [SERIAL_BYTES]u8,
}

LOG_BYTES       :: 16 * 1024
THREADS_MOST    :: 256
VECTORS_MOST    :: 256
DEVICES_MOST    :: 64
DISKS_MOST      :: 16
PARTITIONS_MOST :: 32 // our choice: those with a larger number are not seen

Name :: [24]u8 // ends early at a 0

// Only the kernel writes it, all of it whenever somebody asks.
Telemetry :: struct #align (4096) {
	version:     u64, // rises with every time, and is odd meanwhile
	now_us:      u64,
	pages_free:  u64,
	pages_all:   u64,
	arena_bytes: u64,
	cores:       u32,
	idle_us:     u64, // of all cores together
	partitions:  [PARTITIONS_MOST]Partition_Info,
	disks:       [DISKS_MOST]Disk_Info,
	devices:     [DEVICES_MOST]Device_Info,
	threads:     [THREADS_MOST]Thread_Info,
	vectors:     [VECTORS_MOST]Vector_Info,
	log_count:   u32,
	log:         [LOG_BYTES]u8, // oldest first
}

Thread_State :: enum u32 {
	None,
	Ready,
	Running,
	Waiting,
}

Thread_Info :: struct {
	name:   Name,
	state:  Thread_State,
	core:   u32,
	ran_us: u64,
}

Vector_Info :: struct {
	name:  Name,
	count: u64,
}

Device_Info :: struct {
	bus, slot, function:       u8,
	class, subclass, progif:   u8,
	vendor, device:            u16, // both 0: none
}

Disk_Info :: struct {
	name:       Name,
	block_size: u32, // 0: none
	blocks:     u64,
}

Partition_Info :: struct {
	name:       [36]u8,
	disk:       u32,
	block_size: u32, // 0: none
	first:      u64,
	blocks:     u64,
	serial:     u32, // another one means another partition
	writable:   b32, // it is of our own type
}
