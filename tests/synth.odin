package tests

import "core:math"
import "core:testing"
import "lib:ini"
import "lib:synth"

@(private = "file")
g_synth: synth.Synth
@(private = "file")
POINTS :: 16384
@(private = "file")
g_frames: [POINTS]synth.Frame

// How loud each frequency is, by a Fourier transform with a window that leaves 90 dB between a tone and what is far from it.
@(private = "file")
spectrum_of :: proc(frames: []synth.Frame) -> []f64 {
	p := make([]complex128, POINTS, context.temp_allocator)
	for frame, i in frames[:POINTS] {
		t := math.TAU * f64(i) / POINTS
		window := 0.355768 - 0.487396 * math.cos(t) + 0.144232 * math.cos(2 * t) - 0.012604 * math.cos(3 * t) // Nuttall's
		at := 0
		for bit in uint(0) ..< 14 {
			at |= (i >> bit & 1) << (13 - bit)
		}
		p[at] = complex(f64(frame.x) * window, 0)
	}
	for half := 1; half < POINTS; half *= 2 {
		for k in 0 ..< half {
			sine, cosine := math.sincos(-math.PI * f64(k) / f64(half))
			turn := complex(cosine, sine)
			for a := k; a < POINTS; a += 2 * half {
				b := p[a + half] * turn
				p[a], p[a + half] = p[a] + b, p[a] - b
			}
		}
	}
	loud := make([]f64, POINTS / 2, context.temp_allocator)
	for &l, i in loud {
		l = abs(p[i])
	}
	return loud
}

// Each wave sounds at the pitch of its key, and all else in it is a harmonic of that: what does not fit below half of the
// rate is left out and does not come back as another note.
@(test)
synth_waves :: proc(t: ^testing.T) {
	for wave in synth.Wave.Sine ..= synth.Wave.Pulse {
		for key in ([?]f32{45, 69, 82.5, 100}) {
			patch := synth.patch_default()
			patch.values[.Wave_A], patch.values[.Width], patch.values[.Sustain] = i32(wave), 30, 100
			synth.open(&g_synth)
			synth.note_start(&g_synth, &patch, key)
			synth.run(&g_synth, g_frames[:4800])
			synth.run(&g_synth, g_frames[:])
			loud := spectrum_of(g_frames[:])
			pitch := 440 * math.pow(2, (f64(key) - 69) / 12) * POINTS / synth.RATE
			top, other := 0, 0.0
			for l, i in loud {
				top = i if l > loud[top] else top
				if harmonic := math.round(f64(i) / pitch); abs(f64(i) - harmonic * pitch) > 5 && i > 8 {
					other = max(other, l)
				}
			}
			testing.expectf(t, abs(f64(top) - pitch) <= 1, "%v at %v sounds at %v and not at %v", wave, key, top, pitch)
			testing.expectf(t, other < loud[top] / 1000, "%v at %v has something at %.1f dB", wave, key, 20 * math.log10(other / loud[top]))
		}
	}
}

// Any settings and any notes at any time leave the sum within its bounds, and once all have ended there is silence.
@(test)
synth_any_patch :: proc(t: ^testing.T) {
	dice := Dice{}
	patches: [6]synth.Patch
	samples: [300]i16
	for &sample in samples {
		sample = i16(roll(&dice, 65536) - 32768)
	}
	for _ in 0 ..< 12 {
		synth.open(&g_synth)
		for &patch in patches {
			for param in synth.Param {
				info := synth.param_info(param)
				patch.values[param] = info.low + i32(roll(&dice, int(info.high - info.low) + 1))
			}
			patch.values[.Release] = min(patch.values[.Release], 300)
		}
		recording := synth.Sample{samples[:], 1 + roll(&dice, 100_000), 60, roll(&dice, 200), roll(&dice, 301)}
		for _ in 0 ..< 60 {
			sample := &recording if roll(&dice, 3) == 0 else nil
			note := synth.note_start(&g_synth, &patches[roll(&dice, len(patches))], f32(roll(&dice, 128)), 1, sample)
			if roll(&dice, 2) == 0 {
				synth.note_end(&g_synth, note)
			}
			part := g_frames[:1 + roll(&dice, 500)]
			synth.run(&g_synth, part)
			for frame in part {
				testing.expect(t, abs(int(frame.x)) <= 32_000 && abs(int(frame.y)) <= 32_000)
			}
		}
		synth.notes_end(&g_synth)
		for _ in 0 ..< 60 {
			synth.run(&g_synth, g_frames[:])
		}
		testing.expect(t, synth.is_silent(&g_synth))
		for frame in g_frames {
			testing.expect_value(t, frame, synth.Frame{})
		}
	}
}

@(test)
synth_patch_text :: proc(t: ^testing.T) {
	for number in 0 ..< synth.PRESETS {
		patch, again := synth.preset(number), synth.Patch{}
		text: [2048]u8
		w := ini.Writer{into = text[:]}
		testing.expect_value(t, synth.patch_write(&w, "instrument", &patch), ini.Error.None)
		r := ini.reader(string(text[:w.count]))
		for _, key, value in ini.next(&r) {
			testing.expect(t, synth.patch_read(&again, key, value))
		}
		testing.expect(t, patch == again)
	}
	patch := synth.patch_default()
	testing.expect(t, synth.patch_read(&patch, "cutoff", "99999999999") && patch.values[.Cutoff] == 18_000)
	testing.expect(t, !synth.patch_read(&patch, "wave_a", "wrong") && !synth.patch_read(&patch, "wrong", "1"))
}

// A note without sustain ends by itself, though its key is still down, and one with some goes on.
@(test)
synth_ends :: proc(t: ^testing.T) {
	s := new(synth.Synth)
	defer free(s)
	synth.open(s)
	drum := synth.preset(11)
	organ := synth.preset(8)
	short := synth.note_start(s, &drum, 60)
	long := synth.note_start(s, &organ, 60)
	frames: [4800]synth.Frame
	for _ in 0 ..< 20 { // two seconds
		synth.run(s, frames[:])
	}
	testing.expect(t, !synth.note_is_there(s, short) && synth.note_is_there(s, long))
}

// Parts of whole blocks are the same as all at once, also when a note begins and ends within a block.
@(test)
synth_parts :: proc(t: ^testing.T) {
	EVENTS :: [?]int{777, 10_007, 24_000} // a second note, its end, and the end of all
	whole := make([]synth.Frame, 24_000)
	defer delete(whole)
	parts := make([]synth.Frame, 24_000)
	defer delete(parts)
	s := new(synth.Synth)
	defer free(s)
	for frames, i in ([2][]synth.Frame{whole, parts}) {
		synth.open(s)
		pads := [2]synth.Patch{synth.preset(5), synth.preset(9)}
		synth.note_start(s, &pads[0], 48)
		second: synth.Note
		at := 0
		for event, number in EVENTS {
			for at < event {
				count := min(event - at, 512 - at % 512 if i == 1 else event)
				synth.run(s, frames[at:][:count])
				at += count
			}
			switch number {
			case 0: second = synth.note_start(s, &pads[1], 67)
			case 1: synth.note_end(s, second)
			}
		}
	}
	for frame, i in whole {
		if frame != parts[i] {
			testing.expectf(t, false, "frame %i is %v and %v", i, frame, parts[i])
			break
		}
	}
}
