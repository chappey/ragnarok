package synth_app

import "lib:ipc"
import "lib:media/drums"
import "lib:media/music_ui"
import "lib:media/synth"
import "lib:ui/app"

/*
What is heard: the notes of the keys, the loops, and a metronome, put into the stream just in time. Whatever shows the song, or
asks what a player has listened to, goes by `song_heard`.
*/

g_synth: synth.Synth
g_metronome: bool
g_click: synth.Patch
g_click_note: synth.Note

sound_open :: proc "contextless" () {
	synth.open(&g_synth)
	g_player.voices = &g_synth
	drums.open(&g_player.kit)
	g_click = synth.patch_default()
	for setting in ([?]struct {param: synth.Param, value: i32} {
		{.Wave_A, 0}, {.Decay, 40}, {.Sustain, 0}, {.Release, 40}, {.Volume, 75},
	}) {
		synth.param_set(&g_click, setting.param, setting.value)
	}
	beat_changed()
	song_begin()
}

// To the start of a beat, or of a round
song_begin :: proc "contextless" () {
	g_player.song = g_round if g_round != 0 else 4 * g_beat
	g_player.drums_from = g_player.song
}

// The echo goes with the beat.
beat_changed :: proc "contextless" () {
	synth.echo_set(&g_synth, g_beat * 3 / 4, 45)
	g_player.drums_beat = g_beat
}

tempo_get :: proc "contextless" () -> int {
	return (synth.RATE * 60 + g_beat / 2) / g_beat
}

tempo_set :: proc "contextless" (tempo: int) {
	before := g_beat
	g_beat = synth.RATE * 60 / clamp(tempo, TEMPO_LEAST, TEMPO_MOST)
	if g_drums_play && g_recording != .On { // they go on at the same step
		g_player.song = g_player.drums_from + max(g_player.song - g_player.drums_from, 0) * g_beat / before
	}
	beat_changed()
}

TEMPO_LEAST :: 40
TEMPO_MOST  :: 240
BEAT_LEAST  :: synth.RATE * 60 / TEMPO_MOST
BEAT_MOST   :: synth.RATE * 60 / TEMPO_LEAST

// Whether the song goes on without anybody pressing a key.
song_runs :: proc "contextless" () -> bool {
	return g_round != 0 || g_metronome || g_recording != .Off || g_drums_play || arpeggio_holds()
}

// Where the song is for whoever listens. It is never below 0, as the song begins later than the delay is long.
song_heard :: proc "contextless" () -> int {
	return max(g_player.song - music_ui.delay(), 0)
}

// Fills the stream as far as it should be. While all is silent nothing is written, so the first note is heard sooner.
sound_feed :: proc "contextless" () {
	s := app.g_sound
	if s == nil {
		return
	}
	music_ui.frame_heard() // sees what was taken
	record_check()
	for song_runs() || !synth.is_silent(&g_synth) {
		room := music_ui.frames_wanted()
		if room == 0 {
			return
		}
		frames: [256]synth.Frame
		count := min(room, len(frames))
		if g_metronome {
			count = min(count, tick(g_beat))
		}
		if g_arpeggio != .Off {
			if g_arp.note != 0 {
				if g_arp.left <= 0 {
					arpeggio_end()
				} else {
					count = min(count, g_arp.left)
				}
			}
			if g_player.song % arpeggio_step() == 0 {
				arpeggio_next()
			}
			count = min(count, tick(arpeggio_step()))
		} else {
			arpeggio_end()
		}
		if g_metronome && g_player.song % g_beat == 0 {
			synth.note_end(&g_synth, g_click_note)
			g_click_note = synth.note_start(&g_synth, &g_click, 96 if g_player.song / g_beat % 4 == 0 else 84, 0.6)
		}
		player_run(&g_player, &g_tracks, frames[:count])
		g_arp.left -= count
		ipc.audio_write(s, app.g_sound_peer, frames[:count])
	}
}

// Frames until the song is at the next multiple of `step`.
@(private="file")
tick :: proc "contextless" (step: int) -> int {
	return step - g_player.song % step
}

metronome_toggle :: proc "contextless" () {
	g_metronome = !g_metronome
	if g_metronome && g_round == 0 && g_recording != .On {
		song_begin()
	}
}