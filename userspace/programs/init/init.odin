/*
The first program, and the only one that can start others. It loads them, decides what each can reach
and connects them; from then on they talk without it. A service that ends is started again and gets
all its clients back. Services 2
*/
package init

import "base:intrinsics"
import "lib:proto"
import "lib:sys"

PROGRAMS_MOST :: 40 // our choice
PAGES_MOST    :: 32 * 1024 // our choice: 128 MiB for any one program
TICK_US       :: u64(2_000_000) // our choice: how soon a window manager that hangs is noticed

Kind :: enum {
	None,
	Volume,
	Net,
	Audio,
	Wm,
	Terminal, // it has all files, the network and sound, starts programs and turns the machine off
	Program, // it has what it was started with
}

Program :: struct {
	kind:         Kind,
	task:         sys.Handle, // 0 while it does not run
	wake:         sys.Handle, // stays when a service starts again
	start_region: sys.Handle,
	start:        ^proto.Start,
	volume:       int, // of a Volume
	run:          u32, // the number of its row, for the parent
	stage:        u32,
	parent:       int, // -1: nobody wants to know
	stopped:      bool, // on purpose
	began_us:     u64,
	launches:     bool, // it was given Launch
	again_us:     u64, // when a service that ended starts again; 0: not at all
}

// A connection. It outlives a server that ends, and not a client.
Link :: struct {
	id:             u32, // 0: a free row
	service:        proto.Service,
	client, server: int, // programs; a client of -1 is init
	region:         sys.Handle,
	pages:          u32,
	volume:         u32,
	writable:       bool,
	single:         bool,
	overlay:        bool,
	trusted:        bool,
	root_count:     int,
	root:           [proto.PATH_BYTES_MOST]u8,
}

Volume :: struct {
	state:     enum {
		None,
		Unread, // no service knows it
		Ready,
	},
	number:    u32, // of the partition
	serial:    u32,
	writable:  bool,
	is_fat:    bool,
	program:   int,
	files:     proto.Files, // our own connection
}

s: ^proto.System
g_telemetry: ^proto.Telemetry
g_input: ^proto.Input
g_programs: [PROGRAMS_MOST]Program
g_links: [128]Link
g_volumes: [proto.BLOCK_CHANNELS]Volume // each on the channel with its number
g_boot: int // the volume with /PROGRAMS/, or -1
g_next_id: u32
g_font: sys.Handle
g_font_bytes: u32
g_wm, g_net, g_audio, g_serial: int // programs, or -1

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^proto.System) -> ! {
	s = memory
	@(static) own: proto.Start // what the procedures of proto expect
	own.wake, own.clock = s.wake, s.clock
	proto.start_open(&own)
	at, _ := sys.region_map(s.telemetry, {.Read})
	g_telemetry = (^proto.Telemetry)(at)
	at, _ = sys.region_map(s.input.region, {.Read, .Write})
	g_input = (^proto.Input)(at)
	g_boot, g_wm, g_net, g_audio, g_serial = -1, -1, -1, -1, -1

	volumes_follow()
	if g_boot >= 0 {
		services_start()
	}
	for {
		if !requests_answer() {
			wait()
		}
	}
}

services_start :: proc "contextless" () {
	font, bytes := file_load(g_boot, "PROGRAMS/FONT.TTF")
	g_font, g_font_bytes = font, u32(bytes)
	if s.net.region != 0 {
		g_net = service_new(.Net)
	}
	if s.audio.region != 0 {
		g_audio = service_new(.Audio)
	}
	if s.display.region != 0 {
		g_wm = service_new(.Wm)
	}
	if s.serial.region != 0 {
		g_serial = service_new(.Terminal)
	}
	if g_wm >= 0 {
		p := program_new(.Terminal, "terminal", {}, -1)
		if p >= 0 {
			window_link(p)
			program_start(p)
		}
	}
}

// Sleeps until something needs us, and looks after what has ended.
wait :: proc "contextless" () {
	list: [1 + PROGRAMS_MOST]sys.Handle
	whose: [1 + PROGRAMS_MOST]int
	list[0] = s.wake
	count := 1
	for p, i in g_programs {
		if p.task != 0 {
			list[count], whose[count] = p.task, i
			count += 1
		}
	}
	@(static) popped, tick: u64
	@(static) stuck: int
	index, error := sys.event_wait_any(list[:count], proto.now_us() + TICK_US)
	if index > 0 {
		program_ended(whose[index])
	}
	now := proto.now_us()
	if error == .Timeout || now >= tick {
		tick = now + TICK_US
		// It takes events at once, or it hangs.
		events := &g_input.events
		stuck = stuck + 1 if events.popped != events.pushed && events.popped == popped else 0
		if g_wm >= 0 && stuck == 3 {
			sys.task_stop(g_programs[g_wm].task)
		}
		popped = events.popped
	}
	for &p, i in g_programs {
		if p.again_us != 0 && now >= p.again_us {
			p.again_us = 0
			service_start(i)
		}
	}
	volumes_follow()
	if g_wm >= 0 && g_programs[g_wm].start != nil {
		start := g_programs[g_wm].start
		start.net_status, start.audio_status = status_of(g_net), status_of(g_audio)
	}
}

