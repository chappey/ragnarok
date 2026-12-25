package files

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"

// The trash of a volume: what was deleted lies in one folder of it, and in another a small file for each of them says
// where it was. Only whoever has the volume as a whole can get there. Services 23.9

TRASH       :: ".trash"
TRASH_FILES :: ".trash/files"
TRASH_NOTES :: ".trash/notes"
NOTE_ENDING :: ".txt" // the path and nothing else, as any sign may be in one

g_told: ui.Phrase // in the status line, until the next key: what was done
g_origin: struct { // of the picked entry in the trash
	entry: Name,
	path:  Path_Text,
}

told_set :: proc "contextless" (count: u64, what: string) {
	g_told.count = 0
	ui.phrase_number(&g_told, count)
	ui.phrase_add(&g_told, what)
}

told_text :: proc "contextless" (parts: ..string) {
	g_told.count = 0
	ui.phrase_add(&g_told, ..parts)
}

trash_shown :: proc "contextless" () -> bool {
	return g.at != TOP && app.g_folders[g.at].root_count == 0 && path_now() == TRASH_FILES
}

// Whether something that is deleted here can go to the trash. It cannot go there twice.
trash_there :: proc "contextless" () -> bool {
	path := path_now()
	is_in := fmt.starts_fold(path, TRASH) && (len(path) == len(TRASH) || path[len(TRASH)] == '/')
	return app.g_folders[g.at].root_count == 0 && !is_in
}

trash_open :: proc "contextless" () {
	at := g.at
	if at == TOP || app.g_folders[at].root_count > 0 || !app.g_folders[at].files.writable {
		first, i := app.volume_first()
		at = i if first != nil else TOP
	}
	if at == TOP {
		message_set("There is no volume here with a trash")
		return
	}
	if !trash_make(&app.g_folders[at].files) {
		return
	}
	g.at = at
	g.path_count = copy(g.path[:], TRASH_FILES)
	folder_show("")
}

@(private="file")
trash_make :: proc "contextless" (files: ^ipc.Files) -> bool {
	for folder in ([3]string{TRASH, TRASH_FILES, TRASH_NOTES}) {
		if error := ipc.fs_call(files, .Make_Directory, folder); error != .None && error != .Exists {
			message_set("Cannot make the trash: ", error_text(error))
			return false
		}
	}
	return true
}

@(private="file")
note_path :: proc "contextless" (into: ^Path_Text, name: string) -> bool {
	text: [NAME_MOST + len(NOTE_ENDING)]u8
	return path_make(into, TRASH_NOTES, fmt.bprintf(text[:], "%s%s", name, NOTE_ENDING))
}

trash_note_remove :: proc "contextless" (files: ^ipc.Files, name: string) {
	@(static) note: Path_Text
	if note_path(&note, name) {
		ipc.fs_call(files, .Remove, path_text(&note))
	}
}

// Moves them to the trash. The note comes first: then nothing lies there of which nobody knows where it was.
picks_trash :: proc "contextless" () {
	files := &app.g_folders[g.at].files
	if !picks_take(&g_picks) || !trash_make(files) {
		return
	}
	job_begin("Deleting")
	for at := 0; at < g_picks.count; g_job.items_all += 1 {
		picks_next(&g_picks, &at)
	}
	@(static) source, target, note: Path_Text
	at := 0
	for name in picks_next(&g_picks, &at) {
		if !job_breathe() || !path_make(&source, path_now(), name) || !free_name(files, TRASH_FILES, name, &target, len(NOTE_ENDING)) {
			break
		}
		if !note_path(&note, path_text(&target)[len(TRASH_FILES) + 1:]) {
			break
		}
		job_name(name)
		if error := file_write(files, path_text(&note), path_text(&source)); error != .None {
			job_fail("Cannot write to the trash: ", error)
			break
		}
		if error := ipc.fs_move(files, path_text(&source), path_text(&target)); error != .None {
			ipc.fs_call(files, .Remove, path_text(&note))
			job_fail("Cannot delete ", error, name)
			break
		}
		g_job.done += 1
	}
	done := g_job.done
	job_end()
	if done > 0 && g_message_count == 0 {
		told_set(done, " in the trash: T shows it")
	}
}

file_write :: proc "contextless" (files: ^ipc.Files, path, text: string) -> ipc.Fs_Error {
	ipc.fs_call(files, .Create, path) or_return
	files.channel.count = u32(copy(files.channel.data.bytes[:], text))
	if error := ipc.fs_call(files, .Write); error != .None {
		ipc.fs_call(files, .Forget)
		return error
	}
	return ipc.fs_call(files, .Keep)
}

// Where something in the trash was. Nothing if that is not known.
trash_origin :: proc "contextless" (files: ^ipc.Files, name: string, into: ^Path_Text) -> bool {
	@(static) note: Path_Text
	into.count = 0
	if !note_path(&note, name) || ipc.fs_call(files, .Open, path_text(&note)) != .None {
		return false
	}
	count, error := ipc.fs_load(files, into.bytes[:])
	if error == .None && count > 0 && ipc.path_is_below(string(into.bytes[:count])) {
		into.count = count
	}
	return into.count > 0
}

// For the status line. It is read once for each entry that is picked.
picked_origin :: proc "contextless" () -> string {
	name := picked_entry().name
	files := &app.g_folders[g.at].files
	if g_job.what == "" && !g_wait.on && !volume_hangs(files) && ui.field_text(&g_origin.entry) != name { // else the connection is in use
		was := g_wait.gave_up
		g_wait.gave_up = false
		g_origin.entry = name_of(name)
		trash_origin(files, name, &g_origin.path)
		if g_wait.gave_up {
			g_origin.entry.count = 0
		}
		g_wait.gave_up = was
	}
	return path_text(&g_origin.path)
}

// Puts them back where they were. If something else has the name by now they get another one.
picks_restore :: proc "contextless" () {
	if !picks_take(&g_picks) {
		return
	}
	files := &app.g_folders[g.at].files
	job_begin("Restoring")
	@(static) source, origin, target: Path_Text
	at := 0
	for name in picks_next(&g_picks, &at) {
		if !job_breathe() || !path_make(&source, TRASH_FILES, name) {
			break
		}
		if !trash_origin(files, name, &origin) { // somebody has put it there by hand
			path_make(&origin, name)
		}
		whole := path_text(&origin)
		slash := 0
		for c, i in transmute([]u8)whole {
			if c == '/' {
				ipc.fs_call(files, .Make_Directory, whole[:i]) // the folder may be gone. If this fails, so does the rest
				slash = i
			}
		}
		if !free_name(files, whole[:slash], whole[slash + 1 if slash > 0 else 0:], &target) {
			break
		}
		if error := ipc.fs_move(files, path_text(&source), path_text(&target)); error != .None {
			job_fail("Cannot restore ", error, name)
			break
		}
		trash_note_remove(files, name)
		g_job.done += 1
	}
	done := g_job.done
	job_end()
	if done > 0 && g_message_count == 0 {
		told_set(done, " restored")
	}
}

trash_empty :: proc "contextless" () {
	files := &app.g_folders[g.at].files
	job_begin("Emptying the trash")
	if tree_remove(files, TRASH_FILES) && tree_remove(files, TRASH_NOTES) {
		told_text("The trash is empty")
	}
	trash_make(files)
	job_end()
}
