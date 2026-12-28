#+vet !unused-procedures
// Which app a file is for, and starting an app with a file or folder of ours. Services 23.2
package launch

import "lib:ipc"
import "lib:strings"
import "lib:system/registry"
import "lib:system/settings"
import "lib:ui/app"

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

@(private)
g_opens: settings.Opens // what the user has chosen

// Reads what the user has chosen for `app_for`, from the volume that has the settings. Call it before what the user
// opens, as they may have changed it in another window.
choices_read :: proc "contextless" (volume: ^ipc.Files) {
	if s, error := settings.load(volume, ipc.SETTINGS_FILE); error == .None {
		g_opens = s.opens
	}
}

// Has files with the ending of that name open with this app from now on. Returns why not, or "".
choice_keep :: proc "contextless" (volume: ^ipc.Files, path, program: string) -> string {
	Choice :: struct {
		ending, app: string,
		fits:        bool,
	}
	choice := Choice{ending_of(path), "" if usual_for(path) == program else program, false}
	s, error := settings.change(volume, ipc.SETTINGS_FILE, proc "contextless" (s: ^settings.Settings, data: rawptr) {
		c := (^Choice)(data)
		c.fits = settings.open_set(&s.opens, c.ending, c.app)
	}, &choice)
	if error != .None {
		return ipc.fs_error_text(error)
	}
	if !choice.fits {
		return "Only an ending of up to 12 letters and digits can be remembered, and 32 of them"
	}
	g_opens = s.opens
	return ""
}

// Without the point, or "".
ending_of :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i > 0 && path[i] != '/'; i -= 1 {
		if path[i] == '.' {
			return path[i + 1:] if path[i - 1] != '/' else ""
		}
	}
	return ""
}

// Whether an app can be started with one file.
app_takes_file :: proc "contextless" (a: ^registry.App) -> bool {
	FILES :: bit_set[registry.Type]{.Path, .Either, .Either_New, .Page}
	return !a.overlay && len(a.args) > 0 && a.args[0].type in FILES && (len(a.args) == 1 || a.args[1].type not_in FILES)
}

// The app that opens a file of that name: what the user has chosen, or the usual one.
app_for :: proc "contextless" (path: string) -> string {
	ending := ending_of(path)
	for &o in g_opens.items[:g_opens.count] {
		if strings.equal_fold(settings.open_text(o.ending[:]), ending) {
			if a := registry.app_find(settings.open_text(o.app[:])); a != nil && app_takes_file(a) {
				return a.name
			}
		}
	}
	return usual_for(path)
}

usual_for :: proc "contextless" (path: string) -> string {
	Ending :: struct {
		ending, app: string,
	}
	@(static, rodata) ENDINGS := [?]Ending {
		{".png", "view"}, {".jpg", "view"}, {".jpeg", "view"}, {".gif", "view"}, {".webp", "view"}, {".ico", "view"}, {".svg", "view"},
		{".mp3", "play"}, {".flac", "play"}, {".wav", "play"}, {".mid", "play"}, {".midi", "play"}, {".mkv", "play"}, {".m3u", "play"}, {".m3u8", "play"},
		{".pdf", "read"}, {".epub", "read"}, {".docx", "read"}, {".docm", "read"}, {".md", "read"}, {".txt", "read"},
		{".html", "browse"}, {".htm", "browse"},
		{".sheet", "sheet"}, {".csv", "sheet"}, {".tsv", "sheet"}, {".xlsx", "sheet"}, {".xlsm", "sheet"},
		{".obj", "scene"}, {".glb", "scene"}, {".synth", "synth"}, {".song", "tracker"}, {".mod", "tracker"}, {".xm", "tracker"},
		{".wad", "doom"},
	}
	for e in ENDINGS {
		if strings.ends_fold(path, e.ending) {
			return e.app
		}
	}
	kind, _ := archive_of(path)
	return "files" if kind != .None else "edit"
}

Archive :: enum u8 {
	None,
	Zip,
	Tar,
}

// What kind of archive a file of that name is, and its ending.
archive_of :: proc "contextless" (path: string) -> (kind: Archive, ending: string) {
	for e in ([?]string{".zip", ".tar", ".tar.gz", ".tgz", ".tar.zst"}) {
		if strings.ends_fold(path, e) {
			return .Zip if e == ".zip" else .Tar, e
		}
	}
	return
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
	entry := registry.app_find(program)
	grants := entry.grants
	if !ipc.g_window_clipboard { // nobody can pass on what they do not have
		grants -= {.Clipboard}
	}
	if app.g_sound == nil {
		grants -= {.Audio}
	}
	if app.g_net == nil { // a page that is opened from `files` is only looked at
		grants -= {.Net}
	}
	ipc.run_begin(grants)
	ipc.run_add(program)
	fits := registry.app_give(files, path, folder, entry.reads)
	if len(entry.args) > 1 && entry.args[1].type == .Folder {
		fits &&= ipc.run_give(files, folder_of(path), true)
	}
	if entry.makes != "" {
		first, _ := app.volume_first()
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
