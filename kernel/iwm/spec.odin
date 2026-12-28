#+private
/*
Registers, commands and messages of Intel's Wireless-AC 8260 and 8265, with revision 36 of their firmware. No logic.

Intel publishes no datasheet for these cards. The only public description is OpenBSD's driver, under the ISC licence:
sys/dev/pci/if_iwmreg.h and if_iwm.c (https://cvsweb.openbsd.org/src/sys/dev/pci/if_iwmreg.h). What is here says the
same in our words, and only for these two cards. Drivers 16
*/
package iwm

// -- Registers --

INT_COALESCE     :: 0x004 // one byte, in 32 us
INT              :: 0x008
INT_MASK         :: 0x00C
INT_DMA          :: 0x010
RESET            :: 0x020
CONTROL          :: 0x024
REVISION         :: 0x028
LINK_STATE       :: 0x03C
RADIO_OFF_CLEAR  :: 0x05C
MAILBOX_SET      :: 0x088
LED              :: 0x094
SHADOW           :: 0x0A8
CONFIG           :: 0x000
CHICKEN          :: 0x100
HPET             :: 0x240
LINK_POWER       :: 0x250

INT_RECEIVED :: 1 << 31
INT_HARDWARE_ERROR :: 1 << 29
INT_LOADED   :: 1 << 27 // a piece of the firmware has arrived
INT_FIRMWARE_ERROR :: 1 << 25
INT_RADIO_SWITCH :: 1 << 7
INT_RECEIVED_TOO :: 1 << 3
INT_WAKEUP   :: 1 << 1
INT_ALIVE    :: 1 << 0
INT_ALL      :: INT_RECEIVED | INT_HARDWARE_ERROR | INT_LOADED | INT_FIRMWARE_ERROR | INT_RADIO_SWITCH | INT_RECEIVED_TOO | INT_WAKEUP | INT_ALIVE

INT_DMA_RECEIVED :: 1 << 30 | 1 << 17 | 1 << 16
INT_DMA_LOADED   :: 1 << 1 | 1 << 0

RESET_ALL          :: 0x080
RESET_MASTER_IS_OFF :: 0x100
RESET_MASTER_STOP  :: 0x200

CONTROL_CLOCK_READY :: 1 << 0
CONTROL_INIT_DONE   :: 1 << 2
CONTROL_ACCESS      :: 1 << 3 // stay awake: we use the inner registers
CONTROL_GOING_TO_SLEEP      :: 1 << 4
CONTROL_RADIO_ON    :: 1 << 27 // the switch of the machine allows it

CONFIG_READY        :: 1 << 22
CONFIG_WAKE_L1A     :: 1 << 19
CONFIG_PREPARE      :: 1 << 27
CONFIG_WAKE_EVENTS  :: 1 << 28
CONFIG_KIND_MASK    :: 0x0000_FF0F // revision of the chip, and what radio it has

LINK_POWER_OFF :: 1 << 31
MAILBOX_ALIVE  :: 1 << 5
CHICKEN_NO_L0S :: 1 << 23
LINK_NO_L0S    :: 1 << 1
LED_ON  :: 0x60
LED_OFF :: 0x20

// Behind a window: the inner memory, and the inner registers
MEMORY_READ_ADDRESS  :: 0x40C
MEMORY_WRITE_ADDRESS :: 0x410
MEMORY_WRITE_DATA    :: 0x418
PRPH_WRITE_ADDRESS  :: 0x444
PRPH_READ_ADDRESS   :: 0x448
PRPH_WRITE_DATA     :: 0x44C
PRPH_READ_DATA      :: 0x450
PRPH_WORD      :: 3 << 24 // all four bytes
DOORBELL        :: 0x460 // queue << 8 | the first entry that is not ready

PRPH_CPU_RESET      :: 0x00300C
PRPH_CPU_RELEASE    :: 1 << 24
PRPH_WIDE_ADDRESS   :: 0xA01FF8 // bit 0: for memory from 0x40000 to 0x57FFF
PRPH_SCHEDULER_BASE :: 0xA02C08 // of the table of lengths, >> 10
PRPH_SCHEDULER_ON   :: 0xA02C10 // which FIFOs
PRPH_QUEUE_READ     :: 0xA02C68 // + 4 for each queue
PRPH_QUEUE_STATE    :: 0xA02D0C // + 4 for each queue
PRPH_SCHEDULER_CONTROL :: 0xA02DA8
PRPH_QUEUE_CHAIN    :: 0xA02E44
PRPH_QUEUE_AGGREGATES :: 0xA02E48
PRPH_QUEUE_ENABLE   :: 0xA02E54
PRPH_CLOCKS         :: 0xA03030
PRPH_MAC            :: [2]u32{0xA03080, 0xA03084}
PRPH_REVISION       :: 0xA200B0

