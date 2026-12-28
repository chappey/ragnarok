#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:strconv"
import "lib:strings"
import "lib:sys"

/*
How a program begins. init gives each one page of its own, a Start, before anything else. All that the
program may reach comes from there: it is told of each connection by a message. Services 2
*/

VERSION :: "0.9" // of the system, for whoever asks

ARGS_BYTES_MOST   :: 2048
STATUS_BYTES_MOST :: 160
MESSAGES_MOST     :: 104
TEXT_BYTES_MOST   :: PATH_BYTES_MOST + 32
MEMORY_LEAST      :: 128 << 20 // our choice: every program may have so much, if the machine has it

Start :: struct #align (4096) {
	wake:             sys.Handle, // to the program: something changed, in any memory it has a part in
	init:             sys.Handle, // from it: a request in this page, or its response to one
	font:             sys.Handle, // a TrueType file, to read. This and the next: only if it was granted
	telemetry:        sys.Handle,
	telemetry_notify: sys.Handle,
	font_bytes:       u32,
	screen:           Screen,
	clock:            Clock,
	args_count:       u32,
	args:             [ARGS_BYTES_MOST]u8, // each with a 0 behind it
	// By the program: how it went, for whoever started it
	done:             b32, // it ended by itself
	failed:           b32,
	status_count:     u32,
	status:           [STATUS_BYTES_MOST]u8,
	request:          Request,
	messages:         Messages,
	// By init, for the window manager, also later: `screen`, and, for the settings too, what those services have as their status
	net_status:       Name,
	audio_status:     Name,
	unix_start:       i64, // by the network service, for the request Clock
	// By the program, with `done`: what else it has to say than that it failed. `diff` says 1 for a difference
	code:             u32,
	desktop:          sys.Handle, // with `telemetry`: a Desktop. 0 without a screen
	// By the window manager, whose next run finds it there again if it fails
	lock:             Lock,
	memory_bytes:     u64, // by init: the most that the program may have, with its image and stack
}

// Whether the screen is locked. No other value than these is ever taken for Open, so memory that was damaged does not
// open it.
Lock :: enum u32 {
	Unknown     = 0, // as Passphrase
	Open        = 0x4F50_454E,
	Without_Key = 0x4C4F_434B, // any key opens it
	Passphrase  = 0x5041_5353, // only the one in the settings does
}

// From init. Pushed and popped only rise.
Messages :: struct {
	pushed, popped: u64,
	items:          [MESSAGES_MOST]Message,
}

Message_Kind :: enum u32 {
	None,
	Connect, // a new connection, by the number `id`
	Disconnect, // that one is over. Close its handles
	Leave, // to the window manager: a program with Power wants the machine to start again, or, with `id` 1, to be switched off, once all windows are closed
	Unread, // to the window manager: `volume` is there and cannot be read
	Ended, // the program with the number `id` that you started. `text` says why if it failed. The window manager also learns of others that failed, see init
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
	peer:       sys.Handle, // raise it for the other side
	arrived:    sys.Handle, // raised by the kernel, for hardware
	pages:      u32,
	using _:    struct #raw_union {
		volume: u32, // Files: the number of the partition
		code:   u32, // Ended: the one in its Start, and never 0 if it failed
		cells:  [2]u16, // Window, to the window manager: characters across and down that are enough. 0: as many as there are
	},
	writable:   b32, // Files. Audio, to the service: the client can set the volume of all. Net, to the service: it can do more than ask for Status
	single:     b32, // Files, to the service: `text` is one file and not a folder
	room:       b32, // Files, to the service: the client may know how much room the volume has
	restored:   b32, // to a service: the connection is older than this run of it
	overlay:    b32, // Window, to the window manager
	corner:     b32, // Window: it is in the corner of the screen, and never gets the keys
	clipboard:  b32, // Window, to the window manager: the program can use the clipboard by its own keys
	failed:     b32, // Ended
	raw:        b32, // Net, to the service: it can open connections of any kind
	listens:    b32, // the same: others can connect to it
	routed:     b32, // the same: also from beyond our link, if it asks for that. To the client as well
	tunes:      b32, // the same: it can say which wireless network this machine is in
	given:      Given, // Files, to the client
	stage:      u32, // Ended: which of the programs in a row
	name:       Name, // Ended: of the file of the program
	text_count: u32, // Files, to the service: what the client is confined to. To the client: a name. Window, to the window manager: the program's name
	text:       [TEXT_BYTES_MOST]u8,
}

