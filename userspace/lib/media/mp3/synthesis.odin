package mp3

import "base:intrinsics"

/*
From frequencies to samples. Each of the 32 subbands has 18 lines, or three times 6, which an inverse MDCT turns into 36
samples that overlap with those before. Then a filter with 512 taps makes 32 samples of one from each subband. All of it is
done for four subbands or four moments at once.
*/

@(private)
Lane :: #simd[4]f32

@(private)
g_windows: [4][36]Lane // for each kind of block. Short ones only have the first 12
@(private)
g_turns_36: [2][9][2]f32 // cosine and sine
@(private)
g_turns_12: [2][3][2]f32
@(private)
g_turns_9: [3][3][2]f32
@(private)
g_secants: [32]Lane // those for a transform of 2n are from n on
@(private)
g_taps: [16][8]Lane

// Forgets what is left of the sound before.
@(private)
sound_forget :: proc "contextless" (d: ^Decoder) {
	d.main_count, d.wave_at = 0, 0
	intrinsics.mem_zero(&d.overlap, size_of(d.overlap))
	intrinsics.mem_zero(&d.waves, size_of(d.waves))
}

@(private)
granule_synthesize :: proc "contextless" (d: ^Decoder, channel: int, g: ^Granule, at: int) {
	lines := &d.lines[channel]
	if g.block == .Short {
		windows_mix(lines, g)
	}
	long := (4 if d.bands == BANDS_8000 else 2) if g.mixed else 0 // subbands that are long whatever the rest is
	seams := long - 1 if g.block == .Short else 31
	used := (g.used + 17) / 18
	for band in 1 ..= min(seams, used) {
		if band == 32 {
			break
		}
		below, above := lines[18 * band - 8:][:8], lines[18 * band:][:8]
		for turn, i in g_aliases {
			b, a := below[7 - i], above[i]
			below[7 - i], above[i] = b * turn[0] + a * turn[1], a * turn[0] - b * turn[1]
		}
	}
	used = min(used + 1, 32)

	moments := &d.moments
	for four in 0 ..< 8 {
		overlap := &d.overlap[channel][four]
		out: [18]Lane = ---
		if 4 * four >= used { // silent, but for the end of what was before
			out = overlap^
			overlap^ = {}
		} else {
			x: [18]Lane = ---
			for &lane, i in x {
				l := lines[72 * four + i:][:55]
				lane = {l[0], l[18], l[36], l[54]}
			}
			if before := overlap^; four == 0 && long == 2 && g.block != .Long {
				rest, rest_overlap := out, before
				transform(&x, .Long, overlap, &out)
				transform(&x, g.block, &rest_overlap, &rest)
				lower :: #simd[4]u32{max(u32), max(u32), 0, 0}
				for i in 0 ..< 18 {
					out[i] = intrinsics.simd_select(lower, out[i], rest[i])
					overlap[i] = intrinsics.simd_select(lower, overlap[i], rest_overlap[i])
				}
			} else {
				transform(&x, .Long if four == 0 && long == 4 else g.block, overlap, &out)
			}
		}
		for lane, i in out { // every other moment of every other subband is upside down
			sign := Lane{1, -1, 1, -1} if i % 2 != 0 else Lane{1, 1, 1, 1}
			intrinsics.unaligned_store((^Lane)(&moments[i][4 * four]), lane * sign)
		}
	}
	filter(d, channel, moments, at)
}

// The lines of the three windows of a short block lie one after the other in each band. The transform wants them in turns.
@(private)
windows_mix :: proc "contextless" (lines: ^[LINES]f32, g: ^Granule) {
	before := lines^
	line, used := 0, 0
	for width in g.widths[:g.long_bands] {
		line += int(width)
	}
	for band := g.long_bands; band + 2 < g.band_count; band += 3 {
		width := int(g.widths[band])
		for i in 0 ..< width {
			for window in 0 ..< 3 {
				lines[line + 3 * i + window] = before[line + width * window + i]
			}
		}
		if g.used > line { // they are in another order now
			used = line + 3 * width
		}
		line += 3 * width
	}
	g.used = max(g.used, used)
}

