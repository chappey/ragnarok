package tests

import "core:math/rand"
import "core:strings"
import "core:testing"
import "lib:ini"
import "lib:song"
import "lib:synth"

@(private = "file")
g_song, g_other: song.Song
@(private = "file")
g_voices: synth.Synth
@(private = "file")
g_text: [song.BYTES_MOST]u8

@(private = "file")
text_of :: proc(t: ^testing.T, s: ^song.Song) -> string {
	w := ini.Writer{into = g_text[:], most = len(g_text)}
	testing.expect_value(t, song.head_write(s, &w), ini.Error.None)
	for number in 0 ..< song.PATTERNS_MOST {
		testing.expect_value(t, song.pattern_write(s, &w, number), ini.Error.None)
	}
	return string(g_text[:w.count])
}

// What is written is read back as it was, whatever is in it.
@(test)
song_text :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	song.title_set(s, "  Snö ") // blanks at the ends could not be saved
	s.tempo, s.speed, s.order_count = 140, 5, 3
	s.order[0], s.order[2] = 63, 7
	synth.param_set(&s.patches[1], .Cutoff, 333)
	synth.param_set(&s.patches[2], .Cutoff, 444)
	s.patterns[0][0][0] = {60, 5, 65, 0, 0}
	s.patterns[0][0][1] = {song.KEY_OFF, 0, 0, 0, 0}
	s.patterns[0][0][15] = {0, 0, 1, 0xF, 0x06}
	for _ in 0 ..< 600 {
		key := u8(song.KEY_LEAST + rand.int_max(song.KEY_MOST - song.KEY_LEAST + 1))
		cell := song.Cell{key, u8(rand.int_max(song.INSTRUMENTS + 1)), u8(rand.int_max(66)), u8(rand.int_max(16)), u8(rand.int_max(256))}
		s.patterns[rand.int_max(song.PATTERNS_MOST)][rand.int_max(song.ROWS)][rand.int_max(song.TRACKS)] = cell
	}
	s.patterns[0][0][0] = {60, 5, 65, 0, 0}
	s.patterns[0][0][1] = {song.KEY_OFF, 0, 0, 0, 0}
	text := text_of(t, s)
	testing.expect(t, strings.contains(text, "\n[pattern 1]\n00 = 1 C-4 i5 v64, 2 OFF"))
	song.read(&g_other, text)
	testing.expect(t, g_other == g_song)

	// Of what makes no sense the rest is taken.
	song.read(s, "[tracker]\ntempo = 9999\nspeed = 0\norder = 65 0 2 x\n[pattern 1]\n64 = 1 C-4\n00 = 17 C-4, 0 C-4, 2 H-4 i99 v65 GG1 D#5, ,3\n[pattern 65]\n00 = 1 C-4")
	testing.expect_value(t, s.tempo, song.TEMPO_MOST)
	testing.expect_value(t, s.speed, 1)
	testing.expect_value(t, s.order_count, 1)
	testing.expect_value(t, s.order[0], 1)
	testing.expect_value(t, s.patterns[0][0], [song.TRACKS]song.Cell{1 = {key = 75}})
	testing.expect_value(t, s.patterns[1][0], [song.TRACKS]song.Cell{})
}

// The largest song that there can be is saved and read like any other.
@(test)
song_largest :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	song.title_set(s, "0123456789012345678901234567890123456789")
	s.tempo, s.speed, s.order_count = song.TEMPO_MOST, song.SPEED_MOST, song.ORDER_MOST
	for &number in s.order {
		number = song.PATTERNS_MOST - 1
	}
	for &p in s.patches {
		synth.patch_name_set(&p, "01234567890123456789012345678901")
		for param in synth.Param {
			info := synth.param_info(param)
			synth.param_set(&p, param, info.low if info.low < 0 else info.high)
		}
	}
	for &pattern in s.patterns {
		for &row in pattern {
			for &cell in row {
				cell = {61, song.INSTRUMENTS, song.VOLUME_MOST + 1, 0xF, 0xFF}
			}
		}
	}
	text := text_of(t, s)
	testing.expect(t, len(text) > song.BYTES_MOST * 9 / 10) // the limit is no larger than it has to be
	song.read(&g_other, text)
	testing.expect(t, g_other == g_song)
}

