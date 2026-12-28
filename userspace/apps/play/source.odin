package play

import "base:intrinsics"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/midi"
import "lib:media/mp3"
import "lib:media/wave"
import "lib:strings"
import "lib:ui/app"

// From the file to the mixer: blocks of samples, resampled to its rate, and cut to 16 bits.

CHUNK :: 1024 // our choice: frames at once

Format :: enum {
	Flac,
	Mp3,
	Wave,
	Matroska,
	Midi,
}

Source :: struct {
	format:                Format,
	rate, channels, depth: int,
	total:                 u64, // samples of each channel, or 0 if the file does not say
	track:                 ^Track,
	decoder:               flac.Decoder,
	mp3:                   mp3.Decoder,
	wave:                  wave.Wave,
	// The block that is played, of which `at` are done
	at, count, stride:     int,
	rest:                  int, // silence that is still to follow the end
	ended, done:           bool, // there are no more blocks, and no more frames
	held:                  bool, // enough pictures wait, so there is nothing to do before the next is shown
	skipped:               bool, // a damaged place was left out since the last look at the keys
	passed:                u64, // how long the damaged places were that a block came after, in frames of ours
	resampler:             flac.Resampler,
}

g_source: Source
g_samples: ^[flac.SAMPLES_MOST]i64 // 4 MiB, once something is played
#assert(flac.SAMPLES_MOST >= mp3.SAMPLES_MOST)

// Notes in the place of sound. Most never play such a file, so there is memory for it once one is opened.
Midi_Source :: struct {
	player: midi.Player,
	bytes:  [midi.FILE_MOST]u8,
}

g_midi: ^Midi_Source
#assert(midi.RATE == ipc.AUDIO_RATE)

file_of :: proc "contextless" (t: ^Track) -> ^ipc.Files {
	return &app.g_folders[t.given].files
}

// What there is of the current file from there on.
source_read :: proc "contextless" (track: rawptr, offset: u64, into: []u8) -> int {
	data, error := ipc.fs_read(file_of((^Track)(track)), offset, min(len(into), ipc.FILE_BYTES))
	if error != .None {
		g_message = ipc.fs_error_text(error)
	}
	return copy(into, data)
}

source_open :: proc "contextless" (t: ^Track) -> (wrong: string) {
	s := &g_source
	matroska_close()
	if g_samples == nil {
		g_samples = (^[flac.SAMPLES_MOST]i64)(ipc.memory_new(size_of(g_samples^)))
	}
	s.track, s.total = t, 0
	f := file_of(t)
	if error := ipc.fs_call(f, .Open, path_of(t)); error != .None {
		return ipc.fs_error_text(error)
	}
	if f.channel.is_directory {
		return "It is a folder"
	}
	size := f.channel.size
	head: [4]u8
	source_read(t, 0, head[:])
	if head == {0x1A, 0x45, 0xDF, 0xA3} { // RFC 8794, 11.2.1
		s.format = .Matroska
		if wrong = matroska_open(t, size); wrong != "" {
			return
		}
	} else if string(head[:]) == "RIFF" {
		s.format = .Wave
		if wrong = wave.open(&s.wave, source_read, t, size, g_samples); wrong != "" {
			return
		}
		s.rate, s.channels, s.depth, s.total = s.wave.rate, s.wave.channels, s.wave.depth, s.wave.total
		s.stride = wave.BLOCK
	} else if string(head[:]) == "MThd" {
		s.format = .Midi
		if wrong = midi_open(t, size); wrong != "" {
			return
		}
		s.rate, s.channels, s.depth, s.total = midi.RATE, 2, 16, u64(g_midi.player.total)
		s.stride = CHUNK
	} else if string(head[:]) != "fLaC" && !strings.ends_fold(track_name(t), ".flac") {
		s.format = .Mp3
		d := &s.mp3
		if error := mp3.open(d, source_read, t, size, (^[mp3.SAMPLES_MOST]i64)(g_samples)); error != .None {
			return mp3.error_text(error)
		}
		s.rate, s.channels, s.depth, s.total = d.rate, d.channels, mp3.DEPTH, d.total
		s.stride = mp3.FRAME_SAMPLES
	} else { // also one with a tag in front of it
		s.format = .Flac
		d := &s.decoder
		if error := flac.open(d, source_read, t, size, g_samples); error != .None {
			return flac.error_text(error)
		}
		s.rate, s.channels, s.depth, s.total = d.rate, d.channels, d.depth, d.total
		s.stride = len(flac.channel_samples(d, 0))
	}
	source_begin()
	return ""
}

@(private = "file")
midi_open :: proc "contextless" (t: ^Track, size: u64) -> (wrong: string) {
	if g_midi == nil {
		g_midi = (^Midi_Source)(ipc.memory_new(size_of(Midi_Source)))
	}
	if size > len(g_midi.bytes) {
		return midi.error_text(.Too_Large)
	}
	count := 0
	for count < int(size) {
		part := source_read(t, u64(count), g_midi.bytes[count:size])
		if part == 0 {
			break
		}
		count += part
	}
	if wrong = midi.error_text(midi.open(&g_midi.player, g_midi.bytes[:count])); wrong == "" && g_midi.player.song.damaged {
		g_message = DAMAGED
	}
	return
}

