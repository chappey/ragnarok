package view

import "lib:dsa"
import "lib:ipc"
import "lib:strings"
import "lib:ui/app"

// The pictures to go through: one file, or those in a folder in the order that `files` shows them. The folder is
// also where copies are saved.

PICTURES_MOST :: 4096 // our choice, as the others
ENTRIES_MOST  :: 1 << 16 // that are looked at
NAMES_BYTES   :: 256 * 1024
ENDINGS       :: ".png .jpg .jpeg .gif .webp .ico .svg"

Name :: struct {
	at, count: u32, // in g_names
}

g_names: [NAMES_BYTES]u8
g_names_count: int
g_pictures: [PICTURES_MOST]Name
g_count: int
g_now: int // of g_pictures
g_folder: ^ipc.Files // they are in; nil if there is only the file itself

name_text :: proc "contextless" (n: ^Name) -> string {
	return string(g_names[n.at:][:n.count])
}

name_now :: proc "contextless" () -> string {
	if g_pasted {
		return "pasted"
	}
	return name_text(&g_pictures[g_now]) if g_now < g_count else ""
}

// Where the picture on show is.
picture_place :: proc "contextless" () -> (files: ^ipc.Files, path: string) {
	if g_folder == nil {
		return &app.g_folders[0].files, ""
	}
	return g_folder, name_now()
}

name_add :: proc "contextless" (name: string) {
	if g_count < PICTURES_MOST && g_names_count + len(name) <= NAMES_BYTES {
		g_pictures[g_count] = {u32(g_names_count), u32(len(name))}
		g_count += 1
		g_names_count += copy(g_names[g_names_count:], name)
	}
}

// Finds out what was given: a file, a file and the folder that it is in, or a folder.
pictures_find :: proc "contextless" () {
	if app.g_folder_count == 0 {
		return
	}
	first := &app.g_folders[0]
	if error := ipc.fs_call(&first.files, .Open); error == .None && first.channel.is_directory {
		folder_read(&first.files)
		g_beside = &first.files
		return
	}
	path := string(first.root[:first.root_count])
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	name, above := path[start:], path[:max(start - 1, 0)]
	second := &app.g_folders[1]
	if app.g_folder_count > 1 && second.volume == first.volume {
		if root := second.root_count; root == 0 {
			g_beside, g_beside_path = &second.files, path[:start]
		} else if start > root && strings.equal_fold(string(second.root[:root]), path[:root]) && path[root] == '/' {
			g_beside, g_beside_path = &second.files, path[root + 1:start]
		}
	}
	// A terminal gives the folder that it is in, wherever the picture is.
	if app.g_folder_count > 1 && second.volume == first.volume && strings.equal_fold(string(second.root[:second.root_count]), above) {
		folder_read(&second.files)
		for i in 0 ..< g_count {
			if strings.equal_fold(name_text(&g_pictures[i]), name) {
				g_now = i
				return
			}
		}
	}
	// It is not in there, or not with one of the endings: then it is all there is.
	g_folder, g_count, g_names_count = nil, 0, 0
	name_add(name)
}

folder_read :: proc "contextless" (f: ^ipc.Files) {
	g_folder = f
	if ipc.fs_call(f, .Open) != .None {
		return
	}
	for left := ENTRIES_MOST; left > 0 && ipc.fs_call(f, .Next) == .None; left -= 1 {
		c := f.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if !c.is_directory && (strings.ends_fold(name, ".png") || strings.ends_fold(name, ".jpg") || strings.ends_fold(name, ".jpeg") || strings.ends_fold(name, ".gif") || strings.ends_fold(name, ".webp") || strings.ends_fold(name, ".ico") || strings.ends_fold(name, ".svg")) {
			name_add(name)
		}
	}
	dsa.sort(g_pictures[:g_count], proc "contextless" (a, b: ^Name) -> bool {
		return strings.before_fold(name_text(a), name_text(b))
	})
}