package synth

import "lib:math"

/*
What happens to the sum of all voices: a chorus, an echo from side to side, a room, and a limiter behind them. Each only
runs while there is something in it.
*/

Send :: enum u8 {
	Chorus,
	Echo,
	Room,
}

ECHO_MOST :: RATE // frames, a second

@(private)
CHORUS_FRAMES :: 2048
@(private)
Chorus :: struct {
	line: [CHORUS_FRAMES]i32,
	at:   u32,
	slow: u32, // of a turn
	left: int, // frames until it is empty
}

@(private)
Echo :: struct {
	lines:  [2][ECHO_MOST]i32,
	at:     int,
	frames: int, // from one to the next, as wanted
	used:   int, // and as it is
	back:   i32, // how much comes back, of 1 << 16
	soft:   [2]i32, // each time it is duller
	left:   int,
}

@(private)
ROOM_LINES :: 8
@(private, rodata)
g_room_frames := [ROOM_LINES]int{1009, 1201, 1429, 1597, 1789, 2003, 2203, 2393} // primes, 21 to 50 ms
@(private)
Room :: struct {
	lines: [ROOM_LINES][2393]i32,
	at:    [ROOM_LINES]int,
	gain:  [ROOM_LINES]i64, // of 1 << 16
	pole:  [ROOM_LINES]i64,
	soft:  [ROOM_LINES]i32,
	left:  int,
	tail:  int, // frames that it sounds on
}

// Below this it is not heard any more: 90 dB below the loudest.
@(private)
FAINT :: 1 << FINE

@(private)
is_faint :: proc "contextless" (send: []i32) -> bool {
	for frame in send {
		if abs(frame) > FAINT / 4 {
			return false
		}
	}
	return true
}

// Two copies that are 9 to 17 ms late, and slowly go nearer and farther in opposite ways, so each is a little out of tune.
@(private)
chorus_run :: proc "contextless" (c: ^Chorus, send: []i32, sums: ^[BLOCK][2]i32) {
	if !is_faint(send) {
		c.left = CHORUS_FRAMES
	}
	if c.left <= 0 {
		return
	}
	c.left -= len(send)
	TURN :: u32(7 * (1 << 32) / (10 * RATE)) // our choice: 0.7 times a second
	for frame, i in send {
		c.line[c.at % CHORUS_FRAMES] = frame
		wave := table_at(&g_sine, c.slow) // up to WAVE_PEAK
		c.slow += TURN
		for side in 0 ..< 2 {
			late := u32(i32(624 << 8) + (wave if side == 0 else -wave) * 192 / 108) // frames, 24.8
			a := c.line[(c.at - late >> 8) % CHORUS_FRAMES]
			b := c.line[(c.at - late >> 8 - 1) % CHORUS_FRAMES]
			sums[i][side] += a + i32(i64(b - a) * i64(late & 255) >> 8)
		}
		c.at += 1
	}
}

@(private)
echo_run :: proc "contextless" (e: ^Echo, send: []i32, sums: ^[BLOCK][2]i32) {
	changes := e.frames != e.used // what is in there would be heard in pieces, so it fades away in this block
	defer if changes {
		e.used, e.at, e.soft, e.left = e.frames, 0, {}, 0
		for &line in e.lines {
			line = {}
		}
	}
	if !is_faint(send) {
		e.left = e.used * 40 // it gets softer by at least 2 dB each time
	}
	if e.left <= 0 || e.used <= 0 {
		return
	}
	e.left -= len(send)
	for frame, i in send {
		left, right := e.lines[0][e.at], e.lines[1][e.at]
		if changes {
			fades := i32(len(send) - i)
			sums[i] += {left, right} / i32(len(send)) * fades
		} else {
			sums[i] += {left, right}
		}
		e.soft += {i32(i64(right - e.soft.x) * 40000 >> 16), i32(i64(left - e.soft.y) * 40000 >> 16)}
		e.lines[0][e.at] = frame + faded(e.soft.x, i64(e.back))
		e.lines[1][e.at] = faded(e.soft.y, i64(e.back))
		e.at += 1
		if e.at >= e.used {
			e.at = 0
		}
	}
}

