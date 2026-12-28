package init

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"

// What programs ask for. Nobody is trusted for what it is or where it came from: a program can pass on
// what it has itself, and nothing else. Security 3

FILES_MOST :: 16 // our choice: files and folders that one program is started with

// Handles all that are there. False if there were none, or only such that wait.
requests_handle :: proc "contextless" () -> (any: bool) {
	for &p, i in g_programs {
		requested := false
		if p.start != nil {
			_, requested = intrinsics.atomic_compare_exchange_strong(&p.start.request.turn, ipc.Turn.Requested, ipc.Turn.Handled)
		}
		if !requested {
			images_release(i) // it may have cancelled its request
			continue
		}
		op := intrinsics.volatile_load(&p.start.request.op)
		g_can_wait = op == .Run || op == .App || op == .Font || op == .Update
		error := request_handle(i, op, &p.start.request)
		waits := g_waits
		g_can_wait, g_waits = false, false
		if waits { // for a disk. It is done anew once there is news, or cancelled
			if p.start != nil {
				intrinsics.atomic_store(&p.start.request.turn, .Requested)
			}
			continue
		}
		any = true
		images_release(i)
		if p.start != nil {
			request_end(&p, error)
		}
		if v := &g_volumes[p.volume]; p.kind == .Volume && error == .None && v.state == .Starting && v.program == i {
			volume_ready(p.volume)
		}
	}
	return
}

// Lets a program go on that waits for what it has asked for.
request_end :: proc "contextless" (p: ^Program, error: ipc.Fs_Error) {
	p.start.request.error = error
	intrinsics.atomic_store(&p.start.request.turn, .Responded)
	sys.event_raise(p.wake)
}

request_handle :: proc "contextless" (number: int, op: ipc.Init_Op, r: ^ipc.Request) -> ipc.Fs_Error {
	p := &g_programs[number]
	id := intrinsics.volatile_load(&r.id)
	switch op {
	case .None:
	case .Ready: // requests_handle goes on with it. A service that started again says it as well
		return r.error
	case .Run:
		return run(number, r) if .Launch in p.grants else .Refused
	case .App: // Security 3.8
		if p.kind != .Wm || id > u32(max(ipc.App)) {
			return .Refused
		}
		@(static) args: [ipc.ARGS_BYTES_MOST]u8 // our copy, as the caller can still write there
		count := copy(args[:], r.text[:min(intrinsics.volatile_load(&r.text_count), ipc.ARGS_BYTES_MOST)])
		run, error := app_start(ipc.App(id), number, args[:count])
		if g_waits || error != .None {
			return error // and nothing is written, as the request may still be needed
		}
		r.id = run
	case .Stop:
		found := false
		for child, i in g_programs { // what the caller has started
			if child.task != 0 && child.parent == number && child.run == id && id != 0 {
				program_stop(i)
				found = true
			}
		}
		if .Stop_Windows in p.grants { // or the program behind a window
			for &link in g_links {
				if link.id == id && link.service == .Window {
					program_stop(link.client)
					found = true
				}
			}
		}
		return .None if found else .Not_Found
	case .Drop, .Choose:
		return files_delegate(r, .Dropped if op == .Drop else .Chosen) if p.kind == .Wm else .Refused
	case .Image:
		if .Clipboard not_in p.grants || g_wm < 0 || id == 0 || id > ipc.IMAGE_BYTES {
			return .Refused
		}
		for &link in g_links { // one at a time
			if link.id != 0 && link.client == number && link.service == .Image {
				link_close(&link)
			}
		}
		return .None if link_new(number, g_wm, .Image, size_of(ipc.Picture) + int(id)) != nil else .Full
	case .Net: // it does not get more this way than it has
		have, raw, routed := 0, false, false
		for link in g_links {
			if link.id != 0 && link.client == number && link.service == .Net && link.writable {
				have += 1
				raw ||= link.raw && !link.listens
				routed ||= link.routed // of the mesh: that one needs a connection for each machine, and all of them can do the same
			}
		}
		if have == 0 {
			return .Refused
		}
		link := net_link(number, raw = raw, listens = routed, routed = routed) if have < ipc.NETS_MOST else nil
		if link == nil {
			return .Full
		}
		r.id = link.id
	case .Close:
		for &link in g_links {
			if link.id == id && id != 0 && link.client == number && (link.service == .Files || link.service == .Image || link.service == .Net) {
				link_close(&link)
				return .None
			}
		}
		return .Not_Found
	case .Clock:
		if .Clock not_in p.grants {
			return .Refused
		}
		return clock_set(intrinsics.volatile_load(&p.start.unix_start))
	case .Backdrop:
		if p.kind != .Wm {
			return .Refused
		}
		@(static) path: [ipc.PATH_BYTES_MOST]u8 // our copy, as above
		at := 0
		word, _ := ipc.word_next(path[:copy(path[:], r.text[:min(intrinsics.volatile_load(&r.text_count), len(path))])], &at)
		return backdrop_set(word)
	case .Font: // for anyone: all can read it, and nobody can change it. Security 3.17
		if id > u32(max(ipc.Font_Name)) {
			return .Refused
		}
		font := font_load(ipc.Font_Name(id))
		if font.region == 0 {
			return .Not_Found
		}
		there: sys.Handle
		if !grant(p, font.region, {.Read}, &there) {
			return .Full
		}
		r.id, r.text_count = u32(there), font.bytes
	case .Reboot, .Halt: // the user, in a menu or at a prompt
		if .Power not_in p.grants {
			return .Refused
		}
		update_finish()
		log_finish()
		kernel_request(.Reboot if op == .Reboot else .Halt)
	case .Leave:
		if .Power not_in p.grants || g_wm < 0 || id > 1 {
			return .Refused
		}
		return .None if message_push_optional(g_wm, &{kind = .Leave, id = id}) else .Full
	case .Update: // Security 3.25
		if p.kind not_in BRIDGES || id > 2 {
			return .Refused
		}
		if id == 2 {
			log_finish()
			kernel_request(.Reboot)
			return .Broken
		}
		update_run(writes = false) or_return // it says what is wrong while everything still is as it was
		if id == 0 {
			g_update_waits = true
			return .None
		}
		return update_run(writes = true)
	case .Remote:
		return remote_handle(p, r)
	}
	return .None
}

