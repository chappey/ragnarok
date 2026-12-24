package play

/*
Which place in the track each frame of the stream to the mixer belongs to. The stream is filled more than a second
ahead, so where the track jumps, as in a loop, both sides of that can wait in it. Places are frames too, but at the
speed of the file.
*/

JUMPS_MOST :: 32 // our choice: far more than the shortest loop can have in the stream. Of more, the oldest are lost

Clock :: struct {
	quarters: u64, // the speed: 4 is that of the file
	jumps:    [JUMPS_MOST]Jump,
	newest:   u64, // counted from the beginning
	kept:     int,
}

Jump :: struct {
	count, place: u64, // from this frame of the stream on it is there
}

clock_begin :: proc "contextless" (c: ^Clock, count, place, quarters: u64) {
	c.quarters, c.newest, c.kept = quarters, 0, 1
	c.jumps[0] = {count, place}
}

clock_jump :: proc "contextless" (c: ^Clock, count, place: u64) {
	c.newest += 1
	c.jumps[c.newest % JUMPS_MOST] = {count, place}
	c.kept = min(c.kept + 1, JUMPS_MOST)
}

clock_place :: proc "contextless" (c: ^Clock, count: u64) -> (place: u64) {
	for back in 0 ..< c.kept {
		jump := c.jumps[(c.newest - u64(back)) % JUMPS_MOST]
		place = jump.place // of the oldest, if nothing is as old
		if jump.count <= count {
			return place + (count - jump.count) * c.quarters / 4
		}
	}
	return
}

// The frame that a place comes with, now that the last jump is behind. One before it comes with the jump.
clock_count :: proc "contextless" (c: ^Clock, place: u64) -> u64 {
	jump := c.jumps[c.newest % JUMPS_MOST]
	return jump.count + (place - min(place, jump.place)) * 4 / max(c.quarters, 1)
}

// -- Loops --

FADE :: 240 // our choice: 5 ms at the seam of a loop, as a step would click

// How loud a frame of a loop is, of FADE: `since` the last jump, and with `left` frames to the next.
loop_gain :: proc "contextless" (since, left: u64) -> i64 {
	return i64(min(since, left, FADE))
}
