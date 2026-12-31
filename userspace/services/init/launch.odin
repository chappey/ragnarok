package init

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"

// Requests of programs. A program's name and origin count for nothing: it can delegate what it holds
// itself, and nothing else. [doc:security#3]

FILES_MOST :: 16 // our choice: files and folders passed to one program at its start

// Handles all pending requests. False if there were none, or all are waiting for a disk.
requests_handle :: proc "contextless" () -> (any: bool) {
	for &p, i in g_programs {
		requested := false
		if p.start != nil {
			_, requested = intrinsics.atomic_compare_exchange_strong(&p.start.request.turn, ipc.Turn.Requested, ipc.Turn.Handled)
		}
		if !requested {
			images_release(i) // it may have cancelled
			continue
		}
		op := intrinsics.volatile_load(&p.start.request.op)
		g_can_wait = op == .Run || op == .App || op == .Font || op == .Update
		error := request_handle(i, op, &p.start.request)
		waits := g_waits
		g_can_wait, g_waits = false, false
		if waits { // for a disk. It is retried after the next event, unless cancelled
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

// Responds to a program's request.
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
	case .Ready: // requests_handle does the rest. A restarted service sends it too
		return r.error
	case .Run:
		return run(number, r) if .Launch in p.grants else .Refused
	case .App: // [doc:security#3] (3.8)
		if p.kind != .Wm || id > u32(max(ipc.App)) {
			return .Refused
		}
		@(static) args: [ipc.ARGS_BYTES_MOST]u8 // our copy, as the caller can still write there
		count := copy(args[:], r.text[:min(intrinsics.volatile_load(&r.text_count), ipc.ARGS_BYTES_MOST)])
		run, error := app_start(ipc.App(id), number, args[:count])
		if g_waits || error != .None {
			return error // `r` stays as it is, as the request may be retried
		}
		r.id = run
	case .Stop:
		found := false
		for child, i in g_programs { // the caller's own children
			if child.task != 0 && child.parent == number && child.run == id && id != 0 {
				program_stop(i)
				found = true
			}
		}
		if .Stop_Windows in p.grants { // or the owner of a window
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
	case .Net: // another connection with the rights of those it has
		have, raw, routed := 0, false, false
		for link in g_links {
			if link.id != 0 && link.client == number && link.service == .Net && link.writable {
				have += 1
				raw ||= link.raw && !link.listens
				routed ||= link.routed // the mesh needs one for each machine, all with the same rights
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
	case .Font: // for any program, read-only. [doc:security#3] (3.17)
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
	case .Reboot, .Halt: // from the power menu or a terminal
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
	case .Update: // [doc:security#3] (3.25)
		if p.kind not_in BRIDGES || id > 2 {
			return .Refused
		}
		if id == 2 {
			log_finish()
			kernel_request(.Reboot)
			return .Broken
		}
		update_run(writes = false) or_return // checks everything before anything changes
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

// Our choice: files and folders that a running program can be given and has not closed yet, so that one
// program cannot use up a volume's connections.
GIVEN_MOST :: 2 * ipc.DROPS_MOST

// Gives files to a running program, after the user dropped them on its window or picked them in the chooser. The
// window manager vouches for the user and the target. The source program names the files, and can only name what it
// holds itself. A file need not exist: the target can then create it, and nothing beside it.
// [doc:security#3] (3.19, 3.32)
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
		writable := d.writable && !reads
		if writable && !d.single && ipc.is_started_from(d.path) { // it could change what runs next
			if how == .Chosen {
				return .Refused // the chooser refuses it too
			}
			writable = false
		}
		want := Link{volume = d.volume, single = d.single, writable = writable, given = how}
		if has + int(given) >= GIVEN_MOST || link_new(to, g_volumes[d.volume].program, .Files, size_of(ipc.Fs_Channel), want, d.path) == nil {
			return .Full
		}
		given += 1
	}
	return .None
}

// -- Apps: the only programs that the window manager can open --

// What each app gets. Its program is in ipc.app_names
App :: struct {
	kind:    Kind,
	grants:  ipc.Run_Flags, // .Audio only if there is a sound card
	folders: bool, // `folder` on every volume, the system volume first
	folder:  string,
	overlay: bool, // its window is centred above the tiles
	corner:  bool, // its window is in the corner above the tiles; it can write the settings
	shows:   string, // one file on the system volume, read-only
	cells:   [2]u16, // the size of a floating window, in characters. [doc:services/05-wm#5] (5.18)
	finds:   bool, // also the whole first writable volume, to search it
	keeps:   string, // its folder on the first writable volume
	screen:  bool, // no window: gets a screenshot
	records: bool, // gets the screen and all sound, and can write the settings
	browses: bool, // gets the network and the browser's files
	state:   string, // its writable file at the top of the first writable volume
	online:  bool, // gets the network and its status
	reminds: bool, // no window: reads its folder and the alarms, and sends reminders to the window manager
	chooses: bool, // writes the settings, with chooser_connect
}

READ_STATE_FILE :: "read_state.ini" // `read` finds it by this name. [doc:services/50-read#50] (50.17)
SCORES_FILE     :: "scores.ini" // shared by the games. [doc:services/35-tetris#35] (35.8)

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

// The share of memory for a program, by its name in a request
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
		// A volume does one thing at a time, and all of this is retried until both folders exist.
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
		has_sites = false // the user may delete the folder, so the next start checks again
	}
	number := program_new(app.kind, image, args, parent, brief = app.overlay || app.screen, part = memory_part(name))
	if number < 0 {
		return 0, g_start_error
	}
	g_next_id += 1
	id = g_next_id
	g_programs[number].run = id
	name_set(number, name)
	if !app_connect(number, app) || g_waits { // all of it is retried then
		program_discard(number)
		return 0, g_start_error
	}
	program_start(number)
	return id, .None
}

app_connect :: proc "contextless" (number: int, app: ^App) -> bool {
	g_programs[number].grants = app.grants - {.Audio} // that right is a connection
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

// One file on the first writable volume. No such volume is no error.
first_link :: proc "contextless" (number: int, file: string, writable: bool) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			return files_link(number, i, file, single = true, writable = writable) != nil
		}
	}
	return true
}