// Rounds towards 0, or what is left at the end would never fade away.
@(private)
faded :: #force_inline proc "contextless" (value: i32, gain: i64) -> i32 {
	product := i64(value) * gain
	return i32((product + product >> 63 & 0xFFFF) >> 16)
}

/*
Reverberation: eight delay lines that feed each other through a Householder matrix, which loses nothing, each behind a filter
of the first order that makes it as much softer as it is long, and high notes more so. Julius O. Smith, Physical Audio Signal
Processing, "Householder Feedback Matrix", "Choice of Delay Lengths" and "First-Order Delay-Filter Design",
https://ccrma.stanford.edu/~jos/pasp/
*/
@(private)
room_run :: proc "contextless" (r: ^Room, send: []i32, sums: ^[BLOCK][2]i32) {
	if !is_faint(send) {
		r.left = r.tail
	}
	if r.left <= 0 {
		return
	}
	r.left -= len(send)
	for frame, i in send {
		outs: [ROOM_LINES]i32
		sum: i32
		#no_bounds_check for &out, l in outs {
			out = faded(r.lines[l][r.at[l]], r.gain[l]) + faded(r.soft[l], r.pole[l])
			r.soft[l] = out
			sum += out
		}
		sums[i] += {(outs[0] - outs[2] + outs[4] - outs[6]) >> 1, (outs[1] - outs[3] + outs[5] - outs[7]) >> 1}
		shared := sum / (ROOM_LINES / 2) - frame >> 1
		#no_bounds_check for out, l in outs {
			r.lines[l][r.at[l]] = out - shared
			r.at[l] += 1
			if r.at[l] >= g_room_frames[l] {
				r.at[l] = 0
			}
		}
	}
}

// How many seconds until a sound in it is 60 dB softer. High notes take a third of that.
@(private)
room_tune :: proc "contextless" (r: ^Room, seconds: f32) {
	for frames, l in g_room_frames {
		low := math.pow(f32(10), -3 * f32(frames) / RATE / seconds)
		high := low * low * low
		r.gain[l] = i64(2 * low * high / (low + high) * 65536)
		r.pole[l] = i64((low - high) / (low + high) * 65536)
	}
	r.tail = int(seconds * RATE * 1.6)
}

/*
Keeps the sum within 16 bits. It holds back two parts of 32 frames, so it knows how loud the next one gets before that is
heard, and is already softer when it comes: at each border between two parts the gain fits both, and in between it goes in a
straight line.
*/
@(private)
LIMITER_FRAMES :: 32

@(private)
Limiter :: struct {
	coming, waiting, going: [LIMITER_FRAMES][2]i32,
	fill:                   int,
	from, to:               i32, // the gain at both ends of `going`, of 1 << 16
	fits:                   i32, // the most that `waiting` can bear
}

@(private)
LIMIT :: 32_000 << FINE

@(private)
limiter_run :: proc "contextless" (l: ^Limiter, sums: [][2]i32, out: []Frame, volume: i64) {
	RISE :: (1 << 16) * LIMITER_FRAMES / (RATE / 4) // back to full within 250 ms
	HALF :: 1 << (15 + FINE)
	for sum, i in sums {
		going := l.going[l.fill]
		l.coming[l.fill] = {i32(i64(sum.x) * volume >> 16), i32(i64(sum.y) * volume >> 16)}
		l.fill += 1
		gain := i64(l.from + (l.to - l.from) * i32(l.fill) / LIMITER_FRAMES)
		out[i] = {i16((i64(going.x) * gain + HALF) >> (16 + FINE)), i16((i64(going.y) * gain + HALF) >> (16 + FINE))}
		if l.fill < LIMITER_FRAMES {
			continue
		}
		l.fill = 0
		peak := i32(1)
		for frame in l.coming {
			peak = max(peak, abs(frame.x), abs(frame.y))
		}
		fits := i32(min(i64(LIMIT) << 16 / i64(peak), 1 << 16))
		l.from, l.to = l.to, min(l.fits, fits, l.to + RISE)
		l.going, l.waiting, l.fits = l.waiting, l.coming, fits
	}
}