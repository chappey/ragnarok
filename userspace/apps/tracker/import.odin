package tracker

import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"

// MOD and XM files, which become songs of ours. They are only read: what is saved is a new .song file.

IMPORT_ENDINGS :: ".mod .xm"

g_imported: ui.Phrase // the name of the file that the song came from, while it has none of its own

is_module :: proc "contextless" (name: string) -> bool {
	return strings.ends_fold(name, ".mod") || strings.ends_fold(name, ".xm")
}

// What a new .song file could be called
song_suggested :: proc "contextless" () -> string {
	@(static) text: ui.Phrase
	name := ui.phrase_text(&g_imported)
	if name == "" {
		return "my song" + ENDING
	}
	text = {}
	ui.phrase_add(&text, name[:len(name) - (3 if strings.ends_fold(name, ".xm") else 4)], ENDING)
	return ui.phrase_text(&text)
}

import_open :: proc "contextless" (file: app.Folder) {
	file := file
	defer ipc.files_leave(&file.files)
	if recordings_are_held() {
		return
	}
	if error := ipc.fs_call(&file.files, .Open); error != .None {
		message_set("Not opened: ", ipc.fs_error_text(error), wrong = true)
		return
	}
	size := file.channel.size
	if file.channel.is_directory || size == 0 || size > song.MODULE_BYTES_MOST {
		message_set("Not opened: ", "it is a folder" if file.channel.is_directory else "the file is empty" if size == 0 else "the file is larger than 16 MiB", wrong = true)
		return
	}
	at, failed := ipc.memory_try(size_of(song.Module) + int(size))
	if failed != .None {
		message_set("Not opened: not enough memory", wrong = true)
		return
	}
	defer ipc.memory_free(at, size_of(song.Module) + int(size))
	m := (^song.Module)(at)
	bytes := at[size_of(song.Module):][:size]
	music_ui.work_begin()
	defer music_ui.work_end()
	for done := 0; done < len(bytes); {
		data, error := ipc.fs_read(&file.files, u64(done), min(len(bytes) - done, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			message_set("Not opened: ", ipc.fs_error_text(error) if error != .None else "the file has become shorter", wrong = true)
			return
		}
		done += copy(bytes[done:], data)
		app.g_meanwhile()
	}
	switch song.module_open(m, bytes) {
	case .None:
	case .Unknown:
		message_set("Not opened: not a MOD or XM file", wrong = true)
		return
	case .Old_Version:
		message_set("Not opened: this XM file is older than version 1.04", wrong = true)
		return
	case .Damaged:
		message_set("Not opened: the file is damaged", wrong = true)
		return
	}

	song_leave()
	recordings_open()
	song.module_write(m, &g_song, g_recordings)
	if !song.has_recordings(&g_song) {
		recordings_close()
	}
	ui.phrase_add(&g_imported, music_ui.folder_name(&file)) // nothing is lost if it is left as it is
	if m.lost == {} {
		message_set("Space plays it. Ctrl+S saves it as a ", ENDING, " file")
		return
	}
	message_set("Not all of it has a place here:", wrong = true)
	NAMES := [song.Module_Loss]string{.Tracks = "tracks", .Patterns = "patterns", .Sounds = "sounds", .Recordings = "recordings", .Effects = "effects"}
	first := true
	for lost in m.lost {
		ui.phrase_add(&g_message, " some " if first else ", some ", NAMES[lost])
		first = false
	}
	ui.phrase_add(&g_message, " are left out")
}
