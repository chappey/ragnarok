/*
The first program, and the only one that can start others. It loads them, gives each what it may reach
and connects them; from then on they talk without it. A service that ends is started again and gets
all its clients back. Together with the kernel it is all that security rests on. Services 2, Security 2

  init.odin     programs: what they have, how they begin, end and begin again
  links.odin    connections, and the messages about them
  launch.odin   what programs ask for
  pictures.odin what is behind the windows, and what is saved of the screen
  volumes.odin  volumes, and what is loaded from them
  log.odin      what the kernel says, on a disk
  system.odin   which volume the system is on
  update.odin   another system in its place
  remote.odin   who may drive this machine over the network
*/
package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

PROGRAMS_MOST :: 56 // our choice
PROGRAMS_LEFT :: 6 // our choice: of these, for utilities in a line and what is only there for a moment, so that nobody loses them with too many windows
MEMORY_PART   :: 8 // our choice: any one program may have one of so many parts of the machine's memory, or ipc.MEMORY_LEAST
MEMORY_PART_BROWSE :: 4 // our choice: the scripts of large sites need more than 120 MiB beside the page itself
TICK_US       :: u64(2_000_000) // our choice: how soon a window manager that hangs is noticed
LOG_US        :: u64(60_000_000) // our choice: how long what the kernel says is asked for with every tick, and
LOG_LATER_US  :: u64(30_000_000) // how often after that
START_PAGES   :: size_of(ipc.Start) / sys.PAGE_BYTES

Kind :: enum {
	None,
	Volume,
	Net,
	Audio,
	Gpu,
	Wm,
	Terminal, // the user's own hands: it is given all volumes, the network and sound. Security 3.7
	Program, // it has what it was started with
	Bridge, // whoever runs the machine, over the channel they attached to it. Security 3.11
	Puppet, // the same over the network, for whoever has the key on our disk. Security 3.24
	Mesh, // for the machines that a list on our disk names, what it lets each do. Security 3.31
}

Program :: struct {
	kind:         Kind,
	task:         sys.Handle, // 0 while it does not run
	wake:         sys.Handle, // stays when a service starts again
	start_region: sys.Handle,
	start:        ^ipc.Start,
	volume:       int, // of a Volume
	run:          u32, // the number of its row, for the parent
	name:         ipc.Name, // of its file, if somebody asked for it
	stage:        u32,
	parent:       int, // -1: nobody wants to know
	stopped:      bool, // on purpose
	told:         bool, // it learns the status of the network and of sound
	piped:        bool, // it works for its parent, between pipes, and ends with it
	began_us:     u64,
	grants:       ipc.Run_Flags, // those that lead to no connection, if it was given them
	again_us:     u64, // when a service that ended starts again; 0: not at all
	falls:        bool, // a service: the user knows that it ended, and it has not run for long since
}

BRIDGES :: bit_set[Kind]{.Bridge, .Puppet, .Mesh} // all the same program

TERMINAL_GRANTS :: ipc.Run_Flags{.Telemetry, .Launch, .Clipboard, .Wallpaper, .Power, .Record, .Gpu}
BRIDGE_GRANTS   :: ipc.Run_Flags{.Telemetry, .Launch, .Screen, .Stop_Windows, .Record, .Gpu}
WM_GRANTS       :: ipc.Run_Flags{.Stop_Windows, .Power}
NET_GRANTS      :: ipc.Run_Flags{.Clock}
NEVER_PASSED    :: ipc.Run_Flags{.Stop_Windows, .Clock, .Power, .Remote} // on to another program. Security 3.14

s: ^ipc.System
g_telemetry: ^ipc.Telemetry
g_input: ^ipc.Input
g_programs: [PROGRAMS_MOST]Program
g_next_id: u32
g_fonts: [ipc.Font_Name]Font_File
g_wm_end: ipc.Message // that the window manager has failed, for the one that comes after it. None: it has not
g_wm_lock := ipc.Lock.Open // as the last run of the window manager has left it
g_desktop: sys.Handle // what the window manager counts, for whoever has the telemetry
g_wm, g_net, g_audio, g_gpu, g_serial, g_bridge, g_puppet, g_mesh: int // programs, or -1
// Our choice: no clock is right outside of 2026 to 2099.
UNIX_LEAST :: i64(1_767_225_600)
UNIX_MOST  :: i64(4_102_444_799)