// Our choice: files and folders that one program has been given while it runs. It gives back what it is done with. So
// one that never does cannot take all the connections that a volume can have.
GIVEN_MOST :: 2 * ipc.DROPS_MOST

// The user has dragged files from one window to another, or has chosen them there for it. What they are is what the first
// program said, and it can only name what it has itself; that it was the user, and to where, is what the window manager
// says. A file need not be there yet: the other one can make it then, and nothing beside it. Security 3.19, 3.32
files_delegate :: proc "contextless" (r: ^ipc.Request, how: ipc.Given) -> ipc.Fs_Error {
	from, to := -1, -1
	for link in g_links {
		if link.id != 0 && link.service == .Window {
			from = link.client if link.id == intrinsics.volatile_load(&r.id) else from
			to = link.client if link.id == u32(intrinsics.volatile_load(&r.stages)) else to
		}
	}
	if from < 0 || to < 0 || from == to {
		return .Not_Found
	}
	@(static) text: [ipc.DRAG_BYTES]u8 // our copy, as the caller can still write there
	path: [ipc.PATH_BYTES_MOST]u8
	count := copy(text[:], r.text[:min(intrinsics.volatile_load(&r.text_count), ipc.DRAG_BYTES)])
	reads := .Read_Only in intrinsics.volatile_load(&r.flags)
	has := 0
	for link in g_links {
		has += 1 if link.id != 0 && link.client == to && link.given != .No else 0
	}
	given := u32(0)
	defer r.id = given
	for at := 0; at < count && given < ipc.DROPS_MOST; {
		word, there := ipc.word_next(text[:count], &at)
		if !there || word == "" || word[0] != ipc.FILE_MARK && word[0] != ipc.FOLDER_MARK {
			return .Refused
		}
		d := delegation_find(from, word, path[:]) or_return
		if how == .Chosen && !d.single && d.writable && !reads && ipc.is_started_from(d.path) {
			return .Refused // the chooser says so before
		}
		want := Link{volume = d.volume, single = d.single, writable = d.writable && !reads, given = how}
		if has + int(given) >= GIVEN_MOST || link_new(to, g_volumes[d.volume].program, .Files, size_of(ipc.Fs_Channel), want, d.path) == nil {
			return .Full
		}
		given += 1
	}
	return .None
}

