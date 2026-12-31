#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:strconv"
import "lib:strings"
import "lib:sys"

/*
How a program starts. init maps a Start into each program, which holds its arguments, its handles, and a queue of
messages. Every connection to a service arrives as such a message. Services 2
*/
// [doc:services/02#2]

VERSION :: "0.9" // of the system, for whoever asks

ARGS_BYTES_MOST   :: 2048
STATUS_BYTES_MOST :: 160
MESSAGES_MOST     :: 104
TEXT_BYTES_MOST   :: PATH_BYTES_MOST + 32
MEMORY_LEAST      :: 128 << 20 // our choice: the lowest memory limit that init gives a program

Start :: struct #align (4096) {
	wake:             sys.Handle, // raised for the program when anything changed in memory that it shares
	init:             sys.Handle, // raised by the program: `request` or its status changed
	font:             sys.Handle, // a TrueType file, to read. This and the next two: 0 unless granted
	telemetry:        sys.Handle,
	telemetry_notify: sys.Handle,
	font_bytes:       u32,
	screen:           Screen,
	clock:            Clock,
	args_count:       u32,
	args:             [ARGS_BYTES_MOST]u8, // each ends with a 0
	// By the program: its result, for whoever started it
	done:             b32, // it exited, and did not crash
	failed:           b32,
	status_count:     u32,
	status:           [STATUS_BYTES_MOST]u8,
	request:          Request,
	messages:         Messages,
	// By init, kept up to date: the status texts of two services, for the window manager and `settings`. It also updates
	// `screen` for the window manager
	net_status:       Name,
	audio_status:     Name,
	unix_start:       i64, // by the network service, for the request Clock
	code:             u32, // by the program, with `done`: its exit code. `diff` returns 1 for a difference
	desktop:          sys.Handle, // a Desktop, granted with `telemetry`. 0 without a screen
	lock:             Lock, // by the window manager. Kept here so that the lock survives its crash
	memory_bytes:     u64, // by init: the program's memory limit, which includes its image and stack
}

// Whether the screen is locked. Only the exact value of Open unlocks it, so damaged memory cannot.
Lock :: enum u32 {
	Unknown     = 0, // treated as Passphrase
	Open        = 0x4F50_454E,
	Without_Key = 0x4C4F_434B, // any key unlocks
	Passphrase  = 0x5041_5353, // the passphrase in the settings unlocks
}

// A ring that init writes and the program reads. Both counts only rise.
Messages :: struct {
	pushed, popped: u64,
	items:          [MESSAGES_MOST]Message,
}

Message_Kind :: enum u32 {
	None,
	Connect, // the new connection `id`
	Disconnect, // the connection `id` has ended: close its handles
	Leave, // to the window manager: close all windows, then reboot, or with `id` 1 power off. From a program with Power
	Unread, // to the window manager: `volume` exists but cannot be read
	Ended, // the program `id` that this one started. `text` says why it failed. The window manager gets those of others too, see init
}

Service :: enum u32 {
	None,
	Block, // a Block_Channel. `arrived` is the kernel's response
	Files, // a Fs_Channel
	Net, // a Net_Channel
	Audio, // an Audio_Stream
	Window, // a Window
	Input, // a Pipe to read
	Output, // a Pipe to write
	Serial, // COM1
	Card, // a Net_Card
	Keyboard, // an Input
	Display, // a Display
	Pixels, // of the screen
	Speaker, // an Audio_Ring
	Wallpaper, // a Picture, by the client
	Screenshot, // a Picture, by the window manager
	Host, // a Host_Channel. `arrived` is raised by the kernel
	Desktop, // a Remote
	Tap, // an Audio_Tap, only to read
	Capture, // a Capture, by the window manager
	Recorder, // a Recorder, by the same
	Image, // a Picture of 0xAARRGGBB for the clipboard or from it. To the window manager `code` is the window
	Agenda, // an Agenda, by the window manager
	Renderer, // a Gpu_Card
	Gpu, // a Channel of lib:draw/gpu, of GPU_LINK_BYTES
}

