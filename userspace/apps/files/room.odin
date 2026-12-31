package files

import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/app"

// How much room there is on the volumes that were given as a whole. [doc:services/23-files#23] (23.19)

@(private="file")
g_rooms: [app.FOLDERS_MOST]ipc.Fs_Room // `total` 0: not known

room_read :: proc "contextless" (at: int) {
	was := g_wait.what
	if aside_begin(at) {
		room, _ := ipc.fs_room(&app.g_folders[at].files)
		g_rooms[at] = room if !g_wait.gave_up else g_rooms[at]
	}
	aside_end(at, was)
}

// What a file of that size takes there, or a folder with nothing in it.
room_needed :: proc "contextless" (at: int, size: u64, is_folder := false) -> u64 {
	unit := max(g_rooms[at].unit, 1)
	return math.ceil_div(max(size, 1) if is_folder else size, unit) * unit
}

// Whether what a job has measured fits. If nobody knows, the disk says it later.
room_there :: proc "contextless" (at: int) -> bool {
	r := &g_rooms[at]
	if r.total == 0 || g_job.needs <= r.free {
		return true
	}
	text: ui.Phrase
	ui.phrase_add(&text, "That needs ")
	size_add(&text, g_job.needs)
	ui.phrase_add(&text, ", and there is only room for ")
	size_add(&text, r.free)
	message_set(ui.phrase_text(&text))
	g_job.failed = true
	return false
}

// Such as ", 1.5 GiB free", or nothing.
room_text :: proc "contextless" (at: int) -> (text: ui.Phrase) {
	if r := &g_rooms[at]; r.total > 0 {
		ui.phrase_add(&text, ", ")
		size_add(&text, r.free)
		ui.phrase_add(&text, " free")
	}
	return
}