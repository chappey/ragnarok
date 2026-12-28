#+vet !unused-procedures
package drums

import "lib:media/midi"
import "lib:media/song"
import "lib:media/synth"

// The chain as a song of lib:media/song, to go on with in the tracker: each drum is a sound and a track, and each step a row.
to_song :: proc "contextless" (b: ^Beat, s: ^song.Song, beat: int) {
	song.reset(s)
	song.title_set(s, "Beat")
	s.tempo = clamp((synth.RATE * 60 + beat / 2) / beat, song.TEMPO_LEAST, song.TEMPO_MOST) // four rows are a beat there too
	s.order_count = 0
	for number in b.chain[:b.chain_count] {
		s.order[s.order_count] = number
		s.order_count += 1
	}
	kit: [DRUMS]midi.Drum_Sound
	for &sound, i in kit {
		sound = midi.drum_sound(g_drums[i].midi)
		s.patches[i] = sound.patch
		synth.patch_name_set(&s.patches[i], g_drums[i].name)
	}
	late := u8(((b.swing - 50) * 2 * s.speed + 50) / 100) // the swing in ticks, of which a row has 6
	for &p, number in b.patterns {
		rows := &s.patterns[number]
		for step in 0 ..< p.steps {
			delay := song.Cell{effect = u8(song.Effect.Extended), value = u8(song.Extended.Delay) << 4 | late}
			if step % 2 == 0 || late == 0 {
				delay = {}
			}
			for drum in 0 ..< DRUMS {
				if hit := p.hits[drum][step]; hit != .None && drum not_in b.muted {
					cell := delay
					cell.key, cell.instrument = u8(kit[drum].key), u8(drum) + 1
					cell.volume = u8(loudness(b, drum, hit) * song.VOLUME_MOST + 0.5) + 1
					rows[step][drum] = cell
				}
			}
			if rows[step][CLOSED_HAT].key != 0 && rows[step][OPEN_HAT].key == 0 {
				rows[step][OPEN_HAT] = delay
				rows[step][OPEN_HAT].key = song.KEY_OFF
			}
		}
		rows[p.steps - 1][DRUMS] = {effect = u8(song.Effect.Break)}
	}
}
