/*
Plays FLAC, WAV and Matroska files: those it was given, and all in the folders it was given. Services 28

  play.odin    keys, and what plays at which place
  queue.odin   finding the files
  source.odin  samples of any file, and the stream to the mixer
  video.odin   Matroska files, and their pictures
  clip.odin    a part of a video as a new file
  view.odin    the window
*/
package play

import "base:intrinsics"
import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

STEP_US     :: u64(5_000_000) // what h and l move by
VOLUME_STEP :: 5
PICTURE_US  :: u64(100_000) // our choice: between two pictures while it plays

g_playing: bool
g_now: int // the track
g_ready: bool // it is open
g_place: u64 // where it stands while it does not play, as all places in frames of ours
g_begun: u64 // of the stream: the frame that the last seek began with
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
	queue_begin()
	app.g_meanwhile = proc "contextless" () { // a picture of a large window takes long
		sound_feed()
	}
	drawn := u64(0)
	picture_us := PICTURE_US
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
			if event.kind == .Drop {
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
			due |= video_step(place_us())
		}
		if g_playing {
			due |= now >= drawn + picture_us
		} else {
			due |= idle // waking for nothing may mean a new size
		}
		if due {
			view_draw()
			due = false
			drawn = ipc.now_us()
			picture_us = max(PICTURE_US, (drawn - now) * 4) // most of the time is for the sound
			more |= sound_feed(PORTION)
		}
		ipc.window_playing(g_playing)
		if !more {
			until := drawn + picture_us if g_playing else 0
			if moving {
				until = min(until, ipc.now_us() + video_wait_us())
			}
			app.wait(until)
		}
	}
}

queue_begin :: proc "contextless" () {
	queue_read()
	if g_track_count > 0 {
		track_start(int(g_order[0]), 1, playing = true)
	} else if g_message == "" {
		g_message = "There are no FLAC, WAV or MKV files here"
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
	g_clips, g_track_count, g_folder_count, g_names_count = nil, 0, 0, 0
	g_now, g_place, g_marks, g_list = 0, 0, {}, {}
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
	case keys.TAB:        g_queue_hidden = !g_queue_hidden
	case keys.LEFT, ',':  place_move(-1)
	case keys.RIGHT, '.': place_move(1)
	case '+', '=':        volume_set(g_volume + VOLUME_STEP)
	case '-':             volume_set(g_volume - VOLUME_STEP)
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
	place := g_place + (taken - g_begun if taken > g_begun else 0)
	whole := place_end()
	return min(place, whole) if whole != 0 else place
}

// What is heard now, which is what the mixer has taken without all that still waits for the card.
place_heard :: proc "contextless" () -> u64 {
	place := place_now()
	return max(place - min(place, ipc.MIX_FRAMES), g_place) if g_playing else place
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
}

// Goes on from there. While nothing plays, sound is only searched for once it does.
place_set :: proc "contextless" (place: u64) {
	if !g_ready {
		return
	}
	g_place = min(place, place_end()) if place_end() != 0 else place
	if g_playing {
		ipc.audio_take_back(app.g_sound)
		source_seek(g_place)
		g_begun = app.g_sound.written.count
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
		g_begun = app.g_sound.written.count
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
	g_marks = {}
	wrong = source_open(&g_tracks[index])
	g_ready = wrong == ""
	g_tracks[index].damaged = !g_ready
	ipc.window_title(track_title())
	return
}

// A track is over: the next one follows without a gap, and after the last one all is as at the start.
track_ended :: proc "contextless" () {
	// Repeating what has no sound would never end.
	g_empties = g_empties + 1 if app.g_sound.written.count == g_begun else 0
	if g_repeat == .One && g_empties < 2 && track_open(g_now) == "" {
		g_begun = app.g_sound.written.count
		return
	}
	index, more := g_now, g_empties <= g_track_count
	for _ in 0 ..< g_track_count {
		if !more {
			break
		}
		index, more = order_step(index, 1)
		if more && track_open(index) == "" {
			g_begun = app.g_sound.written.count
			return
		}
	}
	g_playing = false
	for track in g_order[:g_track_count] {
		if track_open(int(track)) == "" {
			return
		}
	}
}
