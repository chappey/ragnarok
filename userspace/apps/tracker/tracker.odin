/*
A music studio in one window: notes are written into patterns, row by row on 16 tracks, and the patterns are put in an order.
lib:media/song has the song and plays it with lib:media/synth. [doc:services/89-tracker#89]

  tracker.odin    the window, the keys, and what is asked before something is lost
  edit.odin       the cursor, writing into a pattern and into the order, changing a sound, undo
  sounds.odin     the page where a sound is made
  recording.odin  recordings as sounds
  sound.odin      what goes to the mixer, and which row is heard
  file.odin       files with songs
  import.odin     MOD and XM files
  export.odin     the song as a WAV or FLAC file
  view.odin       the picture
*/
package tracker

import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

PICTURE_US :: 100_000 // our choice: between two pictures while something sounds. A new row is shown at once

KEY_ONE :: 0x1E // HID Usage Tables 1.7, 10

// What waits for an answer, as it would lose what is not saved
Question :: enum {
	None,
	Quit,
	New,
	Open, // asks for a file
	Take, // the one that was dropped
}

g_ui: ui.Context
g_question: Question
g_naming: bool
g_name: ui.Field
g_message: ui.Phrase
g_message_wrong: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "tracker")
	app.g_closes = .Later
	ipc.drop_accept(.Writes)
	synth.open(&g_voices)
	song_first()
	app.g_meanwhile = proc "contextless" () { // a picture of a large window takes long
		sound_feed()
	}
	message_set("Space plays this song. The letter keys write notes where the cursor is")
	if app.g_folder_count > 0 {
		first := app.g_folders[0]
		app.g_folder_count = 0
		if ipc.fs_call(&first.files, .Open) == .None && first.channel.is_directory { // the one that a shell is in
			ipc.files_leave(&first.files)
		} else if is_recording(music_ui.folder_name(&first)) {
			recording_load(first)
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
		due |= row_follow()
		export_step()
		sound_feed()
		moves := g_plays || g_export.out.runs || !synth.is_silent(&g_voices)
		if due || idle && !moves || moves && ipc.now_us() >= drawn + pause { // woken for nothing: it may have a new size
			began := ipc.now_us()
			view_draw()
			due = false
			drawn = ipc.now_us()
			pause = max(PICTURE_US, (drawn - began) * 4) // most of the time is for the sound
		}
		ipc.window_playing(g_plays)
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
		if !event.down {
			heard_end(event.code)
		} else if (g_field == .Note || g_shows_sound) && !app.control_held() && !g_naming && g_question == .None {
			if event.code == KEY_ONE && !g_shows_sound {
				note_write(song.KEY_OFF)
				return true
			}
			if above, ok := music_ui.letter_find(event.code); ok {
				note := (g_octave + 1) * 12 + int(above)
				if note <= song.KEY_MOST {
					heard_begin(event.code, u8(note))
					if !g_shows_sound {
						note_write(u8(note))
					}
					sound_feed()
				}
				return true
			}
		}
	case .Blur: heard_end_all() // the keys go up somewhere else
	case .Paste:
		if g_naming {
			ui.field_paste(&g_name, ipc.clip_pasted())
			return true
		}
	case .Drop:
		if g_changed && !all_recordings(app.g_dropped[:app.g_dropped_count]) {
			ask(.Take)
		} else {
			drop_take()
		}
		return true
	case .Chosen:
		choice_take()
		return true
	}
	if key == 0 {
		return false
	}
	if event.kind != .Key && !g_naming { // a held key writes no more notes, and does not start and stop the song
		if key == ' ' || key == keys.ENTER || (g_field == .Note || g_shows_sound) && key > ' ' && key < 0x80 {
			return false
		}
	}
	key_take(key)
	return true
}

key_take :: proc "contextless" (key: keys.Key) {
	if g_question != .None {
		answer_take(ui.dialog_key(key))
		return
	}
	if g_naming {
		switch key {
		case keys.ENTER:
			g_naming = false
			if g_shows_sound {
				synth.patch_name_set(&g_song.patches[g_instrument], ui.field_text(&g_name))
			} else {
				song.title_set(&g_song, ui.field_text(&g_name))
			}
			g_changed = true
		case keys.ESCAPE: g_naming = false
		case:             ui.field_key(&g_name, key)
		}
		return
	}
	if g_shows_sound {
		switch key { // the others that write into the pattern do nothing here
		case keys.UP:     instrument_set(g_instrument - 1)
		case keys.DOWN:   instrument_set(g_instrument + 1)
		case keys.LEFT:   octave_set(g_octave - 1)
		case keys.RIGHT:  octave_set(g_octave + 1)
		case keys.ESCAPE: sound_page_toggle()
		case ' ', keys.F2, keys.F3, keys.CONTROL | 'z', keys.CONTROL | 'y', keys.CONTROL | 'n', keys.CONTROL | 'o', keys.CONTROL | 's', keys.CONTROL | 'e', keys.CONTROL | 'r',
		     keys.CONTROL | keys.UP, keys.CONTROL | keys.DOWN, keys.CONTROL | keys.LEFT, keys.CONTROL | keys.RIGHT,
		     keys.CONTROL | keys.SHIFT | keys.UP, keys.CONTROL | keys.SHIFT | keys.DOWN, keys.CONTROL | keys.SHIFT | keys.LEFT, keys.CONTROL | keys.SHIFT | keys.RIGHT:
			command_take(key)
		}
		return
	}
	command_take(key)
}