status_of :: proc "contextless" (service: int) -> (status: proto.Name) {
	if service >= 0 && g_programs[service].start != nil {
		start := g_programs[service].start
		copy(status[:len(status) - 1], start.status[:min(start.status_count, proto.STATUS_BYTES_MOST)])
	}
	return
}

// -- Programs --

// A program and what every program has, before its first thread. -1 if that is not possible. `args`
// have a 0 behind each.
program_new :: proc "contextless" (kind: Kind, name: string, args: []u8, parent: int) -> int {
	for &p, i in g_programs {
		if p.kind != .None {
			continue
		}
		image := image_find(name)
		if image == 0 {
			return -1
		}
		p = {kind = kind, parent = parent}
		p.wake, _ = sys.event_new()
		if !program_make(i, image, args) {
			sys.handle_close(p.wake)
			p = {}
			return -1
		}
		return i
	}
	return -1
}

program_make :: proc "contextless" (number: int, image: sys.Handle, args: []u8) -> bool {
	p := &g_programs[number]
	PAGES :: size_of(proto.Start) / sys.PAGE_BYTES
	p.start_region, _ = sys.region_new(PAGES)
	at, error := sys.region_map(p.start_region, {.Read, .Write})
	if error == .None {
		p.task, error = sys.task_new(image, p.start_region, PAGES_MOST)
	}
	if error != .None {
		sys.region_unmap(at, PAGES)
		sys.handle_close(p.start_region)
		return false
	}
	start := (^proto.Start)(at)
	p.start = start
	start.clock, start.screen = s.clock, s.screen
	start.args_count = u32(copy(start.args[:], args))
	start.wake, _ = sys.task_grant(p.task, p.wake, {.Read})
	start.init, _ = sys.task_grant(p.task, s.wake, {.Write})
	p.stopped = false
	return true
}

program_start :: proc "contextless" (number: int) {
	p := &g_programs[number]
	p.began_us = proto.now_us()
	sys.task_start(p.task)
}

font_grant :: proc "contextless" (number: int) {
	p := &g_programs[number]
	p.start.font, _ = sys.task_grant(p.task, g_font, {.Read})
	p.start.font_bytes = g_font_bytes
}

telemetry_grant :: proc "contextless" (number: int) {
	p := &g_programs[number]
	p.start.telemetry, _ = sys.task_grant(p.task, s.telemetry, {.Read})
	p.start.telemetry_notify, _ = sys.task_grant(p.task, s.telemetry_notify, {.Write})
}

// Everything that is left of a program goes, and whoever cares is told.
program_ended :: proc "contextless" (number: int) {
	p := &g_programs[number]
	start := p.start
	if p.parent >= 0 && g_programs[p.parent].task != 0 {
		m := proto.Message{kind = .Ended, id = p.run, stage = p.stage, failed = start.failed || (!start.done && !b32(p.stopped))}
		m.text_count = u32(copy(m.text[:], start.status[:min(start.status_count, proto.STATUS_BYTES_MOST)]))
		if m.failed && m.text_count == 0 {
			m.text_count = u32(copy(m.text[:], "ended by the processor"))
		}
		message_push(p.parent, &m)
	}
	sys.region_unmap(p.start, size_of(proto.Start) / sys.PAGE_BYTES)
	sys.handle_close(p.start_region)
	sys.handle_close(p.task)
	p.task, p.start = 0, nil
	for &link in g_links {
		if link.id != 0 && link.client == number {
			link_end(&link)
		}
	}
	for &child in g_programs {
		if child.kind != .None && child.parent == number {
			child.parent = -1
		}
	}
	if is_service(number) {
		now := proto.now_us()
		// At once, but not over and over.
		p.again_us = now if now - p.began_us > 5_000_000 else now + 500_000
		return
	}
	sys.handle_close(p.wake)
	p^ = {}
}

