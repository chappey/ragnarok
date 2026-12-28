package scene

import "lib:draw/gpu"
import "lib:ipc"
import "lib:strings"
import "lib:sys"
import "lib:ui/app"

/*
A model from a file: the first thing that the program was given. An OBJ names other files with its materials and pictures.
Those come from the folder that is given behind it, or from what was dropped together with it, and from nowhere else.
*/

// Our choice, all three. Together with CONTEXT_BYTES and the window they fit in the 128 MiB of a task.
FILE_BYTES_MOST   :: 24 << 20
BESIDE_BYTES_MOST :: 12 << 20 // of each file that a model asks for
WORK_BYTES        :: 32 << 20

g_model: gpu.Model
@(private="file")
g_name: [64]u8
@(private="file")
g_beside: [^]u8 // the last of the other files
@(private="file")
g_beside_bytes: int
@(private="file")
g_first: int // which of app.g_folders has the model

// False if there is no file. If one cannot be shown, g_note says why, and what was there before is gone.
file_show :: proc "contextless" () -> bool {
	g_first = -1
	for &f, i in app.g_folders[:app.g_folder_count] {
		name := string(f.root[:f.root_count])
		if strings.ends_fold(name, ".obj") || strings.ends_fold(name, ".glb") {
			g_first = i
			break
		}
	}
	if g_first < 0 {
		// A folder is what a terminal gives to whoever is started without a file.
		if app.g_folder_count == 0 || ipc.fs_call(&app.g_folders[0].files, .Open) != .None || app.g_folders[0].channel.is_directory {
			return false
		}
		g_first = 0 // its first bytes tell what it is
	}
	f := &app.g_folders[g_first]
	g_note = ""
	// On a large screen there would be no room for them as well. The next picture makes them again.
	for b in ([]^ipc.Buffer{&g_full, &g_small, &g_depth}) {
		if b.pages != 0 {
			ipc.memory_free(([^]u8)(b.pixels), int(b.pages) * sys.PAGE_BYTES)
			b^ = {}
		}
	}
	file, count, error := file_read(f, "", FILE_BYTES_MOST)
	if error != "" {
		show_begin(.Monument)
		g_note = error
		return true
	}
	gpu.release(&g_context, g_common)
	work := ipc.memory_new(WORK_BYTES)
	wrong := gpu.model_load(&g_context, &g_model, file[:count], work[:WORK_BYTES], file_beside)
	ipc.memory_free(work, WORK_BYTES)
	ipc.memory_free(file, max(count, 1))
	beside_drop()
	if wrong != .None {
		show_begin(.Monument)
		g_note = gpu.load_error_text(wrong)
		return true
	}
	path := string(f.root[:f.root_count])
	count = copy(g_name[:], path[len(path) - len(name_last(path)):])
	if model_stage(&g_context, &g_stage, &g_model, string(g_name[:count])) != .None {
		show_begin(.Monument)
		g_note = "There is no memory for all of it"
		return true
	}
	if g_model.textures_lost > 0 {
		g_note = "Some materials or pictures are missing or damaged"
	}
	stage_shown()
	return true
}

@(private="file")
file_read :: proc "contextless" (f: ^app.Folder, path: string, most: u64) -> (file: [^]u8, count: int, error: string) {
	if wrong := ipc.fs_call(&f.files, .Open, path); wrong != .None {
		return nil, 0, ipc.fs_error_text(wrong)
	}
	if f.channel.is_directory {
		return nil, 0, "That is a folder"
	}
	if f.channel.size > most {
		return nil, 0, "The file is too large"
	}
	size := int(f.channel.size)
	file = ipc.memory_new(max(size, 1))
	wrong: ipc.Fs_Error
	count, wrong = ipc.fs_load(&f.files, file[:size])
	if wrong != .None || count != size {
		ipc.memory_free(file, max(size, 1))
		return nil, 0, ipc.fs_error_text(wrong if wrong != .None else .Broken)
	}
	return
}

// What a model asks for by name. A gpu.Fetch
@(private="file")
file_beside :: proc "contextless" (user_ptr: rawptr, name: string) -> []u8 {
	beside_drop()
	path_bytes: [ipc.PATH_BYTES_MOST]u8
	path := string(path_bytes[:copy(path_bytes[:], name)])
	for &b in path_bytes[:len(path)] {
		if b == '\\' {
			b = '/'
		}
	}
	for len(path) > 2 && path[:2] == "./" {
		path = path[2:]
	}
	error := "?"
	for &f, i in app.g_folders[:app.g_folder_count] {
		if i == g_first || error == "" {
			continue
		}
		if strings.equal_fold(name_last(string(f.root[:f.root_count])), name_last(path)) {
			g_beside, g_beside_bytes, error = file_read(&f, "", BESIDE_BYTES_MOST)
			continue
		}
		// Paths of the machine it was made on mean nothing here, but the file is often right beside.
		if ipc.path_is_below(path) {
			g_beside, g_beside_bytes, error = file_read(&f, path, BESIDE_BYTES_MOST)
		}
		if error != "" {
			g_beside, g_beside_bytes, error = file_read(&f, name_last(path), BESIDE_BYTES_MOST)
		}
	}
	return g_beside[:g_beside_bytes] if error == "" else nil
}

@(private="file")
beside_drop :: proc "contextless" () {
	if g_beside != nil {
		ipc.memory_free(g_beside, max(g_beside_bytes, 1))
		g_beside, g_beside_bytes = nil, 0
	}
}

@(private="file")
name_last :: proc "contextless" (path: string) -> string {
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	return path[start:]
}