SCHEDULER_CONTEXTS :: 0x600 // in the inner memory, from the scheduler's base; 8 for each queue
SCHEDULER_END      :: 0x808

// The DMA engine
QUEUE_BASES    :: 0x19D0 // of queues 0 to 15, >> 8
QUEUE_BASES_16 :: 0x1BF0 // of 16 to 19
QUEUE_BASES_20 :: 0x1B20
KEEP_WARM_BASE      :: 0x197C // >> 4: a page that the card reads to keep the link awake

LOAD_CHANNEL   :: 9
LOAD_TARGET    :: 0x19C8
LOAD_FROM      :: 0x1948
LOAD_SIZE      :: 0x194C // bits 32 to 35 of the address << 28 | bytes
LOAD_STATE     :: 0x1E28
LOAD_STATE_ONE :: 1 << 20 | 1 << 12 | 3 // one buffer, and it is valid
LOAD_PROGRESS  :: 0x1AF0

SEND_CHANNEL   :: 0x1D00 // + 0x20 for each
SEND_CHANNELS  :: 8
SEND_STATUS    :: 0x1EB0 // bit 16 + channel: idle
SEND_CHICKEN   :: 0x1E98
SEND_ON        :: 1 << 31
SEND_CREDIT    :: 1 << 3
SEND_INTERRUPTS :: 1 << 20

RECEIVE_CONFIG  :: 0x1C00
RECEIVE_WRITE_0 :: 0x1C08
RECEIVE_FLUSH   :: 0x1C10
RECEIVE_STATUS  :: 0x1C44
RECEIVE_IDLE    :: 1 << 24
RECEIVE_BUFFERS :: 0x1BC4 // >> 8
RECEIVE_REPORT  :: 0x1BC0 // >> 4
RECEIVE_WRITE   :: 0x1BC8
RECEIVE_READ    :: 0x1BCC
RECEIVE_ON      :: 1 << 31 | 1 << 2 | 1 << 12 | 0x11 << 4 | 8 << 20 // buffers of 4 KiB, and 1 << 8 of them

// -- Queues --

QUEUES       :: 31
ENTRIES      :: 256 // of each queue
PIECES_MOST  :: 20

QUEUE_COMMANDS :: 0
QUEUE_SCAN     :: 1 // the firmware's own frames
QUEUE_FRAMES   :: 5 // the first of those that a station may have

FIFO_BEST_EFFORT :: 1
FIFO_MULTICAST      :: 5
FIFO_COMMANDS    :: 7

Piece :: struct #packed {
	low:      u32,
	high_size: u16, // bits 32 to 35 of the address, and the bytes << 4
}

Entry :: struct #packed {
	_:      [3]u8,
	count:  u8,
	pieces: [PIECES_MOST]Piece,
	_:      u32,
}
#assert(size_of(Entry) == 128)

LENGTHS :: ENTRIES + 64 // the first 64 come again at the end
Lengths :: [QUEUES][LENGTHS]u16 // station << 12 | words

Command_Head :: struct #packed {
	code:  u8,
	group: u8,
	index: u8,
	queue: u8, // with bit 7: the firmware speaks for itself
}

Command_Head_Wide :: struct #packed { // of a group that is not 0
	using head: Command_Head,
	length:     u16,
	_:          u8,
	version:    u8,
}
#assert(size_of(Command_Head_Wide) == 8)

NOT_A_RESPONSE :: 1 << 7
FAILED        :: 1 << 6 // in the group of an answer

// What the card writes into a receive buffer, several after each other
Message_Head :: struct #packed {
	size:       u32, // of what follows this word, in 14 bits
	using head: Command_Head,
}
MESSAGE_SIZE_MASK :: 0x3FFF
MESSAGE_NONE      :: 0x5555_0000
MESSAGE_ALIGN     :: 64

Receive_Report :: struct #packed {
	closed: u16, // the first buffer that is not full, in 12 bits
	_:      [14]u8,
}

// -- Commands and messages: group << 8 | code --