// a + bi turned by an angle, clockwise
@(private)
turn :: #force_inline proc "contextless" (a, b: Lane, by: [2]f32) -> (Lane, Lane) {
	c, s := Lane(by[0]), Lane(by[1])
	return a * c + b * s, b * c - a * s
}

@(private)
Complex :: [2]Lane

// The Fourier transform of three numbers.
@(private)
fourier_3 :: #force_inline proc "contextless" (a, b, c: Complex) -> (Complex, Complex, Complex) {
	SINE :: 0.86602540378443864676
	sum, difference := b + c, b - c
	middle := Complex{a[0] - sum[0] * Lane(0.5), a[1] - sum[1] * Lane(0.5)}
	side := Complex{difference[1] * Lane(SINE), -difference[0] * Lane(SINE)}
	return a + sum, middle + side, middle - side
}

/*
The cosine transform of type IV of 2n lines, y[k] = sum of x[m] cos(pi/8n (2k+1)(2m+1)), out of a Fourier transform of n
complex numbers: x[2j] + i x[2n-1-2j], turned by pi(4j+1)/8n before it and pi p/2n behind it, gives y[2p] - i y[2n-1-2p].
This follows from cos(pi/2 (2k+1) - a) = (-1)^k sin(a), with k = 2p. An inverse MDCT is that with its halves turned over.
*/
@(private)
cosines_18 :: proc "contextless" (x: ^[18]Lane) -> (y: [18]Lane) {
	z, s: [9]Complex = ---, ---
	#unroll for j in 0 ..< 9 {
		z[j][0], z[j][1] = turn(x[2 * j], x[17 - 2 * j], g_turns_36[0][j])
	}
	#unroll for v in 0 ..< 3 {
		a, b, c := fourier_3(z[v], z[v + 3], z[v + 6])
		s[3 * v] = a
		s[3 * v + 1][0], s[3 * v + 1][1] = turn(b[0], b[1], g_turns_9[v][1])
		s[3 * v + 2][0], s[3 * v + 2][1] = turn(c[0], c[1], g_turns_9[v][2])
	}
	#unroll for p in 0 ..< 3 {
		z[p], z[p + 3], z[p + 6] = fourier_3(s[p], s[p + 3], s[p + 6])
	}
	#unroll for p in 0 ..< 9 {
		a, b := turn(z[p][0], z[p][1], g_turns_36[1][p])
		y[2 * p], y[17 - 2 * p] = a, -b
	}
	return
}

@(private)
cosines_6 :: #force_inline proc "contextless" (x: [6]Lane) -> (y: [6]Lane) {
	z: [3]Complex = ---
	#unroll for j in 0 ..< 3 {
		z[j][0], z[j][1] = turn(x[2 * j], x[5 - 2 * j], g_turns_12[0][j])
	}
	z[0], z[1], z[2] = fourier_3(z[0], z[1], z[2])
	#unroll for p in 0 ..< 3 {
		a, b := turn(z[p][0], z[p][1], g_turns_12[1][p])
		y[2 * p], y[5 - 2 * p] = a, -b
	}
	return
}

@(private)
transform :: proc "contextless" (x: ^[18]Lane, block: Block, overlap, out: ^[18]Lane) {
	window := &g_windows[block]
	if block != .Short {
		y := cosines_18(x)
		#unroll for i in 0 ..< 9 {
			out[i] = y[i + 9] * window[i] + overlap[i]
			out[i + 9] = overlap[i + 9] - y[17 - i] * window[i + 9]
			overlap[i] = -y[8 - i] * window[i + 18]
			overlap[i + 9] = -y[i] * window[i + 27]
		}
		return
	}
	all: [36]Lane
	for w in 0 ..< 3 {
		y := cosines_6({x[w], x[w + 3], x[w + 6], x[w + 9], x[w + 12], x[w + 15]})
		to := all[6 * w + 6:][:12]
		#unroll for i in 0 ..< 3 {
			to[i] += y[i + 3] * window[i]
			to[i + 3] -= y[5 - i] * window[i + 3]
			to[i + 6] -= y[2 - i] * window[i + 6]
			to[i + 9] -= y[i] * window[i + 9]
		}
	}
	for i in 0 ..< 18 {
		out[i] = all[i] + overlap[i]
		overlap[i] = all[i + 18]
	}
}

