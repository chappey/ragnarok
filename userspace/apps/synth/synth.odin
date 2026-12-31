/*
An instrument to play with the keys of the computer: 14 sounds to begin with, all that makes them up to turn, and phrases that
repeat while one plays over them. lib:media/synth makes the sound. [doc:services/83-synth#83]

  synth.odin  the window, the keys, and what is asked before something is lost
  piano.odin  from keys to notes, chords and arpeggios
  loops.odin  phrases that repeat, and recording them
  drums.odin  the page with the drum machine
  sound.odin  what goes to the mixer, and when it is heard
  file.odin   files with sounds and loops, and those with sound
  view.odin   the picture
*/
package synth_app

import "lib:draw"
import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

PICTURE_US :: 50_000 // our choice: between two pictures while something sounds

KEY_SHIFTS :: [2]u8{0xE1, 0xE5} // HID Usage Tables 1.7, 10

// What waits for an answer, as it would lose what is not saved
Question :: enum {
	None,
	Quit,
	New,
	Open, // asks for a file
	Take, // the one that was dropped
}

g_ui: ui.Context
g_patches: [synth.PRESETS]synth.Patch
g_slot: int // the one that the keys play
g_question: Question
g_naming: bool
g_name: ui.Field
g_message: ui.Phrase
g_message_wrong: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "synth")
	app.g_closes = .Later
	ipc.drop_accept(.Writes)
	sound_open()
	all_reset()
	app.g_meanwhile = proc "contextless" () { // a picture of a large window takes long
		sound_feed()
	}
	message_set("Play on the letter keys, as on the piano above")
	if app.g_folder_count > 0 {
		first := app.g_folders[0]
		app.g_folder_count = 0
		if ipc.fs_call(&first.files, .Open) == .None && first.channel.is_directory { // the one that a shell is in
			ipc.files_leave(&first.files)
		} else {
			song_open(first)
		}
	}
	if app.g_sound == nil {
		message_set("There is no sound card, so nothing will be heard", wrong = true)
	}
	drawn, pause := u64(0), u64(PICTURE_US)
	due := true
	for {
		idle := true
		for event, key in app.next() {
			idle = false
			due |= ui.event(&g_ui, event)
			due |= event_take(event, key)
			if event.kind == .Button {
				sound_feed()
				view_draw()
			}
		}
		if app.g_closes == .Wished {
			app.g_closes = .Later
			ask(.Quit)
			due = true
		}
		sound_feed()
		export_step()
		moves := song_runs() || !synth.is_silent(&g_synth) || g_recording != .Off || g_export.out.runs
		if due || idle && !moves || moves && ipc.now_us() >= drawn + pause { // woken for nothing: it may have a new size
			began := ipc.now_us()
			view_draw()
			due = false
			drawn = ipc.now_us()
			pause = max(PICTURE_US, (drawn - began) * 4) // most of the time is for the sound
		}
		ipc.window_playing(song_runs())
		if !g_export.out.runs {
			app.wait(drawn + pause if moves else 0)
		}
	}
}

message_set :: proc "contextless" (parts: ..string, wrong := false) {
	g_message, g_message_wrong = {}, wrong
	ui.phrase_add(&g_message, ..parts)
}

// True if the picture could be another one.
event_take :: proc "contextless" (event: ipc.Event, key: keys.Key) -> bool {
	#partial switch event.kind {
	case .Key:
		if event.code == KEY_SHIFTS[0] || event.code == KEY_SHIFTS[1] {
			pedal_set(event.down)
			return true
		}
		if g_drums_shown {
			if drum, ok := drum_of(event); ok && event.down && !app.control_held() && g_question == .None {
				drum_play(drum)
				sound_feed()
				return true
			}
		} else if above, ok := music_ui.letter_find(event.code); ok && !g_naming && g_question == .None {
			if !event.down {
				piano_up(event.code)
				return true
			}
			if !app.control_held() {
				piano_down(event.code, above)
				sound_feed()
				return true
			}
		} else if !event.down {
			piano_up(event.code)
		}
	case .Pad: // on both pages
		if drum, ok := drum_of(event); ok && event.down {
			drum_play(drum)
			sound_feed()
			return true
		}
	case .Blur: piano_release() // the keys go up somewhere else
	case .Paste:
		if g_naming {
			ui.field_paste(&g_name, ipc.clip_pasted())
			return true
		}
	case .Button:
		if event.code != 1 {
			break
		}
		if above, ok := piano_at({int(event.x), int(event.y)}); ok && event.down && g_question == .None {
			piano_down(POINTER, above)
		} else if !event.down {
			piano_up(POINTER)
		}
	case .Motion: // from one key to the next while the button is down
		if g_paint.on {
			return true
		}
		if held := held_find(POINTER); held != nil && !held.up {
			if above, ok := piano_at({int(event.x), int(event.y)}); ok && above != held.above {
				piano_down(POINTER, above)
				sound_feed()
				return true
			}
		}
	case .Drop:
		if g_changed {
			ask(.Take)
		} else {
			drop_take()
		}
		return true
	case .Chosen:
		choice_take()
		return true
	}
	repeats := g_naming || g_question != .None || key == keys.UP || key == keys.DOWN || key == keys.LEFT || key == keys.RIGHT
	if key != 0 && (event.kind == .Key || repeats) {
		key_take(key)
		return true
	}
	return false
}

