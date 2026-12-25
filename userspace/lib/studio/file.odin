#+vet !unused-procedures
package studio

import "lib:app"
import "lib:ini"
import "lib:ipc"
import "lib:synth"
import "lib:wave"

name_of :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return path[i + 1:]
		}
	}
	return path
}

folder_name :: proc "contextless" (file: ^app.Folder) -> string {
	return name_of(string(file.root[:file.root_count]))
}

// -- Files with text --

Load_Error :: enum {
	None,
	Not_Read, // `failed` says why
	Not_Ours, // a folder, too large, or it begins with something else
}

// A large file must not stop the sound. Until what waits by then was heard, a key is heard that much later.
@(private="file")
meanwhile :: proc "contextless" () {
	if app.g_meanwhile != nil {
		app.g_meanwhile()
	}
}

// The text of a file that has to begin with that section and version. It stays open only if all is well.
text_load :: proc "contextless" (file: ^app.Folder, into: []u8, section, version: string) -> (text: string, failed: ipc.Fs_Error, error: Load_Error) {
	size: int
	failed = ipc.fs_call(&file.files, .Open)
	if failed == .None {
		if file.channel.is_directory || file.channel.size > u64(len(into)) {
			ipc.files_leave(&file.files)
			return "", .None, .Not_Ours
		}
		g_ahead = AHEAD_FILE
		defer g_ahead = AHEAD
		meanwhile()
		for size < int(file.channel.size) {
			data: []u8
			data, failed = ipc.fs_read(&file.files, u64(size), min(len(into) - size, ipc.FILE_BYTES))
			if len(data) == 0 {
				break
			}
			size += copy(into[size:], data)
			meanwhile()
		}
	}
	if failed != .None {
		ipc.files_leave(&file.files)
		return "", failed, .Not_Read
	}
	text = string(into[:size])
	r := ini.reader(text, len(into))
	if first, key, value, ok := ini.next(&r); !ok || first != section || key != "version" || value != version {
		ipc.files_leave(&file.files)
		return "", .None, .Not_Ours
	}
	return
}

// Writes it whole, or leaves the file as it was.
text_save :: proc "contextless" (save: ^ipc.Save, file: ^app.Folder, text: []u8) -> ipc.Fs_Error {
	g_ahead = AHEAD_FILE
	defer g_ahead = AHEAD
	meanwhile()
	ipc.save_begin(save, &file.files, "") or_return
	for at := 0; at < len(text); at += ipc.FILE_BYTES {
		ipc.save_put(save, text[at:min(at + ipc.FILE_BYTES, len(text))])
		meanwhile()
	}
	return ipc.save_keep(save)
}

// "loop 3" is 2.
section_number :: proc "contextless" (section, name: string, most: int) -> (number: int, ok: bool) {
	if len(section) <= len(name) || section[:len(name)] != name {
		return
	}
	n := ini.parse_i64(section[len(name):]) or_return
	return int(n) - 1, n >= 1 && n <= i64(most)
}

// -- WAV files --

Wav :: struct {
	runs: bool,
	file: app.Folder,
	save: ipc.Save,
	at:   int, // frames that are written
}

// Takes over the file.
wav_begin :: proc "contextless" (w: ^Wav, file: app.Folder) -> ipc.Fs_Error {
	w.file, w.at = file, 0
	if error := ipc.save_begin(&w.save, &w.file.files, ""); error != .None {
		ipc.files_leave(&w.file.files)
		return error
	}
	head: [wave.HEAD_BYTES]u8
	ipc.save_put(&w.save, head[:]) // how long it is comes at the end
	w.runs = true
	return .None
}

// False if it cannot go on. `wav_end` says why.
wav_put :: proc "contextless" (w: ^Wav, frames: []synth.Frame) -> bool {
	ipc.save_put(&w.save, ([^]u8)(raw_data(frames))[:len(frames) * size_of(synth.Frame)])
	w.at += len(frames)
	return w.save.error == .None
}

wav_end :: proc "contextless" (w: ^Wav) -> ipc.Fs_Error {
	w.runs = false
	head: [wave.HEAD_BYTES]u8
	wave.head_make(&head, synth.RATE, 2, w.at)
	ipc.save_patch(&w.save, 0, head[:])
	error := ipc.save_keep(&w.save)
	ipc.files_leave(&w.file.files)
	return error
}

// Leaves no file.
wav_stop :: proc "contextless" (w: ^Wav) {
	if w.runs {
		w.runs = false
		ipc.save_forget(&w.save)
		ipc.files_leave(&w.file.files)
	}
}
