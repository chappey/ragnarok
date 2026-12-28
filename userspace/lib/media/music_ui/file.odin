#+vet !unused-procedures
package music_ui

import "lib:encoding/ini"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/synth"
import "lib:media/wave"
import "lib:strings"
import "lib:ui/app"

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
text_load :: proc "contextless" (file: ^app.Folder, into: []u8, section: string, versions: ..string) -> (text: string, failed: ipc.Fs_Error, error: Load_Error) {
	size: int
	failed = ipc.fs_call(&file.files, .Open)
	if failed == .None {
		if file.channel.is_directory || file.channel.size > u64(len(into)) {
			ipc.files_leave(&file.files)
			return "", .None, .Not_Ours
		}
		work_begin()
		defer work_end()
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
	first, key, value, ok := ini.next(&r)
	if ok && first == section && key == "version" {
		for version in versions {
			if value == version {
				return
			}
		}
	}
	ipc.files_leave(&file.files)
	return "", .None, .Not_Ours
}

// Writes it whole, or leaves the file as it was.
text_save :: proc "contextless" (save: ^ipc.Save, file: ^app.Folder, text: []u8) -> ipc.Fs_Error {
	text_begin(save, file) or_return
	text_put(save, text)
	return text_keep(save)
}

// The same for a text that comes in parts, so that nobody needs room for all of it. After an error the parts go nowhere, and
// text_keep says it.
text_begin :: proc "contextless" (save: ^ipc.Save, file: ^app.Folder) -> (error: ipc.Fs_Error) {
	work_begin()
	if error = ipc.save_begin(save, &file.files, ""); error != .None {
		work_end()
	}
	return
}

text_put :: proc "contextless" (save: ^ipc.Save, text: []u8) {
	for at := 0; at < len(text); at += ipc.FILE_BYTES {
		ipc.save_put(save, text[at:min(at + ipc.FILE_BYTES, len(text))])
		meanwhile()
	}
}

text_keep :: proc "contextless" (save: ^ipc.Save) -> ipc.Fs_Error {
	defer work_end()
	return ipc.save_keep(save)
}

// While a large file is read or written, more of the sound waits.
work_begin :: proc "contextless" () {
	g_ahead = AHEAD_FILE
	meanwhile()
}

work_end :: proc "contextless" () {
	g_ahead = AHEAD_FILE if g_exports else AHEAD
}

// "loop 3" is 2.
section_number :: proc "contextless" (section, name: string, most: int) -> (number: int, ok: bool) {
	if len(section) <= len(name) || section[:len(name)] != name {
		return
	}
	n := ini.parse_i64(section[len(name):]) or_return
	return int(n) - 1, n >= 1 && n <= i64(most)
}

// -- Files with sound --

EXPORT_ENDINGS :: ".wav .flac"

// One that is being written, in parts. Its ending says which kind it is.
Export :: struct {
	runs:    bool,
	file:    app.Folder,
	save:    ipc.Save,
	at:      int, // frames that came
	packer:  ^Packer, // if it is FLAC
}

// Only there while a FLAC file is written
@(private="file")
Packer :: struct {
	encoder: flac.Encoder,
	block:   [flac.WRITE_BLOCK]synth.Frame, // those that wait for a whole one
}

@(private="file")
packer_free :: proc "contextless" (e: ^Export) {
	if e.packer != nil {
		ipc.memory_free(([^]u8)(e.packer), size_of(Packer))
		e.packer = nil
	}
}

@(private="file")
g_exports: bool // more of the sound waits then too, as each step takes time from it

// Takes over the file.
export_begin :: proc "contextless" (e: ^Export, file: app.Folder) -> (wrong: string) {
	e.file, e.at = file, 0
	name := folder_name(&e.file)
	if strings.ends_fold(name, ".flac") {
		at, failed := ipc.memory_try(size_of(Packer))
		if failed != .None {
			ipc.files_leave(&e.file.files)
			return "Not enough memory"
		}
		e.packer = (^Packer)(at)
		e.packer.encoder.rate = synth.RATE
	}
	if error := ipc.save_begin(&e.save, &e.file.files, ""); error != .None {
		ipc.files_leave(&e.file.files)
		packer_free(e)
		return ipc.fs_error_text(error)
	}
	head: [max(wave.HEAD_BYTES, flac.WRITE_HEAD_BYTES)]u8
	ipc.save_put(&e.save, head[:flac.WRITE_HEAD_BYTES if e.packer != nil else wave.HEAD_BYTES]) // how long it is comes at the end
	e.runs, g_exports = true, true
	work_begin()
	return ""
}

// False if it cannot go on. `export_end` says why.
export_put :: proc "contextless" (e: ^Export, frames: []synth.Frame) -> bool {
	if e.packer == nil {
		ipc.save_put(&e.save, ([^]u8)(raw_data(frames))[:len(frames) * size_of(synth.Frame)])
		e.at += len(frames)
		return e.save.error == .None
	}
	for left := frames; len(left) > 0; {
		waits := e.at % flac.WRITE_BLOCK
		count := copy(e.packer.block[waits:], left)
		left = left[count:]
		e.at += count
		if waits + count == flac.WRITE_BLOCK {
			block_put(e, e.packer.block[:])
		}
	}
	return e.save.error == .None
}

@(private="file")
block_put :: proc "contextless" (e: ^Export, frames: []synth.Frame) {
	into: [flac.WRITE_BYTES_MOST]u8
	ipc.save_put(&e.save, into[:flac.frame_write(&e.packer.encoder, frames, into[:])])
}

export_end :: proc "contextless" (e: ^Export) -> ipc.Fs_Error {
	e.runs, g_exports = false, false
	defer work_end()
	if e.packer != nil {
		block_put(e, e.packer.block[:e.at % flac.WRITE_BLOCK])
		head: [flac.WRITE_HEAD_BYTES]u8
		flac.head_write(&e.packer.encoder, &head)
		ipc.save_patch(&e.save, 0, head[:])
	} else {
		head: [wave.HEAD_BYTES]u8
		wave.head_make(&head, synth.RATE, 2, e.at)
		ipc.save_patch(&e.save, 0, head[:])
	}
	packer_free(e)
	error := ipc.save_keep(&e.save)
	ipc.files_leave(&e.file.files)
	return error
}

// Leaves no file.
export_stop :: proc "contextless" (e: ^Export) {
	if e.runs {
		e.runs, g_exports = false, false
		defer work_end()
		packer_free(e)
		ipc.save_forget(&e.save)
		ipc.files_leave(&e.file.files)
	}
}
