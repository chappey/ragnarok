package gift

import "lib:ipc"
import "lib:math"

/*
What the music is played on. A voice goes through one turn of a wave again and again, with a dull and a bright form of it
mixed by how bright the voice is at the time. Loops over samples have whole numbers only, and all that changes slowly is
worked out for each BLOCK. Behind them comes a hall: four delays that feed each other.
*/

BLOCK       :: 64 // frames
VOICES_MOST :: 72
WAVE_STEP   :: 2048 // of a turn

Wave :: enum u8 {
	Sine,
	Choir,
	Flute,
	Saw,
	Horn,
	Pluck,
}

Instrument :: enum u8 {
	Choir,
	Whistle,
	Strings,
	Chug, // short strings
	Lyre,
	Bell,
	Bass,
	Horn,
	Taiko,
	Drum,
	Jingle,
	Riser,
	Boom,
	Tick,
}

Sound :: struct {
	wave:    Wave,
	attack, decay, sustain, release: f32, // seconds, seconds, a share, seconds
	bright_from, bright_to, bright_time: f32,
	apart:   f32, // semitones between its two waves
	vibrato: f32, // semitones
	loud:    f32,
	hall:    f32,
	noise:   f32, // a share of it
}

@(private="file", rodata)
g_sounds := #partial [Instrument]Sound {
	.Choir   = {.Choir, 0.45, 1, 0.85, 0.9, 0.2, 0.75, 1.2, 0.13, 0.16, 0.20, 0.55, 0.03},
	.Whistle = {.Flute, 0.09, 0.4, 0.8, 0.25, 0.7, 0.35, 0.5, 0.02, 0.22, 0.34, 0.5, 0.10},
	.Strings = {.Saw, 0.22, 1, 0.8, 0.5, 0.15, 0.55, 0.9, 0.12, 0.10, 0.17, 0.4, 0},
	.Chug    = {.Saw, 0.008, 0.16, 0.25, 0.10, 0.95, 0.25, 0.14, 0.09, 0, 0.23, 0.25, 0.02},
	.Lyre    = {.Pluck, 0.003, 1.5, 0, 0.5, 1, 0.05, 0.35, 0.03, 0, 0.42, 0.45, 0},
	.Bass    = {.Saw, 0.02, 0.8, 0.7, 0.2, 0.5, 0.18, 0.4, 0.06, 0, 0.36, 0.08, 0},
	.Horn    = {.Horn, 0.07, 0.6, 0.85, 0.35, 0.1, 0.95, 0.35, 0.07, 0.09, 0.30, 0.45, 0},
	.Bell    = {.Sine, 0.002, 1, 0, 0.5, 0, 0, 1, 0, 0, 0.30, 0.6, 0},
}

@(private="file")
Voice :: struct {
	at, step:      [2]u32, // of a turn, all 32 bits
	wave:          [2]^[WAVE_STEP]i16, // dull and bright
	loud:          [2]i32, // left and right, of 1 << 12
	hall:          i32,
	amp, amp_to:   f32, // of the envelope
	bright:        i32, // of 256
	noise:         i32,
	low, band:     i32, // of the filter behind the noise
	sound:         Sound,
	kind:          Instrument,
	age, long:     f32, // seconds
	fall:          f32, // for what falls in pitch
	base:          f32, // steps for one semitone more or less are worked out from it
	alive:         bool,
}

@(private="file")
g_voices: [VOICES_MOST]Voice
@(private="file")
g_waves: [Wave][2][WAVE_STEP]i16
@(private="file")
g_noise: u32 = 0x1234567
g_wind: f32 // how loud the wind is, from 0 to 1
@(private="file")
g_wind_now: f32
@(private="file")
g_wind_low, g_wind_band: [2]i32
@(private="file")
g_seconds: f32

@(private="file")
HALL :: [4]int{2473, 3109, 3767, 4481} // frames, our choice: no two have a common part
@(private="file")
g_hall: [4][4481]i32
@(private="file")
g_hall_at: [4]int
@(private="file")
g_hall_dull: [4]i32