// How a program that runs already came to a file
Given :: enum u32 {
	No,
	Dropped, // the user has let it go over its window
	Chosen, // the user has chosen it, as the program asked for one
}

// -- Requests to init, one at a time --

Init_Op :: enum u32 {
	None,
	Ready, // from a service that has looked at its volume: `error` says if it can serve it
	Run, // start the programs in `text`, up to STAGES_MOST. The response is `id`
	App, // from the wm: open the App `id`, with the arguments in `text`. The response is `id`
	Stop, // end the program `id` that the caller started, or, with Stop_Windows, that has window `id`
	Reboot, // with Power, and so is Halt
	Halt,
	Leave, // the same with Power, but the window manager has all windows closed first, and the user can still go back. `id` 0: Reboot, 1: Halt
	Clock, // with Clock: the machine was started at `unix_start` of the caller's Start
	Backdrop, // from the wm: put the picture in `text`, such as "0:/wallpapers/a.png", behind the windows; empty: the usual one
	Drop, // from the wm: give the files in `text`, which the program with window `id` can use, to the one with window `stages`. With Read_Only only to read. The response is how many in `id`
	Image, // with Clipboard: a picture of up to `id` bytes, to share with the window manager. It comes as an Image
	Net, // another connection to the network, for a program that has one. Up to NETS_MOST in all. The response is its `id`
	Close, // the Files, Image or Net connection `id` of the caller is not needed any more
	Update, // from a bridge, with what is in UPDATE_FOLDER. `id` 0: check it, and put it in place of the system when the machine stops. 1: do that now. 2: start again
	Remote, // with Remote: whether this machine can be driven over the network. `id` is one of those below, and the key is in `text`. The response is 1 in `id` if it can, and the key in `text` if there is one
	Font, // from anyone: the Font_Name `id`, to read. The response is a handle in `id`, and its bytes in `text_count`
	Choose, // from the wm, as Drop: what the user has chosen in window `id` for the one that asked
}

REMOTE_ASK :: 0
REMOTE_ON  :: 1 // from now on, for whoever has the key in `text`, 32 bytes. Everybody who is connected has to go
REMOTE_OFF :: 2 // and forget the key

Font_Name :: enum u32 {
	Mono, // the one that each program with a window has anyway
	Sans, // as wide as Helvetica
	Serif, // as wide as Times
	Sans_Bold,
	Serif_Bold,
}

// What the wm can open. init knows what each of them gets.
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
	Wallpapers, // to choose the picture behind the windows
	Screenshot, // saves what is on the screen
	Settings, // the one program that can change them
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
	Sample, // a document that came with the system, in `read`
	Chooser, // `files`, for a program that asks for a file
	Edit,
	Play,
	Inspect,
	Compare,
	Remind, // no window: it says when it is time for something
}

// The program that each of them is, as a name in /programs/.
@(rodata)
app_names := [App]string {
	.Terminal = "terminal", .Files = "files", .Launcher = "launcher", .Monitor = "monitor", .Doom = "doom", .Mines = "mines",
	.Tetris = "tetris", .Solitaire = "solitaire", .Chess = "chess", .Wallpapers = "launcher", .Screenshot = "screenshot",
	.Settings = "settings", .Calendar = "calendar", .Calc = "calc", .Clock = "clock", .Notes = "notes", .Glyphs = "glyphs",
	.Maps = "maps", .Storage = "storage", .Paint = "paint", .View = "view", .Record = "record", .Read = "read",
	.Browse = "browse", .Sheet = "sheet", .Guide = "guide", .Sample = "read", .Chooser = "files",
	.Edit = "edit", .Play = "play", .Inspect = "inspect", .Compare = "compare", .Remind = "remind",
}

// At the top of a volume, what runs is started from here: by the machine, by init and by the launcher. Whoever can write
// there decides what runs next.
SYSTEM_FOLDER   :: "EFI"
PROGRAMS_FOLDER :: "programs"

