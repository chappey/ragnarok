#+vet !unused-procedures
package synth

import "lib:math"

/*
Frequency modulation as in the YM3812 of the AdLib and Sound Blaster cards: a voice is two sines, and one bends the
other. After https://moddingwiki.shikadi.net/wiki/OPL_chip, but not bit by bit: loudness is counted in decibels as in
the chip, while the time that an envelope takes is a formula of ours that is close to its table.
*/

FM_VOICES :: 18 // our choice, as some instruments take two. The chip had 9
@(private="file")
FM_STEPS  :: 1024 // of a turn
@(private="file")
SILENCE   :: 96 << 16 // decibels, 16.16

// How one of the two sounds, in the bits of the registers of the chip
Fm_Operator :: struct #packed {
	character, attack, sustain, wave, scale, level: u8,
}

Fm_Patch :: struct #packed {
	modulator: Fm_Operator,
	feedback:  u8, // and in its lowest bit whether both are heard
	carrier:   Fm_Operator,
}
#assert(size_of(Fm_Patch) == 13)

@(private="file")
Phase :: enum u8 {
	Off,
	Attack,
	Decay,
	Sustain,
	Release,
}

@(private="file")
Operator :: struct {
	at, step:                 u32, // of a turn, all 32 bits
	multiple:                 f32,
	wave:                     u8,
	holds:                    bool, // at its level until the key goes up
	phase:                    Phase,
	quiet:                    i32, // decibels below the loudest, from the envelope
	level:                    i32, // and from the instrument and the note
	attack, decay, release:   i32, // decibels in a sample. Of the attack: a share of what is left, of 1 << 16
	sustain:                  i32,
	own:                      f32, // the level that the instrument has, in decibels
	tremolo, vibrato, scales: bool,
	attack_rate, decay_rate:  u8,
	release_rate:             u8,
	key_scale:                u8,
}

@(private="file")
Fm_Voice :: struct {
	operators: [2]Operator, // the first one bends the second one
	feedback:  u32,
	last:      [2]i32,
	adds:      bool, // both are heard, and nothing is bent
	loud:      [2]i32, // left and right, of 256
}

Fm_Chip :: struct {
	voices: [FM_VOICES]Fm_Voice,
	slow:   u32, // the clock of tremolo and vibrato
	rest:   [2]i32, // the mean of what was heard, 24.8
}

@(private="file")
g_waves: [4][FM_STEPS]i32 // 4096 is 1
@(private="file")
g_decibels: [96 * 8]i32 // what is left at so many eighths of a decibel, of 1 << 16

// Before anything else. All voices are silent then.
fm_reset :: proc "contextless" (chip: ^Fm_Chip) {
	chip^ = {slow = chip.slow}
	if g_decibels[0] != 0 {
		return
	}
	for i in 0 ..< FM_STEPS {
		sine := i32(math.round(math.sin((f32(i) + 0.5) * (math.TAU / FM_STEPS)) * 4096))
		g_waves[0][i] = sine
		g_waves[1][i] = max(sine, 0)
		g_waves[2][i] = abs(sine)
		g_waves[3][i] = abs(sine) if i & 256 == 0 else 0
	}
	for &left, i in g_decibels {
		left = i32(math.round(math.pow(f32(10), -f32(i) / 8 / 20) * 65536))
	}
}

fm_set :: proc "contextless" (chip: ^Fm_Chip, voice: int, from: ^Fm_Patch) {
	v := &chip.voices[voice]
	v^ = {loud = v.loud}
	v.feedback = u32(from.feedback >> 1 & 7)
	v.adds = from.feedback & 1 != 0
	for source, i in ([2]Fm_Operator{from.modulator, from.carrier}) {
		o := &v.operators[i]
		multiple := source.character & 15
		o.multiple = f32(multiple) if multiple > 0 else 0.5
		if multiple == 11 || multiple == 13 {
			o.multiple -= 1
		} else if multiple == 14 {
			o.multiple = 15
		}
		o.tremolo = source.character & 0x80 != 0
		o.vibrato = source.character & 0x40 != 0
		o.holds = source.character & 0x20 != 0
		o.scales = source.character & 0x10 != 0
		o.attack_rate, o.decay_rate = source.attack >> 4, source.attack & 15
		o.release_rate = source.sustain & 15
		sustain := i32(source.sustain >> 4)
		o.sustain = (sustain * 3 if sustain < 15 else 93) << 16
		o.wave = source.wave & 3
		o.key_scale = source.scale >> 6
		o.own = f32(source.level & 63) * 0.75
		o.quiet = SILENCE
	}
}

fm_tune :: proc "contextless" (chip: ^Fm_Chip, voice: int, hertz: f32) {
	v := &chip.voices[voice]
	octave := math.log2(max(hertz, 20) / 48.5) // about the block of the chip
	for &o in v.operators {
		o.step = u32(f64(hertz * o.multiple) / RATE * (1 << 32))
		block := clamp(octave, 0, 7)
		faster := block * 2 if o.scales else block / 2
		o.attack = rate_attack(o.attack_rate, faster)
		o.decay = rate_fall(o.decay_rate, faster)
		o.release = rate_fall(o.release_rate, faster)
	}
}

