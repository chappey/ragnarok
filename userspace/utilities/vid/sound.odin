package vid

import "lib:ipc"
import "lib:media/flac"
import "lib:media/mkv"
import "lib:media/wave"
import "lib:system/utility"

/*
Sound that has to become other sound: that of a WAV or FLAC file, or of another video, or the same at another speed.
All of it ends as 16 bits at 48 kHz, with one channel if there was only one. The faster way is to take the sound for
one of a higher rate, so its pitch rises with the speed, as on a tape.
*/

CHUNK :: ipc.AUDIO_RATE / 20 // our choice: frames in a packet, 50 ms
JOIN  :: 20 // of a second: sound that is off by less than such a part just goes on, as in play

Voice :: struct {
	input:                 Input,
	kind:                  enum {Flac, Wave, Track},
	rate, channels, depth: int,
	stride, at, count:     int, // the block in g_samples, of which `at` are done
	ended:                 bool, // there are no more blocks
	rest:                  int, // silence that is still to follow
	pending:               mkv.Packet, // Track: the next one, if its size is not 0
	sample:                u64, // Track: of the file, after this block
	made:                  u64, // frames that are in the new file
}

g_voice: Voice
g_samples: ^[flac.SAMPLES_MOST]i64 // samples_get
g_flac: flac.Decoder
g_wave: wave.Wave
g_resampler: flac.Resampler

// Memory for a block of sound, 4 MiB, which most of what vid does never needs.
samples_get :: proc "contextless" () -> ^[flac.SAMPLES_MOST]i64 {
	if g_samples == nil {
		g_samples = (^[flac.SAMPLES_MOST]i64)(ipc.memory_new(size_of(g_samples^)))
	}
	return g_samples
}

voice_open :: proc "contextless" (word: utility.Word) {
	v := &g_voice
	i := &v.input
	file_open(i, word)
	head: [4]u8
	input_read(i, 0, head[:])
	switch {
	case head == {0x1A, 0x45, 0xDF, 0xA3}: // RFC 8794, 11.2.1
		v.kind = .Track
		input_open(i, word)
		if i.sound < 0 {
			utility.fail(word.text, ": there is no sound in it")
		}
		i.picture = -1
		t := &i.demuxer.tracks[i.sound]
		v.rate, v.channels, v.depth, v.stride = t.rate, t.channels, t.depth, wave.BLOCK
		if t.codec == .Flac {
			if error := flac.open_header(&g_flac, bytes_load(i, t.private_at, t.private_size), samples_get()); error != .None {
				utility.fail(word.text, ": ", flac.error_text(error))
			}
			v.stride = len(flac.channel_samples(&g_flac, 0))
		}
	case string(head[:]) == "RIFF":
		v.kind = .Wave
		if wrong := wave.open(&g_wave, input_read, i, i.size, samples_get()); wrong != "" {
			utility.fail(word.text, ": ", wrong)
		}
		v.rate, v.channels, v.depth, v.stride = g_wave.rate, g_wave.channels, g_wave.depth, wave.BLOCK
	case:
		v.kind = .Flac
		if error := flac.open(&g_flac, input_read, i, i.size, samples_get()); error != .None {
			utility.fail(word.text, ": ", flac.error_text(error))
		}
		v.rate, v.channels, v.depth, v.stride = g_flac.rate, g_flac.channels, g_flac.depth, len(flac.channel_samples(&g_flac, 0))
	}
	if v.channels > flac.CHANNELS_MOST || v.depth % 8 != 0 && v.kind != .Flac || v.depth > 32 || v.rate < 1 {
		utility.fail(word.text, ": the sound is of a kind that it does not know")
	}
}

// Adds its track. `factor` is the speed in thousandths.
voice_begin :: proc "contextless" (factor := u64(1000)) {
	v := &g_voice
	flac.resample_begin(&g_resampler, max(int(u64(v.rate) * factor / 1000), 1))
	v.rest = flac.resample_rest(&g_resampler)
	g_out.sound = out_track({codec = .Pcm, rate = ipc.AUDIO_RATE, channels = 1 if v.channels == 1 else 2, depth = 16})
}

voice_end_us :: proc "contextless" () -> u64 {
	return g_voice.made * 1_000_000 / ipc.AUDIO_RATE
}