Message :: struct {
	kind:       Message_Kind,
	service:    Service,
	id:         u32,
	region:     sys.Handle,
	peer:       sys.Handle, // wakes the other side
	arrived:    sys.Handle, // raised by the kernel, for hardware
	pages:      u32,
	using _:    struct #raw_union {
		volume: u32, // Files: the number of the partition
		code:   u32, // Ended: Start.code, and never 0 if the program failed
		cells:  [2]u16, // Window, to the window manager: the columns and rows that the program needs. 0: no limit
	},
	writable:   b32, // Files. Audio, to the service: the client may set the master volume. Net, to the service: it may do more than Status
	single:     b32, // Files, to the service: `text` is one file, not a folder
	room:       b32, // Files, to the service: the client may use Room
	restored:   b32, // to a service: the connection existed before the service crashed and was restarted
	overlay:    b32, // Window, to the window manager
	corner:     b32, // Window: it is in the corner of the screen and never has the keyboard focus
	clipboard:  b32, // Window, to the window manager: the program may use the clipboard by itself
	failed:     b32, // Ended
	raw:        b32, // Net, to the service: the client may open TCP connections
	listens:    b32, // Net, to the service: it may listen for connections
	routed:     b32, // Net, to the service and the client: it may also listen for hosts beyond the local link
	tunes:      b32, // Net, to the service: it may choose the wireless network
	given:      Given, // Files, to the client
	stage:      u32, // Ended: the program's place in its pipeline
	name:       Name, // Ended: the program's file name
	text_count: u32,
	text:       [TEXT_BYTES_MOST]u8, // Files, to the service: the client's root. Files, to the client: a name. Window, to the window manager: the program's name
}

// How a running program was given a file
Given :: enum u32 {
	No,
	Dropped, // the user dropped it on the window
	Chosen, // the user picked it in the file chooser
}

// -- Requests to init, one at a time --

Init_Op :: enum u32 {
	None,
	Ready, // from a file system service that has examined its volume: `error` says whether it can serve it
	Run, // starts the pipeline in `text`, of up to STAGES_MOST programs. Returns its `id`
	App, // from the window manager: starts the App `id` with the arguments in `text`. Returns its `id`
	Stop, // ends the program `id` that the caller started. With Stop_Windows: the one that has window `id`
	Reboot, // needs Power
	Halt, // needs Power
	Leave, // needs Power. As Reboot, or with `id` 1 as Halt, but the window manager closes all windows first, and the user can cancel
	Clock, // needs Clock: sets the time to `unix_start` in the caller's Start
	Backdrop, // from the window manager: shows the picture at `text`, such as "0:/wallpapers/a.png", behind the windows. Empty: the default
	Drop, // from the window manager: gives the files in `text`, from the program of window `id`, to that of window `stages`. Returns their number in `id`
	Image, // needs Clipboard: shares a picture of up to `id` bytes with the window manager. It arrives as an Image message
	Net, // opens another network connection for a program that has one, up to NETS_MOST in all. Returns its `id`
	Close, // the caller is done with its Files, Image or Net connection `id`
	Update, // from a bridge, for the files in UPDATE_FOLDER. `id` 0: check them, and install them at shutdown. 1: install them now. 2: reboot
	Remote, // needs Remote: control of this machine over the network. `id` is a REMOTE constant. Returns 1 in `id` if it is on, and its key in `text` if there is one
	Font, // maps the Font_Name `id` for anyone. Returns a handle in `id` and the size in `text_count`
	Choose, // from the window manager: as Drop, for files that the user picked in the chooser, window `id`
}

REMOTE_ASK :: 0
REMOTE_ON  :: 1 // allow it, with the key of 32 bytes in `text`. Ends all present connections
REMOTE_OFF :: 2 // forbid it and delete the key

Font_Name :: enum u32 {
	Mono, // the one in Start.font
	Sans, // has the widths of Helvetica
	Serif, // has the widths of Times
	Sans_Bold,
	Serif_Bold,
}

