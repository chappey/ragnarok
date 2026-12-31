#+vet !unused-procedures
/*
The protocols between programs, services and the kernel: the layouts of shared memory, their limits, and the procedures
for both sides. The other side can write anything there at any time, so read each value once, and check it. Services 1

files, save    file system channels, and writing whole files
start          what init gives a program, messages, and requests to init
stream         pipes
window, shown  windows, the clipboard, and a window's text for the bridge
net            requests to the network service
audio, record  sound, screen recording
agenda         reminders on the desktop
hw, gpu_card   the kernel's hardware interfaces and telemetry
*/
// [doc:services/01#1]
package ipc

import "lib:sys"

// -- The hardware interfaces, which init gets from the kernel: six, and `host` and `gpu` on some machines. Kernel ABI 6
// [doc:abi#6] --

// The page that the kernel starts init with, and by which init sends it requests
System :: struct #align (4096) {
	wake:              sys.Handle, // raised by the kernel: a response, or a disk was added or removed
	notify:            sys.Handle, // raised by init: a request in this page
	telemetry:         sys.Handle, // a Telemetry
	telemetry_notify:  sys.Handle, // raised by its readers: update it
	fat:               sys.Handle, // the image of `fat`, which reads the boot volume
	block:             [BLOCK_CHANNELS]Interface,
	net:               Interface, // a Net_Card
	input:             Interface, // an Input
	display:           Interface, // a Display
	audio:             Interface, // an Audio_Ring
	serial:            Interface, // a Serial
	host:              Interface, // a Host_Channel, only if whoever runs the machine attached one
	gpu:               Interface, // a Gpu_Card, only if the graphics card draws in 3D
	firmware:          sys.Handle, // memory for FIRMWARE_FILE, if there is a card that needs it
	firmware_pages:    u64,
	pixels:            sys.Handle, // of the screen
	pixels_pages:      u64,
	screen:            Screen, // `wake` says when it has another size
	clock:             Clock,
	// A request, one at a time
	turn:              Turn,
	op:                System_Op,
	channel:           u32, // Bind
	partition:         u32,
	writable:          b32,
	system:            b32, // Bind: the channel may also write the boot volume
	firmware_bytes:    u32, // Firmware
	ok:                b32,
}

FIRMWARE_FILE :: "firmware/iwl8265.ucode" // on the system volume, if the build included it

// One hardware interface. `region` is 0 if the machine has no such device.
Interface :: struct {
	region:  sys.Handle,
	arrived: sys.Handle, // raised by the kernel
	notify:  sys.Handle, // raised by the other side
	pages:   u64,
}

System_Op :: enum u32 {
	None,
	Bind, // connects the block channel `channel` to `partition`, for reading, and for writing if `writable`
	Reboot,
	Halt,
	Firmware, // the firmware has been loaded into `firmware`
}

// The state of a request channel, which says whose turn it is to write there
Turn :: enum u32 {
	Idle, // the client may send a request
	Requested, // the server has to respond
	Responded, // the client has to take the response
	Closed, // set by init: the server is gone for good
	Handled, // the server has begun, so the client can no longer cancel. Only used for requests to init
}

Clock :: struct {
	start:      u64, // the TSC when the kernel's clock was 0
	khz:        u64, // the TSC's frequency
	unix_start: i64, // the Unix time at that moment
}

Screen :: struct {
	width, height: u32,
	pitch:         u32, // pixels from one row to the next
	red_first:     b32,
	direct:        b32, // the pixels are the framebuffer itself: writes show at once, with no Display.given and no hardware cursor
	monitor_count: u32, // at least 1
	monitors:      [MONITORS_MOST]Part, // what each of them shows: they are side by side, from the left, all at the top
}

MONITORS_MOST :: 2 // our choice

// Room for a picture that fills any one of the monitors
screen_most :: proc "contextless" (s: ^Screen) -> (width, height: u32) {
	for m in s.monitors[:min(s.monitor_count, MONITORS_MOST)] {
		width, height = max(width, m.width), max(height, m.height)
	}
	return
}

// -- display: the program changes the pixels, says which, and leaves them alone until they are shown --

PARTS_MOST   :: 12
POINTER_SIZE :: 64

Part :: struct {
	x, y, width, height: u32,
}

Display :: struct #align (4096) {
	shown:          Count, // by the kernel: how many pictures it is done with
	// By the program
	given:          Count, // how many it has finished
	width, height:  u32, // of the picture, whose rows follow each other without gaps. With a new size all is new
	part_count:     u32,
	parts:          [PARTS_MOST]Part, // what is new in it
	pointer:        [2]u16, // where the pointer is, written as one
	pointer_shapes: u32, // rises when its image is another one, or it is hidden or shown
	pointer_hidden: b32,
	pointer_image:  Pointer_Image,
}