// -- Programs of the system that the window manager opens. This table is all it can ask for --

// What each gets. Its program is in ipc.app_names
App :: struct {
	kind:    Kind,
	grants:  ipc.Run_Flags, // .Audio: if the machine has a sound card
	folders: bool, // it gets `folder` of every volume, first the one that the machine started from
	folder:  string,
	overlay: bool, // its window is above the tiles, in the middle
	corner:  bool, // or above them in the corner of the screen, and it gets the settings to keep its own there
	shows:   string, // one file on the system volume, only to read
	cells:   [2]u16, // enough for its window, in characters. It floats then. Services 5.18
	finds:   bool, // the first volume that can be written as well, for what the user looks for there
	keeps:   string, // a folder that it can write to, on one volume
	screen:  bool, // no window: it gets a picture of the screen
	records: bool, // it gets all that is to be seen and heard, and the settings to keep its own there
	browses: bool, // it gets the network, and what it keeps of the web
	state:   string, // one file of its own that it can write, at the top of that volume
	online:  bool, // it gets the network, and learns whether there is one
	reminds: bool, // no window: it only reads what it `keeps`, and the alarms, and tells the window manager
	chooses: bool, // it changes the settings, and gets what it needs for that and nothing else of the user
}

READ_STATE_FILE :: "read_state.ini" // of `read`, which finds it by this name. Services 50.17
SCORES_FILE     :: "scores.ini" // which the games share. Services 35.8

@(rodata)
APPS := [ipc.App]App {
	.Terminal   = {kind = .Terminal},
	.Files      = {kind = .Program, grants = {.Launch, .Audio, .Clipboard, .Gpu}, folders = true},
	.Launcher   = {kind = .Program, grants = {.Launch, .Audio, .Clipboard, .Gpu}, folders = true, folder = ipc.PROGRAMS_FOLDER, overlay = true, finds = true},
	.Monitor    = {kind = .Program, grants = {.Telemetry, .Clipboard}},
	.Doom       = {kind = .Program, grants = {.Audio}, keeps = "doom"},
	.Mines      = {kind = .Program, state = SCORES_FILE},
	.Tetris     = {kind = .Program, grants = {.Audio}, state = SCORES_FILE},
	.Solitaire  = {kind = .Program, state = SCORES_FILE},
	.Chess      = {kind = .Program, grants = {.Clipboard, .Audio}},
	.Wallpapers = {kind = .Program, grants = {.Launch, .Wallpaper}, folders = true, folder = "wallpapers", overlay = true},
	.Screenshot = {kind = .Program, grants = {.Clipboard}, keeps = "screenshots", screen = true},
	.Settings   = {kind = .Program, cells = {92, 34}, grants = {.Telemetry, .Power, .Remote, .Clipboard}, chooses = true},
	.Calendar   = {kind = .Program, grants = {.Clipboard}, keeps = "calendar"},
	.Calc       = {kind = .Program, cells = {56, 26}, grants = {.Clipboard}},
	.Clock      = {kind = .Program, cells = {64, 26}, grants = {.Audio, .Clipboard}, state = ipc.ALARMS_FILE},
	.Notes      = {kind = .Program, grants = {.Launch, .Clipboard}, keeps = "notes"},
	.Glyphs     = {kind = .Program, cells = {92, 34}, grants = {.Clipboard}, state = "glyphs.ini"},
	.Maps       = {kind = .Program, grants = {.Clipboard}, keeps = "maps", online = true},
	.Storage    = {kind = .Program, grants = {.Launch, .Clipboard}, folders = true},
	.Paint      = {kind = .Program, grants = {.Clipboard}, keeps = "pictures"},
	.Sheet      = {kind = .Program, grants = {.Clipboard}, keeps = "sheets"},
	.View       = {kind = .Program, grants = {.Clipboard}, keeps = "pictures"},
	.Read       = {kind = .Program, grants = {.Clipboard}, keeps = "documents", state = READ_STATE_FILE},
	.Browse     = {kind = .Program, grants = {.Clipboard, .Launch}, keeps = "downloads", browses = true},
	.Record     = {kind = .Program, grants = {.Launch, .Audio}, keeps = "videos", records = true},
	.Guide      = {kind = .Program, corner = true},
	.Sample     = {kind = .Program, grants = {.Clipboard}, shows = ipc.SAMPLE_FILE},
	.Chooser    = {kind = .Program, grants = {.Clipboard}, folders = true, overlay = true},
	.Edit       = {kind = .Program, grants = {.Clipboard}},
	.Play       = {kind = .Program, grants = {.Audio}, keeps = "videos"}, // for clips
	.Inspect    = {kind = .Program, grants = {.Clipboard}},
	.Compare    = {kind = .Program},
	.Remind     = {kind = .Program, grants = {.Audio}, keeps = "calendar", reminds = true},
}