// For `settings`: the settings file, the wallpapers, the master volume, and the status of the network.
// [doc:security#3] (3.8)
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

// For `browse`: the network, its bookmarks, cookies, history and site data, which no other app gets,
// the settings file, and the welcome page read-only. [doc:security#3] (3.22)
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

// One file on the system volume, read-only.
system_link :: proc "contextless" (number: int, file: string) -> bool {
	return g_boot < 0 || files_link(number, g_boot, file, single = true, writable = false) != nil
}

// For `record`: the screen, all sound, the settings file, and a second connection to its folder, as it
// writes two files at once. That one can also ask for the free space. [doc:security#3] (3.18)
recorder_connect :: proc "contextless" (number: int, folder: string) -> bool {
	return first_link(number, ipc.SETTINGS_FILE, writable = true) &&
	       keeping_connect(number, folder, room = true) &&
	       link_new(number, g_wm, .Capture, ipc.CAPTURE_BYTES) != nil &&
	       (g_audio < 0 || link_new(number, g_audio, .Tap, size_of(ipc.Audio_Tap)) != nil)
}

// An app's folder on the first writable volume. app_start has made it.
keeping_connect :: proc "contextless" (number: int, folder: string, room := false, writable := true) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			return link_new(number, v.program, .Files, size_of(ipc.Fs_Channel), {volume = i, writable = writable, room = room}, folder) != nil
		}
	}
	g_start_error = .No_Volume
	return false
}

// -- Programs that other programs start --

// What a program can delegate. [doc:security#3] (3.4)
flags_held :: proc "contextless" (number: int) -> ipc.Run_Flags {
	held := g_programs[number].grants - NEVER_PASSED + {.Pipes, .Read_Only} // these give nothing beyond the caller
	for &link in g_links {
		if link.id != 0 && link.client == number {
			#partial switch link.service {
			case .Net:
				if link.writable { // otherwise it can only read the status
					held += {.Net, .Tcp} if link.raw else {.Net}
				}
			case .Audio: held += {.Audio}
			}
		}
	}
	return held
}

// Starts a pipeline of up to STAGES_MOST programs, or none of them.
run :: proc "contextless" (parent: int, r: ^ipc.Request) -> ipc.Fs_Error {
	@(static) text: [ipc.ARGS_BYTES_MOST]u8 // our copy, as the caller can still write there
	count := copy(text[:], r.text[:min(intrinsics.volatile_load(&r.text_count), ipc.ARGS_BYTES_MOST)])
	stages, flags := intrinsics.volatile_load(&r.stages), intrinsics.volatile_load(&r.flags)
	if stages < 1 || stages > ipc.STAGES_MOST || (stages > 1 && .Pipes not_in flags) || flags - flags_held(parent) != {} {
		return .Refused
	}
	if .Wallpaper in flags && (flags != {.Wallpaper} || stages != 1) { // it gets nothing else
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
		if error == .None && !g_waits { // otherwise all of it is retried
			program_start(number)
		} else {
			program_discard(number)
		}
	}
	r.id = id
	return error
}

// A file or folder that a caller delegates, named through a connection of its own.
Delegation :: struct {
	volume:           int,
	single, writable: bool,
	path:             string, // from the top of the volume
}

// Creates the next program of a request with all that it is given, ready to start.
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
	case name == "terminal" && .Pipes not_in flags: // it gets more than most callers hold
		if k := g_programs[parent].kind; k != .Terminal && k not_in BRIDGES {
			return -1, .Refused
		}
		kind = .Terminal
		image = image_named(name)
	case:
		// These get the clipboard by name, as `browse` and `bridge` start them without holding it.
		grants += {.Clipboard} if name == "edit" || name == "view" || name == "read" || name == "browse" || name == "sheet" else {}
		image = image_named(name)
		recalls = name == "read" // only it gets the file with the reading positions. [doc:security#3] (3.28)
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

// Reads the arguments of one program, up to an empty word or the end of the request. Files and folders
// become full paths in `args`, to be shown, and are collected in `delegations`.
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
			return 0, 0, .Refused // it may have been truncated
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
Resolves "<mark><connection id>:<path below it>" of a caller. The id only counts for the caller's own
connections. The path is appended to the root of that connection and cannot contain "..", so it never
leads out of it. [doc:security#3] (3.3)
*/
delegation_find :: proc "contextless" (caller: int, word: string, into: []u8) -> (found: Delegation, error: ipc.Fs_Error) {
	id, digits := strconv.read_u64(word[1:])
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

// Sends a request to the kernel and waits for the response. [doc:abi#6] (6.4)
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
