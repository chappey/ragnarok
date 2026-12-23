package play

import "base:intrinsics"
import "lib:app"
import "lib:flac"
import "lib:ipc"
import "lib:wave"

// From the file to the mixer: blocks of samples, resampled to its rate, and cut to 16 bits.

CHUNK :: 1024 // our choice: frames at once

Format :: enum {
	Flac,
	Wave,
	Matroska,
}

Source :: struct {
	format:                Format,
	rate, channels, depth: int,
	total:                 u64, // samples of each channel, or 0 if the file does not say
	track:                 ^Track,
	decoder:               flac.Decoder,
	wave:                  wave.Wave,
	// The block that is played, of which `at` are done
	at, count, stride:     int,
	rest:                  int, // silence that is still to follow the end
	ended, done:           bool, // there are no more blocks, and no more frames
	held:                  bool, // enough pictures wait, so there is nothing to do before the next is shown
	skipped:               bool, // a damaged place was left out since the last look at the keys
	resampler:             flac.Resampler,
}

g_source: Source
g_samples: [flac.SAMPLES_MOST]i64

file_of :: proc "contextless" (t: ^Track) -> ^ipc.Files {
	return &app.g_folders[t.given].files
}

// What there is of the current file from there on. A service that had to start again has forgotten what was
// open, so this asks twice.
source_read :: proc "contextless" (track: rawptr, offset: u64, into: []u8) -> int {
	t := (^Track)(track)
	f := file_of(t)
	count := min(len(into), ipc.FILE_BYTES)
	data, error := ipc.fs_read(f, offset, count)
	if error != .None && ipc.fs_call(f, .Open, path_of(t)) == .None {
		data, error = ipc.fs_read(f, offset, count)
	}
	if error != .None {
		g_message = ipc.fs_error_text(error)
	}
	return copy(into, data)
}

source_open :: proc "contextless" (t: ^Track) -> (wrong: string) {
	s := &g_source
	matroska_close()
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
		if wrong = wave.open(&s.wave, source_read, t, size, &g_samples); wrong != "" {
			return
		}
		s.rate, s.channels, s.depth, s.total = s.wave.rate, s.wave.channels, s.wave.depth, s.wave.total
		s.stride = wave.BLOCK
	} else {
		s.format = .Flac
		d := &s.decoder
		if error := flac.open(d, source_read, t, size, &g_samples); error != .None {
			return flac.error_text(error)
		}
		s.rate, s.channels, s.depth, s.total = d.rate, d.channels, d.depth, d.total
		s.stride = len(flac.channel_samples(d, 0))
	}
	source_begin()
	return ""
}

@(private)
source_begin :: proc "contextless" () {
	s := &g_source
	flac.resample_begin(&s.resampler, s.rate)
	s.at, s.count, s.ended, s.done = 0, 0, false, false
	s.rest = flac.resample_rest(&s.resampler)
}

// Samples of the file in frames of ours, and the other way around.
places_of :: proc "contextless" (samples: u64) -> u64 {
	return samples * ipc.AUDIO_RATE / u64(g_source.rate)
}

source_seek :: proc "contextless" (place: u64) {
	s := &g_source
	source_begin()
	sample := place * u64(s.rate) / ipc.AUDIO_RATE
	switch s.format {
	case .Matroska: matroska_seek(sample)
	case .Wave:     s.wave.at = min(sample, s.total)
	case .Flac:
		status: flac.Status
		s.at, s.count, status = flac.seek(&s.decoder, sample)
		s.ended = status == .End
		if status == .Damaged {
			g_message = DAMAGED
			g_place = places_of(s.decoder.sample) // it goes on from there, and not from where we asked
		}
	}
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
	before := s.decoder.sample
	status: flac.Status
	s.count, status = flac.next(&s.decoder)
	switch status {
	case .Ok:
		// If some was left out, the place moves on with it.
		if start := s.decoder.sample - u64(s.count); start > before {
			g_place += places_of(start - before)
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

// Fills the stream to the mixer, or adds only so many chunks. True if there is more to do right away.
sound_feed :: proc "contextless" (chunks := int(ipc.STREAM_FRAMES / CHUNK)) -> bool {
	@(static) made: [CHUNK][2]i32
	@(static) frames: [CHUNK]ipc.Frame
	if g_source.skipped { // the next place could take as long, and a picture calls this several times
		return true
	}
	for _ in 0 ..< chunks {
		if !g_playing {
			return false
		}
		stream := app.g_sound
		waiting := stream.written.count - intrinsics.atomic_load(&stream.read.count)
		if g_source.done {
			if waiting > (0 if video_shown() else LAST) { // the last pictures are still to come
				return false
			}
			track_ended()
			continue
		}
		if waiting + CHUNK > ipc.STREAM_FRAMES {
			return false
		}
		count := frames_make(made[:])
		for frame, i in made[:count] {
			for sample, side in frame {
				frames[i][side] = i16(clamp((sample + 128) >> 8, -0x8000, 0x7FFF)) // from 24 bits
			}
		}
		ipc.audio_write(stream, app.g_sound_peer, frames[:count])
		if count < CHUNK {
			if !g_source.ended {
				return !g_source.held
			}
			g_source.done = true
		}
	}
	return true
}
#assert(flac.DEPTH_OUT == 24 && flac.RATE_OUT == ipc.AUDIO_RATE)

// If a picture has to wait, as there would soon be no sound.
sound_low :: proc "contextless" () -> bool {
	stream := app.g_sound
	return stream.written.count - intrinsics.atomic_load(&stream.read.count) < ipc.AUDIO_RATE / 4
}

// The loudest of what is heard in the next 50 ms, left and right, of 32768.
level_now :: proc "contextless" () -> (level: [2]int) {
	stream := app.g_sound
	if stream == nil || !g_playing {
		return
	}
	read, written := intrinsics.atomic_load(&stream.read.count), stream.written.count
	for at := read; at < min(written, read + ipc.AUDIO_RATE / 20); at += 1 {
		for sample, side in stream.frames[at % ipc.STREAM_FRAMES] {
			level[side] = max(level[side], abs(int(sample)))
		}
	}
	for &side in level {
		side = side * (1 << 16 - int(stream.softer)) >> 16
	}
	return
}
