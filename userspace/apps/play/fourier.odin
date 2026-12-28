package play

import "lib:math"

// Which notes are in the sound, and how loud each is.

FFT_BITS   :: 11
FFT_SIZE   :: 1 << FFT_BITS // our choice: 43 ms
BANDS_MOST :: 96 // our choice
BAND_LOW   :: 40.0 // Hz, our choice, as is the next
BAND_HIGH  :: 16_000.0
BAND_DB    :: 72.0 // our choice: what is quieter is not shown

Fourier :: struct {
	points: [FFT_SIZE][2]f32, // left and right, as the two parts of a complex number
	turns:  [FFT_SIZE / 2][2]f32,
	window: [FFT_SIZE]f32, // that of Hann, so that a note does not smear over all others
	ready:  bool,
	edges:  [BANDS_MOST + 1]f32, // of the bands, in steps of the spectrum
	bands:  int, // that the edges are for
}

fourier_open :: proc "contextless" (f: ^Fourier, bands, rate: int) {
	if !f.ready {
		f.ready = true
		for &turn, i in f.turns {
			sine, cosine := math.sincos(-2 * math.PI * f64(i) / FFT_SIZE)
			turn = {f32(cosine), f32(sine)}
		}
		for &part, i in f.window {
			part = f32(0.5 - 0.5 * math.cos(2 * math.PI * f64(i) / FFT_SIZE))
		}
	}
	if bands != f.bands {
		f.bands = bands
		for &edge, i in f.edges[:bands + 1] { // each band is the same step to the ear
			edge = f32(BAND_LOW * math.pow(f64(BAND_HIGH / BAND_LOW), f64(i) / f64(bands)) * FFT_SIZE / f64(rate))
		}
	}
}

// The transform of `points` in place, by halves: Cooley and Tukey, radix 2.
fourier_run :: proc "contextless" (f: ^Fourier) {
	p := &f.points
	mirrored := 0
	for i in 0 ..< FFT_SIZE - 1 { // the order of the bits of each index is turned around
		if i < mirrored {
			p[i], p[mirrored] = p[mirrored], p[i]
		}
		bit := FFT_SIZE / 2
		for ; mirrored & bit != 0; bit /= 2 {
			mirrored -= bit
		}
		mirrored += bit
	}
	for half := 1; half < FFT_SIZE; half *= 2 {
		step := FFT_SIZE / (2 * half)
		for start := 0; start < FFT_SIZE; start += 2 * half {
			for i in 0 ..< half {
				turn := f.turns[i * step]
				a, b := p[start + i], p[start + i + half]
				b = {b[0] * turn[0] - b[1] * turn[1], b[0] * turn[1] + b[1] * turn[0]}
				p[start + i], p[start + i + half] = a + b, a - b
			}
		}
	}
}

// How loud each band is, from 0 to 1, after fourier_run. The samples were from -1 to 1.
bands_read :: proc "contextless" (f: ^Fourier, to: []f32) {
	power :: proc "contextless" (f: ^Fourier, i: int) -> f32 {
		// The two halves together have the sum of what is in left and in right.
		a, b := f.points[i], f.points[FFT_SIZE - i]
		return a[0] * a[0] + a[1] * a[1] + b[0] * b[0] + b[1] * b[1]
	}
	for &band, i in to[:min(len(to), f.bands)] {
		low, high := f.edges[i], f.edges[i + 1]
		first, end := clamp(int(math.ceil(low)), 1, FFT_SIZE / 2 - 1), clamp(int(math.ceil(high)), 1, FFT_SIZE / 2)
		loudest := f32(0)
		for step in first ..< end {
			loudest = max(loudest, power(f, step))
		}
		if first >= end { // narrower than a step, so it is between two
			middle := (low + high) / 2
			at := clamp(int(middle), 1, FFT_SIZE / 2 - 2)
			part := clamp(middle - f32(at), 0, 1)
			loudest = power(f, at) * (1 - part) + power(f, at + 1) * part
		}
		FULL :: FFT_SIZE * FFT_SIZE / 4 // a sine as loud as can be, on both sides
		band = 0
		if loudest > 0 {
			band = clamp(1 + 10 * f32(math.log10(f64(loudest) / FULL)) / BAND_DB, 0, 1)
		}
	}
}
