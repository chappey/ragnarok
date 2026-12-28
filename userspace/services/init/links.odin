package init

import "base:intrinsics"
import "lib:ipc"
import "lib:math"
import "lib:sys"

// Connections. Each is memory that two programs share, and the event that wakes the other one. A row here
// is what a program may do: whoever asks for something is asked for its rows, never for its name.
// Services 2.2, Security 3

LINKS_MOST :: 512 // our choice
// Our choices: of one service, and of the window manager. Each of the latter can have two messages in the queue, that its
// window is gone and why. When a service starts again it finds one for each, and up to 6 more: the window manager gets
// the screen, its pixels, the keyboard, sound, the network and its settings.
CLIENTS_MOST    :: 56
CLIENTS_MOST_WM :: 48 // of which PROGRAMS_LEFT keeps some
#assert(CLIENTS_MOST < ipc.CLIENTS_MOST && CLIENTS_MOST + 8 <= ipc.MESSAGES_MOST && 2 * CLIENTS_MOST_WM + 8 <= ipc.MESSAGES_MOST)

// A connection. It outlives a server that ends, and not a client.
Link :: struct {
	id:             u32, // 0: a free row
	service:        ipc.Service,
	client, server: int, // programs; a client of -1 is init
	region:         sys.Handle,
	pages:          u32,
	writable:       bool, // Files. Audio: it can set the volume of all. Net: it can do more than ask for Status
	overlay:        bool, // Window
	corner:         bool, // Window
	clipboard:      bool, // Window
	cells:          [2]u16, // Window
	given:          ipc.Given, // Files
	raw:            bool, // Net: it can open connections of any kind
	listens:        bool, // Net: others can connect to it
	routed:         bool, // Net: also from beyond our link
	tunes:          bool, // Net: it can say which wireless network the machine is in
	// Files: what the client is confined to
	volume:         int,
	single:         bool, // one file, or something that is treated as one
	room:           bool, // it can ask how much room the volume has, though it only has a part of that
	root_count:     int,
	root:           [ipc.PATH_BYTES_MOST]u8,
}

g_links: [LINKS_MOST]Link

// Puts a message into a program's queue. One that has not started again yet needs none: it is told then.
message_push :: proc "contextless" (to: int, m: ^ipc.Message) -> bool {
	p := &g_programs[to]
	if p.start == nil {
		return true
	}
	q := &p.start.messages
	at := q.pushed
	if at - intrinsics.atomic_load(&q.popped) >= ipc.MESSAGES_MOST {
		sys.task_stop(p.task) // it does not listen
		return false
	}
	q.items[at % ipc.MESSAGES_MOST] = m^
	intrinsics.atomic_store(&q.pushed, at + 1)
	return sys.event_raise(p.wake) == .None
}

// As message_push, for what is only good to know: it is left out if the rest of the queue may be needed for connections
// that end, as a program whose queue is full is stopped.
message_push_optional :: proc "contextless" (to: int, m: ^ipc.Message) -> bool {
	start := g_programs[to].start
	if start != nil && int(start.messages.pushed - intrinsics.atomic_load(&start.messages.popped)) + CLIENTS_MOST + 2 <= ipc.MESSAGES_MOST {
		return message_push(to, m)
	}
	return false
}

hardware_connect :: proc "contextless" (number: int, service: ipc.Service, hardware: ipc.Interface) -> bool {
	p := &g_programs[number]
	m := ipc.Message{kind = .Connect, service = service, pages = u32(hardware.pages)}
	grant(p, hardware.region, {.Read, .Write}, &m.region) or_return
	grant(p, hardware.arrived, {.Read}, &m.arrived) or_return
	grant(p, hardware.notify, {.Write}, &m.peer) or_return
	return message_push(number, &m)
}

pixels_connect :: proc "contextless" (number: int) -> bool {
	m := ipc.Message{kind = .Connect, service = .Pixels, pages = u32(s.pixels_pages)}
	grant(&g_programs[number], s.pixels, {.Write_Combining} if s.screen.direct else {.Read, .Write}, &m.region) or_return
	return message_push(number, &m)
}

