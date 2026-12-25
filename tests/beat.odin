package tests

import "core:math/rand"
import "core:testing"
import "lib:beat"
import "lib:ini"
import "lib:song"
import "lib:synth"

// Each step begins at its frame, whatever the tempo and the swing, and the chain goes round without a frame too many.
@(test)
beat_steps :: proc(t: ^testing.T) {
	b: beat.Beat
	beat.start(&b)
	b.patterns[2].steps = 32
	b.chain_count, b.chain[1] = 2, 2
	for swing in ([]int{50, 57, 66, 75}) {
		for length in ([]int{12_000, 24_000, 21_333, 28_801, 72_000}) { // frames of a beat
			b.swing = swing
			all := beat.chain_frames(&b, length)
			testing.expect_value(t, all, 12 * length)
			began := 0
			for frame := -all; frame < 2 * all; {
				at := beat.place_at(&b, frame, length)
				testing.expect_value(t, at.since, 0)
				step := began % 48
				testing.expect(t, at.link == int(step >= 16) && at.step == (step - 16 if step >= 16 else step))
				testing.expect_value(t, frame %% all, beat.step_frame(&b, step, length))
				last := beat.place_at(&b, frame + at.left - 1, length)
				testing.expect(t, last.link == at.link && last.step == at.step && last.left == 1)
				frame += at.left
				began += 1
			}
			testing.expect_value(t, began, 3 * 48)
		}
	}
	b.swing = 75
	testing.expect_value(t, beat.step_frame(&b, 1, 24_000), 9000) // three quarters of an eighth, which is 12000
}

// What is written comes back, and of what makes no sense the rest is taken.
@(test)
beat_text :: proc(t: ^testing.T) {
	a, b: beat.Beat
	text: [8192]u8
	for _ in 0 ..< 50 {
		beat.start(&a)
		a.swing, a.chain_count = 50 + rand.int_max(26), 1 + rand.int_max(beat.CHAIN_MOST)
		for &link in a.chain[:a.chain_count] {
			link = u8(rand.int_max(beat.PATTERNS))
		}
		for &p in a.patterns {
			p.steps = 16 + 16 * rand.int_max(2)
			for &row in p.hits {
				for &hit in row {
					hit = beat.Hit(rand.int_max(3))
				}
			}
		}
		for i in 0 ..< beat.DRUMS {
			a.levels[i] = rand.int_max(beat.LEVEL_MOST + 1)
			a.muted += {i} if rand.int_max(3) == 0 else {}
		}
		w := ini.Writer{into = text[:], most = len(text)}
		testing.expect_value(t, beat.write(&a, &w), ini.Error.None)
		beat.read_begin(&b)
		r := ini.reader(string(text[:w.count]))
		for section, key, value in ini.next(&r) {
			testing.expect(t, beat.read(&b, section, key, value))
		}
		testing.expect(t, a == b)
	}
	beat.read_begin(&b)
	r := ini.reader("[drums]\nswing = 9223372036854775807\nchain = 9 0 x\nbass = -5 off\nsnare = off\n[drums 9]\nbass = X\n[drums 1]\nsteps = 99\nbass = xXyxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n[drum 1]\nbass = x")
	for section, key, value in ini.next(&r) {
		testing.expect_value(t, beat.read(&b, section, key, value), section != "drum 1")
	}
	testing.expect(t, b.swing == beat.SWING_MOST && b.chain_count == 1 && b.chain[0] == 0 && b.levels[0] == 0 && b.muted == {0} && b.levels[1] == 80)
	testing.expect(t, b.patterns[0].steps == 16 && b.patterns[0].hits[0][1] == .Loud && b.patterns[0].hits[0][2] == .None && b.patterns[0].hits[0][31] == .Plain)
}

// In the sound a step is where it belongs too: with one drum the silence ends at the frame of the step.
@(test)
beat_heard :: proc(t: ^testing.T) {
	b: beat.Beat
	beat.start(&b)
	b.patterns[0].hits = {}
	b.patterns[0].hits[6][5] = .Loud // the cowbell, which begins at once
	b.swing = 66
	p: beat.Player
	beat.open(&p)
	voices := new(synth.Synth)
	defer free(voices)
	synth.open(voices)
	BEAT :: 24_000
	first, frame := -1, 0
	for frame < 2 * BEAT && first < 0 {
		part: [700]synth.Frame
		count := min(beat.run(&p, &b, voices, frame, BEAT), len(part))
		synth.run(voices, part[:count])
		for f, i in part[:count] {
			if f != {} && first < 0 {
				first = frame + i
			}
		}
		frame += count
	}
	at := beat.step_frame(&b, 5, BEAT) + synth.DELAY
	testing.expect(t, first >= at && first <= at + 8)
}

// As a song each step has its row, at the same time but for the rounding of the swing to a tick.
@(test)
beat_song :: proc(t: ^testing.T) {
	b: beat.Beat
	beat.start(&b)
	b.patterns[1].steps = 32
	b.patterns[1].hits[7][31] = .Loud
	b.chain_count, b.chain[1], b.swing, b.levels[7] = 3, 1, 66, 100
	s := new(song.Song)
	defer free(s)
	voices := new(synth.Synth)
	defer free(voices)
	beat.to_song(&b, s, 24_000)
	testing.expect_value(t, s.tempo, 120)
	testing.expect_value(t, s.patterns[1][31][7], song.Cell{key = 60, instrument = 8, volume = 65, effect = 0xE, value = 0xD2})
	testing.expect_value(t, s.patterns[0][0][4].key, song.KEY_OFF) // the closed hat ends the open one
	p: song.Player
	synth.open(voices)
	song.start(&p, s, voices, 0, 0)
	frames: [6000]synth.Frame // a row
	for i in 0 ..< 64 {
		song.run(&p, frames[:])
		row, ok := song.row_heard(&p, i * 6000)
		testing.expect(t, ok && row.at == i * 6000)
		testing.expect(t, row.place == (0 if i < 16 else 1 if i < 48 else 2) && row.row == (i if i < 16 else i - 16 if i < 48 else i - 48))
	}

	// The largest one fits into the text that a program has for it.
	for &pattern in b.patterns {
		pattern.steps = 32
		for &row in pattern.hits {
			row = .Loud
		}
	}
	b.chain_count = beat.CHAIN_MOST
	beat.to_song(&b, s, 24_000)
	text := make([]u8, ini.BYTES_MOST)
	defer delete(text)
	w := ini.Writer{into = text}
	testing.expect_value(t, song.head_write(s, &w), ini.Error.None)
	for number in 0 ..< beat.PATTERNS {
		testing.expect_value(t, song.pattern_write(s, &w, number), ini.Error.None)
	}
	testing.expect(t, w.count < len(text) / 2)
}