// Whether a path from the top of a volume is one of those, or in it.
is_started_from :: proc "contextless" (path: string) -> bool {
	rest := path
	name, _ := path_next(&rest)
	return strings.equal_fold(name, SYSTEM_FOLDER) || strings.equal_fold(name, PROGRAMS_FOLDER)
}

GPU_LINK_BYTES :: 9 << 20 // our choice. See lib:draw/gpu, which nothing here has to know

NETS_MOST   :: 12 // our choice: connections to the network for one program
STAGES_MOST :: 4 // our choice: programs in a row, each reading what the one before writes

// What the program gets besides a window and files. Whoever asks must have it too, except for
// Pipes and Read_Only.
Run_Flag :: enum u32 {
	Pipes, // no window: the caller writes the input of the first and reads the output of the last
	Net, // pages, and whatever else it takes to get them
	Tcp, // connections to any port of a host, and pages
	Audio,
	Telemetry,
	Launch, // it can start programs itself, and pass on to them what it has
	Clipboard, // it can put text there, and ask for it, while it has the keys. Services 5.9
	Wallpaper, // no window: it gets one file, and its Picture goes behind all windows
	Screen, // a picture of all that is on the screen
	Record, // it can give orders to the program that records. What that writes goes to its own folder
	Read_Only, // nothing more: it cannot change the files that it is given, even if the caller can
	Gpu, // the service that draws in 3D, if there is one. Without it nothing fails, as a program can also draw by itself
	// From init to programs of the system, and never in a Run: nobody can pass these on. Security 3.14
	Stop_Windows, // it can end the program behind any window
	Clock, // it says what time it is
	Power, // it can restart the machine and power it off
	Remote, // it says who can drive the machine over the network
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
	// Run: for each program its file, its arguments, each with a 0 behind it, and one more 0. The file is
	// a name in /programs/. Or else it, and any argument, is a file that the caller can use: FILE_MARK,
	// the number of its connection to a folder or that file, a colon, and the path from there. The
	// program gets a connection to that file, and as the argument its whole path. The same with
	// FOLDER_MARK for a folder, and with the other two for one that it can only read. Security 3.3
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

// Makes wake_wait return for this one as well.
wake_add :: proc "contextless" (event: sys.Handle) {
	if event != 0 && g_wait_count < len(g_wait) {
		g_wait[g_wait_count] = event
		g_wait_count += 1
	}
}

// Returns when anything may have changed, or at the deadline. Look at everything after it.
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

message_pop :: proc "contextless" () -> (m: ^Message, ok: bool) {
	q := &g_start.messages
	@(static) copy_of: Message // init may already write the next one there
	at := q.popped
	if at == intrinsics.atomic_load(&q.pushed) {
		return
	}
	copy_of = q.items[at % MESSAGES_MOST]
	intrinsics.atomic_store(&q.popped, at + 1)
	return &copy_of, true
}

// Maps what a message brought. Nil if there is no room.
connect :: proc "contextless" ($T: typeid, m: ^Message, rights := sys.Rights{.Read, .Write}) -> ^T {
	at, _ := sys.region_map(m.region, rights)
	return (^T)(at)
}

// Lets go of what a message brought, where there is no room for it.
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

// The most that this program may have, for whoever shares it out: never less than MEMORY_LEAST, which they are built for.
memory_most :: proc "contextless" () -> int {
	if g_start.memory_bytes < MEMORY_LEAST {
		exit("This program was given too little memory")
	}
	return int(g_start.memory_bytes)
}

// Whole pages of zeroes, or the end of the program. Each call takes one of the 64 mappings a task can have.
memory_new :: proc "contextless" (bytes: int) -> [^]u8 {
	at, error := memory_try(bytes)
	if error != .None {
		exit("Too many memory mappings" if error == .Full else "Not enough memory")
	}
	return at
}

// The same, for whoever can go on without it.
memory_try :: proc "contextless" (bytes: int) -> (at: [^]u8, error: sys.Error) {
	r := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES) or_return
	mapped: rawptr
	mapped, error = sys.region_map(r, {.Read, .Write})
	sys.handle_close(r) // the mapping keeps it
	return ([^]u8)(mapped), error
}

