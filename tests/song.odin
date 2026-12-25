package tests

import "core:math"
import "core:math/rand"
import "core:mem"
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

// All but the recordings, which are elsewhere in memory
@(private = "file")
same :: proc(a, b: ^song.Song) -> bool {
	return mem.compare_ptrs(a, b, int(offset_of(song.Song, samples))) == 0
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
	testing.expect(t, same(&g_other, &g_song))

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
	testing.expect(t, same(&g_other, &g_song))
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

// Recordings come back sample by sample, also as many of them as there can be. Of a file that was cut off or damaged the rest comes.
@(test)
song_recordings :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	r, unpacker := new(song.Recordings), new(song.Unpacker)
	other := new(song.Recordings)
	defer {
		free(r)
		free(unpacker)
		free(other)
	}
	number := 0
	for count in ([]int{1, 4096, 4097, 30_000, song.RECORDED_MOST}) {
		take, ok := song.take_new(r, min(count, song.RECORDED_MOST - r.used), 8000 + count)
		testing.expect(t, ok)
		for &frame, i in song.take_frames(r, take) { // the last one is noise, which nothing can make smaller
			frame = i16(i * 7 % 3000) if count < song.RECORDED_MOST else i16(rand.uint32())
		}
		s.samples[number * 15] = song.take_sample(r, take)
		number += 1
	}
	s.samples[15].loop_start, s.samples[15].loop_end = 5, 4096
	s.samples[30].key = 71.25
	_, ok := song.take_new(r, 1, 8000)
	testing.expect(t, !ok)

	bytes := make([]u8, song.RECORDED_BYTES_MOST)
	defer delete(bytes)
	w := ini.Writer{into = bytes, most = len(bytes)}
	testing.expect_value(t, song.head_write(s, &w), ini.Error.None)
	for i in 0 ..< song.INSTRUMENTS {
		for line in 0 ..< song.recording_lines(s, i) {
			testing.expect_value(t, song.recording_write(s, &r.encoder, &w, i, line), ini.Error.None)
		}
	}
	text := string(bytes[:w.count])
	testing.expect(t, strings.has_prefix(text, "[tracker]\nversion = 2\n"))
	testing.expect(t, !song.read(&g_other, text, other, unpacker))
	testing.expect(t, same(&g_other, s))
	for &sample, i in s.samples {
		back := &g_other.samples[i]
		testing.expect(t, back.rate == sample.rate && back.key == sample.key && back.loop_start == sample.loop_start && back.loop_end == sample.loop_end)
		testing.expect(t, len(back.frames) == len(sample.frames) && mem.compare_ptrs(raw_data(back.frames), raw_data(sample.frames), 2 * len(sample.frames)) == 0)
	}

	// Without what is not needed any more there is room again, and the others stay as they are.
	song.takes_pack(r, {0, 3}, s)
	testing.expect_value(t, r.used, 30_001)
	testing.expect(t, song.take_of(r, s.samples[45]) == 1 && s.samples[45].frames[29_999] == i16(29_999 * 7 % 3000))

	small := text[:strings.index(text, "[recording 61]")]
	other.count, other.used = 0, 0
	testing.expect(t, song.read(&g_other, small, other, unpacker)) // one that was said to come is missing
	for _ in 0 ..< 60 {
		copied := transmute([]u8)strings.clone(small)
		defer delete(copied)
		for _ in 0 ..< 1 + rand.int_max(20) {
			copied[rand.int_max(len(copied))] = u8(rand.uint32())
		}
		other.count, other.used = 0, 0
		song.read(&g_other, string(copied[:rand.int_max(len(copied))]), other, unpacker)
		for &sample in g_other.samples {
			testing.expect(t, sample.loop_end <= len(sample.frames) && (len(sample.frames) == 0 || sample.rate >= song.RATE_LEAST))
		}
	}
}