// Connects a client to a service by new memory. `want` has what only some services need. Nil, and
// nothing has changed for the client, if it is not possible.
link_new :: proc "contextless" (client, server: int, service: ipc.Service, bytes: int, want := Link{}, root := "") -> ^Link {
	if server < 0 || len(root) > ipc.PATH_BYTES_MOST {
		return nil
	}
	clients := 0
	for &link in g_links {
		clients += 1 if link.id != 0 && link.server == server else 0
	}
	each := 2 if server == g_wm else 1
	if clients >= (CLIENTS_MOST_WM if server == g_wm else CLIENTS_MOST) {
		return nil
	}
	// Each connection keeps room for what is said when it ends, so no client can fill the queue.
	if to := g_programs[server].start; to != nil && int(to.messages.pushed - intrinsics.atomic_load(&to.messages.popped)) + each * (clients + 1) > ipc.MESSAGES_MOST {
		return nil
	}
	for &link in g_links {
		if link.id != 0 {
			continue
		}
		pages := pages_of(u64(bytes))
		region, error := sys.region_new(pages)
		if error != .None {
			start_error_set(error)
			return nil
		}
		link = want
		if link.id == 0 {
			g_next_id += 1
			link.id = g_next_id
		}
		link.service, link.client, link.server = service, client, server
		link.region, link.pages = region, u32(pages)
		link.root_count = copy(link.root[:], root)
		if !link_send(&link, server = true) || !link_send(&link, server = false) {
			link_close(&link)
			return nil
		}
		return &link
	}
	return nil
}

link_send :: proc "contextless" (link: ^Link, server: bool, restored := false) -> bool {
	to, other := link.server if server else link.client, link.client if server else link.server
	if to < 0 || g_programs[to].task == 0 {
		return true // that is init itself, or it is told when it starts again
	}
	p := &g_programs[to]
	m := ipc.Message{
		kind = .Connect, service = link.service, id = link.id, pages = link.pages,
		writable = b32(link.writable), single = b32(link.single), restored = b32(restored),
		overlay = b32(link.overlay), corner = b32(link.corner), clipboard = b32(link.clipboard), given = link.given,
		raw = b32(link.raw), listens = b32(link.listens), routed = b32(link.routed), tunes = b32(link.tunes),
	}
	if link.service == .Files {
		m.volume = g_volumes[link.volume].number
	}
	if link.service == .Window {
		m.cells = link.cells
	}
	if link.service == .Image && server {
		m.code = g_programs[link.client].run
	}
	m.room = b32(link.room || (link.service == .Files && !link.single && link.root_count == 0))
	m.text_count = u32(copy(m.text[:], link.root[:link.root_count]))
	if link.service == .Window && server {
		m.text_count = u32(copy(m.text[:], ipc.name_text(&g_programs[link.client].name)))
	}
	// What all play is the only thing here that nobody can answer.
	rights := sys.Rights{.Read} if link.service == .Tap && !server else {.Read, .Write}
	grant(p, link.region, rights, &m.region) or_return
	grant(p, g_programs[other].wake if other >= 0 else s.wake, {.Write}, &m.peer) or_return
	return message_push(to, &m)
}

link_close :: proc "contextless" (link: ^Link) {
	m := ipc.Message{kind = .Disconnect, id = link.id}
	message_push(link.server, &m)
	sys.handle_close(link.region)
	link^ = {}
}

// -- What each service needs to know --

files_link :: proc "contextless" (client, volume: int, root: string, single, writable: bool) -> ^Link {
	return link_new(client, g_volumes[volume].program, .Files, size_of(ipc.Fs_Channel), {volume = volume, single = single, writable = writable}, root)
}

// The one file that the window manager can read, or that the network service has, on the first volume that can be
// written. It need not be there.
own_link :: proc "contextless" (service: int, file: string, writable := false) {
	for &link in g_links {
		if link.id != 0 && link.client == service && link.service == .Files {
			return
		}
	}
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			files_link(service, i, file, single = true, writable = writable) // either is better without it than not at all
			return
		}
	}
}

volume_link :: proc "contextless" (client, volume: int, root := "") -> bool {
	return files_link(client, volume, root, single = false, writable = g_volumes[volume].writable) != nil
}