Pointer_Image :: struct #align (4096) {
	pixels: [POINTER_SIZE * POINTER_SIZE]u32, // 0xAARRGGBB; the first one is where it points
}

// -- block --

BLOCK_CHANNELS :: 8 // our choice: volumes in use at one time
BLOCK_BYTES    :: 64 * 1024 + 3 * SECTOR_BYTES_MOST // what a file is read into, and three sectors to keep
SECTOR_BYTES_MOST :: 4096

Block_Op :: enum u32 {
	Read, // into `data`
	Write, // from `data`. With `count` 0: flush the disk's write cache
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
	// By the kernel. Before it is ready there is no address, and nothing can be sent
	is_ready:      b32,
	is_radio:      b32, // the frames are those of 802.11, and what follows has a meaning
	mac:           [6]u8,
	radio:         Radio,
	asked:         u32, // by the service: rises with each request
	request:       Radio_Request,
	switches:      u32, // by the kernel: rises when another card is about to take over
	switches_seen: u32, // by the service, which has sent its last frame to the one before
	received_data: Slots,
	sent_data:     Slots,
}

Received :: struct {
	slot:    u32,
	length:  u32,
	channel: u8, // from a radio
	signal:  i8, // dBm
}

RADIO_FRAME_BYTES_MOST :: SLOT_BYTES - FRAME_AT

Radio_State :: enum u32 {
	None,
	Waiting, // for its firmware
	Starting,
	Ready,
	Blocked, // by a switch of the machine
	Failed,
}

Radio :: struct {
	state:    Radio_State,
	starts:   u32, // how often it became ready. It knows nothing of what was asked before
	scans:    u32, // how many have ended
	losses:   u32, // how often the access point fell silent
	answered: u32, // the last request that it is done with
	ok:       b32,
}

Radio_Op :: enum u32 {
	None,
	Scan, // listen on every channel, and with a name ask for that. `scans` rises at the end
	Join, // go to a channel and listen to one access point there
	Associated, // it has taken us in, as number `id`
	Leave,
}

Radio_Request :: struct {
	op:             Radio_Op,
	bssid:          [6]u8,
	channel:        u8,
	dtim:           u8, // beacons
	interval:       u16, // from one beacon to the next, in units of 1024 us
	rates:          u16, // bit 0 is 1 Mbit/s, bit 11 54, in the order of 802.11b and then of 802.11g
	rates_basic:    u16, // what every member must have
	id:             u16,
	short_preamble: b8,
	short_slot:     b8,
	name_count:     u8,
	name:           [32]u8, // to ask for in a Scan, as it may hide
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

// -- serial: COM1 --

SERIAL_BYTES :: 4096

Serial :: struct #align (4096) {
	typed, typed_read:   Count, // from COM1
	put, put_read:       Count, // to it
	typed_bytes:         [SERIAL_BYTES]u8,
	put_bytes:           [SERIAL_BYTES]u8,
}

// -- host: bytes to and from whoever runs the machine --

HOST_BYTES :: 64 * 1024 // our choice, for each direction

// The counts only rise, and a byte is at its count modulo HOST_BYTES.
Host_Channel :: struct #align (4096) {
	received:      Count, // by the kernel
	received_read: Count, // by the program
	sent:          Count, // by the program
	sent_read:     Count, // by the kernel, once the device is done with them
	received_data: Host_Data,
	sent_data:     Host_Data,
}

// Aligned, so that the device gets to these bytes and no others.
Host_Data :: struct #align (4096) {
	bytes: [HOST_BYTES]u8,
}

// -- gpu: the program lists what the card is to do, and has its turn again when that is done --

GPU_COMMANDS_MOST     :: 64 // our choice, in one turn
GPU_WORDS_MOST        :: 64 * 1024 // our choice
GPU_RESOURCES_MOST    :: 1024 // our choice
GPU_RESOURCE_FIRST    :: 16 // those before it are the kernel's
GPU_SIDE_MOST         :: 8192 // our choice, pixels
GPU_BUFFER_BYTES_MOST :: 16 << 20 // our choice

Gpu_Card :: struct #align (4096) {
	turn:       Turn,
	count:      u32,
	ok:         b32, // if not, only Reset helps
	data_bytes: u64, // by the kernel: how many there are
	commands:   [GPU_COMMANDS_MOST]Gpu_Command,
	words:      Gpu_Words,
	data:       Gpu_Data,
}

