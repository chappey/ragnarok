/*
Plays MP3, FLAC, WAV, MIDI and Matroska files: those it was given, and all in the folders it was given.
[doc:services/28-play#28]

  play.odin    keys, and what plays at which place
  queue.odin   finding the files
  source.odin  samples of any file, and the stream to the mixer
  stretch.odin other speeds at the same pitch
  clock.odin   which place each part of the stream has
  video.odin   Matroska files, and their pictures
  clip.odin    the marks, the loop between them, and a part of a video as a new file
  view.odin    the window
  spectrum.odin, fourier.odin  the notes that are heard
*/
package play

import "base:intrinsics"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

STEP_US     :: u64(5_000_000) // what Left and Right move by
VOLUME_STEP :: 5
PICTURE_US  :: u64(100_000) // our choice: between two pictures while it plays

g_playing: bool
g_now: int // the track
g_ready: bool // it is open
g_place: u64 // where it stands while it does not play, as all places in frames of ours
g_begun: u64 // of the stream: the frame that the track or the last seek began with
g_volume := 100 // percent, of this program alone
g_ui: ui.Context
g_message: string // what is wrong, until the next key

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "play")
	ipc.drop_accept(.Reads)
	g_message = "Looking for sound"
	view_draw()
	g_message = ""
	clips_find()
	queue_begin()
	app.g_meanwhile = proc "contextless" () { // a picture of a large window takes long
		sound_feed()
	}
	drawn := u64(0)
	picture_us := u64(0)
	due := true
	for {
		idle := true
		g_source.skipped = false
		for event, key in app.next() {
			idle = false
			due |= ui.event(&g_ui, event)
			if key != 0 {
				key_take(key)
				due = true
			}
			if event.kind == .Drop || event.kind == .Chosen && app.chosen_drop() {
				queue_drop()
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		if g_clip != nil {
			clip_step()
			due |= g_clip == nil || ipc.now_us() >= drawn + PICTURE_US
		}
		more := sound_feed(PORTION) || g_clip != nil
		now := ipc.now_us()
		moving := g_playing && video_shown()
		if moving && !(more && sound_low()) {
			due |= video_step()
		}
		if g_playing {
			due |= now >= drawn + picture_us
		} else {
			due |= idle // waking for nothing may mean a new size
		}
		if g_shown != .Nothing && now >= g_shown_until {
			g_shown = .Nothing
			due = true
		}
		if due {
			view_draw()
			due = false
			drawn = ipc.now_us()
			picture_us = max(SPECTRUM_US if g_spectrum_seen else PICTURE_US, (drawn - now) * 4) // most of the time is for the sound
			more |= sound_feed(PORTION)
		}
		ipc.window_playing(g_playing)
		if !more {
			until := drawn + picture_us if g_playing || spectrum_falls() else 0
			if moving {
				until = min(until, ipc.now_us() + video_wait_us())
			}
			if g_shown != .Nothing {
				until = min(until, g_shown_until) if until != 0 else g_shown_until
			}
			app.wait(until)
		}
	}
}

queue_begin :: proc "contextless" () {
	queue_read()
	if g_track_count > 0 {
		track_start(int(g_order[0]), 1, playing = true)
	} else if app.g_folder_count - (1 if g_clips != nil else 0) == 0 {
		g_note = {}
		ui.phrase_add(&g_note, "O opens music and videos")
	} else if g_message == "" {
		g_message = "There are no MP3, FLAC, WAV, MIDI or MKV files here"
	}
}

// What was dropped takes the place of all there was.
queue_drop :: proc "contextless" () {
	if g_clip != nil {
		app.dropped_forget()
		return
	}
	if g_playing {
		ipc.audio_take_back(app.g_sound)
	}
	g_playing, g_ready, g_message, g_note, g_replaced = false, false, "", {}, true
	matroska_close()
	app.dropped_take(keep_last = g_clips != nil)
	if g_clips != nil { // it has moved there
		g_clips = &app.g_folders[app.g_folder_count - 1].files
	}
	g_track_count, g_folder_count, g_names_count = 0, 0, 0
	g_now, g_place, g_marks, g_looping, g_list = 0, 0, {}, false, {}
	ipc.window_title("play")
	queue_begin()
}

key_take :: proc "contextless" (key: keys.Key) {
	if g_clip != nil {
		if key == keys.ESCAPE {
			clip_drop("Stopped, and nothing was saved")
		}
		return
	}
	g_message, g_note = "", {}
	if ui.list_key(&g_list, key) {
		return
	}
	switch key {
	case ' ':             play_toggle()
	case '\n':            track_start(g_list.picked, 1, playing = true)
	case 'n':
		if next, ok := order_step(g_now, 1); ok {
			track_start(next, 1, g_playing)
		}
	case 'p': // the first begins anew
		if next, ok := order_step(g_now, -1); ok {
			track_start(next, -1, g_playing)
		} else {
			track_start(g_now, -1, g_playing)
		}
	case 'z':             shuffle_toggle()
	case 'l':             repeat_step()
	case keys.TAB:        g_queue_shown = Queue_Shown((int(g_queue_shown) + 1) % len(Queue_Shown))
	case 'O', keys.CONTROL | 'o': app.choose_open(ENDINGS, many = true)
	case 'F':
		if g_track_count > 0 {
			t := &g_tracks[g_now]
			app.place_show(&app.g_folders[t.given].files, path_of(t))
		}
	case 'v':             g_spectrum_hidden = !g_spectrum_hidden
	case keys.LEFT:       place_move(-1)
	case keys.RIGHT:      place_move(1)
	case ',':             picture_move(-1)
	case '.':             picture_move(1)
	case '+', '=':
		volume_set(g_volume + VOLUME_STEP)
		overlay_show(.Volume)
	case '-':
		volume_set(g_volume - VOLUME_STEP)
		overlay_show(.Volume)
	case '<':             speed_set(g_speed - 1)
	case '>':             speed_set(g_speed + 1)
	case keys.BACKSPACE:  speed_set(SPEED_NORMAL)
	case 'b':             loop_toggle()
	case '[':             mark_set(0)
	case ']':             mark_set(1)
	case 'x':             clip_begin()
	case 'q', keys.ESCAPE:
		if g_playing {
			ipc.audio_take_back(app.g_sound)
		}
		ipc.exit()
	}
}

volume_set :: proc "contextless" (percent: int) {
	g_volume = clamp(percent, 0, 100)
	if app.g_sound != nil { // by the square, which makes even steps to the ear
		app.g_sound.softer = u32(1 << 16 - g_volume * g_volume * (1 << 16) / 10_000)
	}
}

// Where it is now: what the mixer has taken, and not what is only on its way there.
place_now :: proc "contextless" () -> u64 {
	if !g_playing {
		return g_place
	}
	taken := intrinsics.atomic_load(&app.g_sound.read.count)
	place := clock_place(&g_clock, taken)
	whole := place_end()
	return min(place, whole) if whole != 0 else place
}

// What is heard now, which is what the mixer has taken without all that still waits for the card.
place_heard :: proc "contextless" () -> u64 {
	place := clock_place(&g_clock, count_heard()) if g_playing else g_place
	whole := place_end()
	return min(place, whole) if whole != 0 else place
}

// The frame of the stream that is heard now, or the first one of this track.
count_heard :: proc "contextless" () -> u64 {
	return max(ipc.audio_heard(app.g_sound), g_begun)
}

// How long the track is, or 0 if nobody knows.
place_end :: proc "contextless" () -> u64 {
	return places_of(g_source.total) if g_ready else 0
}

play_toggle :: proc "contextless" () {
	if !g_ready {
		return
	}
	if g_playing {
		g_place = place_now()
		g_playing = false
		ipc.audio_take_back(app.g_sound)
	} else if app.g_sound == nil {
		g_message = NO_SOUND
	} else {
		g_playing = true
		place_set(g_place)
	}
}

NO_SOUND :: "There is no sound card"

place_move :: proc "contextless" (way: int) {
	now, step := place_now(), STEP_US * ipc.AUDIO_RATE / 1_000_000
	place_set(now + step if way > 0 else now - min(step, now))
	overlay_show(.Place)
}

// To the next picture or the one before, which stops playing. Without pictures it moves by seconds instead.
picture_move :: proc "contextless" (way: int) {
	if !video_shown() {
		place_move(way)
		return
	}
	if g_playing {
		play_toggle()
	}
	if video_single(way) {
		overlay_show(.Picture)
	} else {
		g_message = "There is no picture behind this one" if way > 0 else "This is the first picture"
	}
}

speed_set :: proc "contextless" (quarters: int) {
	speed := clamp(quarters, SPEED_LEAST, SPEED_MOST)
	if speed != g_speed {
		place := place_now()
		g_speed = speed
		if g_playing { // what waits has the old one
			place_set(place)
		}
	}
	overlay_show(.Speed)
}

// Goes on from there. While nothing plays, sound is only searched for once it does.
place_set :: proc "contextless" (place: u64) {
	if !g_ready {
		return
	}
	g_place = min(place, place_end()) if place_end() != 0 else place
	if g_playing {
		ipc.audio_take_back(app.g_sound)
		g_place = source_seek(g_place)
		feed_begin(g_place)
	} else {
		video_land(g_place)
	}
}

// Opens that track, or the next one that way that can be played.
track_start :: proc "contextless" (index, way: int, playing: bool) {
	index := index
	if index < 0 || index >= g_track_count {
		return
	}
	g_empties = 0
	if g_playing {
		ipc.audio_take_back(app.g_sound)
	}
	g_playing = false
	wrong := track_open(index)
	for tries := 1; wrong != "" && tries < g_track_count; tries += 1 {
		index = order_step(index, way) or_break
		wrong = track_open(index)
	}
	if wrong != "" {
		g_message = wrong
	} else if playing && app.g_sound == nil {
		g_message = NO_SOUND
	} else if playing {
		feed_begin(0)
		g_playing = true
	}
}

// Makes it the current one, at its start. What the list shows as picked follows, unless the user went
// elsewhere.
track_open :: proc "contextless" (index: int) -> (wrong: string) {
	if g_list.picked == g_now {
		g_list.picked = index
	}
	g_now, g_place = index, 0
	g_marks, g_looping = {}, false
	wrong = source_open(&g_tracks[index])
	g_ready = wrong == ""
	g_tracks[index].damaged = !g_ready
	ipc.window_title(track_title())
	return
}

// A track is over: the next one follows without a gap, and after the last one all is as at the start.
track_ended :: proc "contextless" () {
	// Repeating what has no sound would never end.
	g_empties = g_empties + 1 if g_feed_place == g_feed_from else 0
	if g_repeat == .One && g_empties < 2 && track_open(g_now) == "" {
		feed_from(0)
		return
	}
	index, more := g_now, g_empties <= g_track_count
	for _ in 0 ..< g_track_count {
		if !more {
			break
		}
		index, more = order_step(index, 1)
		if more && track_open(index) == "" {
			feed_from(0)
			return
		}
	}
	sound_finish()
	g_playing = false
	for track in g_order[:g_track_count] {
		if track_open(int(track)) == "" {
			return
		}
	}
}
