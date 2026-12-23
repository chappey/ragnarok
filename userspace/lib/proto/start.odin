#+vet !unused-procedures
package proto

import "base:intrinsics"
import "lib:sys"

/*
How a program begins. init gives each one page of its own, a Start, before anything else. All that the
program may reach comes from there: it is told of each connection by a message. Services 2
*/

VERSION :: "0.9" // of the system, for whoever asks

ARGS_BYTES_MOST   :: 2048
STATUS_BYTES_MOST :: 160
MESSAGES_MOST     :: 32
TEXT_BYTES_MOST   :: PATH_BYTES_MOST + 32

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
	// By init, for the window manager, also later: `screen`, and what those services have as their status
	net_status:       Name,
	audio_status:     Name,
	unix_start:       i64, // by the network service, for the request Clock
	// By the program, with `done`: what else it has to say than that it failed. `diff` says 1 for a difference
	code:             u32,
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
	Ended, // the program with the number `id` that you started. `text` says why if it failed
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
	Desktop, // a Desktop, by the window manager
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
	},
	writable:   b32, // Files. Audio, to the service: the client can set the volume of all
	single:     b32, // Files, to the service: `text` is one file and not a folder
	restored:   b32, // to a service: the connection is older than this run of it
	overlay:    b32, // Window, to the window manager
	clipboard:  b32, // the same: the program can use the clipboard by its own keys
	failed:     b32, // Ended
	stage:      u32, // Ended: which of the programs in a row
	text_count: u32, // Files, to the service: what the client is confined to. To the client: a name
	text:       [TEXT_BYTES_MOST]u8,
}

// -- Requests to init, one at a time --

Init_Op :: enum u32 {
	None,
	Ready, // from a service that has looked at its volume: `error` says if it can serve it
	Run, // start the programs in `text`, up to STAGES_MOST. The response is `id`
	App, // from the wm: open the App `id`, with the arguments in `text`. The response is `id`
	Stop, // end the program `id` that the caller started, or, from the wm or bridge, that has window `id`
	Reboot,
	Halt,
	Clock, // from the network service: the machine was started at `unix_start` of its Start
}

// What the wm can open. init knows what each of them gets.
App :: enum u32 {
	Terminal,
	Files,
	Launcher,
	Sysmon,
	Wallpapers, // to choose the picture behind the windows
	Screenshot, // saves what is on the screen
}

STAGES_MOST :: 4 // our choice: programs in a row, each reading what the one before writes

// What the program gets besides a window and files. Whoever asks must have it too, except for
// Pipes and Read_Only.
Run_Flag :: enum u32 {
	Pipes, // no window: the caller writes the input of the first and reads the output of the last
	Net,
	Audio,
	Telemetry,
	Launch, // it can start programs itself, and pass on to them what it has
	Clipboard, // it can put text there, and ask for it, by a key that the user presses in its window
	Wallpaper, // no window: it gets one file, and its Picture goes behind all windows
	Screen, // a picture of all that is on the screen
	Read_Only, // nothing more: it cannot change the files that it is given, even if the caller can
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
	// a name in /PROGRAMS/. Or else it, and any argument, is a file that the caller can use: FILE_MARK,
	// the number of its connection to a folder or that file, a colon, and the path from there. The
	// program gets a connection to that file, and as the argument its whole path. The same with
	// FOLDER_MARK for a folder. Security 3.3
	text:       [ARGS_BYTES_MOST]u8,
}

FILE_MARK   :: 1
FOLDER_MARK :: 2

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
	return (u64(intrinsics.read_cycle_counter()) - g_start.clock.start) * 1000 / g_start.clock.khz
}

// Seconds since 1970, UTC
now_unix :: proc "contextless" () -> i64 {
	return intrinsics.atomic_load(&g_start.clock.unix_start) + i64(now_us() / 1_000_000)
}

// Year, month, day, hour, minute and second
date :: proc "contextless" (unix: i64) -> (d: [6]u32) {
	leap :: proc "contextless" (year: i64) -> i64 {
		return 1 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) else 0
	}
	days, rest := unix / 86400, unix % 86400
	year := i64(1970)
	for days >= 365 + leap(year) {
		days -= 365 + leap(year)
		year += 1
	}
	@(static, rodata) lengths := [12]i64{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	month := 0
	for ; month < 11; month += 1 {
		length := lengths[month] + (leap(year) if month == 1 else 0)
		if days < length {
			break
		}
		days -= length
	}
	return {u32(year), u32(month) + 1, u32(days) + 1, u32(rest / 3600), u32(rest / 60 % 60), u32(rest % 60)}
}

