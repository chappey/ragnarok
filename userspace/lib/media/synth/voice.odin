package synth

/*
One note of an instrument: two waves, or a sample in the place of the first, then a filter, then its loudness. What changes
slowly is worked out once for each block and drawn in straight lines through it, so that nothing jumps. The loops over samples
have only whole numbers, which are several times as fast in QEMU without hardware help.
*/

// A recording, or one period of something, that is played faster and slower. One channel.
Sample :: struct {
	frames:               []i16,
	rate:                 int, // of a second, when played at `key`
	key:                  f32,
	loop_start, loop_end: int, // it goes back from the end to the start. The end is 0 if it does not
}

@(private)
BLOCK :: 64 // frames at most, 1.3 ms
@(private)
FINE  :: 4 // bits that a sample has here below those of 16-bit samples
@(private)
GAIN  :: 16 // bits of a loudness behind the point

@(private)
Stage :: enum u8 {
	Off,
	Attack,
	Decay, // to what it is held at
	Release,
	Cut, // another note needs the voice, or replaces this one
}

@(private)
Envelope :: struct {
	stage: Stage,
	value: f32, // 0 to 1
}

@(private)
Voice :: struct {
	number:   Note, // 0: free
	patch:    ^Patch,
	sample:   ^Sample, // nil: none
	key:      f32, // 69 is the A of 440 Hz
	slid:     f32, // where it is while it glides to `key`
	fallen:   f32, // what is left of the drop, 1 to 0
	loud:     f32,
	level:    Envelope,
	tone:     Envelope,
	at:       [2]u32, // of a turn, of both waves
	bent_at:  u32,
	sample_at: u64, // 32.32
	noise:    u32,
	slow:     u32, // of a turn of the vibrato
	gains:    [2]i64, // left and right, at the end of the last block
	coefficients: [3]i64, // of the filter
	first, second: i64, // what the filter remembers
	begun:    bool, // the coefficients are from a block before
}

@(private="file")
QUIET :: 0.0005 // 66 dB below the loudest

// How far an envelope is after n frames, with so many milliseconds until it is within 1 % of where it goes.
@(private)
envelope_run :: proc "contextless" (e: ^Envelope, n: f32, attack, decay, sustain, release: i32) {
	toward :: proc "contextless" (value, goal, n: f32, ms: i32) -> f32 {
		k := n * 4.6 / (f32(ms) * (RATE / 1000))
		return goal + (value - goal) / (1 + k * (1 + k * 0.5)) // about e to the -k, and never beyond the goal
	}
	switch e.stage {
	case .Off:
	case .Attack:
		e.value += n / (f32(attack) * (RATE / 1000))
		if e.value >= 1 {
			e.value, e.stage = 1, .Decay
		}
	case .Decay:
		e.value = toward(e.value, f32(sustain) / 100, n, decay)
		if sustain == 0 && e.value < QUIET { // a drum, or a string that nobody lets go
			e.value, e.stage = 0, .Off
		}
	case .Release:
		e.value = toward(e.value, 0, n, release)
		if e.value < QUIET {
			e.value, e.stage = 0, .Off
		}
	case .Cut:
		e.value -= n / (RATE / 250)
		if e.value <= 0 {
			e.value, e.stage = 0, .Off
		}
	}
}

@(private)
step_of :: proc "contextless" (key: f32) -> u32 {
	hertz := 440 * exp2_near((key - 69) / 12)
	return u32(min(hertz, RATE * 0.45) * (f32(1 << 32) / RATE))
}

