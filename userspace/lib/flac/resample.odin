#+vet !unused-procedures
package flac

/*
Two channels of 24 bits at 48 kHz, from samples of any rate, depth and number of channels. Each new sample
is a sum of those around its place, weighed by a sine that dies away. All weights are worked out before, one
row for each place between two samples that can occur: at 44.1 kHz those are 160. At 48 kHz there is one row,
and in it one weight that is not 0, so what goes in comes out as it was.
*/

RATE_OUT  :: 48_000
DEPTH_OUT :: 24

@(private)
CROSSINGS :: 32 // our choice: times that the sine crosses 0 at each side
@(private)
TAPS_MOST :: 512 // our choice: samples in a sum. Above 384 kHz the sine is cut short
@(private)
WEIGHTS_MOST :: 1 << 16 // our choice: a rate that needs more rows gets the nearest of those that fit
@(private)
WEIGHT_ONE :: 1 << 22

Resampler :: struct {
	rate:       int,
	taps, rows: int,
	ahead:      int, // samples that are still needed for the next sum
	part:       int, // where that is between two samples, in 1/RATE_OUT
	at:         int, // the newest sample
	kept:       [2][2 * TAPS_MOST]i32, // the last ones, twice, so that they always lie in a row
	weights:    [WEIGHTS_MOST]i32,
}

// Starts anew, for sound of that rate, which is above 0.
resample_begin :: proc "contextless" (r: ^Resampler, rate: int) {
	if rate != r.rate {
		r.rate = rate
		weights_make(r)
	}
	r.kept = {}
	r.at, r.part, r.ahead = 0, 0, r.taps / 2 + 1
}

// How many samples of silence have to follow the last one, to get all that depends on it.
resample_rest :: proc "contextless" (r: ^Resampler) -> int {
	return r.taps / 2
}

// Goes on until one of the two is used up.
resample :: proc "contextless" (r: ^Resampler, from, to: [][2]i32) -> (used, made: int) {
	for made < len(to) {
		if r.ahead > 0 {
			if used == len(from) {
				break
			}
			r.at = (r.at + 1) % r.taps
			for channel in 0 ..< 2 {
				r.kept[channel][r.at] = from[used][channel]
				r.kept[channel][r.at + r.taps] = from[used][channel]
			}
			used += 1
			r.ahead -= 1
			continue
		}
		row := (r.part * r.rows + RATE_OUT / 2) / RATE_OUT
		if RATE_OUT % r.rows == 0 {
			row = r.part / (RATE_OUT / r.rows)
		}
		weights := r.weights[min(row, r.rows - 1) * r.taps:][:r.taps]
		left, right := r.kept[0][r.at + 1:][:r.taps], r.kept[1][r.at + 1:][:r.taps]
		sum := [2]i64{WEIGHT_ONE / 2, WEIGHT_ONE / 2}
		for weight, i in weights {
			sum[0] += i64(weight) * i64(left[i])
			sum[1] += i64(weight) * i64(right[i])
		}
		HALF :: 1 << (DEPTH_OUT - 1)
		for channel in 0 ..< 2 {
			to[made][channel] = i32(clamp(sum[channel] >> 22, -HALF, HALF - 1))
		}
		made += 1
		r.part += r.rate
		r.ahead = r.part / RATE_OUT
		r.part %= RATE_OUT
	}
	return
}

@(private)
ONE :: i64(1) << 30
@(private)
PI :: i64(3373259426) // times 2^30

// sin(pi * a / b) times 2^30, by the first terms of its series.
@(private)
sine :: proc "contextless" (a, b: i64) -> i64 {
	x := a % (2 * b)
	x += 2 * b if x < 0 else 0
	negative := x >= b
	x -= b if negative else 0
	x = min(x, b - x) // up to a quarter of a turn
	angle := x * PI / b
	square := angle * angle >> 30
	term, sum := angle, angle
	for k in ([?]i64{2, 4, 6, 8, 10, 12}) {
		term = -(term * square >> 30) / (k * (k + 1))
		sum += term
	}
	return -sum if negative else sum
}