synth_open :: proc "contextless" () {
	add :: proc "contextless" (to: []f32, harmonic: int, loud: f32) {
		for &x, i in to {
			x += loud * math.sin(math.TAU * f32((i * harmonic) % WAVE_STEP) / WAVE_STEP + f32(harmonic) * 0.7)
		}
	}
	for wave in Wave {
		for bright in 0 ..= 1 {
			@(static) sum: [WAVE_STEP]f32
			sum = {}
			most := 14 if bright == 1 else 5
			for h in 1 ..= most {
				n := f32(h)
				loud: f32
				switch wave {
				case .Sine:  loud = 1 if h == 1 else 0
				case .Choir:
					// Two humps, as the mouth makes them
					a, b := (n - 2.2) / 1.5, (n - 6.5) / 1.8
					loud = 1 / n * 0.7 + math.exp(-a * a) * 0.5 + (math.exp(-b * b) * 0.22 if bright == 1 else 0)
				case .Flute: 
					FLUTE := [5]f32{1, 0.36, 0.16, 0.05, 0.03}
					loud = (FLUTE[h - 1] if h <= 5 else 0) * (1 if h == 1 || bright == 1 else 0.35)
				case .Saw:   loud = 1 / n if bright == 1 else 1 / (n * n)
				case .Horn:  loud = (1 / math.pow(n, f32(0.75)) * (1 if h < 9 else 0.5)) if bright == 1 else 1 / math.pow(n, f32(1.9))
				case .Pluck: loud = (abs(math.sin(n * 0.62)) / math.pow(n, f32(0.7))) if bright == 1 else 1 / math.pow(n, f32(2.4))
				}
				if loud > 0 {
					add(sum[:], h, loud)
				}
			}
			peak: f32
			for x in sum {
				peak = max(peak, abs(x))
			}
			for x, i in sum {
				g_waves[wave][bright][i] = i16(x / peak * 30000)
			}
		}
	}
}

// Nothing sounds any more.
synth_hush :: proc "contextless" () {
	for &v in g_voices {
		v.alive = false
	}
	g_hall, g_hall_dull = {}, {}
	g_wind_now = 0
}

@(private="file")
voice_new :: proc "contextless" () -> ^Voice {
	best := &g_voices[0]
	for &v in g_voices {
		if !v.alive {
			return &v
		}
		if v.amp * f32(max(v.loud.x, v.loud.y)) < best.amp * f32(max(best.loud.x, best.loud.y)) {
			best = &v
		}
	}
	return best
}

// `note` counts semitones, and 69 is A at 440 Hz. `pan` is from -1 to 1.
synth_play :: proc "contextless" (kind: Instrument, note, seconds, loud, pan: f32) {
	if kind == .Bell {
		// A bell has overtones of its own, and the high ones end first.
		TONES :: [5][3]f32{{0, 1, 2.6}, {12.0, 0.45, 1.7}, {19.05, 0.22, 1.1}, {24.7, 0.20, 0.7}, {29.3, 0.10, 0.35}}
		for tone in TONES {
			if note + tone[0] < 118 {
				v := voice_begin(kind, note + tone[0], seconds, loud * tone[1], pan)
				v.sound.decay = tone[2] * math.exp2((72 - note) / 30)
			}
		}
		return
	}
	voice_begin(kind, note, seconds, loud, pan)
}

@(private="file")
voice_begin :: proc "contextless" (kind: Instrument, note, seconds, loud, pan: f32) -> ^Voice {
	v := voice_new()
	v^ = {kind = kind, sound = g_sounds[kind], long = seconds, alive = true, base = note}
	s := &v.sound
	#partial switch kind {
	case .Taiko:  s^ = {wave = .Sine, attack = 0.002, decay = 0.55, loud = 0.95, hall = 0.35, noise = 0.10}; v.fall = 14
	case .Drum:   s^ = {wave = .Sine, attack = 0.001, decay = 0.17, loud = 0.42, hall = 0.25, noise = 0.35}; v.fall = 9
	case .Boom:   s^ = {wave = .Sine, attack = 0.004, decay = 2.6, loud = 1.1, hall = 0.8, noise = 0.12}; v.fall = 20
	case .Jingle: s^ = {wave = .Sine, attack = 0.001, decay = 0.09, loud = 0.10, hall = 0.2, noise = 1}
	case .Tick:   s^ = {wave = .Pluck, attack = 0.001, decay = 0.03, loud = 0.10, hall = 0.3, noise = 0.6}
	case .Riser:  s^ = {wave = .Sine, attack = seconds, decay = 0.1, sustain = 1, release = 0.12, loud = 0.20, hall = 0.4, noise = 1}
	}
	for &wave, i in v.wave {
		wave = &g_waves[s.wave][i]
	}
	level := loud * s.loud * 4096
	v.loud = {i32(level * math.sqrt((1 - pan) * 0.5) * 1.3), i32(level * math.sqrt((1 + pan) * 0.5) * 1.3)}
	v.hall = i32(s.hall * 256)
	v.noise = i32(s.noise * 256)
	v.at[1] = 1 << 30
	return v
}