is_service :: proc "contextless" (number: int) -> bool {
	p := g_programs[number]
	return number == g_wm || number == g_net || number == g_audio || number == g_serial ||
	       (p.kind == .Volume && g_volumes[p.volume].state == .Ready && g_volumes[p.volume].program == number)
}

service_new :: proc "contextless" (kind: Kind) -> int {
	for &p, i in g_programs {
		if p.kind == .None {
			p = {kind = kind, parent = -1}
			p.wake, _ = sys.event_new()
			service_start(i)
			return i
		}
	}
	return -1
}

// Starts a service, perhaps again: then its clients come back to it.
service_start :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	@(static, rodata) names := #partial [Kind]string{.Volume = "exfat", .Net = "net", .Audio = "audio", .Wm = "wm", .Terminal = "terminal"}
	image := s.fat if p.kind == .Volume && g_volumes[p.volume].is_fat else image_find(names[p.kind])
	if image == 0 || !program_make(number, image, nil) {
		p.again_us = proto.now_us() + 1_000_000
		return false
	}
	#partial switch p.kind {
	case .Volume:   hardware_connect(number, .Block, s.block[p.volume])
	case .Net:      hardware_connect(number, .Card, s.net)
	case .Audio:    hardware_connect(number, .Speaker, s.audio)
	case .Wm:
		font_grant(number)
		telemetry_grant(number)
		hardware_connect(number, .Display, s.display)
		hardware_connect(number, .Keyboard, s.input)
		g_input.events.popped = g_input.events.pushed
	case .Terminal: hardware_connect(number, .Serial, s.serial)
	}
	for &link in g_links {
		if link.id != 0 && link.server == number {
			link_tell(&link, server = true, restored = true)
		}
	}
	if p.kind == .Terminal {
		terminal_links(number)
	}
	program_start(number)
	return true
}

// -- Messages and connections --

message_push :: proc "contextless" (to: int, m: ^proto.Message) {
	p := &g_programs[to]
	if p.start == nil {
		return
	}
	q := &p.start.messages
	at := q.pushed
	if at - intrinsics.atomic_load(&q.popped) >= proto.MESSAGES_MOST {
		sys.task_stop(p.task) // it does not listen
		return
	}
	q.items[at % proto.MESSAGES_MOST] = m^
	intrinsics.atomic_store(&q.pushed, at + 1)
	sys.event_raise(p.wake)
}

hardware_connect :: proc "contextless" (number: int, service: proto.Service, hardware: proto.Interface) {
	p := &g_programs[number]
	m := proto.Message{kind = .Connect, service = service, pages = u32(hardware.pages)}
	m.region, _ = sys.task_grant(p.task, hardware.region, {.Write_Combining} if service == .Display else {.Read, .Write})
	m.arrived, _ = sys.task_grant(p.task, hardware.arrived, {.Read})
	m.peer, _ = sys.task_grant(p.task, hardware.notify, {.Write})
	message_push(number, &m)
}

// Connects a client to a service by new memory. `root` is what it is confined to, for Files.
link_new :: proc "contextless" (client, server: int, service: proto.Service, bytes: int, volume := -1, root := "", single := false, overlay := false, trusted := false) -> ^Link {
	if server < 0 || len(root) > proto.PATH_BYTES_MOST {
		return nil
	}
	for &link in g_links {
		if link.id != 0 {
			continue
		}
		pages := u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
		region, error := sys.region_new(pages)
		if error != .None {
			return nil
		}
		g_next_id += 1
		link = {id = g_next_id, service = service, client = client, server = server, region = region, pages = u32(pages), single = single, overlay = overlay, trusted = trusted}
		if service == .Audio {
			link.writable = client >= 0 && g_programs[client].kind == .Terminal
		}
		if volume >= 0 {
			link.volume, link.writable = g_volumes[volume].number, g_volumes[volume].writable
		}
		link.root_count = copy(link.root[:], root)
		link_tell(&link, server = true)
		link_tell(&link, server = false)
		return &link
	}
	return nil
}

link_tell :: proc "contextless" (link: ^Link, server: bool, restored := false) {
	to, other := link.server if server else link.client, link.client if server else link.server
	if to < 0 || g_programs[to].task == 0 {
		return // that is init itself, or it is told when it starts again
	}
	task := g_programs[to].task
	m := proto.Message{kind = .Connect, service = link.service, id = link.id, pages = link.pages, volume = link.volume, writable = b32(link.writable), single = b32(link.single), overlay = b32(link.overlay), trusted = b32(link.trusted), restored = b32(restored)}
	m.region, _ = sys.task_grant(task, link.region, {.Read, .Write})
	m.peer, _ = sys.task_grant(task, g_programs[other].wake if other >= 0 else s.wake, {.Write})
	m.text_count = u32(copy(m.text[:], link.root[:link.root_count]))
	message_push(to, &m)
}

