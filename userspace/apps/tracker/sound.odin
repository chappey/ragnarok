package tracker

import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:ui/app"

// What is heard: the song, and the notes that are being written. It is heard some 170 ms after it is made
// ([doc:services/06-audio#6] (6.3)), so whatever shows the place in the song goes by `row_heard`.

g_voices: synth.Synth
g_player: song.Player
g_plays: bool
g_follows := true // the cursor goes with the song
g_base: int // the frame of the stream that the song began with

// Notes whose keys are down
g_heard: [8]struct {
	usage: u8,
	note:  synth.Note,
}

// From the place of the cursor: the song, or this pattern over and over.
play_toggle :: proc "contextless" (stays: bool) {
	if g_plays {
		play_stop()
		return
	}
	if app.g_sound == nil {
		message_set("There is no sound card", wrong = true)
		return
	}
	g_base = int(app.g_sound.written.count)
	song.start(&g_player, &g_song, &g_voices, g_place, 0, stays)
	g_plays, g_shown = true, {place = -1}
	message_set("")
}

play_stop :: proc "contextless" () {
	if g_plays {
		song.stop(&g_player)
		g_plays = false
	}
}

// Fills the stream as far as it should be. While all is silent nothing is written, so the first note is heard sooner.
sound_feed :: proc "contextless" () {
	if app.g_sound == nil {
		return
	}
	music_ui.frame_heard() // sees what was taken
	for g_plays || !synth.is_silent(&g_voices) {
		frames: [256]synth.Frame
		part := frames[:min(music_ui.frames_wanted(), len(frames))]
		if len(part) == 0 {
			return
		}
		if g_plays {
			song.run(&g_player, part)
		} else {
			synth.run(&g_voices, part)
		}
		ipc.audio_write(app.g_sound, app.g_sound_peer, part)
	}
}

row_heard :: proc "contextless" () -> (start: song.Row_Start, ok: bool) {
	if !g_plays {
		return
	}
	return song.row_heard(&g_player, music_ui.frame_heard() - g_base - synth.DELAY)
}

g_shown: song.Row_Start // the row that was heard when this was asked last

// True if another row is heard now.
row_follow :: proc "contextless" () -> bool {
	start, ok := row_heard()
	if !ok || start == g_shown {
		return false
	}
	g_shown = start
	if g_follows {
		g_place, g_row = min(start.place, g_song.order_count - 1), start.row
	}
	return true
}

heard_begin :: proc "contextless" (usage, key: u8) {
	heard_end(usage)
	for &h in g_heard {
		if h.usage == 0 {
			h = {usage, synth.note_start(&g_voices, &g_song.patches[g_instrument], f32(key), 1, &g_song.samples[g_instrument])}
			return
		}
	}
}

heard_end :: proc "contextless" (usage: u8) {
	for &h in g_heard {
		if h.usage == usage && usage != 0 {
			synth.note_end(&g_voices, h.note)
			h = {}
		}
	}
}

heard_end_all :: proc "contextless" () {
	for h in g_heard {
		heard_end(h.usage)
	}
}