// The programs that the window manager can start. init decides what each of them is granted.
App :: enum u32 {
	Terminal,
	Files,
	Launcher,
	Monitor,
	Doom,
	Mines,
	Tetris,
	Solitaire,
	Chess,
	Wallpapers, // `launcher`, as the picker for the wallpaper
	Screenshot,
	Settings, // the only program that can change them
	Calendar,
	Calc,
	Clock,
	Notes,
	Glyphs,
	Maps,
	Storage,
	Paint,
	Sheet,
	View,
	Record,
	Read,
	Browse,
	Guide,
	Sample, // `read`, with SAMPLE_FILE
	Chooser, // `files`, as the file chooser for another program
	Edit,
	Play,
	Inspect,
	Compare,
	Remind, // without a window: tells of alarms and events
}

// The file of each App in PROGRAMS_FOLDER, without its extension
@(rodata)
app_names := [App]string {
	.Terminal = "terminal", .Files = "files", .Launcher = "launcher", .Monitor = "monitor", .Doom = "doom", .Mines = "mines",
	.Tetris = "tetris", .Solitaire = "solitaire", .Chess = "chess", .Wallpapers = "launcher", .Screenshot = "screenshot",
	.Settings = "settings", .Calendar = "calendar", .Calc = "calc", .Clock = "clock", .Notes = "notes", .Glyphs = "glyphs",
	.Maps = "maps", .Storage = "storage", .Paint = "paint", .View = "view", .Record = "record", .Read = "read",
	.Browse = "browse", .Sheet = "sheet", .Guide = "guide", .Sample = "read", .Chooser = "files",
	.Edit = "edit", .Play = "play", .Inspect = "inspect", .Compare = "compare", .Remind = "remind",
}

// The folders in the root of a volume that hold executable code. Write access to them decides what runs next.
SYSTEM_FOLDER   :: "EFI" // read by the firmware
PROGRAMS_FOLDER :: "programs" // read by init and the launcher

// Whether a path from the root of a volume is one of these folders or inside it
is_started_from :: proc "contextless" (path: string) -> bool {
	rest := path
	name, _ := path_next(&rest)
	return strings.equal_fold(name, SYSTEM_FOLDER) || strings.equal_fold(name, PROGRAMS_FOLDER)
}

GPU_LINK_BYTES :: 9 << 20 // our choice: the size of the Channel in lib:draw/gpu, which this package cannot import

NETS_MOST   :: 12 // our choice: network connections of one program
STAGES_MOST :: 4 // our choice: programs in one pipeline

// What a program is granted besides a window and files. The caller of Run must have a grant itself to pass it on, except
// for Pipes and Read_Only.
Run_Flag :: enum u32 {
	Pipes, // no window: the caller writes the input of the first program and reads the output of the last
	Net, // HTTP and WebSockets
	Tcp, // as Net, and TCP to any port of a host
	Audio,
	Telemetry,
	Launch, // it may start programs, and pass on its own grants
	Clipboard, // it may read and write the clipboard while it has the keyboard focus. Services 5.9 [doc:services/05#5]
	Wallpaper, // no window: it gets one file, and draws the Picture behind all windows
	Screen, // it may take screenshots
	Record, // it may control `record`, which writes to a folder of its own
	Read_Only, // a restriction: it cannot change the files it is given, even if the caller can
	Gpu, // the service for 3D, if the machine has one. Programs draw in software without it
	// Only from init to programs of the system. A Run with one of these is refused. Security 3.14 [doc:security#3]
	Stop_Windows, // it may end the program of any window
	Clock, // it may set the time
	Power, // it may reboot and power off
	Remote, // it may decide who controls the machine over the network
}
Run_Flags :: bit_set[Run_Flag; u32]

Request :: struct {
	turn:       Turn,
	op:         Init_Op,
	id:         u32,
	flags:      Run_Flags,
	stages:     u32,
	error:      Fs_Error, // the response
	text_count: u32,
	// Run: for each program its file and its arguments, each ending with a 0, then one more 0. A file is a name in
	// PROGRAMS_FOLDER. Instead of a name or an argument, the caller can pass on a file of its own: FILE_MARK, the id of its
	// Files connection in decimal, a colon, and the path below that. The program then gets a connection to that file, and
	// its full path as the argument. FOLDER_MARK passes a folder, and the READ marks grant only reading. Security 3.3
	// [doc:security#3]
	text:       [ARGS_BYTES_MOST]u8,
}