g_began: bool // the system was found, and all volumes are being looked at
g_serves: bool // the services were started
g_screen: ipc.Screen // as the window manager knows it

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^ipc.System) -> ! {
	s = memory
	@(static) own: ipc.Start // what the procedures of ipc expect
	own.wake, own.clock, own.telemetry_notify = s.wake, s.clock, s.telemetry_notify
	ipc.start_open(&own)
	telemetry, no_telemetry := sys.region_map(s.telemetry, {.Read})
	input, no_input := sys.region_map(s.input.region, {.Read, .Write})
	if no_telemetry != .None || no_input != .None {
		sys.task_exit() // the kernel says so and stops. Services 2.7
	}
	g_telemetry, g_input = (^ipc.Telemetry)(telemetry), (^ipc.Input)(input)
	g_boot, g_wm, g_net, g_audio, g_gpu, g_serial, g_bridge, g_puppet, g_mesh, g_backdrop_program, g_loaded_for = -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1

	others_us: u64 // until when the services wait for volumes, to have all from the start
	volumes_update()
	for {
		if !g_began && g_boot >= 0 {
			g_began, others_us = true, ipc.now_us() + READY_US
			volumes_update() // those that we only looked at
		}
		if g_began && !g_serves && (!volumes_pending() || ipc.now_us() >= others_us) {
			g_serves = true
			services_start()
		}
		if !requests_handle() {
			loads_discard()
			wait()
		}
	}
}

services_start :: proc "contextless" () {
	firmware_load()
	if s.net.region != 0 {
		g_net = service_new(.Net)
	}
	if s.audio.region != 0 {
		g_audio = service_new(.Audio)
	}
	if s.gpu.region != 0 {
		g_gpu = service_new(.Gpu)
	}
	g_screen = s.screen
	if s.display.region != 0 {
		g_desktop, _ = sys.region_new(size_of(ipc.Desktop) / sys.PAGE_BYTES) // without it, nobody can read that
		g_wm = service_new(.Wm)
	}
	if s.serial.region != 0 {
		g_serial = service_new(.Terminal)
	}
	if g_wm >= 0 {
		app_start(.Terminal, -1, nil)
	}
	if s.host.region != 0 { // only then, and nothing else ever starts it. Security 3.11
		g_bridge = service_new(.Bridge)
	}
	remote_start() // only now, and when the user asks for it: a disk that comes later cannot open the machine to anybody
	mesh_start() // only now, for the same reason
}

// Sleeps until something needs us, and looks after what has ended.
wait :: proc "contextless" () {
	list: [PROGRAMS_MOST + 1]sys.Handle
	whose: [PROGRAMS_MOST]int
	count := 0
	for p, i in g_programs {
		if p.task != 0 {
			list[count], whose[count] = p.task, i
			count += 1
		}
	}
	// Last, as the kernel reports the first that is raised: a program that raises this one all the time
	// must not hide those that end.
	list[count] = s.wake
	@(static) tick: u64
	index, error := sys.event_wait_any(list[:count + 1], ipc.now_us() + TICK_US)
	if index >= 0 && index < count {
		program_ended(whose[index])
	}
	now := ipc.now_us()
	if error == .Timeout || now >= tick {
		tick = now + TICK_US
		wm_watchdog()
		log_update(begins = true)
		@(static) log_us: u64
		if now < LOG_US || now >= log_us {
			log_us = now + LOG_LATER_US
			ipc.telemetry_request() // for the next tick
		}
	}
	log_update(begins = false)
	for _, i in g_volumes {
		load_update(i)
	}
	for &p, i in g_programs {
		if p.again_us != 0 && now >= p.again_us {
			p.again_us, g_can_wait = 0, true
			service_start(i)
			if g_waits { // for its image
				p.again_us = now
			}
			g_can_wait, g_waits = false, false
		}
	}
	volumes_update()
	screen_update()
	backdrop_update()
	net, audio := status_of(g_net), status_of(g_audio)
	for p, i in g_programs {
		if (i == g_wm || p.told) && p.start != nil && (net != p.start.net_status || audio != p.start.audio_status) {
			p.start.net_status, p.start.audio_status = net, audio
			sys.event_raise(p.wake)
		}
	}
}

// When the screen has another size, the windows get room for it before the window manager knows.
screen_update :: proc "contextless" () {
	if s.screen == g_screen || g_wm < 0 {
		return
	}
	g_screen = s.screen
	windows_grow()
	if p := &g_programs[g_wm]; p.start != nil {
		p.start.screen = g_screen
		sys.event_raise(p.wake)
	}
}

