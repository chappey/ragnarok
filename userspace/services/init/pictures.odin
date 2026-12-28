package init

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"

// Pictures between the window manager and programs that live for one of them. The window manager never sees
// a file, and those programs never see a window. Security 3.10

// The file behind the windows. We only keep what somebody with that file, and the right to `Wallpaper`, has
// named, for when the screen gets another size.
Backdrop :: struct {
	count:  int, // of the path; 0: none
	path:   [ipc.PATH_BYTES_MOST]u8,
	volume: int,
	serial: u32, // of its partition
	system: bool, // it is a file of the system, and nobody has looked yet if it is as it was signed
}

g_backdrop, g_backdrop_next: Backdrop // the one on show, and the one that is being drawn
g_backdrop_program: int // that draws it, or -1
g_backdrop_screen: ipc.Screen // that one was last drawn for, or was tried
g_backdrop_shown: ipc.Screen // that the one on show was drawn for

picture_link :: proc "contextless" (client: int, service: ipc.Service) -> bool {
	bytes := size_of(ipc.Picture) + int(g_screen.width) * int(g_screen.height) * size_of(u32)
	return link_new(client, g_wm, service, bytes, {clipboard = .Clipboard in g_programs[client].grants}) != nil
}

// Gives a program the one file, only to be read, and the way to put a picture behind the windows.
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

// For each size a picture is drawn once. No size at all: the window manager is new, or another picture was chosen, so
// that there is none on show.
backdrop_mark_tried :: proc "contextless" () {
	if g_backdrop_screen == {} {
		g_backdrop_shown = {}
	}
	g_backdrop_screen = g_screen
}

// Whatever is being drawn now does not count any more.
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
			g_backdrop, g_backdrop_screen = {}, {} // it cannot be shown any more, or never could
			backdrop_default()
		} else if g_backdrop != g_backdrop_next { // another one stays, which may have been stopped while it was drawn anew
			g_backdrop_screen = g_backdrop_shown
		}
	}
}

BACKDROP_US      :: 30_000_000 // our choice: a picture that takes longer to draw never comes
BACKDROP_DEFAULT :: "wallpapers/valknut.svg"

// What the window manager read in the settings: a picture in the folder for them on any volume, or nothing for the
// usual one. The window manager gets to see no more than what `wallpaper` makes of it. Services 39
backdrop_set :: proc "contextless" (text: string) -> ipc.Fs_Error {
	FOLDER :: "wallpapers/"
	b: Backdrop
	if text != "" {
		number, digits := fmt.read_u64(text)
		rest := text[digits:]
		if digits == 0 || len(rest) < 2 || rest[:2] != ":/" {
			return .Refused
		}
		path := rest[2:]
		if len(path) > len(b.path) || len(path) < len(FOLDER) || !fmt.equal_fold(path[:len(FOLDER)], FOLDER) || !ipc.path_is_below(path) {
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

// The picture for as long as nobody has chosen another: it is on the volume with /programs/.
backdrop_default :: proc "contextless" () {
	b := &g_backdrop
	if b.count == 0 && g_boot >= 0 {
		b.count, b.volume, b.serial, b.system = copy(b.path[:], BACKDROP_DEFAULT), g_boot, g_volumes[g_boot].serial, true
	}
}

// Has it drawn at the start, and again when the screen has another size, or the window manager has started again.
backdrop_update :: proc "contextless" () {
	if g_backdrop_program >= 0 { // the one from before stays until it is done, and if it hangs, which the user is told
		if p := g_programs[g_backdrop_program]; ipc.now_us() > p.began_us + BACKDROP_US {
			sys.task_stop(p.task)
		}
		return
	}
	if g_backdrop.count == 0 || g_backdrop_screen == g_screen ||
	   g_wm < 0 || g_programs[g_wm].start == nil {
		return
	}
	// Once it has read what it was given, it has the memory for its bars and menus. Before that the picture could take what is
	// left, and it would end and start again, and the picture with it.
	if m := &g_programs[g_wm].start.messages; intrinsics.atomic_load(&m.popped) != m.pushed {
		return
	}
	before := g_backdrop_screen
	backdrop_mark_tried()
	g_can_wait = true
	defer {
		if g_waits {
			g_backdrop_screen = before // it was not tried before its files are there
		}
		g_can_wait, g_waits = false, false
	}
	b := g_backdrop
	image := image_named("wallpaper")
	if v := g_volumes[b.volume]; image == 0 || v.state != .Ready || v.serial != b.serial {
		return
	}
	if b.system {
		// The program reads it again, but it can do no more than with any other picture. Security 3.10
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
