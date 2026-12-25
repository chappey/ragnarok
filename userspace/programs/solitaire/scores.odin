package solitaire

import "lib:app"
import "lib:ini"
import "lib:ipc"

/*
The file of the best scores, which all games share: each has a section of its own there, and leaves the lines of all
others as they are. Without that file, what this game puts there lasts as long as its window.
*/

SCORES_FILE :: "scores.ini" // at the top of the first volume that can be written

g_scores_file: ^ipc.Files // nil: it was not given
@(private="file")
g_scores_old: [ini.BYTES_MOST + 1]u8 // what is in the file. One byte more shows that it is too long
@(private="file")
g_scores_new: [ini.BYTES_MOST]u8
#assert(ini.BYTES_MOST <= ipc.FILE_BYTES) // so one Write takes all

// Finds the file by its name, wherever it is among what this program was given.
scores_find :: proc "contextless" () {
	for &f in app.g_folders[:app.g_folder_count] {
		if f.writable && string(f.root[:f.root_count]) == SCORES_FILE {
			g_scores_file = &f.files
		}
	}
}

// All that is in the file. One that is not there yet is empty.
scores_read :: proc "contextless" () -> (text: string, error: ipc.Fs_Error) {
	if error = ipc.fs_call(g_scores_file, .Open); error != .None {
		return "", .None if error == .Not_Found else error
	}
	count: int
	count, error = ipc.fs_load(g_scores_file, g_scores_old[:])
	if count > ini.BYTES_MOST {
		return "", .Full
	}
	return string(g_scores_old[:count]), error
}

// Puts a new file in place of the old one. `put` reads its section in the old text, joins that with what is new, and
// writes it. From Create on nobody else can write the file, so nothing of another window is lost.
scores_write :: proc "contextless" (own: string, put: proc "contextless" (text: string, w: ^ini.Writer) -> ini.Error) -> ipc.Fs_Error {
	file := g_scores_file
	ipc.fs_call(file, .Create) or_return
	text, error := scores_read()
	if error == .None {
		w := ini.Writer{into = g_scores_new[:]}
		w.count = others_copy(w.into, text, own)
		if put(text, &w) == .None {
			file.channel.count = u32(copy(file.channel.data.bytes[:], g_scores_new[:w.count]))
			error = ipc.fs_call(file, .Write)
		} else {
			error = .Full // the old file stays, as in the new one something would be missing
		}
	}
	end := ipc.fs_call(file, .Keep if error == .None else .Forget)
	return end if error == .None else error
}

// Copies all lines but those of one section, as they are.
others_copy :: proc "contextless" (into: []u8, text, own: string) -> (count: int) {
	is_own := false
	for start := 0; start < len(text); {
		end := start
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		end = min(end + 1, len(text))
		line := line_trim(text[start:end])
		if len(line) > 1 && line[0] == '[' {
			is_own = line[len(line) - 1] == ']' && line_trim(line[1:len(line) - 1]) == own
		}
		if !is_own {
			count += copy(into[count:], text[start:end])
		}
		start = end
	}
	for count > 0 && line_trim(string(into[count - 1:count])) == "" { // lib:ini puts a line between sections
		count -= 1
	}
	if count > 0 {
		count += copy(into[count:], "\n")
	}
	return
}

@(private="file")
line_trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t' || text[end - 1] == '\r' || text[end - 1] == '\n') {
		end -= 1
	}
	return text[first:end]
}