// For all programs, also those that start later. Each reads it whenever it wants the time.
clock_set :: proc "contextless" (unix_start: i64) -> ipc.Fs_Error {
	now := unix_start + i64(ipc.now_us() / 1_000_000)
	if unix_start < 0 || now < UNIX_LEAST || now > UNIX_MOST {
		return .Refused
	}
	s.clock.unix_start, ipc.g_start.clock.unix_start = unix_start, unix_start
	for p in g_programs {
		if p.start != nil {
			intrinsics.atomic_store(&p.start.clock.unix_start, unix_start)
		}
	}
	return .None
}

// Stops a window manager that hangs: one that leaves events waiting for three ticks. A good one takes
// them at once.
wm_watchdog :: proc "contextless" () {
	@(static) popped: u64 // at the last tick
	@(static) stuck: int // ticks without progress
	events := &g_input.events
	stuck = stuck + 1 if events.popped != events.pushed && events.popped == popped else 0
	popped = events.popped
	if g_wm >= 0 && stuck == 3 {
		sys.task_stop(g_programs[g_wm].task)
	}
}

status_of :: proc "contextless" (service: int) -> (status: ipc.Name) {
	if service >= 0 && g_programs[service].start != nil {
		start := g_programs[service].start
		copy(status[:len(status) - 1], start.status[:min(start.status_count, ipc.STATUS_BYTES_MOST)])
	}
	return
}

// -- Programs --

// A row with an event, for a program that is still to be made. -1 if there is none.
program_slot_new :: proc "contextless" (kind: Kind, parent := -1, volume := 0) -> int {
	for &p, i in g_programs {
		if p.kind != .None {
			continue
		}
		wake, error := sys.event_new()
		if error != .None {
			return -1
		}
		p = {kind = kind, parent = parent, volume = volume, wake = wake}
		return i
	}
	return -1
}

program_free :: proc "contextless" (number: int) {
	sys.handle_close(g_programs[number].wake)
	g_programs[number] = {}
}

// From a name in /programs/, or a path: without the folder and the ending, and in small letters.
name_set :: proc "contextless" (number: int, path: string) {
	name := &g_programs[number].name
	name^ = {}
	count := 0
	for c in transmute([]u8)path {
		switch {
		case c == '/' || c == ':': name^, count = {}, 0
		case count < len(name):    // one that is longer is cut
			name[count] = c + 32 if c >= 'A' && c <= 'Z' else c
			count += 1
		}
	}
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			for &c in name[i:] {
				c = 0
			}
			break
		}
	}
}

// A program with nothing but its Start, before it runs. -1 if that is not possible. `args` have
// a 0 behind each.
// `brief`: it can have one of the last rows.
program_new :: proc "contextless" (kind: Kind, image: sys.Handle, args: []u8, parent: int, brief := false, part := MEMORY_PART) -> int {
	g_start_error = .Full
	free := 0
	for p in g_programs {
		free += 1 if p.kind == .None else 0
	}
	if !brief && free <= PROGRAMS_LEFT {
		return -1
	}
	number := program_slot_new(kind, parent)
	if number >= 0 && !program_create(number, image, args, part) {
		program_free(number)
		return -1
	}
	return number
}

program_create :: proc "contextless" (number: int, image: sys.Handle, args: []u8, part := MEMORY_PART) -> bool {
	p := &g_programs[number]
	if p.kind == .Wm || p.kind == .Terminal || p.kind == .Program {
		font_load(.Mono) // before anybody is told of the program, as it may have to be waited for
		g_start_error = .Full // as program_new has it
	}
	if g_waits {
		return false
	}
	region, error := sys.region_new(START_PAGES)
	if error != .None {
		start_error_set(error)
		return false
	}
	at: rawptr
	if at, error = sys.region_map(region, {.Read, .Write}); error != .None {
		sys.handle_close(region)
		return false
	}
	p.start_region, p.start, p.stopped = region, (^ipc.Start)(at), false
	p.start.memory_bytes = max(g_telemetry.pages_all * sys.PAGE_BYTES / u64(part), ipc.MEMORY_LEAST)
	if p.task, error = sys.task_new(image, region, p.start.memory_bytes / sys.PAGE_BYTES); error != .None {
		start_error_set(error)
		p.task = 0
		program_destroy(number)
		return false
	}
	p.start.clock, p.start.screen = s.clock, g_screen
	p.start.args_count = u32(copy(p.start.args[:], args))
	if !grant(p, p.wake, {.Read}, &p.start.wake) || !grant(p, s.wake, {.Write}, &p.start.init) {
		program_destroy(number)
		return false
	}
	return true
}