link_end :: proc "contextless" (link: ^Link) {
	m := proto.Message{kind = .Disconnect, id = link.id}
	message_push(link.server, &m)
	sys.handle_close(link.region)
	link^ = {}
}

window_link :: proc "contextless" (number: int, overlay := false, trusted := true) -> bool {
	font_grant(number)
	if number >= 0 && g_programs[number].kind == .Terminal {
		terminal_links(number)
	}
	return link_new(number, g_wm, .Window, size_of(proto.Window) + int(s.screen.width) * int(s.screen.height) * size_of(u32), overlay = overlay, trusted = trusted) != nil
}

terminal_links :: proc "contextless" (number: int) {
	telemetry_grant(number)
	for &v, i in g_volumes {
		if v.state == .Ready {
			link_new(number, v.program, .Files, size_of(proto.Fs_Channel), i)
		}
	}
	link_new(number, g_net, .Net, size_of(proto.Net_Channel))
	link_new(number, g_audio, .Audio, size_of(proto.Audio_Stream))
}

// -- Requests --

// Answers all that are there. False if there were none.
requests_answer :: proc "contextless" () -> (any: bool) {
	for &p, i in g_programs {
		if p.start == nil || intrinsics.atomic_load(&p.start.request.turn) != .Requested {
			continue
		}
		any = true
		r := &p.start.request
		error := request_answer(i, r)
		if p.start != nil {
			r.error = error
			intrinsics.atomic_store(&r.turn, .Answered)
			sys.event_raise(p.wake)
		}
	}
	return
}

request_answer :: proc "contextless" (number: int, r: ^proto.Request) -> proto.Fs_Error {
	p := &g_programs[number]
	op := intrinsics.volatile_load(&r.op)
	switch op {
	case .None:
	case .Ready: // volume_start waits for this one; a service that started again says it as well
		return r.error
	case .Run:
		if !is_master(number) && !p.launches {
			return .Refused
		}
		return run(number, r)
	case .Stop:
		id := intrinsics.volatile_load(&r.id)
		if p.kind == .Wm {
			for &link in g_links {
				if link.id == id && link.server == number {
					program_stop(link.client)
				}
			}
			return .None
		}
		for &child, i in g_programs {
			if child.task != 0 && child.parent == number && child.run == id {
				program_stop(i)
			}
		}
	case .Reboot, .Halt:
		if !is_master(number) {
			return .Refused
		}
		system_call(.Reboot if op == .Reboot else .Halt)
	}
	return .None
}

program_stop :: proc "contextless" (number: int) {
	g_programs[number].stopped = true
	sys.task_stop(g_programs[number].task)
}

// Starts up to STAGES_MOST programs in a row.
run :: proc "contextless" (parent: int, r: ^proto.Request) -> proto.Fs_Error {
	@(static) text: [proto.ARGS_BYTES_MOST]u8 // our copy, as the caller can still write there
	@(static) args: [proto.ARGS_BYTES_MOST]u8
	count := copy(text[:], r.text[:min(intrinsics.volatile_load(&r.text_count), proto.ARGS_BYTES_MOST)])
	stages, flags := intrinsics.volatile_load(&r.stages), intrinsics.volatile_load(&r.flags)
	master := is_master(parent)
	if stages < 1 || stages > proto.STAGES_MOST || (stages > 1 && .Pipes not_in flags) || (!master && flags != {}) {
		return .Refused
	}
	g_next_id += 1
	id := g_next_id
	made: [proto.STAGES_MOST]int
	have := 0
	error := proto.Fs_Error.None
	at := 0
	for stage in 0 ..< stages {
		name, there := proto.word_next(text[:count], &at)
		if !there || name == "" || (!master && (name == "terminal" || (!is_plain(name) && !can_reach(parent, name)))) {
			error = .Refused
			break
		}
		used, files := 0, at
		for {
			word := proto.word_next(text[:count], &at) or_break
			if word == "" {
				break
			}
			if word[0] == proto.FILE_MARK || word[0] == proto.FOLDER_MARK {
				word = word[1:]
			}
			used += copy(args[used:], word)
			used += 1 if used < len(args) else 0
			args[used - 1] = 0
		}
		kind := Kind.Terminal if name == "terminal" else .Program
		if kind == .Terminal && .Pipes in flags {
			error = .Refused
			break
		}
		number := program_new(kind, name, args[:used], parent)
		if number < 0 {
			error = .Not_Found
			break
		}
		made[have] = number
		have += 1
		g_programs[number].run, g_programs[number].stage = id, stage
		g_programs[number].launches = .Launch in flags
		for {
			word := proto.word_next(text[:count], &files) or_break
			if word == "" {
				break
			}
			if word[0] != proto.FILE_MARK && word[0] != proto.FOLDER_MARK {
				continue
			}
			if !master && !can_reach(parent, word[1:]) {
				error = .Refused
			} else if !file_link(number, word[1:], single = word[0] == proto.FILE_MARK) {
				error = .Not_Found
			}
		}
		if .Pipes not_in flags && !window_link(number, .Overlay in flags, trusted = is_plain(name)) {
			error = .Refused
		}
		if .Net in flags {
			link_new(number, g_net, .Net, size_of(proto.Net_Channel))
		}
		if .Audio in flags {
			link_new(number, g_audio, .Audio, size_of(proto.Audio_Stream))
		}
		if .Telemetry in flags {
			telemetry_grant(number)
		}
		if error != .None {
			break
		}
	}
	if error == .None && .Pipes in flags && !pipes_connect(parent, id, made[:have]) {
		error = .Full
	}
	for number in made[:have] {
		if error == .None {
			program_start(number)
		} else {
			g_programs[number].parent = -1
			program_stop(number)
		}
	}
	r.id = id
	return error
}

