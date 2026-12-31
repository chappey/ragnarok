package init

import "base:intrinsics"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:sys"

// Pictures passed between the window manager and short-lived programs: the backdrop and screenshots. The
// window manager never reads picture files, and these programs have no window. [doc:security#3] (3.10)

// The file of the backdrop, kept to draw it again for another screen size.
Backdrop :: struct {
	count:  int, // of the path; 0: none
	path:   [ipc.PATH_BYTES_MOST]u8,
	volume: int,
	serial: u32, // of its partition
	system: bool, // a file on the system volume whose signature is not checked yet
}

g_backdrop, g_backdrop_next: Backdrop // shown now, and being drawn
g_backdrop_program: int // the program that draws it, or -1
g_backdrop_screen: ipc.Screen // the screen it was last drawn for, or tried
g_backdrop_shown: ipc.Screen // the screen that the shown one was drawn for

picture_link :: proc "contextless" (client: int, service: ipc.Service) -> bool {
	bytes := size_of(ipc.Picture) + int(g_screen.width) * int(g_screen.height) * size_of(u32)
	return link_new(client, g_wm, service, bytes, {clipboard = .Clipboard in g_programs[client].grants}) != nil
}

// Gives a program one file, read-only, and the connection to deliver the backdrop.
backdrop_connect :: proc "contextless" (number: int, d: Delegation) -> bool {
	picture_link(number, .Wallpaper) or_return
	if files_link(number, d.volume, d.path, single = true, writable = false) == nil {
		return false
	}
	b := &g_backdrop_next
	b^ = {}
	b.count, b.volume, b.serial = copy(b.path[:], d.path), d.volume, g_volumes[d.volume].serial
	backdrop_cancel()
	backdrop_mark_tried()
	g_backdrop_program = number
	return true
}

// Notes that the backdrop was tried for this screen size, so that it is drawn once for each. An empty size
// means that none is shown: the window manager is new, or another picture was chosen.
backdrop_mark_tried :: proc "contextless" () {
	if g_backdrop_screen == {} {
		g_backdrop_shown = {}
	}
	g_backdrop_screen = g_screen
}

// Stops drawing the current one, if any.
backdrop_cancel :: proc "contextless" () {
	if g_backdrop_program >= 0 {
		program_stop(g_backdrop_program)
		g_backdrop_program = -1
	}
}

backdrop_ended :: proc "contextless" (number: int, good: bool) {
	if number == g_backdrop_program {
		g_backdrop_program = -1
		if good {
			g_backdrop, g_backdrop_shown = g_backdrop_next, g_backdrop_screen
		} else if g_backdrop == g_backdrop_next && string(g_backdrop.path[:g_backdrop.count]) != BACKDROP_DEFAULT {
			g_backdrop, g_backdrop_screen = {}, {} // it can no longer be drawn, or never could
			backdrop_default()
		} else if g_backdrop != g_backdrop_next { // the old one stays, and may need drawing again
			g_backdrop_screen = g_backdrop_shown
		}
	}
}

BACKDROP_US      :: 30_000_000 // our choice: the time limit for drawing a picture
BACKDROP_DEFAULT :: "wallpapers/valknut.svg"

// Sets the backdrop that the window manager read in the settings: a path in /wallpapers/ on any volume, or
// empty for the default. The window manager only gets the finished picture. [doc:services/39-settings-file#39]
backdrop_set :: proc "contextless" (text: string) -> ipc.Fs_Error {
	FOLDER :: "wallpapers/"
	b: Backdrop
	if text != "" {
		number, digits := strconv.read_u64(text)
		rest := text[digits:]
		if digits == 0 || len(rest) < 2 || rest[:2] != ":/" {
			return .Refused
		}
		path := rest[2:]
		if len(path) > len(b.path) || len(path) < len(FOLDER) || !strings.equal_fold(path[:len(FOLDER)], FOLDER) || !ipc.path_is_below(path) {
			return .Refused
		}
		for v, i in g_volumes {
			if v.state == .Ready && u64(v.number) == number {
				b.count, b.volume, b.serial, b.system = copy(b.path[:], path), i, v.serial, i == g_boot
			}
		}
		if b.count == 0 {
			return .Not_Found
		}
	}
	g_backdrop, g_backdrop_screen = b, {}
	backdrop_cancel()
	backdrop_default()
	return .None
}

// Uses the default picture on the system volume if none is chosen.
backdrop_default :: proc "contextless" () {
	b := &g_backdrop
	if b.count == 0 && g_boot >= 0 {
		b.count, b.volume, b.serial, b.system = copy(b.path[:], BACKDROP_DEFAULT), g_boot, g_volumes[g_boot].serial, true
	}
}

// Has the backdrop drawn at the start, for a new screen size, and for a restarted window manager.
backdrop_update :: proc "contextless" () {
	if g_backdrop_program >= 0 { // the old one stays until this is done. If it hangs, the user is told
		if p := g_programs[g_backdrop_program]; ipc.now_us() > p.began_us + BACKDROP_US {
			sys.task_stop(p.task)
		}
		return
	}
	if g_backdrop.count == 0 || g_backdrop_screen == g_screen ||
	   g_wm < 0 || g_programs[g_wm].start == nil {
		return
	}
	// Waits until the window manager has read its messages, and so has allocated its bars and menus. Before
	// that, the picture could use up the memory, and the window manager would fail and restart over and over.
	if m := &g_programs[g_wm].start.messages; intrinsics.atomic_load(&m.popped) != m.pushed {
		return
	}
	before := g_backdrop_screen
	backdrop_mark_tried()
	g_can_wait = true
	defer {
		if g_waits {
			g_backdrop_screen = before // not tried yet, as its files are still loading
		}
		g_can_wait, g_waits = false, false
	}
	b := g_backdrop
	image := image_named("wallpaper")
	if v := g_volumes[b.volume]; image == 0 || v.state != .Ready || v.serial != b.serial {
		return
	}
	if b.system {
		// The program reads the file again unchecked, but a bad picture gives it no more rights.
		// [doc:security#3] (3.10)
		region, _ := file_load(b.volume, string(b.path[:b.count]))
		if region == 0 {
			g_backdrop.count = g_backdrop.count if g_waits else 0
			return
		}
		sys.handle_close(region)
		g_backdrop.system = false
	}
	number := program_new(.Program, image, nil, -1, brief = true)
	if number < 0 {
		return
	}
	name_set(number, "wallpaper")
	if !backdrop_connect(number, {volume = b.volume, path = string(b.path[:b.count])}) || g_waits {
		g_backdrop_program = -1
		program_discard(number)
		return
	}
	program_start(number)
}
