package record

import "lib:ipc"

/*
What all programs play, as one channel. It is kept by its place in time, so that a file can take any part of it: sound
n is the one due at n / AUDIO_RATE seconds of the kernel's clock.
*/

SOUNDS_MOST :: 1 << 22 // 87 s, more than REPLAY_S and what a file is behind
FALL        :: 3 // our choice: of 4 parts of the level, what is left of it at the next look

g_tap: ^ipc.Audio_Tap // nil: there is no sound card
g_muted: bool
g_sound_end: u64 // the place up to which it is known
g_level: int // the loudest lately with the gain that the file gets, up to 1 << 15

// True if the level looks different now.
sound_step :: proc "contextless" (now: u64) -> bool {
	if g_tap == nil {
		return false
	}
	end := ipc.tap_place(now - min(now, ipc.TAP_LATE_US))
	if end > g_sound_end + ipc.TAP_FRAMES {
		g_sound_end = end - ipc.TAP_FRAMES / 2 // it was not looked at for long
	}
	if end < g_sound_end + ipc.AUDIO_RATE / 20 {
		return false
	}
	peak := 0
	factor := gain_factor(gain_db())
	block, next: [BLOCK]i16
	block_peak := block_read(g_sound_end, &block)
	g_gain_now = min(g_gain_now, gain_room(block_peak)) // after a break
	for g_sound_end + 2 * BLOCK <= end {
		next_peak := block_read(g_sound_end + BLOCK, &next)
		peak = max(peak, min(block_peak * factor / GAIN_ONE, 1 << 15))
		wish := factor if !g_muted else 0
		to := gain_next(g_gain_now, wish, block_peak, next_peak)
		if min(gain_room(block_peak), gain_room(next_peak)) < wish {
			g_limited_us = now
		}
		gain_apply(block[:], g_gain_now, to)
		if keeping() {
			for sound, i in block {
				g_memory.sounds[(g_sound_end + u64(i)) % SOUNDS_MOST] = sound
			}
		}
		g_gain_now, block, block_peak = to, next, next_peak
		g_sound_end += BLOCK
	}
	before := g_level
	g_level = max(peak, g_level * FALL / 4)
	return level_part(g_level) != level_part(before)
}
// Both channels as one, and the loudest of it.
@(private = "file")
block_read :: proc "contextless" (place: u64, into: ^[BLOCK]i16) -> (peak: int) {
	frames: [BLOCK]ipc.Frame
	ipc.tap_read(g_tap, place, frames[:])
	for frame, i in frames {
		mono := (int(frame.x) + int(frame.y)) >> 1
		peak = max(peak, abs(mono))
		into[i] = i16(mono)
	}
	return
}