Gpu_Op :: enum u32 {
	None,
	Reset, // all resources are gone, and so is what was set by words
	Create,
	Release,
	Submit, // the card gets `count` words from `at` on. It draws after this has ended, but all that follows sees it
	Put, // from `data` into a resource
	Get, // the other way, once all is drawn
}

// How the card counts them, as in Gallium, which its words are made for
Gpu_Shape :: enum u32 {
	Buffer  = 0,
	Picture = 2,
	Cube    = 4,
}

// virgl_hw.h of virglrenderer. The names have the order in memory, and those without Float are from 0 to 1.
Gpu_Format :: enum u32 {
	Bgra8            = 1,
	Bgrx8            = 2,
	Depth32          = 18,
	Depth24          = 21,
	R8               = 64,
	Rgba8            = 67,
	Rgba_Float16     = 94,
	Bgra8_Srgb       = 100,
	Rgba8_Srgb       = 104,
	Rgb_Float11      = 124,
}

// What a resource is for
Gpu_Bind :: enum u32 {
	Depth    = 0,
	Target   = 1,
	Texture  = 3,
	Vertices = 4,
	Indices  = 5,
	Uniforms = 6,
}
Gpu_Binds :: bit_set[Gpu_Bind; u32]
GPU_BINDS_ALL :: Gpu_Binds{.Depth, .Target, .Texture, .Vertices, .Indices, .Uniforms}

Gpu_Command :: struct {
	op:                   Gpu_Op,
	resource:             u32, // from GPU_RESOURCE_FIRST on, and the program chooses it
	at:                   u64, // Submit: words. Put and Get: bytes from the start of `data`
	count:                u32,
	// Create; a buffer has a width in bytes and is R8, 1 high
	shape:                Gpu_Shape,
	format:               Gpu_Format,
	binds:                Gpu_Binds,
	layers:               u32,
	levels:               u32, // of smaller copies
	samples:              u32, // of each pixel, or 0
	// Create, Put and Get
	width, height, depth: u32,
	// Put and Get: the part, and how many bytes there are from one row or layer in `data` to the next
	x, y, z, level:       u32,
	pitch, layer_pitch:   u32,
}

// Aligned, so that the card gets to these and no others.
Gpu_Words :: struct #align (4096) {
	words: [GPU_WORDS_MOST]u32,
}

Gpu_Data :: struct #align (4096) {
	first: [4096]u8, // and the rest behind it
}

// -- telemetry: what the kernel knows of the machine --

LOG_BYTES       :: 16 * 1024
THREADS_MOST    :: 256
VECTORS_MOST    :: 256
DEVICES_MOST    :: 64
DISKS_MOST      :: 16
PORTS_MOST      :: 32
PINS_MOST       :: 32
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
	tasks:       u32,
	idle_us:     u64, // of all cores together
	cpu:         [48]u8, // what its maker calls it; ends early at a 0, and is empty if it does not say
	degrees:     u32, // Celsius, in the hottest place of the processor; 0: it does not say
	batteries:   [BATTERIES_MOST]Battery_Info,
	screen:      Screen,
	screen_by:   Name, // what shows it
	card:        Card_Info,
	ports:       [PORTS_MOST]Port_Info,
	pins:        [PINS_MOST]Pin_Info,
	partitions:  [PARTITIONS_MOST]Partition_Info,
	disks:       [DISKS_MOST]Disk_Info,
	devices:     [DEVICES_MOST]Device_Info,
	threads:     [THREADS_MOST]Thread_Info,
	vectors:     [VECTORS_MOST]Vector_Info,
	log_end:     u64, // bytes of the log ever, of which `log` has the last ones
	log_count:   u32,
	log:         [LOG_BYTES]u8, // oldest first
}

BATTERIES_MOST :: 2

Battery_Info :: struct {
	state:      Battery_State,
	left, full: u32, // what is in it, and what would be, both in the same unit; full is 0 if that is not known
}

Battery_State :: enum u32 {
	None, // there is no battery, or nobody knows how to ask
	Idle,
	Charging,
	Discharging,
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
	memory: Task_Memory, // of its program; none for a thread of the kernel
}

// In pages. Memory counts for who made it: that of windows and pipes for init, and it is shared for those who use it.
Task_Memory :: struct {
	own, most: u64, // with the page tables, and what the program may have
	shared:    u64, // of others, but not of the kernel
}

Vector_Info :: struct {
	name:  Name,
	count: u64,
}

Device_Info :: struct {
	bus, slot, function:       u8,
	class, subclass, progif:   u8,
	vendor, device:            u16, // both 0: none
	driver:                    Name, // empty: nothing here drives it
}

Card_Info :: struct {
	is_there, is_linked, is_radio: b32,
	mac:                 [6]u8,
}

