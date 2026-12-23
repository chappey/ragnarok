package record

import "lib:ipc"

/*
What all programs play, as one channel. It is kept by its place in time, so that a file can take any part of it: sound
n is the one due at n / AUDIO_RATE seconds of the kernel's clock.
*/

SOUNDS_MOST :: 1 << 22 // 87 s, more than REPLAY_S and what a file is behind
PORTION     :: 1024 // our choice: frames that are taken over at once
FALL        :: 3 // our choice: of 4 parts of the level, what is left of it at the next look

g_tap: ^ipc.Audio_Tap // nil: there is no sound card
g_muted: bool
g_sound_end: u64 // the place up to which it is known
g_level: int // the loudest lately, up to 1 << 15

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
	for g_sound_end < end {
		frames: [PORTION]ipc.Frame
		count := int(min(end - g_sound_end, PORTION))
		ipc.tap_read(g_tap, g_sound_end, frames[:count])
		for frame, i in frames[:count] {
			mono := (int(frame.x) + int(frame.y)) >> 1
			peak = max(peak, abs(mono))
			if keeping() {
				g_memory.sounds[(g_sound_end + u64(i)) % SOUNDS_MOST] = i16(mono) if !g_muted else 0
			}
		}
		g_sound_end += u64(count)
	}
	before := g_level
	g_level = max(peak, g_level * FALL / 4)
	return level_part(g_level) != level_part(before)
}