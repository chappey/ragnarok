package storage

import "lib:ipc"
import "lib:ui"
import "lib:ui/app"

/*
A volume on which a change was cut short, as by a power cut, is marked. This says so, has its service look over all of it,
and asks before anything is put right. The terminal's `check` tells more. [doc:services/45-storage#45] (45.13)
*/

g_marked: [app.FOLDERS_MOST]bool

g_look: struct {
	on:      bool,
	given:   int,
	repairs: bool,
	percent: u64,
	plan:    ui.Phrase, // what a repair would do
}

marks_read :: proc "contextless" () {
	for &f, i in app.g_folders[:app.g_folder_count] {
		g_marked[i] = false
		if g_rooms[i].total == 0 || !f.files.writable {
			continue
		}
		if r, error := ipc.fs_check(&f.files); error == .None { // the first step says it
			g_marked[i] = bool(r.is_marked)
			ipc.fs_check(&f.files, stop = true)
		}
	}
}

// The volume that is shown, or picked in the list of all.
volume_shown :: proc "contextless" () -> int {
	if g_open != NONE {
		return int(g_folders[g_open].given)
	}
	return int(g_rows[g_list.picked]) if g_list.count > 0 else NONE
}

look_begin :: proc "contextless" (repairs := false) {
	given := g_look.given if repairs else volume_shown()
	switch {
	case given == NONE:
	case work_is_left():
		message_set("First all has to be read")
	case g_rooms[given].total == 0:
		message_set("Only a whole volume can be checked, and not this one")
	case:
		g_look = {on = true, given = given, repairs = repairs}
	}
}

look_stop :: proc "contextless" () {
	if g_look.on && !g_look.repairs { // one of those ends by itself
		g_look.on = false
		ipc.fs_check(&app.g_folders[g_look.given].files, stop = true)
	}
}

// Goes on until that time. True once it is over.
look_step :: proc "contextless" (until_us: u64) -> bool {
	l := &g_look
	files := &app.g_folders[l.given].files
	for ipc.now_us() < until_us {
		r: ^ipc.Fs_Check
		error: ipc.Fs_Error
		if l.repairs {
			r, error = ipc.fs_repair(files)
		} else {
			r, error = ipc.fs_check(files)
		}
		if error != .None {
			l.on = false
			message_set("Cannot look over it: ", ipc.fs_error_text(error))
			return true
		}
		if r.state != .Going {
			l.on = false
			look_end(r)
			return true
		}
		l.percent = min(r.done * 100 / max(r.all, 1), 99)
	}
	return false
}

@(private="file")
look_end :: proc "contextless" (r: ^ipc.Fs_Check) {
	l := &g_look
	text: ui.Phrase
	r := r^ // the next request writes over it
	g_marked[l.given] = bool(r.is_marked)
	switch {
	case r.state == .Changed:
		message_set("Something wrote there meanwhile: try it again")
	case r.state == .Damaged && r.pairs == 0:
		message_set("It is damaged. Write nothing there: `check` in the terminal says what it is")
	case r.state == .Lost && r.problem != .None:
		message_set("All files are whole. The lost room stays so: `repair` in the terminal says why")
	case l.repairs:
		if r.state != .Sound {
			message_set("Not all could be put right: `check` in the terminal says what is left")
			return
		}
		if r.made > 0 {
			ui.phrase_number(&text, u64(r.made))
			ui.phrase_add(&text, " file is in found-" if r.made == 1 else " files are in found-")
			ui.phrase_number(&text, u64(r.made_in))
			ui.phrase_add(&text, " now. ")
		}
		scan_begin()
		message_set(ui.phrase_text(&text), "All is as it should be")
		g_message_is_good = true
	case r.state == .Sound && !r.is_marked && r.tails == 0:
		message_set("All is as it should be")
		g_message_is_good = true
	case:
		if r.pairs > 0 {
			ui.phrase_add(&text, "One name goes of a file that has two")
		} else if r.state == .Lost {
			ui.phrase_number(&text, r.lost)
			ui.phrase_add(&text, " lost cluster becomes " if r.lost == 1 else " lost clusters become ")
			ui.phrase_number(&text, u64(r.pieces))
			ui.phrase_add(&text, " file in a new folder" if r.pieces == 1 else " files in a new folder")
		} else {
			ui.phrase_add(&text, "All files are whole")
		}
		l.plan = text
		g_asks = .Repair
	}
}