// Seconds since 1970 from a time as FAT and exFAT have it on the disk, the date in the upper half; 0 if
// there is no such time. It does not know its zone.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
// Microsoft FAT 1.03, "Date and Time Formats"
date_packed :: proc "contextless" (packed: u32) -> i64 {
	t := i64(packed)
	year, month, day := t >> 25, t >> 21 & 15, t >> 16 & 31 // the year from 1980 on
	hour, minute, second := t >> 11 & 31, t >> 5 & 63, (t & 31) * 2
	if month < 1 || month > 12 || day < 1 || hour > 23 || minute > 59 || second > 59 {
		return 0
	}
	@(static, rodata) before := [12]i64{0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334}
	EPOCH :: 3652 // days from 1970 to 1980
	days := EPOCH + year * 365 + (year + 3) / 4 + before[month - 1] + day - 1
	days -= 1 if year > 2100 - 1980 else 0 // which has no 29th of February
	days += 1 if month > 2 && year % 4 == 0 && year != 2100 - 1980 else 0
	unix := days * 86400 + hour * 3600 + minute * 60 + second
	return unix if date(unix)[2] == u32(day) else 0 // such as the 31st of April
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

// Whole pages of zeroes, or the end of the program.
memory_new :: proc "contextless" (bytes: int) -> [^]u8 {
	r, error := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	at: rawptr
	if error == .None {
		at, error = sys.region_map(r, {.Read, .Write})
	}
	if error != .None {
		exit("Not enough memory")
	}
	sys.handle_close(r) // the mapping keeps it
	return ([^]u8)(at)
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

// The font, if it was granted.
font_map :: proc "contextless" () -> []u8 {
	at, error := sys.region_map(g_start.font, {.Read})
	return ([^]u8)(at)[:g_start.font_bytes] if error == .None else nil
}

telemetry_map :: proc "contextless" () -> ^Telemetry {
	at, _ := sys.region_map(g_start.telemetry, {.Read})
	return (^Telemetry)(at)
}

// Has all of it made new, which is soon.
telemetry_request :: proc "contextless" () {
	sys.event_raise(g_start.telemetry_notify)
}

// Has all of it made new, and waits for that a moment.
telemetry_refresh :: proc "contextless" (t: ^Telemetry) {
	before, end := intrinsics.atomic_load(&t.version), now_us() + 1_000_000
	telemetry_request()
	for now_us() < end {
		if now := intrinsics.atomic_load(&t.version); now & 1 == 0 && now > before {
			return
		}
		sys.event_wait(g_start.wake, now_us() + 1000)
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
	return intrinsics.atomic_load(&g_start.request.turn) == .Requested
}

// Puts the programs of a Run together: a file, its arguments, then run_end; and so on.
run_begin :: proc "contextless" (flags: Run_Flags) {
	r := &g_start.request
	r.flags, r.stages, r.text_count = flags, 0, 0
}

// Adds a word. False if there is no room, or if it could be taken for something else: an empty one ends a
// program, a 0 ends a word, and a mark in front gives a file away.
run_add :: proc "contextless" (parts: ..string) -> bool {
	return len(parts) > 0 && parts[0] != "" && parts[0][0] > FOLDER_MARK && run_put(..parts)
}

// Adds a file, or a folder, that this program can use itself: a path below what it was given. The program
// that starts can use it too, or is loaded from it if this is the first word.
run_give :: proc "contextless" (f: ^Files, path: string, folder := false) -> bool {
	number: [20]u8
	return run_put("\x02" if folder else "\x01", format_u64(&number, u64(f.id)), ":", path)
}
#assert(FILE_MARK == 1 && FOLDER_MARK == 2)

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

// Leaves a word for whoever started the program.
status_set :: proc "contextless" (parts: ..string) {
	s := g_start
	s.status_count = 0
	for part in parts {
		s.status_count += u32(copy(s.status[s.status_count:], part))
	}
	sys.event_raise(s.init) // it shows those of the services
}

// Ends the calling thread, which should be the last one. With parts to say, the program has failed.
exit :: proc "contextless" (parts: ..string) -> ! {
	if len(parts) > 0 {
		status_set(..parts)
		g_start.failed = true
	}
	g_start.done = true
	sys.thread_exit()
}

name_text :: proc "contextless" (name: ^Name) -> string {
	count := 0
	for count < len(name) && name[count] != 0 {
		count += 1
	}
	return string(name[:count])
}

format_u64 :: proc "contextless" (buffer: ^[20]u8, value: u64) -> string {
	value, at := value, len(buffer)
	for {
		at -= 1
		buffer[at] = u8('0' + value % 10)
		value /= 10
		if value == 0 {
			return string(buffer[at:])
		}
	}
}