@(private)
source_begin :: proc "contextless" () {
	s := &g_source
	flac.resample_begin(&s.resampler, s.rate)
	s.at, s.count, s.ended, s.done, s.passed = 0, 0, false, false, 0
	s.rest = flac.resample_rest(&s.resampler)
}

// Samples of the file in frames of ours, and the other way around.
places_of :: proc "contextless" (samples: u64) -> u64 {
	return samples * ipc.AUDIO_RATE / u64(g_source.rate)
}

// Goes on from there, and returns where that is, as damage can be in the way. With `again` the pictures that wait stay.
source_seek :: proc "contextless" (place: u64, again := false) -> u64 {
	s := &g_source
	source_begin()
	sample := place * u64(s.rate) / ipc.AUDIO_RATE
	switch s.format {
	case .Matroska: matroska_seek(sample, again)
	case .Wave:     s.wave.at = min(sample, s.total)
	case .Midi:     midi.seek(&g_midi.player, int(sample))
	case .Flac:
		status: flac.Status
		s.at, s.count, status = flac.seek(&s.decoder, sample)
		s.ended = status == .End
		if status == .Damaged {
			g_message = DAMAGED
			return places_of(s.decoder.sample)
		}
	case .Mp3:
		status: mp3.Status
		s.at, s.count, status = mp3.seek(&s.mp3, sample)
		s.ended = status == .End
		if status == .Damaged {
			g_message = DAMAGED
			return places_of(s.mp3.sample)
		}
	}
	return place
}

DAMAGED :: "The file is damaged, and some of it is left out"

// Gets the next block. False if there was none: the file has ended, or a part of it was damaged.
block_next :: proc "contextless" () -> bool {
	s := &g_source
	s.at, s.held = 0, false
	if s.format == .Matroska {
		return matroska_next()
	}
	if s.format == .Wave {
		s.count = wave.next(&s.wave)
		s.ended = s.count == 0
		return !s.ended
	}
	if s.format == .Midi {
		p := &g_midi.player
		if s.ended = p.at >= p.total; s.ended {
			return false
		}
		frames: [CHUNK][2]i16
		midi.run(p, frames[:])
		for frame, i in frames {
			g_samples[i], g_samples[CHUNK + i] = i64(frame.x), i64(frame.y)
		}
		s.count = CHUNK
		return true
	}
	if s.format == .Mp3 {
		before := s.mp3.sample
		status: mp3.Status
		s.count, status = mp3.next(&s.mp3)
		if status == .Damaged { // it says at once how much was left out
			s.passed += places_of(s.mp3.sample - before)
			g_message = DAMAGED
			s.skipped = true
			return false
		}
		s.ended = status == .End
		return !s.ended
	}
	before := s.decoder.sample
	status: flac.Status
	s.count, status = flac.next(&s.decoder)
	switch status {
	case .Ok:
		// If some was left out, the place moves on with it.
		if start := s.decoder.sample - u64(s.count); start > before {
			s.passed += places_of(start - before)
		}
	case .End: s.ended = true
	case .Damaged:
		g_message = DAMAGED
		s.skipped = true
		return false
	}
	return !s.ended
}

// Makes frames of ours, and returns how many: fewer than there is room for only at the end of the file, or
// after a damaged place.
frames_make :: proc "contextless" (to: [][2]i32) -> (made: int) {
	s := &g_source
	@(static) mixed: [CHUNK][2]i32
	for made < len(to) {
		from: [][2]i32
		if s.at < s.count {
			from = mixed[:min(CHUNK, s.count - s.at)]
			flac.stereo(g_samples[:], s.stride, s.at, s.channels, s.depth, from)
		} else if !s.ended {
			if !block_next() && !s.ended {
				return // a damaged place can take long, and a key may be waiting
			}
			continue
		} else if s.rest > 0 {
			from = mixed[:min(CHUNK, s.rest)]
			for &frame in from {
				frame = 0
			}
		} else {
			return
		}
		used, count := flac.resample(&s.resampler, from, to[made:])
		made += count
		if s.at < s.count {
			s.at += used
		} else {
			s.rest -= used
		}
	}
	return
}

LAST :: ipc.AUDIO_RATE / 6 // frames that still wait when the next track begins

PORTION :: 8 // our choice: chunks between two looks at the keys

// Frames that wait at most. The rest of the stream keeps what is heard just now, for the spectrum, and has the room
// for the end of a stretched track.
STREAM_MOST :: ipc.STREAM_FRAMES - 12288
#assert(12288 >= ipc.MIX_FRAMES + ipc.CARD_FRAMES + FFT_SIZE / 2 + CHUNK && HOP <= CHUNK)

g_clock: Clock
g_stretch: Stretch
g_speed := SPEED_NORMAL // in quarters
g_feed_place: u64 // of the next frame that frames_make gives
g_feed_from: u64 // where that began, in this track
g_since_jump: u64 // frames since a loop went back, or at least FADE