// For a program that does not start: what the kernel says, if it is no table that is full.
start_error_set :: proc "contextless" (error: sys.Error) {
	#partial switch error {
	case .No_Memory: g_start_error = .No_Memory
	case .Bad_Image: g_start_error = .Broken
	}
}

// Takes back what program_create did, and the connections it was given since. The program itself is over,
// or has never begun.
program_destroy :: proc "contextless" (number: int) {
	p := &g_programs[number]
	if p.task != 0 {
		sys.task_stop(p.task)
		sys.handle_close(p.task)
	}
	sys.region_unmap(p.start, START_PAGES)
	sys.handle_close(p.start_region)
	p.task, p.start, p.start_region = 0, nil, 0
	for &link in g_links {
		if link.id != 0 && link.client == number {
			link_close(&link)
		}
	}
}

// Gives up a program that was made, but not started.
program_discard :: proc "contextless" (number: int) {
	program_destroy(number)
	program_free(number)
}

// If the kernel cannot start it, it counts as ended, and wait sees that.
program_start :: proc "contextless" (number: int) {
	p := &g_programs[number]
	p.began_us = ipc.now_us()
	sys.task_start(p.task)
}

program_stop :: proc "contextless" (number: int) {
	g_programs[number].stopped = true
	sys.task_stop(g_programs[number].task)
}

// Gives a program a handle, and writes the number it has there to `to`. False if it did not get it, and
// then the program must not run: a 0 would only be found out later. Security 3.6
grant :: proc "contextless" (p: ^Program, handle: sys.Handle, rights: sys.Rights, to: ^sys.Handle) -> bool {
	there, error := sys.task_grant(p.task, handle, rights)
	to^ = there
	return error == .None
}

// Without a font it runs too, and says so itself.
font_grant :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	font := font_load(.Mono)
	if g_waits {
		return false
	}
	if font.region == 0 {
		return true
	}
	p.start.font_bytes = font.bytes
	return grant(p, font.region, {.Read}, &p.start.font)
}

// With what the window manager counts, which only that one can write.
telemetry_grant :: proc "contextless" (number: int, desktop := sys.Rights{.Read}) -> bool {
	p := &g_programs[number]
	if g_desktop != 0 {
		grant(p, g_desktop, desktop, &p.start.desktop) or_return
	}
	return grant(p, s.telemetry, {.Read}, &p.start.telemetry) && grant(p, s.telemetry_notify, {.Write}, &p.start.telemetry_notify)
}

CODE_FAILED :: 2 // as POSIX has it for utilities for which 1 has a meaning

// Everything that is left of a program goes, and whoever cares is told.
program_ended :: proc "contextless" (number: int) {
	p := &g_programs[number]
	start, now := p.start, ipc.now_us()
	lasted := now - p.began_us > 5_000_000 // our choice
	broken := start.request.op == .Ready && start.request.error == .Broken // of a volume: it cannot be read
	p.falls &&= !lasted
	m := ipc.Message{kind = .Ended, id = p.run, stage = p.stage, name = p.name, failed = start.failed || (!start.done && !b32(p.stopped))}
	m.code = start.code if start.code != 0 || !m.failed else CODE_FAILED
	if start.done || !m.failed {
		m.text_count = u32(copy(m.text[:], start.status[:min(start.status_count, ipc.STATUS_BYTES_MOST)]))
	}
	if m.failed && m.text_count == 0 {
		m.text_count = u32(copy(m.text[:], "ended unexpectedly, and was started again" if is_service(number) else "ended unexpectedly"))
	}
	told := p.piped || !m.failed || p.falls // the pipes lead to whoever says it
	if p.parent >= 0 && g_programs[p.parent].task != 0 {
		message_push(p.parent, &m)
		told ||= p.parent == g_wm || g_programs[p.parent].kind == .Terminal
	}
	if number == g_wm {
		g_wm_lock = start.lock
	}
	if number == g_wm && m.failed {
		g_wm_end = m // for the next one. It may be the same again, if that did not get to show it
	} else if !told && g_wm >= 0 && p.name != {} { // the user is told by nobody else
		message_push_optional(g_wm, &m)
	}
	images_release(number)
	backdrop_ended(number, bool(start.done && !start.failed))
	program_destroy(number)
	for &child, i in g_programs {
		if child.kind != .None && child.parent == number {
			child.parent = -1
			if child.piped { // nobody is left who could feed it, or tell it to stop
				program_stop(i)
			}
		}
	}
	if is_service(number) {
		// At once, but not over and over. That is also how often the user is told.
		p.again_us = now if lasted else now + 500_000
		p.falls ||= bool(m.failed)
		return
	}
	kind, volume := p.kind, p.volume
	program_free(number)
	if v := &g_volumes[volume]; kind == .Volume && v.state == .Starting && v.program == number {
		volume_start_failed(volume, broken)
	}
}

