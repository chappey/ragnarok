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
	files: ^ipc.Files, // of the folder that it is in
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

/*
Each part of the file belongs to somebody, and the others can change theirs while we are open. So what is there is read
first, and gets only what was changed here. `save` then reads the parts of the others once more, while nobody can write.
Then we say so to the window manager.
*/
file_save :: proc "contextless" () {
	if g_settings == g_saved {
		return
	}
	put :: proc "contextless" (to: ^$T, now, was: T) {
		if now != was {
			to^ = now
		}
	}
	s, error := settings.load(g_file)
	there := s
	n, w := &g_settings, &g_saved
	put(&s.theme, n.theme, w.theme)
	if n.wallpaper != w.wallpaper || n.wallpaper_count != w.wallpaper_count {
		s.wallpaper, s.wallpaper_count = n.wallpaper, n.wallpaper_count
	}
	put(&s.font_percent, n.font_percent, w.font_percent)
	put(&s.bar_bottom, n.bar_bottom, w.bar_bottom)
	put(&s.small_float, n.small_float, w.small_float)
	put(&s.repeat_first_ms, n.repeat_first_ms, w.repeat_first_ms)
	put(&s.repeat_next_ms, n.repeat_next_ms, w.repeat_next_ms)
	put(&s.mouse_percent, n.mouse_percent, w.mouse_percent)
	put(&s.utc_offset_min, n.utc_offset_min, w.utc_offset_min)
	put(&s.hour_24, n.hour_24, w.hour_24)
	put(&s.seconds, n.seconds, w.seconds)
	put(&s.capture.fps, n.capture.fps, w.capture.fps)
	put(&s.capture.rows_most, n.capture.rows_most, w.capture.rows_most)
	put(&s.capture.quality, n.capture.quality, w.capture.quality)
	put(&s.capture.replay_s, n.capture.replay_s, w.capture.replay_s)
	put(&s.capture.pointer, n.capture.pointer, w.capture.pointer)
	put(&s.capture.gain_db, n.capture.gain_db, w.capture.gain_db)
	put(&s.capture.countdown, n.capture.countdown, w.capture.countdown)
	put(&s.bookmarks_bar, n.bookmarks_bar, w.bookmarks_bar)
	put(&s.guide.visible, n.guide.visible, w.guide.visible)
	put(&s.guide.tour_done, n.guide.tour_done, w.guide.tour_done)

	last := s // as the file has it after the last of these
	if error == .None && s.capture != there.capture {
		last = s
		error = settings.save(g_file, &last, .Capture)
	}
	if error == .None && s.bookmarks_bar != there.bookmarks_bar {
		last = s
		error = settings.save(g_file, &last, .Browse)
	}
	if error == .None && s.guide != there.guide {
		last = s
		error = settings.save(g_file, &last, .Guide)
	}
	rest := s // without the parts of the others
	rest.capture, rest.bookmarks_bar, rest.guide = there.capture, there.bookmarks_bar, there.guide
	if error == .None && rest != there {
		last = s
		error = settings.save(g_file, &last, .Desktop)
	}
	if error != .None {
		g_message = ipc.fs_error_text(error)
		g_settings = g_saved // so that nothing is shown that is not so
		picture_find()
		return
	}
	g_settings, g_saved = last, last
	picture_find()
	ipc.settings_saved()
}

g_opens: ui.List // apps that the user has chosen in `files`

// Files with that ending open with the usual app again.
open_forget :: proc "contextless" (index: int) {
	if index >= g_settings.opens.count {
		return
	}
	s, error := settings.load(g_file)
	if error == .None {
		settings.open_set(&s.opens, settings.open_text(g_settings.opens.items[index].ending[:]), "")
		error = settings.save(g_file, &s, .Opens)
	}
	if error != .None {
		g_message = ipc.fs_error_text(error)
		return
	}
	g_settings, g_saved = s, s
	if s.opens.count == 0 {
		g_row = .None
	}
}

g_seen: u64 // of the file

// Takes over what somebody else has written. True if that is something new.
file_look :: proc "contextless" () -> bool {
	if g_ui.down || !ipc.fs_changed(g_file, &g_seen) { // not under a slider that is held
		return false
	}
	there, error := settings.load(g_file)
	if error != .None || there == g_saved {
		return false
	}
	g_settings, g_saved = there, there
	picture_find()
	return true
}

// Has the list on the picture that is chosen.
picture_find :: proc "contextless" () {
	g_pictures.picked = 0
	for i in 1 ..< g_pictures.count {
		if fmt.equal_fold(picture_path(i), settings.wallpaper_text(&g_settings)) {
			g_pictures.picked = i
		}
	}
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
			p.files = &f.files
			p.name = len(fmt.bprintf(p.path[:], "%i:/wallpapers/", f.volume))
			p.count = p.name + copy(p.path[p.name:], name)
			g_pictures.count += 1
		}
	}
	picture_find()
}

picture_path :: proc "contextless" (index: int) -> string {
	return string(g_picture[index].path[:g_picture[index].count])
}

picture_choose :: proc "contextless" (index: int) {
	g_pictures.picked = clamp(index, 0, g_pictures.count - 1)
	settings.wallpaper_set(&g_settings, picture_path(g_pictures.picked))
	file_save()
}