// By the name of a program of the system, or of a connection that stands for a file
memory_part :: proc "contextless" (name: string) -> int {
	return MEMORY_PART_BROWSE if name == "browse" else MEMORY_PART
}

app_start :: proc "contextless" (which: ipc.App, parent: int, args: []u8) -> (id: u32, error: ipc.Fs_Error) {
	app, name := &APPS[which], ipc.app_names[which]
	image := image_named(name)
	if image == 0 {
		return 0, g_start_error
	}
	if own := volume_own(); app.keeps != "" && own >= 0 {
		// A volume is asked for one thing at a time, and all of this is done anew until both are there.
		@(static) has_sites: bool
		if app.browses && !has_sites {
			folder_make(own, "sites")
			has_sites = !g_waits
		}
		if !g_waits {
			folder_make(own, app.keeps)
		}
		if g_waits {
			return 0, .Busy
		}
		has_sites = false // the user may delete it, so the next one looks again
	}
	number := program_new(app.kind, image, args, parent, brief = app.overlay || app.screen, part = memory_part(name))
	if number < 0 {
		return 0, g_start_error
	}
	g_next_id += 1
	id = g_next_id
	g_programs[number].run = id
	name_set(number, name)
	if !app_connect(number, app) || g_waits { // all of it is done anew then
		program_discard(number)
		return 0, g_start_error
	}
	program_start(number)
	return id, .None
}

app_connect :: proc "contextless" (number: int, app: ^App) -> bool {
	g_programs[number].grants = app.grants - {.Audio} // the connection stands for that
	if app.kind == .Terminal {
		terminal_links(number) or_return
	} else if .Telemetry in app.grants {
		telemetry_grant(number) or_return
	}
	if .Audio in app.grants && g_audio >= 0 {
		audio_link(number) or_return
	}
	if app.folders {
		for i in -1 ..< len(g_volumes) {
			volume := g_boot if i < 0 else i
			if volume >= 0 && g_volumes[volume].state == .Ready && (i < 0 || i != g_boot) {
				volume_link(number, volume, app.folder) or_return
			}
		}
	}
	if app.chooses {
		chooser_connect(number) or_return
	}
	if app.browses {
		browser_connect(number) or_return
	}
	if app.finds {
		for v, i in g_volumes {
			if v.state == .Ready && v.writable {
				volume_link(number, i) or_return
				break
			}
		}
	}
	if app.keeps != "" {
		keeping_connect(number, app.keeps, writable = !app.reminds) or_return
	}
	if app.online {
		p := &g_programs[number]
		p.told = true
		p.start.net_status, p.start.audio_status = status_of(g_net), status_of(g_audio)
		if g_net >= 0 && net_link(number) == nil {
			return false
		}
	}
	if app.state != "" {
		first_link(number, app.state, writable = true) or_return
	}
	if app.records {
		recorder_connect(number, app.keeps) or_return
	}
	if app.corner {
		first_link(number, ipc.SETTINGS_FILE, writable = true) or_return
	}
	if app.shows != "" && !system_link(number, app.shows) {
		return false
	}
	if app.reminds {
		return first_link(number, ipc.ALARMS_FILE, writable = false) && link_new(number, g_wm, .Agenda, size_of(ipc.Agenda)) != nil
	}
	return picture_link(number, .Screenshot) if app.screen else window_link(number, app.overlay, app.corner, app.cells)
}

