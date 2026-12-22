package terminal

import "base:intrinsics"
import "lib:proto"

// A note and WAV files, through this terminal's own stream. Services 6

TONE_FRAMES    :: proto.AUDIO_RATE // a second
TONE_FADE      :: proto.AUDIO_RATE / 100 // 10 ms in and out, so that it does not click
TONE_AMPLITUDE :: 4096 // an eighth of full scale

audio_there :: proc "contextless" () -> bool {
	return g_audio.stream != nil || error_write("There is no sound card\n")
}

// Plays them, and waits for room as long as it takes. False if it was cancelled.
play_frames :: proc "contextless" (frames: []proto.Frame) -> bool {
	for sent := 0; sent < len(frames); {
		count := proto.audio_write(g_audio.stream, g_audio.peer, frames[sent:])
		sent += count
		if g_cancelled {
			return false
		}
		if count == 0 {
			wait()
		}
	}
	return true
}

command_tone :: proc "contextless" (args: []string) {
	hertz := u64(440)
	if len(args) == 1 {
		ok: bool
		if hertz, ok = parse_u64(args[0]); !ok || hertz < 20 || hertz > 4000 {
			error_write("From 20 to 4000 hertz\n")
			return
		}
	}
	if !audio_there() {
		return
	}
	// 2 sin(x) with x = pi * hertz / rate, from the first terms of its series, times 2^30
	x := 3.14159265358979 * f64(hertz) / proto.AUDIO_RATE
	turn := i64(2 * (x - x * x * x / 6 + x * x * x * x * x / 120) * (1 << 30))
	chunk: [1024]proto.Frame
	// Two numbers that turn around each other draw a circle, so one of them is a sine.
	sine, cosine := i64(0), i64(TONE_AMPLITUDE) << 16
	for start := 0; start < TONE_FRAMES; start += len(chunk) {
		frames := chunk[:min(len(chunk), TONE_FRAMES - start)]
		for &frame, i in frames {
			at := start + i
			loud := min(at, TONE_FRAMES - 1 - at, TONE_FADE)
			frame = i16((sine >> 16) * i64(loud) / TONE_FADE)
			sine += cosine * turn >> 30
			cosine -= sine * turn >> 30
		}
		play_frames(frames) or_break
	}
}

command_vol :: proc "contextless" (args: []string) {
	percent, ok := parse_u64(args[0])
	if !ok || percent > 100 {
		error_write("From 0 to 100\n")
		return
	}
	if audio_there() {
		g_audio.stream.volume = u32(percent) + 1
		proto.audio_write(g_audio.stream, g_audio.peer, nil)
	}
}

// Plays 16-bit PCM of any rate with one or two channels, as in Microsoft's "Multimedia Programming
// Interface and Data Specifications 1.0": chunks of a name, a size and their bytes.
command_play :: proc "contextless" (args: []string) {
	g_walk = {words = args}
	if !audio_there() || !walk_next(&g_walk) || !walk_open(&g_walk) {
		return
	}
	head, ok := file_chunk(&g_walk, 0)
	if !ok {
		return
	}
	if len(head) < 12 || string(head[0:4]) != "RIFF" || string(head[8:12]) != "WAVE" {
		error_write("Not a WAV file\n")
		return
	}
	channels, rate, at, left := u64(0), u64(0), u64(12), u64(0)
	for {
		if at + 8 > u64(len(head)) {
			error_write("There is no sound at the start of that file\n")
			return
		}
		name, size := string(head[at:][:4]), u64(intrinsics.unaligned_load((^u32le)(&head[at + 4])))
		at += 8
		if name == "data" {
			left = min(size, g_walk.size - at)
			break
		}
		if name == "fmt " && size >= 16 && at + 16 <= u64(len(head)) {
			f := head[at:][:16]
			channels, rate = u64(f[2]), u64(intrinsics.unaligned_load((^u32le)(&f[4])))
			if f[0] != 1 || f[1] != 0 || f[14] != 16 || f[15] != 0 { // PCM, bits
				channels = 0
			}
		}
		at += size + size & 1
	}
	if (channels != 1 && channels != 2) || rate < 1000 || rate > 192_000 {
		error_write("Only 16-bit PCM with one or two channels\n")
		return
	}
	@(static) frames: [1024]proto.Frame
	count := 0
	wide := channels * 2
	due := u64(0) // of our frames, times the rate of the file
	for left >= wide && !line_over() {
		data := file_chunk(&g_walk, at) or_break
		whole := min(u64(len(data)), left) / wide * wide
		if whole == 0 {
			break
		}
		@(static) chunk: [proto.FILE_BYTES]u8
		copy(chunk[:], data[:whole])
		for i := u64(0); i < whole; i += wide {
			x := intrinsics.unaligned_load((^i16le)(&chunk[i]))
			y := intrinsics.unaligned_load((^i16le)(&chunk[i + wide - 2]))
			for due += proto.AUDIO_RATE; due >= rate; due -= rate {
				frames[count] = {i16(x), i16(y)}
				count += 1
				if count == len(frames) {
					count = 0
					if !play_frames(frames[:]) {
						return
					}
				}
			}
		}
		at += whole
		left -= whole
	}
	play_frames(frames[:count])
}