// Every row begins at its frame, in the order that the song and its effects say, and the same song gives the same samples.
@(test)
song_plays :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	s.order_count, s.order[1] = 2, 1
	s.patterns[0][0][0] = {69, 1, 0, 0xF, 3} // 3 ticks a row
	s.patterns[0][1][0] = {effect = 0xF, value = 250} // of 480 frames
	s.patterns[0][2][3] = {effect = 0xD, value = 0x10}
	s.patterns[1][16][0] = {key = song.KEY_OFF, effect = 0xB, value = 0}
	sums: [2]u64
	for &sum in sums {
		p: song.Player
		synth.open(&g_voices)
		song.start(&p, s, &g_voices, 0, 0)
		frames: [700]synth.Frame
		for _ in 0 ..< 20 {
			song.run(&p, frames[:])
			for f in frames {
				sum = sum * 31 + u64(u16(f.x)) + u64(u16(f.y)) << 16
			}
		}
		expected := [?]song.Row_Start{{0, 0, 0}, {2880, 0, 1}, {4320, 0, 2}, {5760, 1, 16}, {7200, 0, 0}}
		for want, i in expected {
			testing.expect_value(t, p.starts[i], want)
		}
		row, ok := song.row_heard(&p, 5759)
		testing.expect(t, ok && row == expected[2])
	}
	testing.expect(t, sums[0] != 0 && sums[0] == sums[1])
}

// Slides go as far as their number says, and stop at their goal. Volumes stay within bounds.
@(test)
song_effects :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	s.patterns[0][0][0] = {60, 9, 0, 0, 0}
	s.patterns[0][1][0] = {effect = 1, value = 0x10}
	s.patterns[0][2][0] = {key = 62, effect = 3, value = 0x20}
	s.patterns[0][3][0] = {effect = 0xA, value = 0x0F}
	p: song.Player
	synth.open(&g_voices)
	song.start(&p, s, &g_voices, 0, 0)
	row: [6 * 960]synth.Frame
	keys := [4]f32{60, 65, 62, 62}
	first: synth.Note
	for want, i in keys {
		song.run(&p, row[:])
		testing.expect_value(t, p.tracks[0].key, want)
		first = p.tracks[0].note if i == 0 else first
		testing.expect_value(t, p.tracks[0].note, first) // none of these begins a new one
	}
	testing.expect_value(t, p.tracks[0].volume, 0)

	// Whatever is in a song, it can be played.
	for _ in 0 ..< 4 {
		cells := ([^]u8)(&s.patterns)[:size_of(s.patterns)]
		for &b in cells {
			b = u8(rand.int_max(256))
		}
		for &n in s.order {
			n = u8(rand.int_max(song.PATTERNS_MOST))
		}
		s.order_count = 1 + rand.int_max(song.ORDER_MOST)
		song.start(&p, s, &g_voices, rand.int_max(200), rand.int_max(100))
		for _ in 0 ..< 20 {
			song.run(&p, row[:])
		}
	}
}

// A song that is played once ends where it would play a row again: behind the last one, or where it jumps back to.
@(test)
song_once :: proc(t: ^testing.T) {
	s, frames := &g_song, [960]synth.Frame{}
	for jumps in ([]bool{false, true}) {
		song.reset(s)
		s.order_count, s.order[1], s.speed = 2, 1, 1
		s.patterns[1][9][2] = {effect = 0xB, value = 1} if jumps else {}
		synth.open(&g_voices)
		p: song.Player
		song.start(&p, s, &g_voices, 0, 0)
		p.once = true
		for _ in 0 ..< 200 {
			song.run(&p, frames[:])
		}
		testing.expect(t, p.ended)
		testing.expect_value(t, p.rows, song.ROWS + 10 if jumps else 2 * song.ROWS)
	}
}