// The next frames of a voice, before its loudness, and what that is at the end of them.
@(private)
voice_run :: proc "contextless" (v: ^Voice, out: []i32, pitch: f32) -> (gains: [2]i64) {
	p, n := &v.patch.values, f32(len(out))
	envelope_run(&v.level, n, p[.Attack], p[.Decay], p[.Sustain], p[.Release])
	envelope_run(&v.tone, n, p[.Tone_Attack], p[.Tone_Decay], p[.Tone_Sustain], p[.Release])

	if v.slid != v.key {
		glide := f32(p[.Glide])
		off := v.key - v.slid
		steps := n * 12 / max(glide * (RATE / 1000), 1) // an octave takes `glide`
		v.slid = v.key if abs(off) <= steps else v.slid + (steps if off > 0 else -steps)
	}
	key := v.slid + pitch + f32(p[.Octave]) * 12
	if v.fallen > 0 {
		k := n * 4.6 / (f32(max(p[.Drop_Time], 1)) * (RATE / 1000))
		v.fallen = v.fallen / (1 + k * (1 + k * 0.5)) if v.fallen > 0.001 else 0
		key += v.fallen * f32(p[.Drop])
	}
	if p[.Vibrato] != 0 {
		key += f32(table_at(&g_sine, v.slow)) * f32(p[.Vibrato]) / (WAVE_PEAK * 100)
		v.slow += u32(f32(p[.Vibrato_Rate]) * n * (f32(1 << 32) / (RATE * 10)))
	}

	step := step_of(key)
	step_b := step_of(key + f32(p[.Tune]) + f32(p[.Fine]) / 100)
	mix := p[.Mix]
	switch {
	case v.sample != nil: sample_run(v, out, key)
	case p[.Bend] > 0 && Wave(p[.Wave_A]) == .Sine: bent_run(v, out, step, step_b, p[.Bend])
	case mix < 100: wave_run(v, 0, out, step, Wave(p[.Wave_A]), p[.Width])
	case: v.at[0] += step * u32(len(out))
	}
	if mix > 0 {
		second: [BLOCK]i32
		wave_run(v, 1, second[:len(out)], step_b, Wave(p[.Wave_B]), p[.Width])
		a, b := (100 - mix) * 655, mix * 655
		#no_bounds_check for &frame, i in out {
			frame = i32((i64(frame) * i64(a) + i64(second[i]) * i64(b)) >> 16)
		}
	} else {
		v.at[1] += step_b * u32(len(out))
	}
	if filter := Filter(p[.Filter]); filter != .Off {
		filter_run(v, out, filter, key)
	}

	volume := f32(p[.Volume]) / 100
	loud := v.level.value * v.loud * volume * volume * (1 << GAIN)
	pan := f32(p[.Pan]) / 100
	return {i64(loud * min(1 - pan, 1)), i64(loud * min(1 + pan, 1))}
}

@(private="file")
wave_run :: proc "contextless" (v: ^Voice, which: int, out: []i32, step: u32, wave: Wave, width: i32) {
	at := v.at[which]
	switch wave {
	case .Sine, .Triangle, .Saw:
		table := &g_sine
		if wave != .Sine {
			number := table_number(step)
			table = &g_saws[number] if wave == .Saw else &g_triangles[number]
		}
		for &frame in out {
			frame = table_at(table, at) << FINE
			at += step
		}
	case .Pulse:
		table := &g_saws[table_number(step)]
		behind := u32(width) * ((1 << 32 - 1) / 100)
		for &frame in out {
			frame = (table_at(table, at) - table_at(table, at + behind)) << (FINE - 1)
			at += step
		}
	case .Noise: // George Marsaglia, Xorshift RNGs, 2003: one of 32 bits
		noise := v.noise
		for &frame in out {
			noise ~= noise << 13
			noise ~= noise >> 17
			noise ~= noise << 5
			frame = i32(noise) >> (17 - FINE)
		}
		v.noise = noise
		at += step * u32(len(out))
	}
	v.at[which] = at
}

/*
A sine that another one bends, as in the FM chip. Its sidebands are as far apart as the pitch of the other one. How loud the
nth of them is with a bend of r radians is the Bessel function of the first kind Jn(r), which is below 1/1000 from about
n = 3 + 1.5 r on. So the bend is made smaller where those before that would not fit below half of RATE.
*/
@(private="file")
bent_run :: proc "contextless" (v: ^Voice, out: []i32, step, step_b: u32, bend: i32) {
	RADIANS :: 8 // our choice
	amount := f32(bend) / 100
	fits := (f32(1 << 31 - 1 - i64(step)) / f32(max(step_b, 1)) - 3) / 1.5
	radians := clamp(amount * amount * RADIANS * v.tone.value, 0, max(fits, 0))
	turns := i64(radians * (f32(1 << 32) / 6.2831853 / WAVE_PEAK) * 256)
	at, bent_at := v.at[0], v.bent_at
	for &frame in out {
		bent := i64(table_at(&g_sine, bent_at)) * turns >> 8
		frame = table_at(&g_sine, at + u32(bent)) << FINE
		at += step
		bent_at += step_b
	}
	v.at[0], v.bent_at = at, bent_at
}