// Numbers that are far too large, or below 0, are left out wherever they stand. Damaged bytes alone hardly ever make one.
@(test)
song_numbers :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	r, unpacker, other := new(song.Recordings), new(song.Unpacker), new(song.Recordings)
	defer {
		free(r)
		free(unpacker)
		free(other)
	}
	take, _ := song.take_new(r, 3 * 4096, 8000)
	for &frame, i in song.take_frames(r, take) {
		frame = i16(i % 3000 + 1)
	}
	s.samples[20] = song.take_sample(r, take)
	s.samples[20].loop_end = 3 * 4096
	s.patterns[0][0][0] = {60, 21, 9, 0xF, 6}
	w := ini.Writer{into = g_text[:], most = len(g_text)}
	testing.expect_value(t, song.head_write(s, &w), ini.Error.None)
	testing.expect_value(t, song.pattern_write(s, &w, 0), ini.Error.None)
	for line in 0 ..< song.recording_lines(s, 20) {
		testing.expect_value(t, song.recording_write(s, &r.encoder, &w, 20, line), ini.Error.None)
	}
	text := string(g_text[:w.count])
	lines := strings.split_lines(text)
	defer delete(lines)

	NUMBERS := []string{
		"2251799813685248", "4503599627370496", // 2^51 and 2^52: times the 4096 frames of a block they are the smallest i64, and 0
		"-1", "-2251799813685248", "-4503599627370496", "0", "3", "65", "4096", "2097153", "2147483648", "4294967296", "4294967297",
		"9223372036854775807", "-9223372036854775807", "-9223372036854775808", "18446744073709551615", "99999999999999999999",
	}
	fronts := [4]string{"", "0 ", "1 i", "1 v"}
	for number in NUMBERS {
		for place in 0 ..< len(lines) {
			for part in 0 ..< 5 {
				b: strings.Builder
				defer strings.builder_destroy(&b)
				for line, i in lines {
					equals := strings.index(line, " = ")
					switch {
					case i != place:
						strings.write_string(&b, line)
					case equals < 0: // a section, or nothing
						space := max(strings.index(line, " "), 0)
						strings.write_string(&b, line[:space])
						strings.write_string(&b, " ")
						strings.write_string(&b, number)
						strings.write_string(&b, "]")
					case part == 0: // the key
						strings.write_string(&b, number)
						strings.write_string(&b, line[equals:])
					case: // the value, a pair of them, or a cell
						strings.write_string(&b, line[:equals + 3])
						strings.write_string(&b, fronts[part - 1])
						strings.write_string(&b, number)
						strings.write_string(&b, " 5" if part == 1 else "")
					}
					strings.write_string(&b, "\n")
				}
				other.count, other.used = 0, 0
				changed := strings.to_string(b)
				testing.expect(t, song.recordings_promised(changed) >= 0)
				damaged := song.read(&g_other, changed, other, unpacker)
				if part == 0 && place > 0 && strings.has_prefix(lines[place], "2 = ") { // its last block is not where it belongs
					testing.expect(t, damaged && g_other.samples[20].frames[0] == 1 && g_other.samples[20].frames[3 * 4096 - 1] == 0)
				}
				testing.expect(t, g_other.order_count >= 1 && g_other.order_count <= song.ORDER_MOST)
				for &sample in g_other.samples {
					testing.expect(t, sample.loop_start >= 0 && sample.loop_end <= len(sample.frames) && (len(sample.frames) == 0 || sample.rate >= song.RATE_LEAST))
				}
			}
		}
	}
}
// A recording is as high as its key says, and an octave above that twice as high, also in the loop.
@(test)
song_recording_pitch :: proc(t: ^testing.T) {
	s := &g_song
	wave: [441]i16 // 10 turns, 1000 Hz at that rate
	for &frame, i in wave {
		frame = 12_000 if i * 20 / len(wave) % 2 == 0 else -12_000
	}
	defer s.samples[20] = {}
	for wanted, octave in ([3]int{250, 500, 1000}) {
		key := 48 + 12 * octave
		song.reset(s)
		s.samples[20] = {frames = wave[:], rate = 44_100, key = 60, loop_end = len(wave)}
		s.patches[20].values[.Sustain] = 100
		s.patterns[0][0][0] = {u8(key), 21, 0, 0, 0}
		s.speed = 31
		synth.open(&g_voices)
		p: song.Player
		song.start(&p, s, &g_voices, 0, 0)
		@(static) frames: [24_000]synth.Frame // half a second
		song.run(&p, frames[:])
		rises := 0
		for i in 1 ..< len(frames) {
			rises += 1 if frames[i - 1].x < 0 && frames[i].x >= 0 else 0
		}
		testing.expectf(t, abs(rises - wanted) <= 5, "%v rises at %v, not %v", rises, key, wanted)
	}
}