// Gives back all that one memory_new returned, for the same number of bytes. Nothing may point there any more.
memory_free :: proc "contextless" (at: [^]u8, bytes: int) {
	sys.region_unmap(at, u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
}

// Pixels of our own that can become more, which loses what was there.
Buffer :: struct {
	pixels: [^]u32,
	pages:  u64,
}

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

// The same, for whoever can go on without it. It keeps the old pixels until it has the new ones, and if it gets none.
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

// The font, if it was granted.
font_map :: proc "contextless" () -> []u8 {
	at, error := sys.region_map(g_start.font, {.Read})
	return ([^]u8)(at)[:g_start.font_bytes] if error == .None else nil
}

// Any font of the system, for programs that need more than that one or have no window. Each call takes a
// mapping, so keep what it returns. Nil if the font is not there.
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

// What the window manager counts, for whoever has the telemetry. Nil without a screen.
desktop_map :: proc "contextless" (rights := sys.Rights{.Read}) -> ^Desktop {
	at, _ := sys.region_map(g_start.desktop, rights)
	return (^Desktop)(at)
}

// Has all of it made new, which is soon.
telemetry_request :: proc "contextless" () {
	sys.event_raise(g_start.telemetry_notify)
}

// Has all of it made new, and waits for that a moment.
telemetry_refresh :: proc "contextless" (t: ^Telemetry) {
	before, end := intrinsics.atomic_load(&t.version), now_us() + 1_000_000
	woken := false
	defer if woken {
		sys.event_raise(g_start.wake) // whatever else that was for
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
	sys.event_raise(g_start.wake) // whatever else that was for
	return g_start.request.error
}

// The same for whoever cannot wait: the request is on its way until request_busy says no.
request_begin :: proc "contextless" (op: Init_Op) {
	g_start.request.op = op
	intrinsics.atomic_store(&g_start.request.turn, .Requested)
	sys.event_raise(g_start.init)
}

request_busy :: proc "contextless" () -> bool {
	turn := intrinsics.atomic_load(&g_start.request.turn)
	return turn == .Requested || turn == .Handled
}

// Gives up a request that waits for a disk, so that another can go first. False if init is at it, or done with it.
request_cancel :: proc "contextless" () -> bool {
	_, waited := intrinsics.atomic_compare_exchange_strong(&g_start.request.turn, Turn.Requested, Turn.Idle)
	return waited
}

// Puts the programs of a Run together: a file, its arguments, then run_end; and so on.
run_begin :: proc "contextless" (flags: Run_Flags) {
	r := &g_start.request
	r.flags, r.stages, r.text_count = flags, 0, 0
}

// Adds a word. False if there is no room, or if it could be taken for something else: an empty one ends a
// program, a 0 ends a word, and a mark in front gives a file away.
run_add :: proc "contextless" (parts: ..string) -> bool {
	return len(parts) > 0 && parts[0] != "" && parts[0][0] > FOLDER_READ_MARK && run_put(..parts)
}

// Adds a file, or a folder, that this program can use itself: a path below what it was given. The program
// that starts can use it too, or is loaded from it if this is the first word.
run_give :: proc "contextless" (f: ^Files, path: string, folder := false, read_only := false) -> bool {
	number: [20]u8
	mark := ("\x04" if folder else "\x03") if read_only else ("\x02" if folder else "\x01")
	return run_put(mark, strconv.format_u64(&number, u64(f.id)), ":", path)
}
#assert(FILE_MARK == 1 && FOLDER_MARK == 2 && FILE_READ_MARK == 3 && FOLDER_READ_MARK == 4)

// The same for a folder at the top of a whole volume, which is made if it is not there.
run_give_made :: proc "contextless" (f: ^Files, folder: string) -> bool {
	fs_call(f, .Make_Directory, folder) // if that fails, so does the use of it
	return run_give(f, folder, folder = true)
}

@(private)
run_put :: proc "contextless" (parts: ..string) -> bool {
	r := &g_start.request
	bytes := 2
	for part in parts {
		bytes += len(part)
		if has(part, 0) {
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

// Why a program did not start, to go behind its name and "could not open: ". The words of fs_error_text are about files.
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

// Leaves a word for whoever started the program.
status_set :: proc "contextless" (parts: ..string) {
	s := g_start
	s.status_count = 0
	for part in parts {
		s.status_count += u32(copy(s.status[s.status_count:], part))
	}
	sys.event_raise(s.init) // it shows those of the services
}

// Ends the program. With parts to say, the program has failed.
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
