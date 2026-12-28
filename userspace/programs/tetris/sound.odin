package tetris

import "lib:math"
import "lib:ui/game"

/*
What is heard is worked out at the start, as the sound chips of old consoles made it: pulses, a triangle and noise,
up to six notes for each effect, one after the other.
*/

VOLUME     :: 0.3 // our choice
SOUND_RATE :: 48000 // samples in a second, as they are played

Wave :: enum u8 {
	Triangle,
	Half, // a pulse, high for so much of the time
	Quarter,
	Eighth,
	Noise,
}

Note :: struct {
	wave:         Wave,
	from, to:     f32, // hertz: it slides
	milliseconds: int,
}

@(rodata)
g_notes := [Effect][6]Note {
	.Fell         = {}, // too often
	.Shifted      = {0 = {.Quarter, 330, 300, 18}},
	.Turned       = {0 = {.Quarter, 440, 560, 28}},
	.Held         = {0 = {.Quarter, 330, 330, 35}, 1 = {.Quarter, 495, 495, 60}},
	.Locked       = {0 = {.Noise, 5000, 900, 22}, 1 = {.Triangle, 150, 55, 90}},
	.Cleared      = {0 = {.Half, 523, 523, 45}, 1 = {.Half, 659, 659, 45}, 2 = {.Half, 784, 784, 150}},
	.Cleared_Four = {0 = {.Half, 523, 523, 55}, 1 = {.Half, 659, 659, 55}, 2 = {.Half, 784, 784, 55}, 3 = {.Half, 1047, 1047, 55}, 4 = {.Half, 1319, 1319, 55}, 5 = {.Half, 1568, 1568, 320}},
	.Spun         = {0 = {.Eighth, 440, 880, 70}, 1 = {.Eighth, 660, 1320, 70}, 2 = {.Eighth, 1175, 1175, 200}},
	.Perfect      = {0 = {.Quarter, 784, 784, 70}, 1 = {.Quarter, 1047, 1047, 70}, 2 = {.Quarter, 1319, 1319, 70}, 3 = {.Quarter, 1568, 1568, 70}, 4 = {.Quarter, 2093, 2093, 70}, 5 = {.Quarter, 2637, 2637, 420}},
	.Level_Up     = {0 = {.Quarter, 392, 392, 80}, 1 = {.Quarter, 523, 523, 80}, 2 = {.Quarter, 784, 784, 80}, 3 = {.Quarter, 1047, 1047, 220}},
	.Ended        = {0 = {.Triangle, 392, 370, 180}, 1 = {.Triangle, 330, 311, 180}, 2 = {.Triangle, 262, 247, 180}, 3 = {.Triangle, 196, 98, 600}},
}

g_sounds: [Effect]game.Sound
g_samples: [5 * SOUND_RATE]i16 // of all of them

sounds_make :: proc "contextless" () {
	left := g_samples[:]
	for &notes, effect in g_notes {
		count := 0
		for note in notes {
			count += note_make(left[count:], note)
		}
		g_sounds[effect] = {left[:count], SOUND_RATE}
		left = left[count:]
	}
}

// One note, which fades out. How many samples it took
note_make :: proc "contextless" (into: []i16, note: Note) -> int {
	ATTACK :: SOUND_RATE / 1000 // samples until it is loud, or it would click
	count := min(note.milliseconds * SOUND_RATE / 1000, len(into))
	random := math.Random{1}
	noise: f32
	phase: f32 // of one wave, 0 to 1
	for &sample, i in into[:count] {
		gone := f32(i) / f32(count)
		loud := (1 - gone) * (1 - gone) * min(f32(i) / ATTACK, 1)
		step := (note.from + (note.to - note.from) * gone) / SOUND_RATE
		wave: f32
		switch note.wave {
		case .Triangle: wave = abs(phase * 4 - 2) - 1
		case .Half:     wave = pulse(phase, 0.5, step)
		case .Quarter:  wave = pulse(phase, 0.25, step)
		case .Eighth:   wave = pulse(phase, 0.125, step)
		case .Noise:    wave = noise
		}
		sample = i16(clamp(wave, -1, 1) * loud * f32(max(i16)))
		phase += step
		if phase >= 1 {
			phase -= 1
			noise = math.random_float(&random, -0.7, 0.7)
		}
	}
	return count
}

// High for `width` of a wave, and as much above the middle as below it. Its two steps are rounded off by a sample each
// way, or what they have above half of SOUND_RATE would come back as other notes: PolyBLEP, Valimaki and Huovilainen,
// Antialiasing Oscillators in Subtractive Synthesis (2007).
pulse :: proc "contextless" (phase, width, step: f32) -> f32 {
	fallen := phase - width
	fallen += 1 if fallen < 0 else 0
	value := (1 if phase < width else -1) + step_round(phase, step) - step_round(fallen, step)
	return (value - (2 * width - 1)) * 0.5
}

@(private="file")
step_round :: proc "contextless" (phase, step: f32) -> f32 {
	if phase < step {
		t := phase / step
		return t + t - t * t - 1
	}
	if phase > 1 - step {
		t := (phase - 1) / step
		return t * t + t + t + 1
	}
	return 0
}