ALIVE            :: 0x01
ERROR            :: 0x02
INIT_COMPLETE    :: 0x04
PHY_CONTEXT      :: 0x08
SCAN_ENDED       :: 0x0F
STATION_ADD      :: 0x18
STATION_REMOVE   :: 0x19
FRAME_SEND       :: 0x1C
QUEUE_CONFIG     :: 0x1D
FRAMES_FLUSH     :: 0x1E
MAC_CONTEXT      :: 0x28
TIME_EVENT       :: 0x29
TIME_EVENT_NOTE  :: 0x2A
BINDING          :: 0x2B
TIME_QUOTA       :: 0x2C
RATE_TABLE       :: 0x4E
PHY_CONFIG       :: 0x6A
CALIBRATED       :: 0x6B
CALIBRATION      :: 0x6C
DEVICE_POWER     :: 0x77
NVM_ACCESS   :: 0x88
ANTENNAS         :: 0x98
BLUETOOTH        :: 0x9B
BEACONS_MISSED   :: 0xA2
MAC_POWER        :: 0xA9
PHY_INFO      :: 0xC0
FRAME_RECEIVED   :: 0xC1
COUNTRY          :: 0xC8
MULTICAST_FILTER    :: 0xD0
SMART_FIFO       :: 0xD1
BEACON_FILTER    :: 0xD2
LATENCY          :: 0xEE
SCAN_CONFIG      :: 0x10C
SCAN             :: 0x10D
SCAN_ABORT       :: 0x10E
PAGING           :: 0x14F
THERMAL_LIMITS      :: 0x404
THERMAL_CRITICAL    :: 0x4FE
COMMAND_QUEUE    :: 0x500

ACTION_ADD    :: 1
ACTION_MODIFY :: 2
ACTION_REMOVE :: 3
NONE          :: 0xFFFF_FFFF

// Numbers that we give
OUR_STATION  :: 0 // the access point, as the firmware sees it
SCAN_STATION :: 1
SCAN_MAC     :: 4

ANTENNAS_BOTH :: 3 // what the firmware can do; g.antennas has what the card does

Alive :: struct #packed { // the third version
	status:         u16,
	_:              [38]u8,
	scheduler_base: u32,
	_:              [24]u8,
}
#assert(size_of(Alive) == 68 && offset_of(Alive, scheduler_base) == 40)
ALIVE_OK :: 0xCAFE

Paging_Command :: struct #packed {
	flags:      u32,
	block_size: u32, // its power of two
	blocks:     u32, // without the first one
	pages:      [33]u32,
}
PAGING_FLAGS :: 1 << 9 | 1 << 8 // secured and enabled; the pages in the last block are added

Nvm_Command :: struct #packed {
	op, target:           u8, // 0: read, from the cache
	type, offset, length: u16,
}
Nvm_Response :: struct #packed {
	offset, length, type, status: u16,
}
NVM_VERSION  :: 1 // which begins with that
NVM_CHANNELS :: 3
NVM_MAC      :: 11
NVM_SKU     :: 12
NVM_BYTES    :: 2048 // at a time

Phy_Config :: struct #packed {
	kind:        u32,
	flow, event: u32, // which calibrations
}

Calibration :: struct #packed {
	type, length: u16,
}
CALIBRATION_BASE   :: 1
CALIBRATION_COMMON :: 2
CALIBRATION_POWER  :: 4 // these two for each group of channels
CALIBRATION_SEND   :: 5
CALIBRATION_GROUPS :: 9

Queue_Config :: struct #packed {
	token, station, kind, queue:       u8,
	enable, aggregates, fifo, window:  u8,
	sequence:                          u16,
	_:                                 u16,
}
#assert(size_of(Queue_Config) == 12)
FRAME_KIND_NONE :: 8

Phy_Context :: struct #packed {
	id, action:      u32,
	apply, color:    u32,
	band:            u8, // 1: 2.4 GHz
	channel:         u8,
	width, position: u8,
	send_chains:     u32,
	receive_chains:  u32,
	_:               [2]u32,
}
#assert(size_of(Phy_Context) == 36)
RECEIVE_CHAINS_ONE :: 1 << 10 | 1 << 12 // one at a time; the antennas are added

Scan_Config :: struct #packed {
	flags:                       u32,
	send_chains, receive_chains: u32,
	rates:                       u32,
	away, home:                  u32,
	dwell:                       [4]u8, // active, passive, in pieces, extended; ms
	mac:                         [6]u8,
	station:                     u8,
	channel_flags:               u8,
	channels:                    [CHANNELS_MOST]u8,
}
#assert(size_of(Scan_Config) == 36 + CHANNELS_MOST)
SCAN_CONFIG_FLAGS :: 1 << 0 | 1 << 3 | 1 << 8 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 13 | 1 << 14 | 1 << 15 | 1 << 17
SCAN_RATES        :: 0xFFF | 0xFFF << 16 // all twelve, and that we support them