// The effects that happen in some ticks do so in those, and what swings comes back.
@(test)
song_ticks :: proc(t: ^testing.T) {
	s := &g_song
	song.reset(s)
	s.patches[8].values[.Sustain] = 100
	s.patterns[0][0][0] = {60, 9, 0, 0xE, 0xD2} // begins in the third tick
	s.patterns[0][1][0] = {effect = 0x4, value = 0x82} // a turn in 8 ticks, 2/16 up and down
	s.patterns[0][2][0] = {effect = 0xE, value = 0x92} // again after 2 and 4 ticks
	s.patterns[0][3][0] = {effect = 0xE, value = 0x14}
	s.patterns[0][4][0] = {effect = 0xE, value = 0xB9}
	s.patterns[0][5][0] = {effect = 0xE, value = 0xC3}
	p: song.Player
	synth.open(&g_voices)
	song.start(&p, s, &g_voices, 0, 0)
	tick: [960]synth.Frame
	began, last := 0, synth.Note(0)
	for number in 0 ..< 36 {
		song.run(&p, tick[:])
		track := &p.tracks[0]
		if track.note != last {
			testing.expect(t, number == 2 || number == 14 || number == 16)
			began, last = began + 1, track.note
		}
		switch number {
		case 12:     testing.expect_value(t, track.key, 60) // the vibrato leaves it where it was
		case 18, 23: testing.expect_value(t, track.key, 60.25)
		case 24, 32: testing.expect_value(t, track.volume, 55)
		case 33:     testing.expect_value(t, track.volume, 0)
		}
	}
	testing.expect_value(t, began, 3)
}

// -- Songs of other trackers --

@(private="file")
g_module: song.Module
@(private="file")
g_module_recordings: song.Recordings
@(private="file")
g_module_bytes: [4096]u8

// Four channels, two patterns played as 1, 0, and one sound of 64 frames that repeats
@(private="file")
mod_make :: proc(bytes: []u8) -> []u8 {
	put :: proc(bytes: []u8, at: int, cell: [4]u8) {
		cell := cell
		copy(bytes[at:], cell[:])
	}
	copy(bytes, "Of our own")
	copy(bytes[20:], "sine")
	bytes[43], bytes[44], bytes[45], bytes[49] = 32, 0xC, 48, 32 // words, half a half tone lower, volume, words of the loop
	bytes[950], bytes[952], bytes[953] = 2, 1, 0
	copy(bytes[1080:], "M.K.")
	first, second := bytes[1084:], bytes[1084 + 1024:]
	put(second, 0, {0x01, 0xAC, 0x10, 0}) // period 428 is C-4
	put(second, 4, {0, 0, 0x0F, 3})
	put(second, 16, {0, 0, 0x01, 20}) // up by 40 in two ticks
	put(second, 5 * 16, {0, 0, 0x0D, 0x12}) // on in row 12
	put(first, 12 * 16, {0x00, 0xD6, 0x10, 0}) // 214 is C-5
	put(first, 13 * 16, {0, 0, 0x0C, 7})
	put(first, 14 * 16, {0, 0, 0x0E, 0x61}) // a loop of rows, which is left out
	for &b, i in bytes[1084 + 2048:][:64] {
		b = u8(i8(100 * math.sin(f64(i) * math.PI / 8)))
	}
	return bytes[:1084 + 2048 + 64]
}