key_take :: proc "contextless" (key: keys.Key) {
	if g_question != .None {
		answer_take(ui.dialog_key(key))
		return
	}
	if g_naming {
		switch key {
		case keys.ENTER:  name_keep()
		case keys.ESCAPE: g_naming = false
		case:             ui.field_key(&g_name, key)
		}
		return
	}
	if g_drums_shown && drums_key(key) {
		return
	}
	switch key {
	case keys.F3:            drums_page()
	case keys.F4:            drums_toggle()
	case keys.UP:            slot_set((g_slot + synth.PRESETS - 1) % synth.PRESETS)
	case keys.DOWN:          slot_set((g_slot + 1) % synth.PRESETS)
	case keys.LEFT:          octave_set(g_octave - 1)
	case keys.RIGHT:         octave_set(g_octave + 1)
	case keys.TAB:           chords_step()
	case keys.ENTER:         arpeggio_toggle()
	case '`', '~':           metronome_toggle()
	case ' ':                record_toggle()
	case keys.BACKSPACE:
		for number := TRACKS - 1; number >= 0; number -= 1 {
			if g_tracks[number].length > 0 {
				track_clear(number)
				break
			}
		}
	case keys.F2:            name_begin()
	case keys.CONTROL | 'n': ask(.New)
	case keys.CONTROL | 'o': ask(.Open)
	case keys.CONTROL | 's':
		if app.shift_held() {
			song_save_as()
		} else {
			song_save()
		}
	case keys.CONTROL | 'e': export_begin()
	case keys.CONTROL | 'z': track_restore()
	case keys.ESCAPE:
		if g_recording != .Off {
			g_recording = .Off
			message_set("Nothing was recorded")
		} else {
			ask(.Quit)
		}
	}
}

slot_set :: proc "contextless" (slot: int) {
	g_slot = slot
}

octave_set :: proc "contextless" (octave: int) {
	g_octave = clamp(octave, -3, 3)
}

chords_step :: proc "contextless" () {
	g_chords = Chords((int(g_chords) + 1) % len(Chords))
}

// What is held goes on in the new way with the next key.
arpeggio_toggle :: proc "contextless" () {
	piano_release()
	g_arpeggio = Arpeggio((int(g_arpeggio) + 1) % len(Arpeggio))
}

name_begin :: proc "contextless" () {
	piano_release()
	g_naming = true
	ui.field_set(&g_name, synth.patch_name(&g_patches[g_slot]))
}

name_keep :: proc "contextless" () {
	g_naming = false
	if g_name.count > 0 {
		synth.patch_name_set(&g_patches[g_slot], ui.field_text(&g_name))
		g_changed = true
	}
}

// -- What could lose something --

ask :: proc "contextless" (question: Question) {
	piano_release()
	g_question = question
	if !g_changed && !(question == .Quit && g_export.out.runs) {
		answer_take(.Yes)
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	if answer == .None {
		return
	}
	question := g_question
	g_question = .None
	if answer == .No {
		if question == .Take {
			app.dropped_forget()
		}
		return
	}
	switch question {
	case .None:
	case .Quit:
		music_ui.export_stop(&g_export.out)
		if app.g_sound != nil {
			ipc.audio_take_back(app.g_sound)
		}
		ipc.exit()
	case .New:
		all_reset()
		file_leave()
		g_mixed.root_count = 0
		message_set("All sounds are as they came")
	case .Open: app.choose_open(ENDING, writes = true)
	case .Take: drop_take()
	}
}

drop_take :: proc "contextless" () {
	if app.g_dropped_count > 0 {
		file := app.g_dropped[0]
		copy(app.g_dropped[:], app.g_dropped[1:app.g_dropped_count])
		app.g_dropped_count -= 1
		app.dropped_forget()
		song_open(file)
	}
}

choice_take :: proc "contextless" () {
	file, ok := app.chosen_take()
	if !ok {
		return
	}
	if app.g_choosing != .Save {
		song_open(file)
		return
	}
	if g_export_asked {
		export_write(file)
		return
	}
	if is_mixed(&file) {
		message_set("Not saved: that file still has sounds or loops of its own. Choose another name", wrong = true)
		ipc.files_leave(&file.files)
		return
	}
	file_leave()
	g_file, g_file_is_there = file, true
	song_save()
}

held_find :: proc "contextless" (usage: u8) -> ^Held {
	for &held in g_held {
		if held.usage == usage {
			return &held
		}
	}
	return nil
}

// The piano key at that place of the window
piano_at :: proc "contextless" (at: [2]int) -> (above: u8, ok: bool) {
	if !draw.contains(g_piano, at) {
		return
	}
	for black in ([2]bool{true, false}) { // those lie on top
		for i in 0 ..< PIANO_KEYS {
			if music_ui.is_black(i) == black && draw.contains(piano_rect(i), at) {
				return u8(i), true
			}
		}
	}
	return
}
