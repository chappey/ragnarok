/*
Records what is on the screen and what is heard, to a file or into memory: then the last seconds can still be saved
once something has happened. [doc:services/54-record#54]

  screen.odin     pictures of the screen, and those that are kept
  sound.odin      the same for what all programs play
  gain.odin       how loud that is in the file
  countdown.odin  three seconds to get ready
  writer.odin     Matroska files of both
  view.odin       the window
  clips.odin      the files that are there
  room.odin       how long there is room for more
*/
package record

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/settings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

TICK_US :: u64(100_000) // our choice: how often the sound is looked at

g_ui: ui.Context
g_options: settings.Settings // of which only `capture` is ours
g_file: ^ipc.Files // of the settings, or nil
g_videos: [2]^ipc.Files // the same folder twice: for a recording and to look at it, and for a replay
g_replaying: bool // the last seconds are kept
g_message: string // what went wrong
g_note: ui.Phrase // or what went well
g_ordered: u32 // the last order that was taken
g_saving_for: bool // that order is over once the file is written

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_message = message
	app.g_closes = .Later
	app.open(start, "record")
	folders_find()
	if g_capture == nil || g_videos[0] == nil {
		ipc.exit("Only the window manager can start it")
	}
	options_load()
	g_capture.window = ipc.g_window_id
	g_capture.status.runs = true
	clips_read()
	seen := ipc.fs_watch(g_videos[0])
	due := true
	for {
		for event, key in app.next() {
			due |= ui.event(&g_ui, event)
			if event.kind == .Key && event.down {
				key_take(key)
			} else if key != 0 {
				ui.list_key(&g_clips, key)
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		if app.g_closes == .Wished { // nothing that was recorded is lost
			count_cancel()
			recording_stop()
			if !g_recording.active && !g_replay.active {
				ipc.exit()
			}
		}
		now := ipc.now_us()
		orders_take()
		due |= count_step(now)
		due |= part_look()
		due |= sound_step(now)
		due |= screen_step(now)
		due |= numbers_step(now)
		room_step(now)
		busy := writers_step(now)
		status_tell(now)
		if !busy && ipc.fs_changed(g_videos[0], &seen) {
			clips_read()
			due = true
		}
		if (due || app.is_picture_due()) && !g_capture.hidden {
			view_draw()
			due = false
		}
		if !busy {
			app.wait(min(now + TICK_US, screen_due_us()))
		}
	}
}

message :: proc "contextless" (m: ^ipc.Message) {
	if m.kind != .Connect {
		return
	}
	#partial switch m.service {
	case .Capture:
		if g_capture != nil { // another run of the window manager: it knows nothing of us
			ipc.exit("The window manager has started again")
		}
		g_capture, g_capture_peer = ipc.connect(ipc.Capture, m), m.peer
	case .Tap: g_tap = ipc.connect(ipc.Audio_Tap, m, {.Read})
	}
}

folders_find :: proc "contextless" () {
	for &f in app.g_folders[:app.g_folder_count] {
		switch {
		case string(f.root[:f.root_count]) == ipc.SETTINGS_FILE: g_file = &f.files
		case g_videos[0] == nil:                                 g_videos[0] = &f.files
		case:                                                    g_videos[1] = &f.files
		}
	}
}

options_load :: proc "contextless" () {
	g_options = settings.DEFAULT
	if g_file != nil {
		error: ipc.Fs_Error
		if g_options, error = settings.load(g_file); error != .None {
			g_message = ipc.fs_error_text(error)
		}
	}
	screen_wish_set()
}

// Another value for one of them, which holds from the next picture on.
option_set :: proc "contextless" (option: ^int, value: int) {
	if option^ != value {
		option^ = value
		options_save()
	}
}