FILE_MARK        :: 1
FOLDER_MARK      :: 2
FILE_READ_MARK   :: 3
FOLDER_READ_MARK :: 4

g_start: ^Start
@(private)
g_wait: [8]sys.Handle // the program's own event first
@(private)
g_wait_count: int

// The first thing in every program_main.
start_open :: proc "contextless" (argument: ^Start) {
	g_start = argument
	g_wait[0], g_wait_count = argument.wake, 1
}

// Adds an event that wake_wait returns for.
wake_add :: proc "contextless" (event: sys.Handle) {
	if event != 0 && g_wait_count < len(g_wait) {
		g_wait[g_wait_count] = event
		g_wait_count += 1
	}
}

// Sleeps until an event or the deadline. It does not say which event came, so check every channel afterwards.
wake_wait :: proc "contextless" (deadline_us: u64 = 0) {
	sys.event_wait_any(g_wait[:g_wait_count], deadline_us)
}

// Microseconds of the kernel's clock
now_us :: proc "contextless" () -> u64 {
	cycles, khz := u64(intrinsics.read_cycle_counter()) - g_start.clock.start, g_start.clock.khz
	return cycles / khz * 1000 + cycles % khz * 1000 / khz // as the kernel does
}

// Seconds since 1970, UTC
now_unix :: proc "contextless" () -> i64 {
	return intrinsics.atomic_load(&g_start.clock.unix_start) + i64(now_us() / 1_000_000)
}

// Takes the next message from init. `m` is valid until the next call.
message_pop :: proc "contextless" () -> (m: ^Message, ok: bool) {
	q := &g_start.messages
	@(static) copy_of: Message // init can reuse the slot as soon as `popped` rises
	at := q.popped
	if at == intrinsics.atomic_load(&q.pushed) {
		return
	}
	copy_of = q.items[at % MESSAGES_MOST]
	intrinsics.atomic_store(&q.popped, at + 1)
	return &copy_of, true
}

// Maps the region of a Connect message. Nil if there is no memory or no mapping left.
connect :: proc "contextless" ($T: typeid, m: ^Message, rights := sys.Rights{.Read, .Write}) -> ^T {
	at, _ := sys.region_map(m.region, rights)
	return (^T)(at)
}

// Closes the handles of a Connect message that the program cannot take.
connection_drop :: proc "contextless" (m: ^Message) {
	sys.handle_close(m.region)
	sys.handle_close(m.peer)
}

// Ends a connection: unmaps what connect returned, and closes both handles.
connection_close :: proc "contextless" (at: rawptr, pages: u64, region, peer: sys.Handle) {
	sys.region_unmap(at, pages)
	sys.handle_close(region)
	sys.handle_close(peer)
}

// The program's memory limit in bytes, for sizing its caches. At least MEMORY_LEAST, or the program ends here.
memory_most :: proc "contextless" () -> int {
	if g_start.memory_bytes < MEMORY_LEAST {
		exit("This program was given too little memory")
	}
	return int(g_start.memory_bytes)
}

// Allocates zeroed pages. Ends the program if there are none. Each call takes one of the 64 mappings of a task.
memory_new :: proc "contextless" (bytes: int) -> [^]u8 {
	at, error := memory_try(bytes)
	if error != .None {
		exit("Too many memory mappings" if error == .Full else "Not enough memory")
	}
	return at
}

// As memory_new, but returns the error.
memory_try :: proc "contextless" (bytes: int) -> (at: [^]u8, error: sys.Error) {
	r := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES) or_return
	mapped: rawptr
	mapped, error = sys.region_map(r, {.Read, .Write})
	sys.handle_close(r) // the mapping keeps it
	return ([^]u8)(mapped), error
}