// One file on the first volume that can be written. Without such a volume there is nothing to give.
first_link :: proc "contextless" (number: int, file: string, writable: bool) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			return files_link(number, i, file, single = true, writable = writable) != nil
		}
	}
	return true
}

// The file with the settings, the pictures for behind the windows, the volume of all, and how the network is.
// Security 3.8
chooser_connect :: proc "contextless" (number: int) -> bool {
	p := &g_programs[number]
	p.told = true
	p.start.net_status, p.start.audio_status = status_of(g_net), status_of(g_audio)
	found := false
	for v, i in g_volumes {
		if v.state == .Ready && v.writable && !found {
			if files_link(number, i, ipc.SETTINGS_FILE, single = true, writable = true) == nil {
				return false
			}
			found = true
		}
	}
	for v, i in g_volumes {
		if v.state == .Ready {
			if files_link(number, i, "wallpapers", single = false, writable = false) == nil {
				return false
			}
		}
	}
	return (g_net < 0 || net_link(number, only_status = true) != nil) && (g_audio < 0 || audio_link(number, loud = true))
}

// The network, three files and a folder of its own, which are the bookmarks, the cookies, the history and what sites keep,
// that nobody else who is started by name gets to see, and the settings, to keep its own there. It can read one page from the disk as well. Security 3.22
browser_connect :: proc "contextless" (number: int) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			for name in ([4]string{"bookmarks.ini", "cookies.ini", "history.ini", ipc.SETTINGS_FILE}) {
				if files_link(number, i, name, single = true, writable = true) == nil {
					return false
				}
			}
			if files_link(number, i, "sites", single = false, writable = true) == nil {
				return false
			}
			break
		}
	}
	return system_link(number, ipc.WELCOME_FILE) && (g_net < 0 || net_link(number) != nil)
}

// One file on the volume that the machine started from, only to read.
system_link :: proc "contextless" (number: int, file: string) -> bool {
	return g_boot < 0 || files_link(number, g_boot, file, single = true, writable = false) != nil
}

// Pictures of the screen, the sound of all, the file with the settings, and its folder once more, as it can write two
// files at once, by which it can also ask how long there is room. Security 3.18
recorder_connect :: proc "contextless" (number: int, folder: string) -> bool {
	return first_link(number, ipc.SETTINGS_FILE, writable = true) &&
	       keeping_connect(number, folder, room = true) &&
	       link_new(number, g_wm, .Capture, ipc.CAPTURE_BYTES) != nil &&
	       (g_audio < 0 || link_new(number, g_audio, .Tap, size_of(ipc.Audio_Tap)) != nil)
}

// The folder where an app keeps its files, on the first volume that can be written. app_start has made it.
keeping_connect :: proc "contextless" (number: int, folder: string, room := false, writable := true) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			return link_new(number, v.program, .Files, size_of(ipc.Fs_Channel), {volume = i, writable = writable, room = room}, folder) != nil
		}
	}
	g_start_error = .No_Volume
	return false
}

// -- Programs that others start --

// What a program can pass on. Security 3.4
flags_held :: proc "contextless" (number: int) -> ipc.Run_Flags {
	held := g_programs[number].grants - NEVER_PASSED + {.Pipes, .Read_Only} // those only lead to whoever asks, or take away
	for &link in g_links {
		if link.id != 0 && link.client == number {
			#partial switch link.service {
			case .Net:
				if link.writable { // or else it only sees the state of the network
					held += {.Net, .Tcp} if link.raw else {.Net}
				}
			case .Audio: held += {.Audio}
			}
		}
	}
	return held
}