is_service :: proc "contextless" (number: int) -> bool {
	p := g_programs[number]
	return number == g_wm || number == g_net || number == g_audio || number == g_gpu || number == g_serial || number == g_bridge || number == g_puppet || number == g_mesh ||
	       (p.kind == .Volume && g_volumes[p.volume].state == .Ready && g_volumes[p.volume].program == number)
}

service_new :: proc "contextless" (kind: Kind) -> int {
	number := program_slot_new(kind)
	if number >= 0 {
		service_start(number)
	}
	return number
}

// Starts a service, perhaps again: then its clients come back to it. If anything is missing it does not
// run, and is tried again a second later.
service_start :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	@(static, rodata) names := #partial [Kind]string{.Volume = "exfat", .Net = "net", .Audio = "audio", .Gpu = "gpu", .Wm = "wm", .Terminal = "terminal", .Bridge = "bridge", .Puppet = "bridge", .Mesh = "bridge"}
	image := s.fat if p.kind == .Volume && g_volumes[p.volume].is_fat else image_named(names[p.kind])
	name_set(number, "fat" if image == s.fat else names[p.kind])
	good := image != 0 && program_create(number, image, nil)
	if good && (!service_connect(number) || g_waits) { // all of it is done anew then
		program_destroy(number)
		good = false
	}
	if !good {
		p.again_us = ipc.now_us() + 1_000_000
		return false
	}
	program_start(number)
	return true
}

service_connect :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	#partial switch p.kind {
	case .Volume: hardware_connect(number, .Block, s.block[p.volume]) or_return
	case .Net:
		p.grants = NET_GRANTS
		hardware_connect(number, .Card, s.net) or_return
		own_link(number, ipc.WIFI_FILE, writable = true)
	case .Audio:  hardware_connect(number, .Speaker, s.audio) or_return
	case .Gpu:    hardware_connect(number, .Renderer, s.gpu) or_return
	case .Wm:
		p.grants, p.start.lock = WM_GRANTS, g_wm_lock
		font_grant(number) or_return
		telemetry_grant(number, desktop = {.Read, .Write}) or_return
		hardware_connect(number, .Display, s.display) or_return
		pixels_connect(number) or_return
		hardware_connect(number, .Keyboard, s.input) or_return
		if g_audio >= 0 {
			audio_link(number) or_return
		}
		own_link(number, ipc.SETTINGS_FILE)
		if g_net >= 0 && net_link(number, only_status = true, tunes = true) == nil {
			return false
		}
		g_input.events.popped = g_input.events.pushed
		g_backdrop_screen = {} // it has to be drawn for this one again
	case .Terminal:
		hardware_connect(number, .Serial, s.serial) or_return
		terminal_links(number) or_return
	case .Bridge, .Puppet, .Mesh:
		if p.kind == .Bridge {
			hardware_connect(number, .Host, s.host) or_return
		} else if link := net_link(number, raw = p.kind == .Mesh, listens = true, routed = p.kind == .Mesh); link == nil {
			return false
		}
		user_links(number, BRIDGE_GRANTS) or_return
		if g_wm >= 0 && link_new(number, g_wm, .Desktop, size_of(ipc.Remote)) == nil {
			return false
		}
	}
	for &link in g_links {
		if link.id != 0 && link.server == number {
			link_send(&link, server = true, restored = true) or_return
		}
	}
	if number == g_wm && g_wm_end.kind != .None {
		message_push(number, &g_wm_end) or_return
		g_wm_end = {}
	}
	return true
}
