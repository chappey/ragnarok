/*
The first program, and the only one that can start others. It loads them, grants their rights and connects
them; after that they talk directly. It restarts services that end and reconnects their clients. All
security rests on init and the kernel. [doc:services/02-init#2], [doc:security#2]

  init.odin     programs and services: start, end, restart
  links.odin    connections between programs
  launch.odin   requests of programs, and the rights of each app
  pictures.odin the backdrop and screenshots
  volumes.odin  volumes, and loading files from them
  log.odin      the kernel log, written to a disk
  system.odin   finding the system volume, and its manifest
  update.odin   installing a new system
  remote.odin   remote control over the network, and the mesh
*/
package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

PROGRAMS_MOST :: 56 // our choice
PROGRAMS_LEFT :: 6 // our choice: slots reserved for pipelines and overlays, so that open windows cannot use them up
MEMORY_PART   :: 8 // our choice: one program may use 1/8 of the machine's memory, or ipc.MEMORY_LEAST if that is more
MEMORY_PART_BROWSE :: 4 // our choice: the scripts of large sites need more than 120 MiB beside the page itself
TICK_US       :: u64(2_000_000) // our choice: the watchdog's period
LOG_US        :: u64(60_000_000) // our choice: for so long after the boot the kernel log is requested every tick,
LOG_LATER_US  :: u64(30_000_000) // and after that at this interval
START_PAGES   :: size_of(ipc.Start) / sys.PAGE_BYTES

Kind :: enum {
	None,
	Volume,
	Net,
	Audio,
	Gpu,
	Wm,
	Terminal, // acts for the user: gets all volumes, the network and sound. [doc:security#3] (3.7)
	Program, // has only what it was started with
	Bridge, // remote control over a channel of the host. [doc:security#3] (3.11)
	Puppet, // remote control over the network, for the holder of the key on our disk. [doc:security#3] (3.24)
	Mesh, // serves the machines listed on our disk, each with its own rights. [doc:security#3] (3.31)
}

Program :: struct {
	kind:         Kind,
	task:         sys.Handle, // 0 while not running
	wake:         sys.Handle, // kept when a service restarts
	start_region: sys.Handle,
	start:        ^ipc.Start,
	volume:       int, // for a Volume
	run:          u32, // the id its parent knows it by
	name:         ipc.Name, // of its file, if started on request
	stage:        u32,
	parent:       int, // -1: none
	stopped:      bool, // by us or the user, so its end is no failure
	told:         bool, // gets the status of the network and of sound
	piped:        bool, // part of its parent's pipeline, and ends with the parent
	began_us:     u64,
	grants:       ipc.Run_Flags, // the rights it holds that are not connections
	again_us:     u64, // when to restart a service that ended; 0: never
	falls:        bool, // a service that keeps failing, which the user was told already
}

BRIDGES :: bit_set[Kind]{.Bridge, .Puppet, .Mesh} // all run the program `bridge`

TERMINAL_GRANTS :: ipc.Run_Flags{.Telemetry, .Launch, .Clipboard, .Wallpaper, .Power, .Record, .Gpu}
BRIDGE_GRANTS   :: ipc.Run_Flags{.Telemetry, .Launch, .Screen, .Stop_Windows, .Record, .Gpu}
WM_GRANTS       :: ipc.Run_Flags{.Stop_Windows, .Power}
NET_GRANTS      :: ipc.Run_Flags{.Clock}
NEVER_PASSED    :: ipc.Run_Flags{.Stop_Windows, .Clock, .Power, .Remote} // cannot be delegated. [doc:security#3] (3.14)

s: ^ipc.System
g_telemetry: ^ipc.Telemetry
g_input: ^ipc.Input
g_programs: [PROGRAMS_MOST]Program
g_next_id: u32
g_fonts: [ipc.Font_Name]Font_File
g_wm_end: ipc.Message // the failure of the last window manager, for its successor to show. None: no failure
g_wm_lock := ipc.Lock.Open // kept when the window manager restarts
g_desktop: sys.Handle // counters of the window manager, for programs with Telemetry
g_wm, g_net, g_audio, g_gpu, g_serial, g_bridge, g_puppet, g_mesh: int // indices in g_programs, or -1
// Our choice: a time outside 2026 to 2099 is taken as wrong.
UNIX_LEAST :: i64(1_767_225_600)
UNIX_MOST  :: i64(4_102_444_799)