// Starts up to STAGES_MOST programs in a row, or none of them.
run :: proc "contextless" (parent: int, r: ^ipc.Request) -> ipc.Fs_Error {
	@(static) text: [ipc.ARGS_BYTES_MOST]u8 // our copy, as the caller can still write there
	count := copy(text[:], r.text[:min(intrinsics.volatile_load(&r.text_count), ipc.ARGS_BYTES_MOST)])
	stages, flags := intrinsics.volatile_load(&r.stages), intrinsics.volatile_load(&r.flags)
	if stages < 1 || stages > ipc.STAGES_MOST || (stages > 1 && .Pipes not_in flags) || flags - flags_held(parent) != {} {
		return .Refused
	}
	if .Wallpaper in flags && (flags != {.Wallpaper} || stages != 1) { // whoever draws that has nothing else
		return .Refused
	}
	g_next_id += 1
	id := g_next_id
	made: [ipc.STAGES_MOST]int
	have := 0
	error := ipc.Fs_Error.None
	at := 0
	for stage in 0 ..< stages {
		number: int
		if number, error = stage_new(parent, id, text[:count], &at, flags); error != .None {
			break
		}
		g_programs[number].stage = stage
		made[have] = number
		have += 1
	}
	if error == .None && .Pipes in flags && !pipes_connect(parent, id, made[:have]) {
		error = g_start_error
	}
	for number in made[:have] {
		if error == .None && !g_waits { // or all of it is done anew
			program_start(number)
		} else {
			program_discard(number)
		}
	}
	r.id = id
	return error
}

// Part of a volume that a caller has named by a connection of its own.
Delegation :: struct {
	volume:           int,
	single, writable: bool,
	path:             string, // from the top of the volume
}

// Makes the next program of a request, up to its first instruction, with all that it is given.
stage_new :: proc "contextless" (parent: int, id: u32, text: []u8, at: ^int, flags: ipc.Run_Flags) -> (number: int, error: ipc.Fs_Error) {
	@(static) args: [ipc.ARGS_BYTES_MOST]u8
	name, there := ipc.word_next(text, at)
	if !there || name == "" {
		return -1, .Refused
	}
	kind, grants := Kind.Program, flags & {.Telemetry, .Launch, .Clipboard, .Record, .Gpu}
	recalls := false
	image: sys.Handle
	switch {
	case name[0] == ipc.FILE_MARK:
		path: [ipc.PATH_BYTES_MOST]u8
		file := delegation_find(parent, name, path[:]) or_return
		image = image_load(parent, file.volume, file.path)
	case name == "terminal" && .Pipes not_in flags: // it has more than anybody else could pass on
		if k := g_programs[parent].kind; k != .Terminal && k not_in BRIDGES {
			return -1, .Refused
		}
		kind = .Terminal
		image = image_named(name)
	case:
		// The clipboard comes with a name: only these ask for it by their own keys, and
		// `browse` and `bridge` start them without it.
		grants += {.Clipboard} if name == "edit" || name == "view" || name == "read" || name == "browse" || name == "sheet" else {}
		image = image_named(name)
		recalls = name == "read" // where its documents were left is for it alone, too. Security 3.28
	}
	if image == 0 {
		return -1, g_start_error
	}

	delegations: [FILES_MOST]Delegation
	used, count := args_read(parent, text, at, args[:], &delegations) or_return
	if .Wallpaper in flags && (count != 1 || !delegations[0].single) {
		return -1, .Refused
	}
	number = program_new(kind, image, args[:used], parent, brief = flags & {.Pipes, .Screen, .Wallpaper} != {}, part = memory_part(name))
	if number < 0 {
		return -1, g_start_error
	}
	g_programs[number].run, g_programs[number].grants = id, grants
	name_set(number, name)
	if !stage_connect(number, delegations[:count], flags) || (recalls && !first_link(number, READ_STATE_FILE, writable = true)) {
		program_discard(number)
		return -1, g_start_error
	}
	return number, .None
}