// Frees what one memory_new or memory_try returned. `bytes` must be the same.
memory_free :: proc "contextless" (at: [^]u8, bytes: int) {
	sys.region_unmap(at, u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
}

// A pixel buffer that can grow, but does not keep its contents then.
Buffer :: struct {
	pixels: [^]u32,
	pages:  u64,
}

// Makes room for `count` pixels, or ends the program. Frees the old pixels first, so both need not fit into memory.
buffer_fit :: proc "contextless" (b: ^Buffer, count: int) {
	pages := u64(count * size_of(u32) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
	if pages <= b.pages {
		return
	}
	if b.pages != 0 {
		sys.region_unmap(b.pixels, b.pages)
	}
	b.pixels, b.pages = ([^]u32)(memory_new(int(pages) * sys.PAGE_BYTES)), pages
}

// As buffer_fit, but returns false without memory, and then keeps the old pixels.
buffer_try :: proc "contextless" (b: ^Buffer, count: int) -> bool {
	more: Buffer
	more.pages = u64(count * size_of(u32) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
	if more.pages <= b.pages {
		return true
	}
	at, error := memory_try(int(more.pages) * sys.PAGE_BYTES)
	if error != .None {
		return false
	}
	if b.pages != 0 {
		sys.region_unmap(b.pixels, b.pages)
	}
	more.pixels = ([^]u32)(at)
	b^ = more
	return true
}

// Maps Start.font. Nil if it was not granted.
font_map :: proc "contextless" () -> []u8 {
	at, error := sys.region_map(g_start.font, {.Read})
	return ([^]u8)(at)[:g_start.font_bytes] if error == .None else nil
}

// Maps any font of the system, also for programs without a window. Each call takes a mapping, so keep the result. Nil if
// the font is missing.
font_request :: proc "contextless" (name: Font_Name) -> []u8 {
	g_start.request.id = u32(name)
	if request(.Font) != .None {
		return nil
	}
	font, bytes := sys.Handle(g_start.request.id), int(g_start.request.text_count)
	at, error := sys.region_map(font, {.Read})
	sys.handle_close(font) // the mapping keeps it
	return ([^]u8)(at)[:bytes] if error == .None else nil
}

telemetry_map :: proc "contextless" () -> ^Telemetry {
	at, _ := sys.region_map(g_start.telemetry, {.Read})
	return (^Telemetry)(at)
}

// Maps the window manager's statistics, granted with the telemetry. Nil without a screen.
desktop_map :: proc "contextless" (rights := sys.Rights{.Read}) -> ^Desktop {
	at, _ := sys.region_map(g_start.desktop, rights)
	return (^Desktop)(at)
}

// Asks the kernel to update the telemetry, without waiting.
telemetry_request :: proc "contextless" () {
	sys.event_raise(g_start.telemetry_notify)
}

// Asks for an update and waits for it, for at most a second.
telemetry_refresh :: proc "contextless" (t: ^Telemetry) {
	before, end := intrinsics.atomic_load(&t.version), now_us() + 1_000_000
	woken := false
	defer if woken {
		sys.event_raise(g_start.wake) // the event was meant for the main loop
	}
	telemetry_request()
	for now_us() < end {
		if now := intrinsics.atomic_load(&t.version); now & 1 == 0 && now > before {
			return
		}
		woken |= sys.event_wait(g_start.wake, now_us() + 1000) == .None
	}
}

// The next argument. Start with `at` 0.
arg_next :: proc "contextless" (at: ^int) -> (arg: string, ok: bool) {
	return word_next(g_start.args[:min(g_start.args_count, ARGS_BYTES_MOST)], at)
}

// The bytes up to the next 0.
word_next :: proc "contextless" (bytes: []u8, at: ^int) -> (word: string, ok: bool) {
	if at^ >= len(bytes) {
		return
	}
	end := at^
	for end < len(bytes) && bytes[end] != 0 {
		end += 1
	}
	word = string(bytes[at^:end])
	at^ = end + 1
	return word, true
}

// Sends a request to init, and returns once it has responded.
request :: proc "contextless" (op: Init_Op) -> Fs_Error {
	request_begin(op)
	for request_busy() {
		sys.event_wait(g_start.wake)
	}
	sys.event_raise(g_start.wake) // the wait may have consumed an event meant for the main loop
	return g_start.request.error
}

// Sends a request without waiting. The response is there once request_busy returns false.
request_begin :: proc "contextless" (op: Init_Op) {
	g_start.request.op = op
	intrinsics.atomic_store(&g_start.request.turn, .Requested)
	sys.event_raise(g_start.init)
}

request_busy :: proc "contextless" () -> bool {
	turn := intrinsics.atomic_load(&g_start.request.turn)
	return turn == .Requested || turn == .Handled
}

// Withdraws a request that init has not begun, as when it waits for a disk. False if init is handling it or has responded.
request_cancel :: proc "contextless" () -> bool {
	_, waited := intrinsics.atomic_compare_exchange_strong(&g_start.request.turn, Turn.Requested, Turn.Idle)
	return waited
}

// Begins the text of a Run. For each program, add its file and its arguments, then call run_end.
run_begin :: proc "contextless" (flags: Run_Flags) {
	r := &g_start.request
	r.flags, r.stages, r.text_count = flags, 0, 0
}

// Adds one word, joined from `parts`. False if there is no room, or if init would misread it: an empty word ends a
// program, a 0 ends a word, and a word that starts with a mark grants a file.
run_add :: proc "contextless" (parts: ..string) -> bool {
	return len(parts) > 0 && parts[0] != "" && parts[0][0] > FOLDER_READ_MARK && run_put(..parts)
}

// Adds a file or folder of this program, as a path below the connection `f`, and grants it to the new program. As the
// first word, it is the file that the program is loaded from.
run_give :: proc "contextless" (f: ^Files, path: string, folder := false, read_only := false) -> bool {
	number: [20]u8
	mark := ("\x04" if folder else "\x03") if read_only else ("\x02" if folder else "\x01")
	return run_put(mark, strconv.format_u64(&number, u64(f.id)), ":", path)
}
#assert(FILE_MARK == 1 && FOLDER_MARK == 2 && FILE_READ_MARK == 3 && FOLDER_READ_MARK == 4)

// As run_give, for a folder in the root of a volume. Makes the folder if it is missing.
run_give_made :: proc "contextless" (f: ^Files, folder: string) -> bool {
	fs_call(f, .Make_Directory, folder) // ignored: it may exist, and any other error shows when the folder is used
	return run_give(f, folder, folder = true)
}

@(private)
run_put :: proc "contextless" (parts: ..string) -> bool {
	r := &g_start.request
	bytes := 2
	for part in parts {
		bytes += len(part)
		if strings.contains_byte(part, 0) {
			return false
		}
	}
	if int(r.text_count) + bytes + STAGES_MOST > len(r.text) {
		return false
	}
	for part in parts {
		r.text_count += u32(copy(r.text[r.text_count:], part))
	}
	r.text[r.text_count] = 0
	r.text_count += 1
	return true
}

run_end :: proc "contextless" () {
	r := &g_start.request
	r.text[r.text_count] = 0
	r.text_count += 1
	r.stages += 1
}

// Why a program did not start, as the end of a sentence like "clock could not open: ". fs_error_text is about files.
start_error_text :: proc "contextless" (error: Fs_Error) -> string {
	#partial switch error {
	case .None:      return ""
	case .No_Memory: return "not enough memory"
	case .Full:      return "too many programs are open"
	case .Not_Found: return "its file is missing"
	case .Broken:    return "its file is damaged, or no program"
	case .Refused:   return "that is not allowed"
	case .No_Volume: return "no disk can be written"
	}
	return "it was not possible"
}

// Sets the status text of the program, which its starter gets when it ends.
status_set :: proc "contextless" (parts: ..string) {
	s := g_start
	s.status_count = 0
	for part in parts {
		s.status_count += u32(copy(s.status[s.status_count:], part))
	}
	sys.event_raise(s.init) // init passes on the status of running services
}

// Ends the program. With `parts`, it counts as failed, and they become its status text.
exit :: proc "contextless" (parts: ..string) -> ! {
	if len(parts) > 0 {
		status_set(..parts)
		g_start.failed = true
	}
	g_start.done = true
	sys.task_exit()
}

name_text :: proc "contextless" (name: ^Name) -> string {
	count := 0
	for count < len(name) && name[count] != 0 {
		count += 1
	}
	return string(name[:count])
}
