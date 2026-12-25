package tests

import "core:math/rand"
import "core:testing"
import "lib:flac"

@(private="file")
g_file: [dynamic]u8
@(private="file")
g_encoder: flac.Encoder
@(private="file")
g_decoder: flac.Decoder
@(private="file")
g_samples: [flac.SAMPLES_MOST]i64

// Whatever is written comes back as it was: silence, a tone, noise, the loudest there can be, and a short last frame.
@(test)
flac_writes :: proc(t: ^testing.T) {
	frames := make([][2]i16, 6 * flac.WRITE_BLOCK + 777)
	defer delete(frames)
	at := [2]f32{}
	for &f, i in frames {
		switch i / flac.WRITE_BLOCK {
		case 0: f = 0
		case 1: f = {i16(i % 100 * 200), i16(i % 100 * 190 - 3000)}
		case 2: f = {i16(rand.int_max(65536) - 32768), i16(rand.int_max(65536) - 32768)}
		case 3: f = {-32768, 32767} if i % 2 == 0 else {32767, -32768}
		case 4: f = {i16(rand.int_max(8)), 1234}
		case: // wanders about
			at += {f32(rand.int_max(201) - 100), f32(rand.int_max(201) - 100)}
			f = {i16(at.x), i16(at.x / 2 + at.y / 8)}
		}
	}
	e := &g_encoder
	e^ = {rate = 48_000}
	defer delete(g_file)
	head: [flac.WRITE_HEAD_BYTES]u8
	append(&g_file, ..head[:])
	into: [flac.WRITE_BYTES_MOST]u8
	for left := frames; len(left) > 0; left = left[min(flac.WRITE_BLOCK, len(left)):] {
		append(&g_file, ..into[:flac.frame_write(e, left, into[:])])
	}
	flac.head_write(e, &head)
	copy(g_file[:], head[:])

	read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
		return copy(into, g_file[min(int(offset), len(g_file)):])
	}
	testing.expect_value(t, flac.open(&g_decoder, read, nil, u64(len(g_file)), &g_samples), flac.Error.None)
	testing.expect_value(t, g_decoder.total, u64(len(frames)))
	done := 0
	for {
		count, status := flac.next(&g_decoder)
		if status != .Ok {
			testing.expect_value(t, status, flac.Status.End)
			break
		}
		left, right := flac.channel_samples(&g_decoder, 0), flac.channel_samples(&g_decoder, 1)
		for i in 0 ..< count {
			if frames[done + i] != {i16(left[i]), i16(right[i])} {
				testing.expectf(t, false, "sample %v is another one", done + i)
				return
			}
		}
		done += count
	}
	testing.expect_value(t, done, len(frames))
}
