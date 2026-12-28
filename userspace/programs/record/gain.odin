package record

import "lib:system/settings"

/*
How loud the sound is in the file. What is heard stays as it is. Louder than a file can hold is never cut off, which
would crackle: the gain goes down before it comes to that, and back up slowly. For that, each block is only taken over
once the next one is known.
*/

GAIN_MOST :: 20 // dB up and down, as in settings.ini
#assert(settings.GAIN_DB == {-GAIN_MOST, GAIN_MOST})
GAIN_ONE  :: 1 << 16
BLOCK     :: 240 // our choice: frames, 5 ms. The gain moves evenly in each
RISE      :: 32 // our choice: blocks that it takes to come back from nothing, 160 ms

g_gain_now: int = GAIN_ONE // at the end of the last block
g_limited_us: u64 // when it was last lower than it should be

gain_db :: proc "contextless" () -> int {
	return g_options.capture.gain_db
}

gain_factor :: proc "contextless" (db: int) -> int {
	STEP :: 1.1220184543019633 // 10^(1/20)
	factor := f64(GAIN_ONE)
	for _ in 0 ..< abs(db) {
		factor = factor * STEP if db > 0 else factor / STEP
	}
	return int(factor + 0.5)
}

// The most that sound with this peak can take.
gain_room :: proc "contextless" (peak: int) -> int {
	return (GAIN_ONE << 15) / max(peak, 1)
}

// Where the gain has to be at the end of a block, so that neither this one nor the next is too loud.
gain_next :: proc "contextless" (now, wish, peak, peak_next: int) -> int {
	next := min(wish, now + max(wish / RISE, 1))
	return min(next, gain_room(peak), gain_room(peak_next))
}

gain_apply :: proc "contextless" (sounds: []i16, from, to: int) {
	for &sound, i in sounds {
		gain := from + (to - from) * i / len(sounds)
		sound = i16(clamp(int(sound) * gain / GAIN_ONE, -1 << 15, 1 << 15 - 1))
	}
}