// `loud` is from 0 to 1, `pan` from -1 to 1. What is not heard itself keeps its level, as that is the tone.
fm_loud :: proc "contextless" (chip: ^Fm_Chip, voice: int, loud, pan: f32) {
	v := &chip.voices[voice]
	softer := -20 * math.log10(max(loud, 0.0001)) // decibels
	for &o, i in v.operators {
		quiet := o.own
		if i == 1 || v.adds {
			quiet += softer
		}
		o.level = i32(min(quiet, 95) * 65536)
	}
	v.loud = {i32(min(1 - pan, 1) * 256), i32(min(1 + pan, 1) * 256)}
}

fm_key :: proc "contextless" (chip: ^Fm_Chip, voice: int, down: bool) {
	for &o in chip.voices[voice].operators {
		if down {
			o.phase, o.at = .Attack, 0
		} else if o.phase != .Off {
			o.phase = .Release
		}
	}
}

fm_is_silent :: proc "contextless" (chip: ^Fm_Chip, voice: int) -> bool {
	v := &chip.voices[voice]
	return v.operators[1].phase == .Off && (!v.adds || v.operators[0].phase == .Off)
}

// Each step of a rate is twice as fast. At 1 the fall through all 96 decibels takes about 40 seconds, and the attack
// is some 14 times faster.
@(private="file")
rate_fall :: proc "contextless" (rate: u8, faster: f32) -> i32 {
	if rate == 0 {
		return 0
	}
	return i32(96 * 65536 / (39.3 * RATE) * math.exp2(f32(rate) - 1 + faster / 4))
}

@(private="file")
rate_attack :: proc "contextless" (rate: u8, faster: f32) -> i32 {
	switch rate {
	case 0:  return 0
	case 15: return 1 << 16
	}
	return i32(min(4 * 65536 / (2.8 * RATE) * math.exp2(f32(rate) - 1 + faster / 4), 65536))
}

@(private="file")
envelope_run :: #force_inline proc "contextless" (o: ^Operator) {
	switch o.phase {
	case .Off:
	case .Attack:
		o.quiet -= i32(i64(o.quiet) * i64(o.attack) >> 16) + min(o.attack, 1)
		if o.quiet <= 1 << 12 {
			o.quiet, o.phase = 0, .Decay
		}
	case .Decay:
		o.quiet += o.decay
		if o.quiet >= o.sustain {
			o.phase = .Sustain if o.holds else .Release
		}
	case .Sustain:
	case .Release:
		o.quiet += o.release
		if o.quiet >= SILENCE {
			o.quiet, o.phase = SILENCE, .Off
		}
	}
}

@(private="file")
operator_run :: #force_inline proc "contextless" (o: ^Operator, bend: i32, tremolo: i32, vibrato: i64) -> i32 {
	envelope_run(o)
	step := o.step
	if o.vibrato {
		step += u32(i64(step) * vibrato >> 16)
	}
	o.at += step
	quiet := (o.quiet + o.level + (tremolo if o.tremolo else 0)) >> 13
	if quiet >= len(g_decibels) {
		return 0
	}
	#no_bounds_check {
		return g_waves[o.wave][(i32(o.at >> 22) + bend) & (FM_STEPS - 1)] * g_decibels[max(quiet, 0)] >> 16
	}
}

// Adds what all voices sound like.
fm_run :: proc "contextless" (chip: ^Fm_Chip, frames: []Frame) {
	// 3.7 times a second one decibel softer, 6.1 times a second 7 cents higher and lower
	chip.slow += u32(len(frames))
	seconds := f32(chip.slow % (RATE * 10)) / RATE
	tremolo := i32((1 + math.sin(seconds * 3.7 * math.TAU)) * 32768)
	vibrato := i64(math.sin(seconds * 6.1 * math.TAU) * 265)
	sums: [512][2]i32
	left := frames
	for len(left) > 0 {
		part := left[:min(len(left), len(sums))]
		for &sum in sums[:len(part)] {
			sum = 0
		}
		for &v, i in chip.voices {
			if fm_is_silent(chip, i) {
				continue
			}
			bender, heard := &v.operators[0], &v.operators[1]
			for &sum in sums[:len(part)] {
				// Its own last two samples bend the first one as well.
				own := (v.last[0] + v.last[1]) >> (10 - v.feedback) if v.feedback > 0 else 0
				first := operator_run(bender, own, tremolo, vibrato)
				v.last = {first, v.last[0]}
				sample := operator_run(heard, 0 if v.adds else first, tremolo, vibrato)
				if v.adds {
					sample += first
				}
				sum += {sample * v.loud.x >> 8, sample * v.loud.y >> 8}
			}
		}
		for &frame, i in part {
			// Half a sine is never below zero. As the capacitor behind the chip, let only changes through, above 4 Hz.
			chip.rest += (sums[i] * 256 - chip.rest) / 2048
			sums[i] -= chip.rest / 256
			frame += {i16(clamp(sums[i].x, -32000, 32000)), i16(clamp(sums[i].y, -32000, 32000))}
		}
		left = left[len(part):]
	}
}
