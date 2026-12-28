package play

import "lib:math"

/*
Faster or slower at the same pitch. Pieces of the sound are laid over each other further apart or closer together
than they were, and each may move a little, to where its waves fit those that the last one would have gone on with.
This is known as WSOLA, overlap-add by the similarity of waves.
*/

HOP    :: 960 // our choice: 20 ms, half of a piece
SEARCH :: 512 // our choice: how far a piece may move, which finds a match for notes down to some 50 Hz
COARSE :: 8 // our choice: the first look is at the means of so many
@(private = "file")
ONE :: 1 << 15
@(private = "file")
WAITING :: 8192 // our choice: more than twice what one step looks at

SPEED_LEAST  :: 2 // in quarters
SPEED_NORMAL :: 4
SPEED_MOST   :: 8

Stretch :: struct {
	quarters: int,
	base:     u64, // the frame of the stream that it began with
	fed:      u64, // frames that came in
	hops:     u64, // that went out, while the speed is not the normal one
	goes_on:  u64, // where the last piece would go on, counted as `fed`
	first:    u64, // the first that is still here
	frames:   [WAITING][2]i32,
	mono:     [WAITING]i32, // of 14 bits
	curve:    [HOP]i64,
}

stretch_begin :: proc "contextless" (s: ^Stretch, base: u64, quarters: int) {
	if s.curve[HOP - 1] == 0 {
		for &part, i in s.curve {
			part = i64((1 - math.cos(math.PI * (f64(i) + 0.5) / HOP)) * ONE / 2 + 0.5)
		}
	}
	s.quarters, s.base = quarters, base
	s.fed, s.hops, s.goes_on, s.first = 0, 0, 0, 0
}

// The frame of the stream that the next one that comes in will be.
stretch_count :: proc "contextless" (s: ^Stretch) -> u64 {
	return s.base + s.fed * 4 / u64(s.quarters)
}

// Takes some in. There is room for CHUNK, if stretch_next had nothing.
stretch_feed :: proc "contextless" (s: ^Stretch, frames: [][2]i32) {
	kept := int(s.fed - s.first)
	if kept + len(frames) > WAITING {
		place := place_of(s)
		needed := min(s.goes_on, place - min(place, SEARCH))
		gone := int(min(needed - min(needed, s.first), u64(kept)))
		copy(s.frames[:], s.frames[gone:kept])
		copy(s.mono[:], s.mono[gone:kept])
		s.first += u64(gone)
		kept -= gone
	}
	count := copy(s.frames[kept:], frames)
	for frame, i in frames[:count] {
		s.mono[kept + i] = (frame[0] + frame[1]) >> 11
	}
	s.fed += u64(count)
}

// Where the next piece is without any search.
@(private = "file")
place_of :: proc "contextless" (s: ^Stretch) -> u64 {
	return s.hops * HOP * u64(s.quarters) / 4
}

// Makes the next HOP frames. False if more has to come in before.
stretch_next :: proc "contextless" (s: ^Stretch, to: [][2]i32) -> bool {
	place := place_of(s)
	if max(s.goes_on, place + SEARCH) + HOP > s.fed {
		return false
	}
	old := s.frames[int(s.goes_on - s.first):][:HOP]
	if s.hops == 0 {
		copy(to, old)
	} else {
		place = u64(int(place) + match_find(s, place))
		new := s.frames[int(place - s.first):][:HOP]
		for &frame, i in to[:HOP] {
			part := s.curve[i]
			for side in 0 ..< 2 {
				frame[side] = i32((i64(old[i][side]) * (ONE - part) + i64(new[i][side]) * part) >> 15)
			}
		}
	}
	s.goes_on = place + HOP
	s.hops += 1
	return true
}

// How far to move the piece from `place`, so that it is most like what would follow the last one.
@(private = "file")
match_find :: proc "contextless" (s: ^Stretch, place: u64) -> int {
	wanted := s.mono[int(s.goes_on - s.first):][:HOP]
	at := int(place - s.first)
	low := -min(at, SEARCH)
	best, best_score := 0, f64(0)

	means: [HOP / COARSE]i32
	around: [(2 * SEARCH + HOP) / COARSE]i32
	means_make(means[:], wanted)
	means_make(around[:(SEARCH - low + HOP) / COARSE], s.mono[at + low:])
	for move := low; move <= SEARCH; move += COARSE {
		from := (move - low) / COARSE
		if from + len(means) > len(around) {
			break
		}
		if score := likeness(means[:], around[from:][:len(means)]); score > best_score {
			best, best_score = move, score
		}
	}
	middle := best
	best_score = 0
	for move in max(middle - COARSE, low) ..= min(middle + COARSE, SEARCH) {
		if score := likeness(wanted, s.mono[at + move:][:HOP]); score > best_score {
			best, best_score = move, score
		}
	}
	return best
}

@(private = "file")
means_make :: proc "contextless" (to: []i32, from: []i32) {
	for &mean, i in to {
		sum := i32(0)
		for sample in from[i * COARSE:][:COARSE] {
			sum += sample
		}
		mean = sum / COARSE
	}
}

// The square of the correlation, without what is the same for all: 0 if they are unlike.
@(private = "file")
likeness :: proc "contextless" (a, b: []i32) -> f64 {
	product, energy := i64(0), i64(0)
	for sample, i in a {
		product += i64(sample) * i64(b[i])
		energy += i64(b[i]) * i64(b[i])
	}
	return f64(product) * f64(product) / f64(energy) if product > 0 && energy > 0 else 0
}