/*
The weight of a sample `t` away is sin(pi t s) / (pi t s), where `s` is below 1 if the new rate is the lower
one, so that nothing stays that is too high for it. A window of four cosines, that of Blackman and Harris,
lets it end without a step.
*/
@(private)
weights_make :: proc "contextless" (r: ^Resampler) {
	rate := i64(r.rate)
	slow := max(rate, RATE_OUT)
	half := min(int((CROSSINGS * slow + RATE_OUT - 1) / RATE_OUT), TAPS_MOST / 2)
	a, b := r.rate, RATE_OUT
	for b != 0 { // their greatest common divisor
		a, b = b, a % b
	}
	r.taps = 2 * half
	r.rows = min(RATE_OUT / a, WEIGHTS_MOST / r.taps)
	for row in 0 ..< r.rows {
		weights := r.weights[row * r.taps:][:r.taps]
		exact: [TAPS_MOST]i64
		sum := i64(0)
		for &weight, i in exact[:r.taps] {
			t := i64(i - half + 1) * i64(r.rows) - i64(row) // times `rows`
			weight = ONE
			if t != 0 {
				a, b := t * RATE_OUT, i64(r.rows) * slow
				weight = sine(a, b) << 32 / (PI * a / b << 2)
			}
			w := i64(half * r.rows)
			window := 35875 * ONE + 48829 * sine(2 * t + w, 2 * w) + 14128 * sine(4 * t + w, 2 * w) + 1168 * sine(6 * t + w, 2 * w)
			weight = weight * (window / 100_000) >> 30
			sum += weight
		}
		// All together are 1, so that what does not change stays as it is.
		rest := i64(WEIGHT_ONE)
		for weight, i in exact[:r.taps] {
			weights[i] = i32(weight * WEIGHT_ONE / sum)
			rest -= i64(weights[i])
		}
		weights[half - 1 if row * 2 <= r.rows else half] += i32(rest)
	}
}

@(private)
Side :: enum u8 {
	None, // the lowest notes: small speakers cannot play them, and they would drown the rest
	Left,
	Right,
	Both,
	Left_Back,
	Right_Back,
}

// What goes where. RFC 9639, 9.1.3, and the same order in WAVE files
@(private, rodata)
g_sides := [CHANNELS_MOST][CHANNELS_MOST]Side {
	{0 = .Both},
	{0 = .Left, 1 = .Right},
	{0 = .Left, 1 = .Right, 2 = .Both},
	{0 = .Left, 1 = .Right, 2 = .Left_Back, 3 = .Right_Back},
	{0 = .Left, 1 = .Right, 2 = .Both, 3 = .Left_Back, 4 = .Right_Back},
	{0 = .Left, 1 = .Right, 2 = .Both, 4 = .Left_Back, 5 = .Right_Back},
	{0 = .Left, 1 = .Right, 2 = .Both, 4 = .Both, 5 = .Left_Back, 6 = .Right_Back},
	{0 = .Left, 1 = .Right, 2 = .Both, 4 = .Left_Back, 5 = .Right_Back, 6 = .Left_Back, 7 = .Right_Back},
}

// Mixes channels of `stride` samples each, that lie one after another, from the sample `at` on. All but the
// two in front count for 0.71 of their size, our choice, and the whole is made smaller so that it always fits.
stereo :: proc "contextless" (samples: []i64, stride, at, channels, depth: int, to: [][2]i32) {
	gains: [CHANNELS_MOST][2]i64
	whole: [2]i64
	for side, channel in g_sides[channels - 1][:channels] {
		gain := i64(256) if side == .Left || side == .Right else 181
		gains[channel] = {
			gain if side == .Left || side == .Both || side == .Left_Back else 0,
			gain if side == .Right || side == .Both || side == .Right_Back else 0,
		}
		whole += gains[channel]
	}
	up, down := uint(max(DEPTH_OUT - depth, 0)), uint(max(depth - DEPTH_OUT, 0))
	for &frame, i in to {
		sum: [2]i64
		for channel in 0 ..< channels {
			sample := samples[channel * stride + at + i]
			sum += {sample * gains[channel][0], sample * gains[channel][1]}
		}
		frame = {i32(sum[0] / whole[0] << up >> down), i32(sum[1] / whole[1] << up >> down)}
	}
}
