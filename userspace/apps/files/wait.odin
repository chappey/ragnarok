package files

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
A disk that fails can take two minutes for one request. Until then the window is drawn, says which volume it waits for, and
can be closed, and whatever only reads can be given up. What the user types meanwhile is not kept, but for what leads
elsewhere: it would be done to a list that nobody has seen yet. [doc:services/03-file-systems#3] (3.14),
[doc:services/23-files#23] (23.22)
*/

// Our choices
WAIT_SLOW_US  :: u64(200_000) // most of what a volume is asked takes less, and is not worth a picture
WAIT_HANGS_US :: u64(2_000_000) // from then on it is said not to respond

// Who wants what is read, and so what gives it up
Wait_For :: enum u8 {
	User, // Escape, or a key or click that leads elsewhere
	Look, // any key or click, as those are about something else
	Aside, // the same, or if it takes long: the window does without it
}

g_wait: struct {
	what:     Wait_For,
	on:       bool, // the picture that is drawn is for this
	gives_up: bool, // Escape would do that
	gave_up:  bool, // something was, since this was last set back
	holds:    bool, // a file is being written, so nothing is given up before its end
	since_us: u64,
}
g_drawing: bool

// Whose volume had not responded when something was asked of it aside, see lacks_follow.
g_lacks: [app.FOLDERS_MOST]bool

// Whether something was given up there and has no response yet. Whatever is asked of it would have to wait for that.
volume_hangs :: proc "contextless" (files: ^ipc.Files) -> bool {
	return files.channel != nil && ipc.fs_busy(files)
}

// Whether an error says that the volume has not responded, and not that another program is writing there.
is_late :: proc "contextless" (files: ^ipc.Files, error: ipc.Fs_Error) -> bool {
	return error == .Busy && (g_wait.gave_up || volume_hangs(files))
}

// For what the window can do without: begins it, unless it would have to wait for something that was given up. Then, or
// if that happens to it, aside_end tells so, and lacks_follow has it done again.
aside_begin :: proc "contextless" (at: int) -> bool {
	g_wait.what, g_wait.gave_up = .Aside, volume_hangs(&app.g_folders[at].files)
	return !g_wait.gave_up
}

aside_end :: proc "contextless" (at: int, was: Wait_For) -> (late: bool) {
	late = g_wait.gave_up
	g_lacks[at] |= late
	g_wait.what, g_wait.gave_up = was, false
	return
}

// Before a file is changed by several requests, reads among them. If one of those were given up, the rest could not be sent
// either, and nobody else could write there. So the first one can be, and then nothing until change_end.
change_begin :: proc "contextless" (files: ^ipc.Files) -> (error: ipc.Fs_Error) {
	g_wait.gave_up = false
	error = ipc.fs_await(files)
	g_wait.holds = error == .None
	return
}

change_end :: proc "contextless" () {
	g_wait.holds = false
}

// Whether a volume has responded that something was missing of.
lacks_follow :: proc "contextless" () -> (new: bool) {
	if g_mode != .List || g_unpacks {
		return
	}
	for &lacks, at in g_lacks[:app.g_folder_count] {
		if lacks && !volume_hangs(&app.g_folders[at].files) {
			lacks, g_places_old, new = false, true, true
			room_read(at)
			for &pane in g_panes {
				if pane.at == TOP && pane.waits {
					pane.waits = false
					g = &pane
					folder_reread()
				}
			}
			g = &g_panes[g_pane]
		}
	}
	return
}

// Why something was not done, where an error alone would blame somebody else.
error_text :: proc "contextless" (error: ipc.Fs_Error) -> string {
	return "The volume does not respond" if error == .Busy && g_wait.gave_up else ipc.fs_error_text(error)
}

// See ipc.g_fs_wait.
volume_wait :: proc "contextless" (since_us: u64) -> bool {
	w := &g_wait
	if slow_us := since_us + WAIT_SLOW_US; ipc.now_us() < slow_us {
		ipc.wake_wait(slow_us)
		return true
	}
	if g_drawing { // the picture itself asks, and cannot be drawn meanwhile
		w.gave_up = true
		return false
	}
	files := &ipc.g_fs_waited
	reads := ipc.fs_only_reads(files.channel.op) && !w.holds
	works := g_job.what != ""
	if !reads && !works && app.g_closes == .At_Once {
		app.g_closes = .Later // what is written comes to its end first
	}
	w.on, w.since_us = true, since_us
	w.gives_up = reads && (!works || g_job.source != nil && g_job.source.channel == files.channel)
	wait_show()
	over := job_events() if works else wait_events(reads)
	if !works && app.g_closes == .Wished && (reads || g_choose.on) {
		ipc.exit()
	}
	hangs_us := since_us + WAIT_HANGS_US
	hangs := ipc.now_us() >= hangs_us
	if !(over && w.gives_up) && !(hangs && reads && !works && w.what == .Aside) {
		ipc.wake_wait(0 if hangs else hangs_us)
		w.on = false
		return true
	}
	w.on, w.gave_up = false, true
	return false
}

// Who asks still uses the paths that a picture is made with.
@(private="file")
wait_show :: proc "contextless" () {
	joined, full, at := g_joined, g_full, g
	view_draw()
	g_joined, g_full, g = joined, full, at
}

// Whether it is to be given up. The keys and clicks that say so because they are about something else stay for later.
@(private="file")
wait_events :: proc "contextless" (reads: bool) -> bool {
	for event in event_first() {
		key: keys.Key
		if event.kind == .Key && event.down {
			none: keys.State
			key = keys.take(&none, event.code, true, 0)
		}
		clicks := event.kind == .Button && event.down
		switch {
		case !reads:
			if g_choose.on && key == keys.ESCAPE { // what it writes is only a try, a new folder, or where it was last
				ipc.exit()
			}
		case g_wait.what != .User:
			if clicks || key != 0 || event.kind == .Wheel || event.kind == .Drop || event.kind == .Paste {
				return true
			}
		case key == keys.ESCAPE:
			if g_choose.on {
				ipc.exit()
			}
			app.next()
			return true
		case g_choose.on: // keys that come too early do not count there
		case clicks, key == 'h', key == 'b', key == keys.LEFT, key == keys.BACKSPACE, key == keys.TAB:
			return true
		}
		app.next()
		#partial switch event.kind {
		case .Drop: drops_forget()
		case .Motion: ui.event(&g_ui, event)
		case .Blur, .Button:
			ui.event(&g_ui, event)
			g_press.on = false
		}
	}
	return false
}

// Lets go of what was dropped but for what is being copied.
drops_forget :: proc "contextless" () {
	for app.g_dropped_count > g_job.drops {
		app.g_dropped_count -= 1
		ipc.files_leave(&app.g_dropped[app.g_dropped_count])
	}
}

// Ends the program if the user has closed the window while something was written.
closing_follow :: proc "contextless" () {
	if app.g_closes == .Wished {
		if g_message_count > 0 {
			ipc.exit(string(g_message[:g_message_count]))
		}
		ipc.exit()
	}
	app.g_closes = .At_Once
}

wait_draw :: proc "contextless" (r: draw.Rect) {
	hangs := ipc.now_us() >= g_wait.since_us + WAIT_HANGS_US
	text: ui.Phrase
	ui.phrase_add(&text, "" if hangs else "Waiting for ")
	ui.phrase_number(&text, u64(ipc.g_fs_waited.volume))
	ui.phrase_add(&text, ":/ does not respond" if hangs else ":/")
	rest := r
	ui.label_next(&g_ui, &rest, ui.phrase_text(&text), theme.WARN if hangs else theme.MUTED_HI)
	works := g_job.what != ""
	hint := "  What is written there has to end first"
	switch {
	case app.g_closes == .Wished:    hint = "  Then it closes"
	case works && g_job.stopped:     hint = "  Then it stops"
	case works && !g_wait.gives_up:  hint = "  Escape stops once it does"
	case works:                      hint = "  Escape stops"
	case g_choose.on:                hint = "  Escape cancels"
	case g_wait.gives_up:            hint = "  Escape gives up"
	}
	ui.label(&g_ui, rest, hint, theme.MUTED_HI)
}