@(private="file")
sine_quick :: #force_inline proc "contextless" (turns: f32) -> f32 { // for what wavers
	return f32(g_waves[.Sine][0][i32(turns * WAVE_STEP) & (WAVE_STEP - 1)]) / 30000
}

// What changes slowly, once for each BLOCK
@(private="file")
voice_step :: proc "contextless" (v: ^Voice) {
	SECONDS :: f32(BLOCK) / ipc.AUDIO_RATE
	s := &v.sound
	v.amp = v.amp_to
	v.age += SECONDS
	t := v.age
	target: f32
	switch {
	case t < s.attack: target = t / s.attack
	case s.sustain <= 0: target = v.amp * (1 - SECONDS * 4.6 / s.decay) if v.amp > 0 && t > s.attack + SECONDS else 1
	case: target = s.sustain + (1 - s.sustain) * max(1 - (t - s.attack) / s.decay, 0)
	}
	if t > v.long && s.sustain > 0 {
		target = min(target, v.amp - SECONDS / max(s.release, 0.01) * max(s.sustain, 0.3))
	}
	v.amp_to = max(target, 0)
	if t > s.attack + SECONDS && v.amp_to < 0.0004 && v.amp < 0.0004 {
		v.alive = false
	}
	v.bright = i32((s.bright_from + (s.bright_to - s.bright_from) * min(t / max(s.bright_time, 0.001), 1)) * 256)
	note := v.base
	if v.fall > 0 {
		note += v.fall * math.exp(-t * 28)
	}
	if s.vibrato > 0 {
		note += s.vibrato * sine_quick(t * 5.3 + v.base * 0.37) * min(t * 1.4, 1)
	}
	hertz := 440 * math.exp2((note - 69) / 12)
	STEP :: f32(1 << 32) / ipc.AUDIO_RATE
	v.step[0] = u32(hertz * (1 - s.apart * 0.0289) * STEP)
	v.step[1] = u32(hertz * (1 + s.apart * 0.0289) * STEP)
}

@(private="file")
voice_run :: proc "contextless" (v: ^Voice, sums, hall: ^[BLOCK][2]i32) {
	voice_step(v)
	amp, amp_by := i32(v.amp * 65536), i32((v.amp_to - v.amp) * 65536) / BLOCK
	at0, at1, step0, step1 := v.at[0], v.at[1], v.step[0], v.step[1]
	dull, bright, mix := v.wave[0], v.wave[1], v.bright
	left, right, wet := v.loud.x, v.loud.y, v.hall
	two := v.sound.apart > 0
	noise, seed := v.noise, g_noise
	low, band := v.low, v.band
	cut := i32(2600) // of 4096: how high the noise is
	#partial switch v.kind {
	case .Taiko, .Boom: cut = 260
	case .Drum:         cut = 1100
	case .Jingle:       cut = 3900
	case .Riser:        cut = i32(300 + 3000 * v.amp * v.amp)
	}
	only_noise := v.kind == .Jingle || v.kind == .Riser
	#no_bounds_check for i in 0 ..< BLOCK {
		x: i32
		if !only_noise {
			j := at0 >> 21
			a := i32(dull[j])
			x = a + (i32(bright[j]) - a) * mix >> 8
			at0 += step0
			if two {
				k := at1 >> 21
				b := i32(dull[k])
				x = (x + b + (i32(bright[k]) - b) * mix >> 8) >> 1
				at1 += step1
			}
		}
		if noise > 0 {
			seed ~= seed << 13
			seed ~= seed >> 17
			seed ~= seed << 5
			raw := i32(seed) >> 17
			high := raw - low - band >> 1
			band += high * cut >> 12
			low += band * cut >> 12
			band = clamp(band, -60000, 60000)
			low = clamp(low, -60000, 60000)
			n := high if v.kind == .Jingle else band if v.kind == .Riser else low
			x += (n - x) * noise >> 8
		}
		y := x * (amp >> 4) >> 12
		amp += amp_by
		l, r := y * left >> 12, y * right >> 12
		sums[i] += {l, r}
		hall[i] += {l * wet >> 8, r * wet >> 8}
	}
	g_noise = seed
	v.at = {at0, at1}
	v.low, v.band = low, band
}