// Something in a USB port
Port_Info :: struct {
	kind:            Port_Kind,
	speed:           u8, // 1 full, 2 low, 3 high, 4 and more super
	controller:      u8,
	port:            u8, // of the controller; 0: none
	route:           u32, // the ports of the hubs behind it, four bits each, the first one lowest
	vendor, product: u16,
}

Port_Kind :: enum u8 {
	Unused,
	Hub,
	Disk,
	Input,
}

// A connector for sound
Pin_Info :: struct {
	codec:  u32, // its vendor and device; 0: none
	config: u32, // High Definition Audio 1.0a, 7.3.3.31
	node:   u8,
	plays:  b8, // it gets the sound
}

Disk_Info :: struct {
	name:       Name,
	block_size: u32, // 0: none
	blocks:     u64,
	is_unread:  b32, // where its partitions are could not be read, so none are known. Drivers 5.9 [doc:drivers#5]
	health:     Disk_Health,
}

// What the disk tells about itself, over its whole life. Drivers 8.9 [doc:drivers#8]
Disk_Health :: struct {
	is_known:           b32, // or else it cannot be asked
	// it did not answer any more, and is out of use until the next start. Drivers 8.6 [doc:drivers#8]
	is_lost:            b32,
	warnings:           Disk_Warnings,
	degrees:            u32, // Celsius; 0: it does not say
	spare, spare_least: u32, // percent of the blocks that stand in for bad ones, and where that is too little
	used:               u32, // percent of the wear that its maker reckons with; may be more than 100
	written:            u64, // bytes
	hours:              u64,
	power_cuts:         u64, // it lost its power without having been told
	errors:             u64, // times that it could not give back what was written
}

// NVMe Base 2.4, 5.2.13.1.3 (Critical Warning)
Disk_Warning :: enum u32 {
	Spare,
	Temperature,
	Unreliable,
	Read_Only,
	Cache,
}

Disk_Warnings :: bit_set[Disk_Warning; u32]

// The one thing about a disk that somebody should know most, the worst last.
Disk_Advice :: enum u32 {
	None,
	Temperature,
	Cache,
	Worn,
	Spare,
	Unreliable,
	Read_Only,
	Unread,
	Lost,
}

WORN_PERCENT :: 90 // our choice: so that there is time to get another one

disk_advice :: proc "contextless" (d: ^Disk_Info) -> Disk_Advice {
	h := &d.health
	switch {
	case h.is_lost:                  return .Lost
	case d.is_unread:                return .Unread
	case !h.is_known:                return .None
	case .Read_Only in h.warnings:   return .Read_Only
	case .Unreliable in h.warnings:  return .Unreliable
	case .Spare in h.warnings:       return .Spare
	case h.used >= WORN_PERCENT:     return .Worn
	case .Cache in h.warnings:       return .Cache
	case .Temperature in h.warnings: return .Temperature
	}
	return .None
}

disk_advice_text :: proc "contextless" (advice: Disk_Advice) -> string {
	switch advice {
	case .None:
	case .Temperature: return "too hot or too cold"
	case .Cache:       return "a power cut may lose what was just written"
	case .Worn:        return "nearly worn out, replace it soon"
	case .Spare:       return "few good blocks left, copy its files now"
	case .Unreliable:  return "failing, copy its files now"
	case .Read_Only:   return "takes no more writes, copy its files now"
	case .Unread:      return "its partition table cannot be read, so its volumes are missing"
	case .Lost:        return "does not answer, and is out of use until a restart"
	}
	return ""
}

// Why a partition is never written, whatever its type is. Drivers 5.6 [doc:drivers#5]
Partition_Doubt :: enum u32 {
	None,
	Backup, // only the copy of the table at the end of the disk says that it is there
	Overlap, // another one has some of the same blocks
	Mbr, // the disk was given a table of the older kind later
	No_Gpt, // the disk has only a table of the older kind, or none
}

// Why something is only read that could else be written; empty without a doubt.
partition_doubt_text :: proc "contextless" (doubt: Partition_Doubt) -> string {
	switch doubt {
	case .None:
	case .Backup:  return "the partition table is damaged"
	case .Overlap: return "it overlaps another partition"
	case .Mbr:     return "the disk has another partition table too"
	case .No_Gpt:  return "the disk has no GPT"
	}
	return ""
}

Partition_Info :: struct {
	name:       [36]u8,
	disk:       u32,
	block_size: u32, // 0: none
	first:      u64,
	blocks:     u64,
	serial:     u32, // another one means another partition
	writable:   b32, // it is of our own type, and there is no doubt
	doubt:      Partition_Doubt,
	failed:     u32, // reads and writes that the disk did not do, since it is there. Drivers 5.9 [doc:drivers#5]
}
