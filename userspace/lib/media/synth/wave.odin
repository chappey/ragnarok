package synth

import "lib:math"

/*
Waves without the harmonics that a sound at RATE cannot have: those would come back as notes that nobody has played. Each
wave has a table for every third of an octave, with as many harmonics as fit below half of RATE at the highest pitch that the
table is for. A pulse is one saw minus another one that is behind it.
*/

@(private)
WAVE_BITS   :: 11
@(private)
WAVE_STEPS  :: 1 << WAVE_BITS // our choice
@(private)
HARMONICS   :: WAVE_STEPS / 2 - 1 // what a table can have at most
@(private)
WAVE_TABLES :: 31 // the last one is empty: no pitch above 19 kHz sounds
@(private)
WAVE_PEAK   :: 27_000 // a saw without its upper harmonics goes 18 % beyond that

@(private)
Table :: [WAVE_STEPS + 1]i16 // the last one is the first one again

@(private)
g_sine: Table
@(private)
g_saws: [WAVE_TABLES]Table
@(private)
g_triangles: [WAVE_TABLES]Table

@(private)
waves_make :: proc "contextless" () {
	if g_sine[1] != 0 {
		return
	}
	sines: [WAVE_STEPS / 2 + 1]i64 // half a turn, 2.30
	for &sine, i in sines {
		sine = i64(math.sin(f64(i) * math.TAU / WAVE_STEPS) * (1 << 30))
	}
	// From the highest pitch down, each table has the harmonics of the one above it and some more.
	saw, triangle: [WAVE_STEPS / 2 + 1]i64 // of these, half a turn is enough: the other half is the same, turned around
	done := 0
	for t := WAVE_TABLES - 1; t >= 0; t -= 1 {
		most := int(HARMONICS * math.exp2(-f64(t) / 3))
		for h in done + 1 ..= most {
			loud := i64(WAVE_PEAK * 2 / math.PI * 65536 / f64(h))
			loud_triangle := i64(WAVE_PEAK * 8 / (math.PI * math.PI) * 65536 / f64(h * h))
			if h & 2 != 0 {
				loud_triangle = -loud_triangle
			}
			at := 0
			for i in 0 ..= WAVE_STEPS / 2 {
				sine := -sines[at - WAVE_STEPS / 2] if at > WAVE_STEPS / 2 else sines[at]
				saw[i] += sine * loud >> 16
				if h & 1 != 0 {
					triangle[i] += sine * loud_triangle >> 16
				}
				at = (at + h) & (WAVE_STEPS - 1)
			}
		}
		done = max(done, most)
		table_fill(&g_saws[t], &saw)
		table_fill(&g_triangles[t], &triangle)
	}
	for &sine in sines {
		sine *= WAVE_PEAK
	}
	table_fill(&g_sine, &sines)
}

@(private="file")
table_fill :: proc "contextless" (table: ^Table, half: ^[WAVE_STEPS / 2 + 1]i64) {
	for i in 0 ..= WAVE_STEPS / 2 {
		value := i16((half[i] + 1 << 29) >> 30)
		table[i], table[WAVE_STEPS - i] = value, -value
	}
}

// The table for a pitch, given as what it adds to a phase of 32 bits with each sample.
@(private)
table_number :: proc "contextless" (step: u32) -> int {
	LOWEST :: f32(1 << 32) / (2 * HARMONICS) // up to here all harmonics fit
	return clamp(int(math.ceil(3 * log2_near(f32(step) / LOWEST) - 0.0001)), 0, WAVE_TABLES - 1)
}

// Between two steps in a straight line
@(private)
table_at :: #force_inline proc "contextless" (table: ^Table, at: u32) -> i32 {
	#no_bounds_check {
		i := at >> (32 - WAVE_BITS)
		a, b := i32(table[i]), i32(table[i + 1])
		return a + (b - a) * i32(at >> (32 - WAVE_BITS - 14) & 0x3FFF) >> 14
	}
}

// -- What each block needs for each voice, so it is quick and not exact --

// 2 to the x. Taylor's series around the nearest whole number
@(private)
exp2_near :: proc "contextless" (x: f32) -> f32 {
	near_x := clamp(x, -120, 120)
	whole := i32(near_x + 0.5 if x >= 0 else near_x - 0.5)
	t := (near_x - f32(whole)) * 0.6931472
	near := 1 + t * (1 + t * (1.0 / 2 + t * (1.0 / 6 + t * (1.0 / 24 + t * (1.0 / 120 + t * (1.0 / 720))))))
	return near * transmute(f32)u32((whole + 127) << 23)
}

// By the series of the inverse hyperbolic tangent
@(private)
log2_near :: proc "contextless" (x: f32) -> f32 {
	TWICE :: 2.8853900 // 2 / ln 2
	bits := transmute(u32)max(x, 1e-30)
	m := transmute(f32)(bits & 0x7FFFFF | 0x3F800000)
	z := (m - 1.4142135) / (m + 1.4142135)
	return f32(i32(bits >> 23) - 127) + 0.5 + z * (TWICE + z * z * (TWICE / 3 + z * z * (TWICE / 5)))
}

// The tangent of what is below 1.35, which is as much as a filter needs, to 1 in 70
@(private)
tan_near :: proc "contextless" (x: f32) -> f32 {
	return x * (15 - x * x) / (15 - 6 * x * x)
}