// Reads the arguments of one program, up to an empty word or the end of the request. What the caller
// names by a connection is written as a whole path for people, and collected in `delegations`.
args_read :: proc "contextless" (parent: int, text: []u8, at: ^int, args: []u8, delegations: ^[FILES_MOST]Delegation) -> (used, count: int, error: ipc.Fs_Error) {
	path: [ipc.PATH_BYTES_MOST]u8
	for {
		word := ipc.word_next(text, at) or_break
		if word == "" {
			break
		}
		if word[0] >= ipc.FILE_MARK && word[0] <= ipc.FOLDER_READ_MARK {
			if count == len(delegations) {
				return 0, 0, .Refused
			}
			d := delegation_find(parent, word, path[:]) or_return
			used += len(fmt.bprintf(args[used:], "%i:/", g_volumes[d.volume].number))
			start := used
			used += copy(args[used:], d.path)
			d.path = string(args[start:used])
			delegations[count] = d
			count += 1
		} else {
			used += copy(args[used:], word)
		}
		if used == len(args) {
			return 0, 0, .Refused // it may have been cut
		}
		args[used] = 0
		used += 1
	}
	return
}

stage_connect :: proc "contextless" (number: int, delegations: []Delegation, flags: ipc.Run_Flags) -> bool {
	if g_programs[number].kind == .Terminal {
		terminal_links(number) or_return
		return window_link(number)
	}
	if .Wallpaper in flags {
		return backdrop_connect(number, delegations[0])
	}
	for d in delegations {
		if files_link(number, d.volume, d.path, d.single, d.writable && .Read_Only not_in flags) == nil {
			return false
		}
	}
	if .Gpu in flags {
		gpu_link(number)
	}
	return (.Pipes in flags || window_link(number)) &&
	       (flags & {.Net, .Tcp} == {} || net_link(number, raw = .Tcp in flags) != nil) &&
	       (.Audio not_in flags || audio_link(number)) &&
	       (.Telemetry not_in flags || telemetry_grant(number)) &&
	       (.Record not_in flags || recorder_link(number)) &&
	       (.Screen not_in flags || picture_link(number, .Screenshot))
}

/*
Finds what a caller means by "<mark><number of its connection>:<path below it>". The number is worth
nothing in the hands of another program. The path goes behind the root of that connection, and as no
part of it can lead up, there is nothing to compare and no name to be mistaken about. Security 3.3
*/
delegation_find :: proc "contextless" (caller: int, word: string, into: []u8) -> (found: Delegation, error: ipc.Fs_Error) {
	id, digits := fmt.read_u64(word[1:])
	at := 1 + digits
	if at >= len(word) || word[at] != ':' {
		return {}, .Refused
	}
	below, single := word[at + 1:], word[0] == ipc.FILE_MARK || word[0] == ipc.FILE_READ_MARK
	writable := word[0] == ipc.FILE_MARK || word[0] == ipc.FOLDER_MARK
	for &link in g_links {
		if link.id == 0 || u64(link.id) != id || link.client != caller || link.service != .Files {
			continue
		}
		if !ipc.path_is_below(below) || (link.single && (below != "" || !single)) {
			return {}, .Refused
		}
		count := copy(into, link.root[:link.root_count])
		if count > 0 && below != "" {
			count += copy(into[count:], "/")
		}
		if count + len(below) > len(into) {
			return {}, .Refused
		}
		count += copy(into[count:], below)
		return {link.volume, single, link.writable && writable, string(into[:count])}, .None
	}
	return {}, .Refused
}

// Asks the kernel. Kernel ABI 6.4
kernel_request :: proc "contextless" (op: ipc.System_Op) -> bool {
	s.op = op
	intrinsics.atomic_store(&s.turn, .Requested)
	sys.event_raise(s.notify)
	for intrinsics.atomic_load(&s.turn) != .Responded {
		sys.event_wait(s.wake)
	}
	sys.event_raise(s.wake) // whatever else that was for
	s.turn = .Idle
	return bool(s.ok)
}
