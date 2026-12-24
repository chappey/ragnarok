package settings

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:settings"
import "lib:ui"

PICTURES_MOST :: 256 // our choice
ENTRIES_MOST  :: 4096 // our choice: looked at in a folder, as a damaged one may have no end

// A file that can go behind the windows, as the settings have it: "0:/wallpapers/a.png".
Picture :: struct {
	path:  [ipc.NAME_BYTES_MOST + 32]u8,
	count: int,
	name:  int, // where that begins
}

g_file: ^ipc.Files // the one with the settings
g_saved: settings.Settings // as the file has them
g_pictures: ui.List // the first is the one of the system
g_picture: [PICTURES_MOST]Picture

// Of all that we were given only that file can be written.
file_find :: proc "contextless" () -> bool {
	for &f in app.g_folders[:app.g_folder_count] {
		if f.writable {
			g_file = &f.files
		}
	}
	return g_file != nil
}

file_load :: proc "contextless" () {
	error: ipc.Fs_Error
	g_settings, error = settings.load(g_file)
	if error != .None {
		g_message = ipc.fs_error_text(error)
	}
	g_saved = g_settings
}

// Says so to the window manager.
file_save :: proc "contextless" () {
	if g_settings == g_saved {
		return
	}
	if error := settings.save(g_file, &g_settings, .Desktop); error != .None {
		g_message = ipc.fs_error_text(error)
		g_settings = g_saved // so that nothing is shown that is not so
		return
	}
	g_saved = g_settings
	ipc.settings_saved()
}
pictures_find :: proc "contextless" () {
	g_pictures.count = 1
	for &f in app.g_folders[:app.g_folder_count] {
		if &f.files == g_file || ipc.fs_call(&f.files, .Open) != .None {
			continue
		}
		for _ in 0 ..< ENTRIES_MOST {
			if g_pictures.count == PICTURES_MOST || ipc.fs_call(&f.files, .Next) != .None {
				break
			}
			c := f.channel
			name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
			if c.is_directory || !(fmt.ends_fold(name, ".png") || fmt.ends_fold(name, ".jpg") || fmt.ends_fold(name, ".jpeg") || fmt.ends_fold(name, ".gif") || fmt.ends_fold(name, ".webp") || fmt.ends_fold(name, ".svg")) {
				continue
			}
			p := &g_picture[g_pictures.count]
			p.name = len(fmt.bprintf(p.path[:], "%i:/wallpapers/", f.volume))
			p.count = p.name + copy(p.path[p.name:], name)
			if fmt.equal_fold(picture_path(g_pictures.count), settings.wallpaper_text(&g_settings)) {
				g_pictures.picked = g_pictures.count
			}
			g_pictures.count += 1
		}
	}
}

picture_path :: proc "contextless" (index: int) -> string {
	return string(g_picture[index].path[:g_picture[index].count])
}

picture_choose :: proc "contextless" (index: int) {
	g_pictures.picked = clamp(index, 0, g_pictures.count - 1)
	settings.wallpaper_set(&g_settings, picture_path(g_pictures.picked))
	file_save()
}