@(test)
song_from_mod :: proc(t: ^testing.T) {
	g_module_bytes = {}
	s, m, r := &g_song, &g_module, &g_module_recordings
	r.count, r.used = 0, 0
	testing.expect_value(t, song.module_open(m, mod_make(g_module_bytes[:])), song.Module_Error.None)
	song.module_write(m, s, r)
	testing.expect_value(t, song.title_text(s), "Of our own")
	testing.expect_value(t, m.lost, bit_set[song.Module_Loss]{.Effects})
	testing.expect_value(t, s.order_count, 2)
	one, two := &s.patterns[s.order[0]], &s.patterns[s.order[1]]
	testing.expect_value(t, one[0][0], song.Cell{key = 60, instrument = 1, volume = 49})
	testing.expect_value(t, one[1][0], song.Cell{effect = 0x1, value = 13}) // from 440.5 to 400.5 with its half of a half tone: 1.65 in two ticks
	testing.expect_value(t, one[5][0].value, 12)
	testing.expect_value(t, two[12][0].key, 72)
	testing.expect_value(t, two[13][0].volume, 8)

	// 8363 Hz with a wave of 16 frames, half a half tone lower
	p: song.Player
	synth.open(&g_voices)
	song.start(&p, s, &g_voices, 0, 0)
	heard: [2880]synth.Frame
	song.run(&p, heard[:])
	rises := 0
	for i in 101 ..< len(heard) {
		rises += 1 if heard[i - 1].x < 0 && heard[i].x >= 0 else 0
	}
	testing.expect(t, abs(rises - 29) <= 1)
}

@(test)
song_from_damaged :: proc(t: ^testing.T) {
	rand.reset(1)
	buffer, xm: [4096]u8
	good := mod_make(buffer[:])
	copy(xm[:], "Extended Module: ")
	xm[59], xm[60], xm[61], xm[64], xm[68], xm[70], xm[72], xm[76], xm[78] = 1, 20, 1, 1, 2, 1, 1, 6, 125
	xm[58] = 4
	xm[336], xm[341], xm[343] = 9, 64, 6
	copy(xm[345:], []u8{0x83, 49, 1, 0x80, 0x80, 0x80})
	xm[351], xm[352], xm[378], xm[380] = 7, 1, 1, 40 // an instrument with one sample
	head := xm[351 + 263:]
	head[0], head[8], head[12], head[14] = 64, 64, 64, 1
	head[40] = 50
	s, m, r := &g_song, &g_module, &g_module_recordings
	for round in 0 ..< 200 {
		bytes := &g_module_bytes
		bytes^ = {}
		length := len(good)
		if round % 2 == 0 {
			copy(bytes[:], good)
		} else {
			bytes^ = xm
			length = 351 + 263 + 40 + 64
		}
		if round >= 2 {
			for _ in 0 ..< 1 + rand.int_max(12) {
				bytes[rand.int_max(length)] = u8(rand.uint32())
			}
			length = rand.int_max(length + 1) if round % 5 == 0 else length
		}
		r.count, r.used = 0, 0
		error := song.module_open(m, bytes[:length])
		if round < 2 {
			testing.expect_value(t, error, song.Module_Error.None)
		}
		if error != .None {
			continue
		}
		song.module_write(m, s, r)
		if round == 1 {
			testing.expect_value(t, s.patterns[0][0][0], song.Cell{key = 60, instrument = 1})
			testing.expect_value(t, len(s.samples[0].frames), 64)
		}
		testing.expect(t, s.order_count >= 1 && s.order_count <= song.ORDER_MOST)
		for sample in s.samples {
			testing.expect(t, sample.loop_end <= len(sample.frames))
		}
		p: song.Player
		synth.open(&g_voices)
		song.start(&p, s, &g_voices, 0, 0)
		heard: [4800]synth.Frame
		song.run(&p, heard[:])
	}
}
