#+vet !unused-procedures
/*
What programs keep in small files of settings, where others may write too, or another window of the same program: each
change is made to what is there by then, while nobody else can write. Services 38.7
*/
// [doc:services/38#38]
package config

import "lib:encoding/ini"
import "lib:ipc"

// Reads what is there, joins that with what is new, and writes all of it. The file stays as it was after an error.
Put :: proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error

@(private)
g_old: [ini.BYTES_MOST + 1]u8 // what is in the file. One byte more shows that it is too long
@(private)
g_new: [ini.BYTES_MOST]u8

// All that is in the file, until the next call. One that is not there yet is empty.
load :: proc "contextless" (file: ^ipc.Files, path := "") -> (text: string, error: ipc.Fs_Error) {
	if error = ipc.fs_call(file, .Open, path); error != .None {
		return "", .None if error == .Not_Found else error
	}
	count: int
	count, error = ipc.fs_load(file, g_old[:])
	if count > ini.BYTES_MOST {
		return "", .Full
	}
	return string(g_old[:count]), error
}

// Nothing is written if all stays as it is, unless `again` says so.
change :: proc "contextless" (file: ^ipc.Files, path: string, put: Put, data: rawptr = nil, again := false) -> ipc.Fs_Error {
	ipc.replace_begin(file, path) or_return
	text, error := load(file, path)
	if error == .None {
		w := ini.Writer{into = g_new[:]}
		#partial switch put(text, &w, data) {
		case .None:
			if again || string(g_new[:w.count]) != text {
				return ipc.replace_end(file, g_new[:w.count])
			}
		case .Full: error = .Full
		case:       error = .Refused
		}
	}
	ipc.fs_call(file, .Forget)
	return error
}

// The same for a file in which each program has a section of its own: `put` writes only that.
section_change :: proc "contextless" (file: ^ipc.Files, path, section: string, put: Put, data: rawptr = nil) -> ipc.Fs_Error {
	Section :: struct {
		name: string,
		put:  Put,
		data: rawptr,
	}
	s := Section{section, put, data}
	return change(file, path, proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
		s := (^Section)(data)
		ini.put_others(w, text, s.name) or_return
		return s.put(text, w, s.data)
	}, &s)
}