CHANNELS_MOST :: 52 // N_SCAN_CHANNELS of the firmware

Scan_Command :: struct #packed {
	flags, id:     u32,
	priority:      u32,
	general:       u16,
	_:             u8,
	mac:           u8,
	dwell:         [3]u8, // active, passive, in pieces; ms
	networks:      [2]u8, // expected on a channel, and on the first ones that everybody uses
	_:             u8,
	budget:        u16,
	away, home:    [2]u32, // at most so long from the channel in use, and back in between; ms
	priority_too:  u32,
	channel_flags: u8,
	channel_count: u8,
	_:             u16,
	channels:      [CHANNELS_MOST]Scan_Channel,
	plans:         [2]struct #packed {interval: u16, times: u8, _: u8},
	delay:         u16,
	_:             u16,
	probe:         Scan_Probe, // nothing in it while we only listen
	names:         [20]Scan_Name, // to ask for. Bit i in the flags of a channel means the i-th
}
// A frame to ask with, and where its parts are: the head with an empty name, which the firmware fills in, and what is
// for one band
Scan_Probe :: struct #packed {
	head:   Scan_Piece,
	bands:  [2]Scan_Piece, // 2.4 GHz and 5 GHz
	common: Scan_Piece,
	frame:  [512]u8,
}
Scan_Piece :: struct #packed {
	at, bytes: u16,
}
Scan_Name :: struct #packed { // an element of 802.11
	id, count: u8,
	bytes:     [32]u8,
}
#assert(size_of(Scan_Probe) == 528 && size_of(Scan_Name) == 34)
Scan_Channel :: struct #packed {
	flags:    u32,
	channel:  u8,
	times:    u8,
	interval: u16,
}
#assert(offset_of(Scan_Command, channels) == 48 && size_of(Scan_Command) == 48 + CHANNELS_MOST * 8 + 12 + 528 + 680)
SCAN_GENERAL :: 1 << 2 | 1 << 5 | 1 << 13 // pass all, say when it ends, adapt the time
SCAN_PASSIVE :: 1 << 3 // and never sends
SCAN_PROBES    :: 1 << 4 // for a network that we are about to join

Edca :: struct #packed {
	window_least, window_most: u16,
	pause:                     u8,
	fifos:                     u8,
	limit:                     u16,
}

Mac_Context :: struct #packed {
	id, action:      u32,
	type:            u32,
	clock:           u32,
	ours:            [6]u8,
	_:               u16,
	bssid:           [6]u8,
	_:               u16,
	rates_b, rates_g: u32, // for answers
	protection:      u32,
	short_preamble:  u32,
	short_slot:      u32,
	filter:          u32,
	quality:         u32,
	edca:            [5]Edca,
	is_member:       u32, // from here on only for members
	dtim_time:       u32,
	dtim_clock:      u64,
	interval:        u32,
	interval_inverse: u32,
	dtim_interval:   u32,
	dtim_inverse:    u32,
	listen:          u32,
	member_id:       u32,
	beacon_time:     u32,
	_:               u32,
}
#assert(size_of(Mac_Context) == 148)
MAC_TYPE_STATION  :: 5
MAC_SHORT_PREAMBLE :: 1 << 5
MAC_SHORT_SLOT     :: 1 << 4
FILTER_MULTICAST     :: 1 << 2
FILTER_BEACONS    :: 1 << 6

Binding :: struct #packed {
	id, action: u32,
	macs:       [3]u32,
	phy:        u32,
}

Station_Command :: struct #packed {
	is_change:       u8,
	_:               u8,
	aggregates_off:  u16,
	mac:             u32,
	address:         [6]u8,
	_:               u16,
	station:         u8,
	changes:         u8,
	_:               u16,
	flags, flags_mask: u32,
	_:               [7]u8,
	type:            u8,
	member_id:       u16,
	_:               u16,
	queues:          u32,
	_:               u32,
}
#assert(size_of(Station_Command) == 48 && offset_of(Station_Command, queues) == 40)
STATION_TYPE_LINK :: 0
STATION_TYPE_SCAN :: 4
STATION_DRAIN     :: 1 << 12
STATION_WIDTHS    :: 3 << 26 | 3 << 28 // width and streams: the lowest of both
STATION_CHANGES   :: 1 << 7 | 1 << 1 // the queues, and what is aggregated
STATION_OK        :: 1