// Puts all sound that begins before that time into the new file. The `last` time it ends there.
voice_put :: proc "contextless" (until_us: u64, last := false) {
	v := &g_voice
	frames: [CHUNK][2]i32
	bytes: [CHUNK * 4]u8
	for !(v.ended && v.at == v.count && v.rest == 0) {
		start := voice_end_us()
		if start >= until_us {
			return
		}
		count := CHUNK
		if last {
			count = int(min((until_us - start) * ipc.AUDIO_RATE / 1_000_000, CHUNK))
		}
		count = voice_take(frames[:count])
		if count == 0 {
			return
		}
		size := 0
		for &frame, n in frames[:count] {
			if g_fade.end > 0 {
				level := i64(fade_level((v.made + u64(n)) * 1_000_000 / ipc.AUDIO_RATE, g_fade.end))
				frame = {i32(i64(frame[0]) * level / FULL), i32(i64(frame[1]) * level / FULL)}
			}
			for sample in frame[:1 if v.channels == 1 else 2] {
				value := u16(i16(clamp((sample + 128) >> 8, -0x8000, 0x7FFF))) // from 24 bits
				bytes[size], bytes[size + 1] = u8(value), u8(value >> 8)
				size += 2
			}
		}
		out_packet(g_out.sound, start, bytes[:size])
		v.made += u64(count)
	}
}
#assert(flac.DEPTH_OUT == 24 && flac.RATE_OUT == ipc.AUDIO_RATE)

// Makes frames of ours. Fewer than there is room for only at the end.
voice_take :: proc "contextless" (to: [][2]i32) -> (made: int) {
	v := &g_voice
	mixed: [1024][2]i32
	for made < len(to) {
		from: [][2]i32
		if v.at < v.count {
			from = mixed[:min(len(mixed), v.count - v.at)]
			flac.stereo(g_samples[:], v.stride, v.at, v.channels, v.depth, from)
		} else if !v.ended {
			block_next()
			continue
		} else if v.rest > 0 {
			from = mixed[:min(len(mixed), v.rest)]
			for &frame in from {
				frame = 0
			}
		} else {
			return
		}
		used, count := flac.resample(&g_resampler, from, to[made:])
		made += count
		if v.at < v.count {
			v.at += used
		} else {
			v.rest -= used
		}
	}
	return
}

block_next :: proc "contextless" () {
	v := &g_voice
	i := &v.input
	v.at, v.count = 0, 0
	switch v.kind {
	case .Wave:
		v.count = wave.next(&g_wave)
		v.ended = v.count == 0
	case .Flac:
		status: flac.Status
		v.count, status = flac.next(&g_flac)
		if status == .Damaged {
			utility.fail(i.name, ": a part of the file is damaged")
		}
		v.ended = status == .End
		v.count = 0 if v.ended else v.count
	case .Track:
		if v.pending.size == 0 {
			p, there := input_next(i)
			if !there {
				v.ended = true
				return
			}
			v.pending = p
		}
		p := &v.pending
		due := min(p.pts_us, MS_MOST * 1000) * u64(v.rate) / 1_000_000
		if due > v.sample + u64(v.rate) / JOIN { // a gap, which has to stay as long as it is
			v.count = int(min(due - v.sample, u64(v.stride)))
			for channel in 0 ..< v.channels {
				for &sample in g_samples[channel * v.stride:][:v.count] {
					sample = 0
				}
			}
			v.sample += u64(v.count)
			return
		}
		if i.demuxer.tracks[i.sound].codec == .Flac {
			ok: bool
			if v.count, ok = flac.decode_packet(&g_flac, bytes_load(i, p.file_offset, p.size)); !ok {
				utility.fail(i.name, ": the sound is damaged")
			}
			p.size = 0
		} else {
			frame := v.channels * v.depth / 8
			v.count = min(int(p.size) / frame, wave.BLOCK)
			bytes := u64(v.count * frame)
			if v.count == 0 {
				p.size = 0
				return
			}
			wave.unpack(bytes_load(i, p.file_offset, bytes), v.channels, v.depth, v.count, g_samples[:])
			p.file_offset += bytes
			p.size -= bytes
			p.pts_us += u64(v.count) * 1_000_000 / u64(v.rate)
		}
		v.sample += u64(v.count)
	}
}