// A window has the number of the run of its program, so that whoever started that can tell which it is.
window_link :: proc "contextless" (client: int, overlay := false, corner := false, cells := [2]u16{}) -> bool {
	font_grant(client) or_return
	return link_new(client, g_wm, .Window, window_bytes(), {id = g_programs[client].run, overlay = overlay, corner = corner, cells = cells, clipboard = .Clipboard in g_programs[client].grants}) != nil
}

// Room for a picture as large as a monitor, in steps, so that one that grows slowly does not need new memory over and
// over.
window_bytes :: proc "contextless" () -> int {
	STEP :: 4 * 1024 * 1024 // our choice
	width, height := ipc.screen_most(&g_screen)
	pixels := int(width) * int(height) * size_of(u32)
	return size_of(ipc.Window) + math.ceil_div(pixels, STEP) * STEP
}

// Gives larger memory to the windows that need it. Where there is none, the window keeps what it has.
windows_grow :: proc "contextless" () {
	pages := pages_of(u64(window_bytes()))
	for &link in g_links {
		if link.id == 0 || link.service != .Window || u64(link.pages) >= pages {
			continue
		}
		region, error := sys.region_new(pages)
		if error != .None {
			continue
		}
		sys.handle_close(link.region)
		link.region, link.pages = region, u32(pages)
		if !link_send(&link, server = true) || !link_send(&link, server = false) {
			sys.task_stop(g_programs[link.client].task) // the two would not share anything any more. The user is told
		}
	}
}

net_link :: proc "contextless" (client: int, only_status := false, raw := false, listens := false, routed := false, tunes := false) -> ^Link {
	return link_new(client, g_net, .Net, size_of(ipc.Net_Channel), {writable = !only_status, raw = raw, listens = listens, routed = routed, tunes = tunes})
}

recorder_link :: proc "contextless" (client: int) -> bool {
	return link_new(client, g_wm, .Recorder, size_of(ipc.Recorder)) != nil
}

KINDS_LOUD :: bit_set[Kind]{.Terminal, .Wm} // they can set the volume of all

// A program draws by itself if this cannot be, so nobody has to know.
gpu_link :: proc "contextless" (client: int) {
	link_new(client, g_gpu, .Gpu, ipc.GPU_LINK_BYTES)
}

audio_link :: proc "contextless" (client: int, loud := false) -> bool {
	return link_new(client, g_audio, .Audio, size_of(ipc.Audio_Stream), {writable = loud || g_programs[client].kind in KINDS_LOUD}) != nil
}

terminal_links :: proc "contextless" (number: int) -> bool {
	return user_links(number, TERMINAL_GRANTS)
}

// All volumes, the network and sound. A machine without a card has no such service, which is no error.
user_links :: proc "contextless" (number: int, grants: ipc.Run_Flags) -> bool {
	g_programs[number].grants = grants
	telemetry_grant(number) or_return
	for v, i in g_volumes {
		if v.state == .Ready {
			volume_link(number, i) or_return
		}
	}
	return (g_net < 0 || net_link(number, raw = true, tunes = true) != nil) && (g_audio < 0 || audio_link(number))
}

// Between each two of them a pipe, and one at either end for the parent.
pipes_connect :: proc "contextless" (parent: int, id: u32, stages: []int) -> bool {
	PAGES :: size_of(ipc.Pipe) / sys.PAGE_BYTES
	for stage in stages {
		g_programs[stage].piped = true
	}
	for i in 0 ..= len(stages) {
		writer := stages[i - 1] if i > 0 else parent
		reader := stages[i] if i < len(stages) else parent
		region, error := sys.region_new(PAGES)
		if error != .None {
			return false
		}
		defer sys.handle_close(region) // those two have it now
		for to, side in ([2]int{writer, reader}) {
			p := &g_programs[to]
			m := ipc.Message{kind = .Connect, service = .Output if side == 0 else .Input, id = id, pages = PAGES}
			grant(p, region, {.Read, .Write}, &m.region) or_return
			grant(p, g_programs[reader if side == 0 else writer].wake, {.Write}, &m.peer) or_return
			message_push(to, &m) or_return
		}
	}
	return true
}