@(private="file")
command_take :: proc "contextless" (key: keys.Key) {
	switch key {
	case ' ':                             play_toggle(stays = false)
	case keys.ENTER:                      play_toggle(stays = true)
	case keys.UP:                         row_move(-1)
	case keys.DOWN:                       row_move(1)
	case keys.PAGE_UP:                    row_move(-16)
	case keys.PAGE_DOWN:                  row_move(16)
	case keys.HOME:                       row_move(-song.ROWS)
	case keys.END:                        row_move(song.ROWS)
	case keys.LEFT:                       field_move(-1)
	case keys.RIGHT:                      field_move(1)
	case keys.TAB:                        track_move(-1 if app.shift_held() else 1)
	case keys.CONTROL | keys.UP:          instrument_set(g_instrument - 1)
	case keys.CONTROL | keys.DOWN:        instrument_set(g_instrument + 1)
	case keys.CONTROL | keys.LEFT:        octave_set(g_octave - 1)
	case keys.CONTROL | keys.RIGHT:       octave_set(g_octave + 1)
	case keys.CONTROL | keys.SHIFT | keys.UP:    speeds_step(1, 0)
	case keys.CONTROL | keys.SHIFT | keys.DOWN:  speeds_step(-1, 0)
	case keys.CONTROL | keys.SHIFT | keys.LEFT:  speeds_step(0, -1)
	case keys.CONTROL | keys.SHIFT | keys.RIGHT: speeds_step(0, 1)
	case keys.CONTROL | keys.PAGE_UP:     place_set(g_place - 1)
	case keys.CONTROL | keys.PAGE_DOWN:   place_set(g_place + 1)
	case keys.DELETE:                     field_clear(1)
	case keys.BACKSPACE:                  field_clear(-1)
	case keys.F2:                         name_begin()
	case keys.F3:                         sound_page_toggle()
	case keys.F4:                         step_next()
	case keys.F6:                         pattern_new()
	case keys.F7:                         pattern_again()
	case keys.F8:                         pattern_copy()
	case keys.F9:                         place_remove()
	case keys.CONTROL | 'm':              song.mute(&g_player, g_track)
	case keys.CONTROL | 'f':              g_follows = !g_follows
	case keys.CONTROL | 'c':              track_copy()
	case keys.CONTROL | 'x':
		track_copy()
		track_clear()
	case keys.CONTROL | 'v':              track_paste()
	case keys.CONTROL | 'z':              undo()
	case keys.CONTROL | 'y':              redo()
	case keys.CONTROL | 'n':              ask(.New)
	case keys.CONTROL | 'o':              ask(.Open)
	case keys.CONTROL | 'e':              export_begin()
	case keys.CONTROL | 'r':              app.choose_open(RECORDING_ENDINGS)
	case keys.CONTROL | 's':
		if app.shift_held() {
			song_save_as()
		} else {
			song_save()
		}
	case keys.ESCAPE:
		if g_plays {
			play_stop()
		} else {
			ask(.Quit)
		}
	case:
		if g_field != .Note && key < 0x80 {
			digit_write(u8(key))
		}
	}
}

name_begin :: proc "contextless" () {
	heard_end_all()
	g_naming = true
	ui.field_set(&g_name, synth.patch_name(&g_song.patches[g_instrument]) if g_shows_sound else song.title_text(&g_song))
}

// -- What could lose something --

ask :: proc "contextless" (question: Question) {
	heard_end_all()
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
		if app.g_sound != nil {
			ipc.audio_take_back(app.g_sound)
		}
		music_ui.export_stop(&g_export.out)
		ipc.exit()
	case .New:
		if recordings_are_held() {
			return
		}
		song_leave()
		song.reset(&g_song)
		message_set("An empty song")
	case .Open: app.choose_open(ENDING + " " + IMPORT_ENDINGS, writes = true)
	case .Take: drop_take()
	}
}

all_recordings :: proc "contextless" (files: []app.Folder) -> bool {
	for &f in files {
		if !is_recording(music_ui.folder_name(&f)) {
			return false
		}
	}
	return true
}

// Recordings become sounds of this song, and a song takes its place.
drop_take :: proc "contextless" () {
	if all_recordings(app.g_dropped[:app.g_dropped_count]) {
		for file in app.g_dropped[:app.g_dropped_count] {
			recording_load(file)
			if g_shows_sound && app.g_dropped_count > 1 { // the next one gets a place of its own
				sound_page_toggle()
			}
		}
		app.g_dropped_count = 0
	} else if app.g_dropped_count > 0 {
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
		if is_recording(music_ui.folder_name(&file)) {
			recording_load(file)
		} else {
			song_open(file)
		}
		return
	}
	if g_export_asked {
		export_write(file)
		return
	}
	file_leave()
	g_file, g_file_is_there = file, true
	song_save()
}