// True for the name of a program in /PROGRAMS/, and not for a path.
is_plain :: proc "contextless" (name: string) -> bool {
	for c in transmute([]u8)name {
		if c == '/' || c == '.' || c == ':' {
			return false
		}
	}
	return true
}

// Between each two of them a pipe, and one at either end for the parent.
pipes_connect :: proc "contextless" (parent: int, id: u32, stages: []int) -> bool {
	PAGES :: size_of(proto.Pipe) / sys.PAGE_BYTES
	for i in 0 ..= len(stages) {
		writer := stages[i - 1] if i > 0 else parent
		reader := stages[i] if i < len(stages) else parent
		region, error := sys.region_new(PAGES)
		if error != .None {
			return false
		}
		defer sys.handle_close(region) // those two have it now
		for to, side in ([2]int{writer, reader}) {
			m := proto.Message{kind = .Connect, service = .Output if side == 0 else .Input, id = id, pages = PAGES}
			m.region, _ = sys.task_grant(g_programs[to].task, region, {.Read, .Write})
			m.peer, _ = sys.task_grant(g_programs[to].task, g_programs[reader if side == 0 else writer].wake, {.Write})
			message_push(to, &m)
		}
	}
	return true
}

// Lets a program reach one file or folder, by a path like 1:/folder/name.
file_link :: proc "contextless" (number: int, path: string, single: bool) -> bool {
	if len(path) >= 3 && path[:3] == "*:/" {
		for i in -1 ..< len(g_volumes) {
			v := g_boot if i < 0 else i
			if g_volumes[v].state == .Ready && (i < 0 || i != g_boot) {
				link_new(number, g_volumes[v].program, .Files, size_of(proto.Fs_Channel), v, path[3:], single)
			}
		}
		return true
	}
	volume, rest := volume_of(path) or_return
	return link_new(number, g_volumes[volume].program, .Files, size_of(proto.Fs_Channel), volume, rest, single) != nil
}

// True for those who can use everything, and give it to others.
is_master :: proc "contextless" (number: int) -> bool {
	kind := g_programs[number].kind
	return kind == .Terminal || kind == .Wm
}

// True if a program has a connection to that file or folder, or to one that it is in.
can_reach :: proc "contextless" (number: int, path: string) -> bool {
	volume, rest := volume_of(path) or_return
	start := 0
	for end in 0 ..= len(rest) {
		if end == len(rest) || rest[end] == '/' {
			if rest[start:end] == ".." {
				return false
			}
			start = end + 1
		}
	}
	for &link in g_links {
		if link.id == 0 || link.client != number || link.service != .Files || link.server != g_volumes[volume].program {
			continue
		}
		root := string(link.root[:link.root_count])
		if root == "" || rest == root || (!link.single && len(rest) > len(root) && rest[:len(root)] == root && rest[len(root)] == '/') {
			return true
		}
	}
	return false
}

system_call :: proc "contextless" (op: proto.System_Op) -> bool {
	s.op = op
	intrinsics.atomic_store(&s.turn, .Requested)
	sys.event_raise(s.notify)
	for intrinsics.atomic_load(&s.turn) != .Answered {
		sys.event_wait(s.wake)
	}
	s.turn = .Idle
	return bool(s.ok)
}