options_save :: proc "contextless" () {
	screen_wish_set()
	if g_file == nil {
		return
	}
	if error := settings.save(g_file, &g_options, .Capture); error != .None {
		g_message = ipc.fs_error_text(error)
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	g_message, g_note = "", {}
	if ui.list_key(&g_clips, key) {
		return
	}
	switch key {
	case 'r':  recording_ask()
	case 'b':  replay_set(!g_replaying)
	case 's':  replay_save("")
	case 'a':  part_set({})
	case 'x':  part_pick()
	case 'c':  pointer_toggle()
	case 'm':  g_muted = !g_muted
	case 't':  counts_toggle()
	case '+', '=': option_set(&g_options.capture.gain_db, min(gain_db() + 1, GAIN_MOST))
	case '-':  option_set(&g_options.capture.gain_db, max(gain_db() - 1, -GAIN_MOST))
	case '0':  option_set(&g_options.capture.gain_db, 0)
	case 'v':  g_preview = !g_preview
	case '\n': clip_open()
	case 'q': app.g_closes = .Wished
	case keys.ESCAPE:
		if counting() {
			count_cancel()
		} else {
			app.g_closes = .Wished
		}
	}
}

// -- What it can do. An empty word means that it worked --

// By the button or the key of this window
recording_ask :: proc "contextless" () {
	if g_options.capture.countdown && !g_recording.active && !counting() {
		count_begin()
	} else {
		recording_toggle()
	}
}

recording_toggle :: proc "contextless" () {
	if counting() {
		count_cancel()
	} else if g_recording.active {
		recording_stop()
	} else if wrong := recording_start(); wrong != "" {
		g_message = wrong
	}
}

recording_start :: proc "contextless" () -> (wrong: string) {
	if g_recording.active {
		return "It is recording already"
	}
	g_begin_us = 0 // an order does not wait for the count
	keeping_begin()
	screen_wish_set() // a picture at once, even if nothing moves
	if wrong = writer_begin(&g_recording, g_videos[0], "rec_", ""); wrong != "" {
		keeping_end()
	}
	return
}

recording_stop :: proc "contextless" () {
	if g_recording.active && g_recording.end_us == 0 {
		g_recording.end_us = ipc.now_us()
	}
}

replay_set :: proc "contextless" (on: bool) {
	if on == g_replaying {
		return
	}
	g_replaying = on
	if on {
		keeping_begin()
		screen_wish_set()
	} else {
		keeping_end()
	}
}

replay_save :: proc "contextless" (name: string) -> (wrong: string) {
	switch {
	case !g_replaying:                wrong = "The replay buffer is off (b)"
	case g_replay.active:             wrong = "A replay is being saved already"
	case g_frame_end == g_frame_first: wrong = "There is nothing in the buffer yet"
	case:
		now := ipc.now_us()
		from := max(now - min(now, u64(g_options.capture.replay_s) * 1_000_000), g_frame[g_frame_first % FRAMES_MOST].at_us)
		at := g_frame_first
		for at + 1 < g_frame_end && g_frame[(at + 1) % FRAMES_MOST].at_us <= from { // the one that was there then
			at += 1
		}
		if wrong = writer_begin(&g_replay, g_videos[1], "replay_", name); wrong == "" {
			w := &g_replay
			w.from_us, w.end_us, w.frame, w.sound, w.is_placed = from, now, at, ipc.tap_place(from), true
		}
	}
	if wrong != "" {
		g_message = wrong
	}
	return
}

// Whoever gives orders sees only what became of them.
orders_take :: proc "contextless" () {
	c := g_capture
	if g_saving_for {
		w := &g_recording if c.order == .Stop else &g_replay
		if !w.active {
			g_saving_for = false
			order_answer(w.wrong)
		}
		return
	}
	if intrinsics.atomic_load(&c.ordered) == c.done {
		return
	}
	wrong := ""
	switch c.order {
	case .Status:
	case .Toggle: recording_toggle()
	case .Start:  wrong = recording_start()
	case .Stop:
		if g_recording.active {
			recording_stop()
			g_saving_for = true
			return
		}
		wrong = "" if counting() else "It is not recording"
		count_cancel()
	case .Replay_On:  replay_set(true)
	case .Replay_Off: replay_set(false)
	case .Save:
		wrong = replay_save(string(c.order_name.bytes[:min(c.order_name.count, len(c.order_name.bytes))]))
		if wrong == "" {
			g_saving_for = true
			return
		}
	}
	order_answer(wrong)
}
order_answer :: proc "contextless" (wrong: string) {
	c := g_capture
	status_fill(ipc.now_us())
	c.answer_count = u32(copy(c.answer[:], wrong))
	intrinsics.atomic_store(&c.done, c.ordered)
	sys.event_raise(g_capture_peer)
}

status_fill :: proc "contextless" (now: u64) {
	s := &g_capture.status
	s.recording, s.replaying = b32(g_recording.active), b32(g_replaying)
	s.recorded_ms = (now - g_recording.from_us) / 1000 if g_recording.active && g_recording.is_placed else 0
	s.buffered_ms = buffered_us(now) / 1000
	s.ring_bytes, s.frames, s.lost = kept_bytes(), g_frame_end, g_lost
}

// For the bar, which shows a light for each of the two.
status_tell :: proc "contextless" (now: u64) {
	s := &g_capture.status
	if bool(s.recording) != g_recording.active || bool(s.replaying) != g_replaying {
		status_fill(now)
		sys.event_raise(g_capture_peer)
	}
}