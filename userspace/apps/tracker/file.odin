package tracker

import "lib:encoding/ini"
import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/app"

// A .song file is the text that lib:media/song makes, and is written whole. It goes only where the user says.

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
	return music_ui.folder_name(&g_file) if g_file_is_there else ui.phrase_text(&g_imported) if g_imported.count > 0 else "New"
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
	recordings_close()
	g_player = {} // no track is muted
	g_place, g_row, g_track, g_field = 0, 0, 0, .Note
	g_changed = false
	g_imported = {}
}

// One of ours, so that there is something to hear
song_first :: proc "contextless" () {
	song.read(&g_song, g_first)
}

song_open :: proc "contextless" (file: app.Folder) {
	file := file
	if is_module(music_ui.folder_name(&file)) {
		import_open(file)
		return
	}
	if recordings_are_held() {
		ipc.files_leave(&file.files)
		return
	}
	// With recordings it needs more room than there is, but only until it is read.
	into := g_text[:]
	if ipc.fs_call(&file.files, .Open) == .None && !file.channel.is_directory {
		if size := file.channel.size; size > len(g_text) && size <= song.RECORDED_BYTES_MOST {
			at, error := ipc.memory_try(int(size))
			if error != .None {
				ipc.files_leave(&file.files)
				message_set("Not opened: not enough memory", wrong = true)
				return
			}
			into = at[:size]
		}
	}
	defer if raw_data(into) != &g_text[0] {
		ipc.memory_free(raw_data(into), len(into))
	}
	text, failed, error := music_ui.text_load(&file, into, song.HEAD, song.VERSION, song.VERSION_2)
	switch error {
	case .None:
	case .Not_Read:
		message_set("Not opened: ", ipc.fs_error_text(failed), wrong = true)
		return
	case .Not_Ours:
		message_set("Not opened: not a valid ", ENDING, " file, or from a later version", wrong = true)
		return
	}

	recordings: ^song.Recordings
	unpacker: ^song.Unpacker
	if song.recordings_promised(text) > 0 {
		at, first := ipc.memory_try(size_of(song.Recordings))
		other, second := ipc.memory_try(size_of(song.Unpacker))
		recordings, unpacker = (^song.Recordings)(at), (^song.Unpacker)(other)
		if first != .None || second != .None {
			if first == .None {
				ipc.memory_free(at, size_of(song.Recordings))
			}
			if second == .None {
				ipc.memory_free(other, size_of(song.Unpacker))
			}
			ipc.files_leave(&file.files)
			message_set("Not opened: not enough memory", wrong = true)
			return
		}
	}
	song_leave()
	g_recordings = recordings
	damaged := song.read(&g_song, text, recordings, unpacker)
	if unpacker != nil {
		ipc.memory_free(([^]u8)(unpacker), size_of(song.Unpacker))
	}
	if damaged { // Ctrl+S must not make it worse
		ipc.files_leave(&file.files)
		g_changed = true
		message_set("The file is damaged, and parts of recordings are missing. Save it anew", wrong = true)
		return
	}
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
	failed := music_ui.text_begin(&g_save, &g_file)
	if failed == .None {
		music_ui.text_put(&g_save, g_text[:w.count])
		if !recordings_save() {
			ipc.save_forget(&g_save)
			music_ui.work_end()
			message_set("Not saved: a recording could not be written as text", wrong = true) // cannot be either
			return
		}
		failed = music_ui.text_keep(&g_save)
	}
	if failed != .None {
		message_set("Not saved: ", ipc.fs_error_text(failed), wrong = true)
		return
	}
	g_changed = false
	message_set("Saved ", file_name())
}

// Behind the patterns, in parts that fit into g_text
@(private="file")
recordings_save :: proc "contextless" () -> bool {
	#assert(len(g_text) > 4 * song.BLOCK_TEXT)
	for number in 0 ..< song.INSTRUMENTS {
		lines := song.recording_lines(&g_song, number)
		if lines == 0 {
			continue
		}
		g_text[0] = '\n' // as between all sections
		w := ini.Writer{into = g_text[1:], most = len(g_text) - 1}
		title: [24]u8
		music_ui.text_put(&g_save, g_text[:1])
		for line in 0 ..< lines {
			if song.recording_write(&g_song, &g_recordings.encoder, &w, number, line) != .None {
				return false
			}
			if len(g_text) - w.count < 2 * song.BLOCK_TEXT || line == lines - 1 {
				music_ui.text_put(&g_save, g_text[1:][:w.count])
				count := copy(title[:], w.section)
				w.count, w.section = 0, string(title[:count]) // it goes on in the same section
			}
			sound_feed()
			if g_save.error != .None {
				return true // text_keep says it
			}
		}
	}
	return true
}

song_save_as :: proc "contextless" () {
	if app.choose_save(file_name() if g_file_is_there else song_suggested(), ENDING) {
		g_export_asked = false
	}
}