@(private="file")
wind_run :: proc "contextless" (sums, hall: ^[BLOCK][2]i32) {
	g_wind_now += (g_wind - g_wind_now) * 0.004
	if g_wind_now < 0.002 {
		return
	}
	for side in 0 ..< 2 {
		t := g_seconds + f32(side) * 7.7
		gust := 0.55 + 0.25 * sine_quick(t * 0.09) + 0.2 * sine_quick(t * 0.23 + 0.3)
		cut := i32(60 + 330 * gust * g_wind_now + 30 * sine_quick(t * 0.61))
		loud := i32(g_wind_now * gust * 1150)
		seed, low, band := g_noise + u32(side) * 77, g_wind_low[side], g_wind_band[side]
		for i in 0 ..< BLOCK {
			seed ~= seed << 13
			seed ~= seed >> 17
			seed ~= seed << 5
			raw := i32(seed) >> 17
			high := raw - low - band >> 3 // it rings, and so whistles
			band += high * cut >> 12
			low += band * cut >> 12
			y := band * loud >> 12
			sums[i][side] += y
			hall[i][side] += y >> 2
		}
		g_noise = seed if seed != 0 else 1
		g_wind_low[side], g_wind_band[side] = low, band
	}
}

// Adds the next frames of all that sounds. There have to be BLOCK of them.
synth_run :: proc "contextless" (frames: []ipc.Frame) {
	sums, wet: [BLOCK][2]i32
	g_seconds += f32(BLOCK) / ipc.AUDIO_RATE
	for &v in g_voices {
		if v.alive {
			voice_run(&v, &sums, &wet)
		}
	}
	wind_run(&sums, &wet)
	lengths := HALL
	#no_bounds_check for i in 0 ..< BLOCK {
		// Jot's network: what comes out of all four goes back into each but with their sum taken away, so nothing is lost
		// but what is meant to be. https://ccrma.stanford.edu/~jos/pasp/Householder_Feedback_Matrix.html
		out: [4]i32
		for j in 0 ..< 4 {
			g_hall_dull[j] += (g_hall[j][g_hall_at[j]] - g_hall_dull[j]) * 5 >> 3
			out[j] = g_hall_dull[j]
		}
		sum := (out[0] + out[1] + out[2] + out[3]) >> 1
		into := [4]i32{wet[i].x, wet[i].y, wet[i].x, wet[i].y}
		for j in 0 ..< 4 {
			g_hall[j][g_hall_at[j]] = clamp(into[j] + (out[j] - sum) * 223 >> 8, -1 << 20, 1 << 20)
			g_hall_at[j] += 1
			if g_hall_at[j] == lengths[j] {
				g_hall_at[j] = 0
			}
		}
		l := limit(sums[i].x + (out[0] - out[2] >> 1 + out[1] >> 2) >> 1)
		r := limit(sums[i].y + (out[1] - out[3] >> 1 + out[0] >> 2) >> 1)
		frames[i] = {i16(l), i16(r)}
	}
}

// What is too loud gets closer to the limit, but never there.
@(private="file")
limit :: #force_inline proc "contextless" (x: i32) -> i32 {
	KNEE :: 18000
	REST :: 32000 - KNEE
	if x > KNEE {
		over := i64(x - KNEE)
		return KNEE + i32(over * REST / (over + REST))
	} else if x < -KNEE {
		over := i64(-KNEE - x)
		return -KNEE - i32(over * REST / (over + REST))
	}
	return x
}
