// What is heard: a piece of wood that is put on a board, worked out at the start. Without --audio or a sound card
// there is nothing, and the game is the same.
package chess

import "lib:ipc"
import "lib:math"
import "lib:ui/app"

Sound :: enum u8 {
	Move,
	Capture, // two pieces touch
	Check,
	End,
}

SOUND_FRAMES :: ipc.AUDIO_RATE * 6 / 10 // of the longest

g_sounds: [Sound][SOUND_FRAMES]ipc.Frame
g_sound_counts: [Sound]int
g_is_silent: bool // the user wants that

sounds_make :: proc "contextless" () {
	KNOCK :: ipc.AUDIO_RATE / 5
	if app.g_sound == nil {
		return
	}
	g_sound_counts = {.Move = KNOCK, .Capture = KNOCK, .Check = SOUND_FRAMES, .End = SOUND_FRAMES}
	knock_add(g_sounds[.Move][:KNOCK], 1, 7000)
	knock_add(g_sounds[.Capture][:KNOCK], 1.35, 6000)
	knock_add(g_sounds[.Capture][ipc.AUDIO_RATE / 22:KNOCK], 0.85, 8000)
	knock_add(g_sounds[.Check][:KNOCK], 1, 7000)
	strike_add(g_sounds[.Check][ipc.AUDIO_RATE / 20:], 659.26, 0.1, 3000) // E5
	knock_add(g_sounds[.End][:KNOCK], 1, 7000)
	for hz, i in ([3]f64{261.63, 329.63, 392}) { // C4, E4, G4
		strike_add(g_sounds[.End][ipc.AUDIO_RATE / 20 * (i + 1):], hz, 0.16, 2500)
	}
}

// The tones of a small block, of which the higher ones are gone first. Our choice, by ear of what wood does
@(private="file")
knock_add :: proc "contextless" (frames: []ipc.Frame, pitch, loud: f64) {
	strike_add(frames, 390 * pitch, 0.030, loud)
	strike_add(frames, 910 * pitch, 0.016, loud * 0.6)
	strike_add(frames, 1720 * pitch, 0.008, loud * 0.4)
	strike_add(frames, 3300 * pitch, 0.003, loud * 0.3)
}

// A sine that fades to 1/e in `fade` seconds, each sample from the two before it: y[n] = 2 r cos(w) y[n-1] - r^2 y[n-2].
// It begins and ends at 0, so there is no click.
@(private="file")
strike_add :: proc "contextless" (frames: []ipc.Frame, hz, fade, loud: f64) {
	turn := math.TAU * hz / ipc.AUDIO_RATE
	left := math.exp(-1 / (fade * ipc.AUDIO_RATE))
	last, sample := 0.0, loud * left * math.sin(turn)
	for i in 1 ..< len(frames) {
		frames[i] += i16(sample * f64(len(frames) - i) / f64(len(frames)))
		last, sample = sample, 2 * left * math.cos(turn) * sample - left * left * last
	}
}

// The last one fades away if it still sounds.
sound_play :: proc "contextless" (sound: Sound) {
	if app.g_sound != nil && !g_is_silent {
		ipc.audio_take_back(app.g_sound)
		ipc.audio_write(app.g_sound, app.g_sound_peer, g_sounds[sound][:g_sound_counts[sound]])
	}
}