g_began: bool // the system volume was found, and all volumes are probed
g_serves: bool // the services were started
g_screen: ipc.Screen // as last given to the window manager

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^ipc.System) -> ! {
	s = memory
	@(static) own: ipc.Start // lib:ipc works on a Start, which init has none of
	own.wake, own.clock, own.telemetry_notify = s.wake, s.clock, s.telemetry_notify
	ipc.start_open(&own)
	telemetry, no_telemetry := sys.region_map(s.telemetry, {.Read})
	input, no_input := sys.region_map(s.input.region, {.Read, .Write})
	if no_telemetry != .None || no_input != .None {
		sys.task_exit() // the kernel reports it and halts. [doc:services/02-init#2] (2.7)
	}
	g_telemetry, g_input = (^ipc.Telemetry)(telemetry), (^ipc.Input)(input)
	g_boot, g_wm, g_net, g_audio, g_gpu, g_serial, g_bridge, g_puppet, g_mesh, g_backdrop_program, g_loaded_for = -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1

	others_us: u64 // when the services start even if some volumes are still being probed
	volumes_update()
	for {
		if !g_began && g_boot >= 0 {
			g_began, others_us = true, ipc.now_us() + READY_US
			volumes_update() // those skipped while searching for the system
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
		g_desktop, _ = sys.region_new(size_of(ipc.Desktop) / sys.PAGE_BYTES) // if this fails, the counters are just not shared
		g_wm = service_new(.Wm)
	}
	if s.serial.region != 0 {
		g_serial = service_new(.Terminal)
	}
	if g_wm >= 0 {
		app_start(.Terminal, -1, nil)
	}
	if s.host.region != 0 { // the only place that starts it. [doc:security#3] (3.11)
		g_bridge = service_new(.Bridge)
	}
	remote_start() // only here and on the user's request, so that a disk plugged in later cannot turn it on
	mesh_start() // only here, for the same reason
}

// Sleeps until an event, a program's end or a deadline, then does all periodic work.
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
	// Last, as the kernel reports the first that is raised: a program that floods this event must not
	// hide the ones that end.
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
			if g_waits { // its image is still loading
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

// On a new screen size, enlarges the windows' memory before telling the window manager.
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

// Sets the clock of all programs, running and future.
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

// Stops the window manager if it has read no input for three ticks although some is waiting.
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

// Reserves a slot and creates its event. -1 if there is none.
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

// Sets the name from a path: the file name in lower case, without its extension.
name_set :: proc "contextless" (number: int, path: string) {
	name := &g_programs[number].name
	name^ = {}
	count := 0
	for c in transmute([]u8)path {
		switch {
		case c == '/' || c == ':': name^, count = {}, 0
		case count < len(name):    // a longer one is truncated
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

// Creates a program with only its Start, not running yet. -1 on failure, with the reason in
// g_start_error. Each of `args` ends with a 0. `brief`: it may use the reserved slots.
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
		font_load(.Mono) // first, as it may have to wait for the disk
		g_start_error = .Full // font_load changes it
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

// Keeps the kernel's reason why a program does not start. The default is Full.
start_error_set :: proc "contextless" (error: sys.Error) {
	#partial switch error {
	case .No_Memory: g_start_error = .No_Memory
	case .Bad_Image: g_start_error = .Broken
	}
}

// Undoes program_create and closes the program's connections. It has ended or never ran.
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

// Frees a program that was created but not started.
program_discard :: proc "contextless" (number: int) {
	program_destroy(number)
	program_free(number)
}

// If the kernel cannot start the task, it counts as ended, which `wait` handles.
program_start :: proc "contextless" (number: int) {
	p := &g_programs[number]
	p.began_us = ipc.now_us()
	sys.task_start(p.task)
}

program_stop :: proc "contextless" (number: int) {
	g_programs[number].stopped = true
	sys.task_stop(g_programs[number].task)
}

// Copies a handle to a program and stores the program's number for it in `to`. If this fails, the
// program must not start. [doc:security#3] (3.6)
grant :: proc "contextless" (p: ^Program, handle: sys.Handle, rights: sys.Rights, to: ^sys.Handle) -> bool {
	there, error := sys.task_grant(p.task, handle, rights)
	to^ = there
	return error == .None
}

// A missing font is no error here: the program reports it.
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

// Includes the counters of the window manager, which alone can write them.
telemetry_grant :: proc "contextless" (number: int, desktop := sys.Rights{.Read}) -> bool {
	p := &g_programs[number]
	if g_desktop != 0 {
		grant(p, g_desktop, desktop, &p.start.desktop) or_return
	}
	return grant(p, s.telemetry, {.Read}, &p.start.telemetry) && grant(p, s.telemetry_notify, {.Write}, &p.start.telemetry_notify)
}

CODE_FAILED :: 2 // as POSIX utilities do where 1 has a meaning of its own

// Cleans up after a program that ended, tells its parent and the user, and schedules a service's restart.
program_ended :: proc "contextless" (number: int) {
	p := &g_programs[number]
	start, now := p.start, ipc.now_us()
	lasted := now - p.began_us > 5_000_000 // our choice
	broken := start.request.op == .Ready && start.request.error == .Broken // from a file service: the disk cannot be read
	p.falls &&= !lasted
	m := ipc.Message{kind = .Ended, id = p.run, stage = p.stage, name = p.name, failed = start.failed || (!start.done && !b32(p.stopped))}
	m.code = start.code if start.code != 0 || !m.failed else CODE_FAILED
	if start.done || !m.failed {
		m.text_count = u32(copy(m.text[:], start.status[:min(start.status_count, ipc.STATUS_BYTES_MOST)]))
	}
	if m.failed && m.text_count == 0 {
		m.text_count = u32(copy(m.text[:], "ended unexpectedly, and was started again" if is_service(number) else "ended unexpectedly"))
	}
	told := p.piped || !m.failed || p.falls // a pipeline's parent reports it
	if p.parent >= 0 && g_programs[p.parent].task != 0 {
		message_push(p.parent, &m)
		told ||= p.parent == g_wm || g_programs[p.parent].kind == .Terminal
	}
	if number == g_wm {
		g_wm_lock = start.lock
	}
	if number == g_wm && m.failed {
		g_wm_end = m // for its successor. Set again if that one fails before showing it
	} else if !told && g_wm >= 0 && p.name != {} { // nobody else tells the user
		message_push_optional(g_wm, &m)
	}
	images_release(number)
	backdrop_ended(number, bool(start.done && !start.failed))
	program_destroy(number)
	for &child, i in g_programs {
		if child.kind != .None && child.parent == number {
			child.parent = -1
			if child.piped { // nobody is left to feed or stop it
				program_stop(i)
			}
		}
	}
	if is_service(number) {
		// At once, but with a pause if it keeps failing. The user is told only of the first failure.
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

// Starts or restarts a service and reconnects its clients. On failure it is tried again after 1 s.
service_start :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	@(static, rodata) names := #partial [Kind]string{.Volume = "exfat", .Net = "net", .Audio = "audio", .Gpu = "gpu", .Wm = "wm", .Terminal = "terminal", .Bridge = "bridge", .Puppet = "bridge", .Mesh = "bridge"}
	image := s.fat if p.kind == .Volume && g_volumes[p.volume].is_fat else image_named(names[p.kind])
	name_set(number, "fat" if image == s.fat else names[p.kind])
	good := image != 0 && program_create(number, image, nil)
	if good && (!service_connect(number) || g_waits) { // all of it is retried then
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
		g_backdrop_screen = {} // the new one has no backdrop yet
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
