#+vet !unused-procedures
// Which app a file is for, and starting an app with a file or folder of ours. Services 23.2
package opener

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:tool"

@(private)
g_wrong: struct {
	bytes: [256]u8,
	count: int,
}

@(private)
wrong :: proc "contextless" (parts: ..string) -> string {
	g_wrong.count = 0
	for part in parts {
		g_wrong.count += copy(g_wrong.bytes[g_wrong.count:], part)
	}
	return string(g_wrong.bytes[:g_wrong.count])
}

// The app that opens a file of that name.
app_for :: proc "contextless" (path: string) -> string {
	Ending :: struct {
		ending, app: string,
	}
	@(static, rodata) ENDINGS := [?]Ending {
		{".png", "view"}, {".jpg", "view"}, {".jpeg", "view"}, {".gif", "view"}, {".webp", "view"}, {".ico", "view"}, {".svg", "view"},
		{".mp3", "play"}, {".flac", "play"}, {".wav", "play"}, {".mkv", "play"}, {".m3u", "play"}, {".m3u8", "play"},
		{".pdf", "read"}, {".epub", "read"}, {".md", "read"}, {".txt", "read"},
		{".html", "browse"}, {".htm", "browse"},
		{".sheet", "sheet"}, {".csv", "sheet"}, {".tsv", "sheet"}, {".xlsx", "sheet"}, {".xlsm", "sheet"},
		{".obj", "scene"}, {".glb", "scene"},
		{".wad", "doom"},
		{".zip", "files"},
	}
	for e in ENDINGS {
		if fmt.ends_fold(path, e.ending) {
			return e.app
		}
	}
	return "edit"
}

// The part of a path in front of its last name.
folder_of :: proc "contextless" (path: string) -> string {
	slash := len(path)
	for slash > 0 && path[slash - 1] != '/' {
		slash -= 1
	}
	return path[:max(slash - 1, 0)]
}

// Opens an app with a file or folder below one that we were given, and with `word` if there is one. An app that also
// wants a folder, as `doom` does for saved games and `view` for the next picture, gets the one that the file is in.
// Returns why it does not work, until the next call, or "".
start :: proc "contextless" (program: string, files: ^ipc.Files, path: string, folder := false, word := "") -> string {
	entry := tool.app_find(program)
	grants := entry.grants - {.Clipboard} // which we do not have ourselves
	if app.g_sound == nil {
		grants -= {.Audio}
	}
	if app.g_net == nil { // a page that is opened from `files` is only looked at
		grants -= {.Net}
	}
	ipc.run_begin(grants)
	ipc.run_add(program)
	fits := tool.app_give(files, path, folder, entry.reads)
	if len(entry.args) > 1 && entry.args[1].type == .Folder {
		fits &&= ipc.run_give(files, folder_of(path), true)
	}
	if entry.makes != "" {
		first: ^app.Folder
		for &f in app.g_folders[:app.g_folder_count] {
			if f.writable && f.root_count == 0 && (first == nil || f.volume < first.volume) {
				first = &f
			}
		}
		fits &&= first == nil || ipc.run_give_made(&first.files, entry.makes)
	}
	if word != "" {
		fits &&= ipc.run_add(word)
	}
	if !fits {
		return "The path is too long"
	}
	ipc.run_end()
	return refusal(program, ipc.request(.Run))
}

// What to tell the user about the response to a Run, until the next call. "" if the program has started.
refusal :: proc "contextless" (program: string, error: ipc.Fs_Error) -> string {
	if error == .None {
		return ""
	}
	return wrong(program, " could not open: ", "this program may not start others (run --launch)" if error == .Refused else ipc.start_error_text(error))
}