RATES_TRIED :: 16
Rate_Table :: struct #packed {
	station:         u8,
	_:               u8,
	control:         u16,
	flags:           u8,
	_:               u8,
	antenna_one:     u8,
	antennas_two:    u8,
	first:           [4]u8,
	aggregate_us:    u16,
	aggregate_tries: u8,
	aggregate_most:  u8,
	_:               u32,
	rates:           [RATES_TRIED]u32,
	_:               u32,
}
#assert(size_of(Rate_Table) == 88)
RATE_IS_B      :: 1 << 9
RATE_ANTENNAS  :: 14 // the first bit of them

// The twelve rates of 802.11 without n, slowest first, first those of 802.11b. In the numbers of the radio
RATES :: 12
RATES_B :: 4
@(rodata)
RATE_CODES := [RATES]u8{10, 20, 55, 110, 13, 15, 5, 7, 9, 11, 1, 3}

Time_Event :: struct #packed {
	mac, action:  u32,
	id:           u32,
	apply:        u32,
	delay_most:   u32,
	_:            u32,
	interval:     u32,
	duration:     u32, // in units of 1024 us
	repeat:       u8,
	pieces:       u8,
	policy:       u16,
}
#assert(size_of(Time_Event) == 36)
Time_Event_Response :: struct #packed {
	status, id, unique, mac: u32,
}
Time_Event_Note :: struct #packed {
	time, session, unique, mac: u32,
	action:                     u32,
	status:                     u32,
}
TIME_EVENT_OVER :: 1 << 1
TIME_EVENT_NOW :: 1 << 11 | 1 << 1 | 1 << 0 // begin at once, and say when it begins and ends

Time_Quota :: struct #packed {
	bindings: [4]struct #packed {id, quota, most, low_latency: u32},
}
QUOTA_ALL :: 128

Smart_Fifo :: struct #packed {
	state:      u32,
	marks:      [2]u32,
	long_delay: [5][2]u32,
	full:       [5][2]u32,
}
#assert(size_of(Smart_Fifo) == 92)
SMART_FIFO_FULL :: 1
SMART_FIFO_OFF  :: 3

Multicast_Filter :: struct #packed {
	own, port, count, all: u8,
	bssid:                 [6]u8,
	_:                     u16,
}

Mac_Power :: struct #packed {
	mac:        u32,
	flags:      u16,
	keep_alive: u16, // seconds
	_:          [32]u8,
}
#assert(size_of(Mac_Power) == 40)

Country :: struct #packed {
	code:   u16,
	source: u8,
	_:      [25]u8,
}
#assert(size_of(Country) == 28)
COUNTRY_WORLD  :: 'Z' << 8 | 'Z'
COUNTRY_SOURCE :: 0x10 // whatever the card knows

Frame_Command :: struct #packed {
	length:         u16,
	assist:         u16,
	flags:          u32,
	tries:          u32, // the card counts here
	rate:           u32,
	station:        u8,
	security:       u8,
	first_rate:     u8,
	_:              u8,
	key:            [16]u8,
	_:              u32,
	life:           u32,
	tries_low:      u32, // where `tries` is
	tries_high:     u8,
	requests_most:  u8,
	tries_most:     u8,
	kind:           u8,
	timeout:        u16,
	_:              u16,
}
#assert(size_of(Frame_Command) == 56)
FRAME_WANTS_ACK    :: 1 << 3
FRAME_RATE_TABLE   :: 1 << 4
FRAME_NO_BLUETOOTH :: 1 << 12
FRAME_NUMBER_IT    :: 1 << 13

Frame_Sent :: struct #packed {
	count:     u8,
	_:         [2]u8,
	failures:  u8,
	_:         [32]u8,
	status:    u16,
	_:         u16,
	next:      u32, // the first entry that is not done, in 12 bits
}
#assert(offset_of(Frame_Sent, status) == 36 && size_of(Frame_Sent) == 44)

Phy_Info :: struct #packed {
	_:       u8,
	_:       [3]u8,
	time:    u32, // by the card's clock, in us
	_:       [14]u8,
	channel: u16,
	_:       u32,
	energy:  [4]u8, // for each antenna: -dBm, or 0
	_:       [36]u8,
}
#assert(offset_of(Phy_Info, channel) == 22 && offset_of(Phy_Info, energy) == 28 && size_of(Phy_Info) == 68)

RECEIVED_OK :: 1 << 0 | 1 << 1 // the checksum is right, and nothing was lost

Beacons_Missed :: struct #packed {
	mac:   u32,
	count: u32, // since anything was heard
}
