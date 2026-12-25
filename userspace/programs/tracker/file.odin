package tracker

import "lib:app"
import "lib:ini"
import "lib:ipc"
import "lib:song"
import "lib:studio"
import "lib:synth"

// A .song file is the text that lib:song makes, and is written whole. It goes only where the user says.

ENDING :: ".song"

g_song: song.Song
g_file: app.Folder // what Ctrl+S writes to
g_file_is_there: bool
g_changed: bool
g_save: ipc.Save
g_text: [song.BYTES_MOST]u8

@(private="file", rodata)
g_first := #load("first.song", string)

file_name :: proc "contextless" () -> string {
	return studio.folder_name(&g_file) if g_file_is_there else "New"
}

file_leave :: proc "contextless" () {
	if g_file_is_there {
		ipc.files_leave(&g_file.files)
	}
	g_file_is_there = false
}

// Before another song takes its place
song_leave :: proc "contextless" () {
	play_stop()
	heard_end_all()
	synth.notes_end(&g_voices, now = true)
	file_leave()
	history_clear()
	g_player = {} // no track is muted
	g_place, g_row, g_track, g_field = 0, 0, 0, .Note
	g_changed = false
}

// One of ours, so that there is something to hear
song_first :: proc "contextless" () {
	song.read(&g_song, g_first)
}

song_open :: proc "contextless" (file: app.Folder) {
	file := file
	text, failed, error := studio.text_load(&file, g_text[:], song.HEAD, song.VERSION)
	switch error {
	case .None:
	case .Not_Read:
		message_set("Not opened: ", ipc.fs_error_text(failed), wrong = true)
		return
	case .Not_Ours:
		message_set("Not opened: this is no ", ENDING, " file, or from a later version", wrong = true)
		return
	}
	song_leave()
	song.read(&g_song, text)
	g_file, g_file_is_there = file, true
	message_set("")
}

song_save :: proc "contextless" () {
	if !g_file_is_there || !g_file.writable {
		song_save_as()
		return
	}
	w := ini.Writer{into = g_text[:], most = len(g_text)}
	error := song.head_write(&g_song, &w)
	for number in 0 ..< song.PATTERNS_MOST {
		if error == .None {
			error = song.pattern_write(&g_song, &w, number)
			sound_feed() // the song goes on
		}
	}
	if error != .None { // cannot be, as every song fits
		message_set("Not saved: the song could not be written as text", wrong = true)
		return
	}
	if failed := studio.text_save(&g_save, &g_file, g_text[:w.count]); failed != .None {
		message_set("Not saved: ", ipc.fs_error_text(failed), wrong = true)
		return
	}
	g_changed = false
	message_set("Saved ", file_name())
}

song_save_as :: proc "contextless" () {
	if app.choose_save(file_name() if g_file_is_there else "my song" + ENDING, ENDING) {
		g_export_asked = false
	}
}
