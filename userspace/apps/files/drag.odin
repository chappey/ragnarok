package files

import "lib:ipc"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"

// Taking entries to other windows by the mouse, and what others let go here. Services 5.21

DRAG_LEAST :: 6 // our choice: pixels from where the button went down

g_press: struct { // of the left button on an entry
	on:      bool,
	at:      [2]int,
	opens:   bool, // the entry, if the button goes up without a drag
	unmarks: bool, // the same
}

press_begin :: proc "contextless" (opens, unmarks: bool) {
	g_press = {true, g_ui.pointer, opens, unmarks}
}

// True if there is something new to draw.
press_event :: proc "contextless" (event: ipc.Event) -> bool {
	p := &g_press
	if !p.on {
		return false
	}
	#partial switch event.kind {
	case .Blur: p.on = false
	case .Motion:
		by := [2]int{int(event.x), int(event.y)} - p.at
		if abs(by.x) + abs(by.y) >= DRAG_LEAST {
			p.on = false
			picks_drag()
			return true
		}
	case .Button:
		if event.code != 1 || event.down {
			return false
		}
		p.on = false
		if p.unmarks {
			marks_clear()
		}
		if p.opens {
			picked_open()
		}
		return p.unmarks || p.opens
	}
	return false
}

@(private = "file")
picks_drag :: proc "contextless" () {
	if g.at == TOP || trash_shown() || g_archive_memory != nil || g.list.count == 0 || g_choose.on {
		return
	}
	about: ui.Phrase
	picks_text(&about)
	ipc.drag_begin(ui.phrase_text(&about))
	files := &app.g_folders[g.at].files
	if g.mark_count == 0 {
		entry := picked_entry()
		if path, ok := path_join(entry.name); ok && ipc.drag_give(files, path, entry.is_folder) {
			ipc.drag_show()
		}
		return
	}
	if g.mark_count > ipc.DROPS_MOST {
		message_set("No more than 8 can be dragged at once: Ctrl+C and Ctrl+V take any number")
		return
	}
	for entry in g.order[:g.count] {
		if !g.marks[entry] {
			continue
		}
		path, ok := path_join(g.entries[entry].name)
		if !ok || !ipc.drag_give(files, path, g.entries[entry].is_folder) {
			message_set("These paths are too long to drag them at once")
			return
		}
	}
	ipc.drag_show()
}

// Copies what was let go here into the folder that is shown.
drop_take :: proc "contextless" () {
	defer app.dropped_forget()
	g_message_count, g_told.count = 0, 0
	if g_mode != .List || g_unpacks || g_archive_memory != nil || trash_shown() {
		message_set("Nothing can be dropped here now")
		return
	}
	if app.g_dropped_count == 0 || !change_allowed() {
		return
	}
	job_begin("Counting")
	g_job.drops = app.g_dropped_count
	room_read(g.at)
	all: Job
	for &f in app.g_dropped[:app.g_dropped_count] {
		g_job.source = &f.files
		tree_measure(&f.files, "", g.at, &all)
	}
	g_job.source = nil
	g_job.what, g_job.items_all, g_job.bytes_all, g_job.needs = "Copying", all.items_all, all.bytes_all, all.needs
	if !g_job.stopped && !room_there(g.at) {
		job_end()
		return
	}
	last: Name
	to := &app.g_folders[g.at].files
	for &f in app.g_dropped[:app.g_dropped_count] {
		path := string(f.root[:f.root_count])
		name := path
		for i := len(path) - 1; i >= 0; i -= 1 {
			if path[i] == '/' {
				name = path[i + 1:]
				break
			}
		}
		if name == "" {
			job_fail("A whole volume cannot be copied", .Refused)
			break
		}
		full: [PATH_MOST + 32]u8
		above := app.folder_path(&f, full[:])
		here := path_full(g.at, path_now())
		if strings.starts_fold(here, above) && (len(here) == len(above) || here[len(above)] == '/') {
			job_fail("A folder cannot go into itself: ", .Refused, name)
			break
		}
		@(static) target: Path_Text
		if !job_breathe() || !free_name(to, path_now(), name, &target) {
			break
		}
		g_job.source = &f.files
		copied := tree_copy(&f.files, "", to, path_text(&target))
		g_job.source = nil
		if !copied {
			break
		}
		last = name_of(path_text(&target)[g.path_count + (1 if g.path_count > 0 else 0):])
	}
	job_end()
	picked_find(ui.field_text(&last))
}