// What is written from now on is this track, from that place on.
feed_begin :: proc "contextless" (place: u64) {
	stretch_begin(&g_stretch, app.g_sound.written.count, g_speed)
	feed_from(place)
}

// The same behind all that has come in already, so without a gap.
feed_from :: proc "contextless" (place: u64) {
	g_begun = stretch_count(&g_stretch)
	clock_begin(&g_clock, g_begun, place, u64(g_speed))
	g_feed_place, g_feed_from, g_since_jump = place, place, FADE
}

// Fills the stream to the mixer, or adds only so many chunks. True if there is more to do right away.
sound_feed :: proc "contextless" (chunks := int(ipc.STREAM_FRAMES / CHUNK)) -> bool {
	@(static) made: [CHUNK][2]i32
	s := &g_source
	if s.skipped { // the next place could take as long, and a picture calls this several times
		return true
	}
	for _ in 0 ..< chunks {
		if !g_playing {
			return false
		}
		waiting := sound_waiting()
		if waiting + CHUNK > STREAM_MOST {
			return false
		}
		if g_speed != SPEED_NORMAL && stretch_next(&g_stretch, made[:]) {
			frames_write(made[:HOP])
			continue
		}
		if s.done {
			if waiting > (0 if video_shown() else LAST) { // the last pictures are still to come
				return false
			}
			track_ended()
			continue
		}
		start, end := loop_part()
		loops := g_looping && g_feed_place < end
		left := end - g_feed_place if loops else max(u64)
		most := int(min(left, CHUNK))
		count := frames_make(made[:most])
		for &frame, i in made[:count] {
			if gain := loop_gain(g_since_jump + u64(i), left - u64(i)); gain < FADE {
				frame = {i32(i64(frame[0]) * gain / FADE), i32(i64(frame[1]) * gain / FADE)}
			}
		}
		if g_speed == SPEED_NORMAL {
			frames_write(made[:count])
			g_stretch.fed += u64(count)
		} else {
			stretch_feed(&g_stretch, made[:count])
		}
		g_feed_place += u64(count)
		g_since_jump += u64(count)
		if s.passed > 0 {
			g_feed_place += s.passed
			s.passed = 0
			clock_jump(&g_clock, stretch_count(&g_stretch), g_feed_place)
		}
		if loops && g_feed_place >= end {
			loop_back(start)
			continue
		}
		if count < most {
			if !s.ended {
				return !s.held
			}
			if loops && g_feed_place >= start + LOOP_LEAST { // what is as good as empty would go round for ever
				loop_back(start)
				continue
			}
			s.done = true
			if video_shown() {
				sound_finish()
			}
		}
	}
	return true
}
#assert(flac.DEPTH_OUT == 24 && flac.RATE_OUT == ipc.AUDIO_RATE)

// Goes on from the start of the loop, which is heard once all is that waits now.
@(private)
loop_back :: proc "contextless" (start: u64) {
	count := stretch_count(&g_stretch)
	if g_source.format == .Matroska {
		frames_forget(count)
	}
	g_feed_place = source_seek(start, again = true)
	clock_jump(&g_clock, count, g_feed_place)
	g_since_jump = 0
}

@(private)
frames_write :: proc "contextless" (made: [][2]i32) {
	@(static) frames: [CHUNK]ipc.Frame
	for frame, i in made {
		for sample, side in frame {
			frames[i][side] = i16(clamp((sample + 128) >> 8, -0x8000, 0x7FFF)) // from 24 bits
		}
	}
	ipc.audio_write(app.g_sound, app.g_sound_peer, frames[:len(made)])
}

// Writes what is still held back to stretch it, as nothing follows.
sound_finish :: proc "contextless" () {
	@(static) made: [CHUNK][2]i32
	@(static, rodata) silence: [CHUNK][2]i32
	if g_speed == SPEED_NORMAL {
		return
	}
	s := &g_stretch
	for left := int(stretch_count(s) - s.base) - int(s.hops * HOP); left > 0; {
		if stretch_next(s, made[:]) {
			frames_write(made[:min(left, HOP)])
			left -= HOP
		} else {
			stretch_feed(s, silence[:])
		}
	}
	stretch_begin(s, app.g_sound.written.count, g_speed)
}

// Frames that the mixer has not taken yet.
sound_waiting :: proc "contextless" () -> int {
	stream := app.g_sound
	return int(stream.written.count - intrinsics.atomic_load(&stream.read.count))
}

// If a picture has to wait, as there would soon be no sound.
sound_low :: proc "contextless" () -> bool {
	return sound_waiting() < ipc.AUDIO_RATE / 4
}

// The loudest of what is heard in the next 50 ms, left and right, of 32768.
level_now :: proc "contextless" () -> (level: [2]int) {
	stream := app.g_sound
	if stream == nil || !g_playing {
		return
	}
	heard, written := ipc.audio_heard(stream), stream.written.count
	for at := heard; at < min(written, heard + ipc.AUDIO_RATE / 20); at += 1 {
		for sample, side in stream.frames[at % ipc.STREAM_FRAMES] {
			level[side] = max(level[side], abs(int(sample)))
		}
	}
	for &side in level {
		side = side * (1 << 16 - int(stream.softer)) >> 16
	}
	return
}
