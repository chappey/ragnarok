package tetris

import "lib:game"

// What is heard is worked out at the start: up to four notes for each effect, one after the other.

VOLUME     :: 0.35 // our choice
SOUND_RATE :: 24000 // samples in a second

Note :: struct {
	from, to:     f32, // hertz: it slides
	milliseconds: int,
}

@(rodata)
g_notes := [Effect][4]Note {
	.Fell         = {}, // too often
	.Shifted      = {{300, 260, 25}, {}, {}, {}},
	.Turned       = {{420, 520, 35}, {}, {}, {}},
	.Held         = {{330, 330, 40}, {495, 495, 60}, {}, {}},
	.Locked       = {{170, 60, 90}, {}, {}, {}},
	.Cleared      = {{523, 523, 60}, {659, 659, 60}, {784, 784, 160}, {}},
	.Cleared_Four = {{523, 523, 70}, {659, 659, 70}, {784, 784, 70}, {1047, 1047, 320}},
	.Level_Up     = {{392, 392, 90}, {523, 523, 90}, {784, 784, 90}, {1047, 1047, 200}},
	.Ended        = {{392, 370, 180}, {330, 311, 180}, {262, 247, 180}, {196, 98, 600}},
}

g_sounds: [Effect]game.Sound
g_samples: [3 * SOUND_RATE]i16 // of all of them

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

// A triangle wave that fades out. How many samples it took
note_make :: proc "contextless" (into: []i16, note: Note) -> int {
	ATTACK :: SOUND_RATE / 500 // samples until it is loud, or it would click
	count := min(note.milliseconds * SOUND_RATE / 1000, len(into))
	phase: f32 // of one wave, 0 to 1
	for &sample, i in into[:count] {
		gone := f32(i) / f32(count)
		loud := (1 - gone) * (1 - gone) * min(f32(i) / ATTACK, 1)
		sample = i16((abs(phase * 4 - 2) - 1) * loud * f32(max(i16)))
		phase += (note.from + (note.to - note.from) * gone) / SOUND_RATE
		phase -= 1 if phase >= 1 else 0
	}
	return count
}
