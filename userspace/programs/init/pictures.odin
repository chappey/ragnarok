package init

import "lib:proto"
import "lib:sys"

// Pictures between the window manager and programs that live for one of them. The window manager never sees
// a file, and those programs never see a window. Security 3.10

// The file behind the windows. We only keep what somebody with that file, and the right to `Wallpaper`, has
// named, for when the screen gets another size.
Backdrop :: struct {
	count:  int, // of the path; 0: none
	path:   [proto.PATH_BYTES_MOST]u8,
	volume: int,
	serial: u32, // of its partition
	system: bool, // it is a file of the system, and nobody has looked yet if it is as it was signed
}

g_backdrop, g_backdrop_next: Backdrop // the one on show, and the one that is being drawn
g_backdrop_program: int // that draws it, or -1
g_backdrop_screen: proto.Screen // that it was drawn for

picture_link :: proc "contextless" (client: int, service: proto.Service) -> bool {
	bytes := size_of(proto.Picture) + int(g_screen.width) * int(g_screen.height) * size_of(u32)
	return link_new(client, g_wm, service, bytes) != nil
}

// Gives a program the one file, only to be read, and the way to put a picture behind the windows.
backdrop_connect :: proc "contextless" (number: int, d: Delegation) -> bool {
	picture_link(number, .Wallpaper) or_return
	if files_link(number, d.volume, d.path, single = true, writable = false) == nil {
		return false
	}
	b := &g_backdrop_next
	b.count, b.volume, b.serial = copy(b.path[:], d.path), d.volume, g_volumes[d.volume].serial
	g_backdrop_program, g_backdrop_screen = number, g_screen
	return true
}

backdrop_ended :: proc "contextless" (number: int, good: bool) {
	if number == g_backdrop_program {
		g_backdrop_program = -1
		if good {
			g_backdrop = g_backdrop_next
		}
	}
}

// The picture for as long as nobody has chosen another: it is on the volume with /PROGRAMS/.
backdrop_default :: proc "contextless" () {
	b := &g_backdrop
	if b.count == 0 {
		b.count, b.volume, b.serial, b.system = copy(b.path[:], "WALLPAPERS/DEFAULT.PNG"), g_boot, g_volumes[g_boot].serial, true
	}
}

// Has it drawn at the start, and again when the screen has another size, or the window manager has started again.
backdrop_follow :: proc "contextless" () {
	if g_backdrop_program >= 0 || g_backdrop.count == 0 || g_backdrop_screen == g_screen ||
	   g_wm < 0 || g_programs[g_wm].start == nil {
		return
	}
	g_backdrop_screen = g_screen // it is tried once
	b := g_backdrop
	image := image_named("wallpaper")
	if v := g_volumes[b.volume]; image == 0 || v.state != .Ready || v.serial != b.serial {
		return
	}
	if b.system {
		// The program reads it again, but it can do no more than with any other picture. Security 3.10
		region, _ := file_load(b.volume, string(b.path[:b.count]))
		if region == 0 {
			g_backdrop.count = 0
			return
		}
		sys.handle_close(region)
		g_backdrop.system = false
	}
	number := program_new(.Program, image, nil, -1)
	if number < 0 {
		return
	}
	if !backdrop_connect(number, {volume = b.volume, path = string(b.path[:b.count])}) {
		g_backdrop_program = -1
		program_discard(number)
		return
	}
	program_start(number)
}

// The folder for what the window manager has saved, on the first volume that can be written. It is made
// if it is not there.
saving_connect :: proc "contextless" (number: int, folder: string) -> bool {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			volume_call(i, .Make_Directory, folder)
			return files_link(number, i, folder, single = false, writable = true) != nil && picture_link(number, .Screenshot)
		}
	}
	return false
}