// Through four of its points, by the curve of Catmull and Rom
@(private="file")
sample_run :: proc "contextless" (v: ^Voice, out: []i32, key: f32) {
	s := v.sample
	count := len(s.frames)
	loops := s.loop_end > s.loop_start && s.loop_start >= 0 && s.loop_end <= count
	end := u64(s.loop_end if loops else count)
	step := u64(f64(f32(s.rate) / RATE * exp2_near((key - s.key) / 12)) * (1 << 32))
	step = min(step, 256 << 32) // no pitch is that high
	point :: #force_inline proc "contextless" (s: ^Sample, at: int, loops: bool) -> i32 {
		at := at
		if loops && at >= s.loop_end {
			at = s.loop_start + (at - s.loop_end) % (s.loop_end - s.loop_start)
		}
		return i32(s.frames[at]) if at >= 0 && at < len(s.frames) else 0
	}
	for &frame in out {
		if v.sample_at >> 32 >= end {
			if !loops {
				frame = 0
				v.level = {}
				continue
			}
			over := v.sample_at - end << 32
			v.sample_at = u64(s.loop_start) << 32 + over % (u64(s.loop_end - s.loop_start) << 32)
		}
		i, t := int(v.sample_at >> 32), i64(u32(v.sample_at) >> 17)
		a, b, c, d := i64(point(s, i - 1, loops)), i64(point(s, i, loops)), i64(point(s, i + 1, loops)), i64(point(s, i + 2, loops))
		curve := (3 * (b - c) + d - a) * t >> 15
		curve = (curve + 2 * a - 5 * b + 4 * c - d) * t >> 15
		curve = (curve + c - a) * t >> 15
		frame = i32(2 * b + curve) << (FINE - 1)
		v.sample_at += step
	}
}

/*
A filter with 12 dB an octave and resonance: the analog one of two integrators in a loop, where each is the area below straight
lines from sample to sample (the trapezoidal rule), and the loop is solved, so that it stays stable at any setting. With g the
tangent of half the angle that the cutoff takes in a sample, and k what the resonance leaves of the damping:

  band = (first + g * (in - second)) / (1 + g * (g + k))    low = second + g * band    high = in - k * band - low
*/
@(private="file")
filter_run :: proc "contextless" (v: ^Voice, out: []i32, filter: Filter, key: f32) {
	POINT :: 26
	p := &v.patch.values
	octaves := f32(p[.Sweep]) * v.tone.value * 0.06 + f32(p[.Follow]) * (key - 60) / 1200
	hertz := clamp(f32(p[.Cutoff]) * exp2_near(octaves), 20, 20_000)
	g := tan_near(hertz * (3.1415927 / RATE))
	resonance := f32(p[.Resonance]) / 100
	k := 2 - 1.94 * resonance
	a := 1 / (1 + g * (g + k))
	goal := [3]i64{i64(a * (1 << POINT)), i64(g * a * (1 << POINT)), i64(g * (1 << POINT))}
	now := v.coefficients
	if !v.begun {
		now, v.begun = goal, true
	}
	change := (goal - now) / i64(len(out))
	damping := i64(k * (1 << POINT))
	softer := i64((1 - 0.6 * resonance) * (1 << 16)) // or it would be much louder at its cutoff
	first, second := v.first, v.second
	for &frame in out {
		now += change
		x := i64(frame) * softer >> 16
		band := (now[0] * first + now[1] * (x - second)) >> POINT
		low := second + now[2] * band >> POINT
		first, second = 2 * band - first, 2 * low - second
		#partial switch filter {
		case .Low:  frame = i32(low)
		case .Band: frame = i32(band)
		case .High: frame = i32(x - damping * band >> POINT - low)
		}
	}
	v.coefficients = goal
	v.first, v.second = clamp(first, -1 << 28, 1 << 28), clamp(second, -1 << 28, 1 << 28)
}

// Adds a voice to what is heard, and to what goes to each effect. The loudness goes in a straight line to `gains`.
@(private)
voice_mix :: proc "contextless" (v: ^Voice, frames: []i32, gains: [2]i64, sums: ^[BLOCK][2]i32, sends: ^[Send][BLOCK]i32) {
	n := i64(len(frames))
	now, change := v.gains * 256, (gains - v.gains) * 256 / n
	for frame, i in frames {
		now += change
		#no_bounds_check {
			sums[i] += {i32(i64(frame) * now.x >> (GAIN + 8)), i32(i64(frame) * now.y >> (GAIN + 8))}
		}
	}
	shares := [Send]i32{.Chorus = v.patch.values[.Chorus], .Echo = v.patch.values[.Echo], .Room = v.patch.values[.Room]}
	for share, send in shares {
		if share <= 0 {
			continue
		}
		into := &sends[send]
		// Of what is louder, so that a sound at one side is not softer there
		from, to := max(v.gains.x, v.gains.y) * i64(share) * 256 / 100, max(gains.x, gains.y) * i64(share) * 256 / 100
		now, change := from, (to - from) / n
		for frame, i in frames {
			now += change
			#no_bounds_check into[i] += i32(i64(frame) * now >> (GAIN + 8))
		}
	}
	v.gains = gains
}