/*
The cosine transform of type II, y[n] = sum of x[k] cos(pi/2N n(2k+1)), by halves: the even ones are that of x[k] + x[N-1-k].
With g[k] = (x[k] - x[N-1-k]) / 2cos(pi/2N (2k+1)), the odd ones are the sums of two neighbours of the transform of g, as
2 cos(a) cos((2n+1)a) = cos(2na) + cos((2n+2)a).
*/
@(private)
cosines :: #force_inline proc "contextless" (x: ^[$N]Lane) {
	when N > 1 {
		HALF :: N / 2
		even, odd: [HALF]Lane = ---, ---
		#unroll for k in 0 ..< HALF {
			a, b := x[k], x[N - 1 - k]
			even[k], odd[k] = a + b, (a - b) * g_secants[HALF + k]
		}
		cosines(&even)
		cosines(&odd)
		when HALF > 1 {
			#unroll for n in 0 ..< HALF - 1 {
				x[2 * n], x[2 * n + 1] = even[n], odd[n] + odd[n + 1]
			}
		}
		x[N - 2], x[N - 1] = even[HALF - 1], odd[HALF - 1]
	}
}

/*
The filter: 64 numbers v[i] = sum of s[k] cos(pi/64 (16+i)(2k+1)) for each moment, of which 32 are different, and 32 samples
from the last 16 times these, by turns from their lower and upper halves.
*/
@(private)
filter :: proc "contextless" (d: ^Decoder, channel: int, moments: ^[20][32]f32, at: int) {
	waves := &d.waves[channel]
	samples := d.samples[channel * FRAME_SAMPLES + at:][:LINES]
	wave_at := d.wave_at[channel]
	for first := 0; first < 18; first += 4 {
		x: [32]Lane = ---
		for &lane, k in x {
			lane = {moments[first][k], moments[first + 1][k], moments[first + 2][k], moments[first + 3][k]}
		}
		cosines(&x)
		y := (^[32][4]f32)(&x)
		for t in 0 ..< min(4, 18 - first) {
			wave_at = (wave_at + 15) % 16
			v := (^[64]f32)(&waves[wave_at])
			for j in 0 ..< 16 {
				v[j], v[48 + j] = y[16 + j][t], -y[j][t]
			}
			v[16] = 0
			for j in 1 ..< 32 {
				v[16 + j] = -y[32 - j][t]
			}
			sums: [8]Lane
			for i in 0 ..< 16 {
				from := (^[8]Lane)(&waves[(wave_at + i) % 16][i % 2 * 8])
				taps := &g_taps[i]
				#unroll for n in 0 ..< 8 {
					sums[n] += from[n] * taps[n]
				}
			}
			to := samples[32 * (first + t):][:32]
			for sum, n in sums {
				LOWEST :: Lane(-(1 << (DEPTH - 1)))
				HIGHEST :: Lane(1 << (DEPTH - 1) - 1)
				near := intrinsics.simd_clamp(sum, LOWEST, HIGHEST)
				near += intrinsics.simd_select(intrinsics.simd_lanes_lt(near, Lane(0)), Lane(-0.5), Lane(0.5))
				whole := transmute([4]i32)cast(#simd[4]i32)near
				#unroll for i in 0 ..< 4 {
					to[4 * n + i] = i64(whole[i])
				}
			}
		}
	}
	d.wave_at[channel] = wave_at
}