package storage

import "lib:app"
import "lib:fmt"
import "lib:ipc"

// The trash of a volume, as `files` keeps it: what was deleted lies in one folder, and in another a small file for each
// says where it was. Only whoever has the volume as a whole can get there. Services 23.9

TRASH       :: ".trash"
TRASH_FILES :: ".trash/files"
TRASH_NOTES :: ".trash/notes"
NAMES_TRIED :: 1000 // our choice

Path :: struct {
	bytes: [PATH_MOST]u8,
	count: int,
}

path_text :: proc "contextless" (p: ^Path) -> string {
	return string(p.bytes[:p.count])
}

path_set :: proc "contextless" (p: ^Path, parts: ..string) -> bool {
	p.count = 0
	for part in parts {
		if len(part) > len(p.bytes) - p.count {
			message_set("The path is too long")
			return false
		}
		p.count += copy(p.bytes[p.count:], part)
	}
	return true
}

// Whether a path is that of the trash, or of something in it.
in_trash :: proc "contextless" (path: string) -> bool {
	return fmt.starts_fold(path, TRASH) && (len(path) == len(TRASH) || path[len(TRASH)] == '/')
}

// Whether something in the folder that is shown can go to the trash.
trash_there :: proc "contextless" () -> bool {
	if g_open == NONE {
		return false
	}
	path: [PATH_MOST]u8
	return app.g_folders[g_folders[g_open].given].root_count == 0 && !in_trash(folder_path(g_open, &path))
}

@(private = "file")
file_write :: proc "contextless" (files: ^ipc.Files, path, text: string) -> ipc.Fs_Error {
	ipc.fs_call(files, .Create, path) or_return
	files.channel.count = u32(copy(files.channel.data.bytes[:], text))
	if error := ipc.fs_call(files, .Write); error != .None {
		ipc.fs_call(files, .Forget)
		return error
	}
	return ipc.fs_call(files, .Keep)
}

// A name that is not taken in the trash, with a number behind it if it has to be.
@(private = "file")
free_name :: proc "contextless" (files: ^ipc.Files, name: string, target, note: ^Path) -> bool {
	dot := len(name)
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	for number in 1 ..= NAMES_TRIED {
		text: [NAME_MOST + 8]u8
		tried := name if number == 1 else fmt.bprintf(text[:], "%s-%i%s", name[:dot], number, name[dot:])
		path_set(target, TRASH_FILES, "/", tried) or_return
		error := ipc.fs_call(files, .Open, path_text(target))
		if error == .Not_Found {
			return path_set(note, TRASH_NOTES, "/", tried, ".txt")
		}
		if error != .None {
			message_set("Cannot look into the trash: ", ipc.fs_error_text(error))
			return false
		}
	}
	message_set("There are too many files with that name in the trash")
	return false
}

// Moves what is at that path to the trash. The note comes first: then nothing lies there of which nobody knows where it
// was.
trash_put :: proc "contextless" (files: ^ipc.Files, path, name: string) -> bool {
	for folder in ([3]string{TRASH, TRASH_FILES, TRASH_NOTES}) {
		if error := ipc.fs_call(files, .Make_Directory, folder); error != .None && error != .Exists {
			message_set("Cannot make the trash: ", ipc.fs_error_text(error))
			return false
		}
	}
	@(static) target, note: Path
	free_name(files, name, &target, &note) or_return
	if error := file_write(files, path_text(&note), path); error != .None {
		message_set("Cannot write to the trash: ", ipc.fs_error_text(error))
		return false
	}
	if error := ipc.fs_move(files, path, path_text(&target)); error != .None {
		ipc.fs_call(files, .Remove, path_text(&note))
		message_set("Cannot delete it: ", ipc.fs_error_text(error))
		return false
	}
	return true
}

// After something was deleted for good that lay in the trash
trash_note_remove :: proc "contextless" (files: ^ipc.Files, name: string) {
	@(static) note: Path
	if path_set(&note, TRASH_NOTES, "/", name, ".txt") {
		ipc.fs_call(files, .Remove, path_text(&note))
	}
}

// Counts what went there. The folder for it is in the table if there was a trash when all was read; if not, or for a look
// into the trash, all is read anew once somebody goes where that shows.
trash_count :: proc "contextless" (given: int, files: int, size: u64, missed: int) {
	find :: proc "contextless" (parent: int, name: string) -> int {
		first, end := folders_in(parent)
		for at in first ..< end {
			if !g_folders[at].is_removed && fmt.equal_fold(folder_name(at), name) {
				return at
			}
		}
		return NONE
	}
	at := find(given, TRASH)
	at = find(at, "files") if at != NONE else NONE
	g_trash_new[given] = .Inside if at != NONE && g_trash_new[given] != .Missing else .Missing
	if at == NONE {
		at = given // so that the volume as a whole stays right
	}
	sums_change(at, files, size, missed, 1)
}

g_trash_new: [app.FOLDERS_MOST]enum u8 { // for each folder that was given: what the table does not have yet
	None,
	Inside, // what is in the trash
	Missing, // the trash itself
}

// Whether a folder has to be read anew before it can be shown.
trash_is_new :: proc "contextless" (folder: int) -> bool {
	if folder == NONE {
		return false
	}
	given := int(g_folders[folder].given)
	path: [PATH_MOST]u8
	switch g_trash_new[given] {
	case .None:
	case .Inside:  return in_trash(folder_path(folder, &path))
	case .Missing: return folder == given
	}
	return false
}