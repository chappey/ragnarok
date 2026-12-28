#+vet !unused-procedures
package synth

// Instruments that are there from the start. All are our own.

@(private="file")
Setting :: struct {
	param: Param,
	value: i32,
}

@(private="file")
Preset :: struct {
	name:     string,
	settings: []Setting, // what is not as in `patch_default`
}

@(private="file", rodata)
g_presets := [?]Preset {
	{"Electric piano", {
		{.Wave_A, 0}, {.Bend, 38}, {.Decay, 2600}, {.Sustain, 0}, {.Release, 260},
		{.Tone_Decay, 900}, {.Tone_Sustain, 15}, {.Chorus, 35}, {.Room, 18}, {.Volume, 82},
	}},
	{"Warm pad", {
		{.Wave_A, 2}, {.Wave_B, 2}, {.Mix, 50}, {.Fine, 9}, {.Attack, 450}, {.Decay, 1500}, {.Sustain, 80}, {.Release, 1400},
		{.Filter, 1}, {.Cutoff, 700}, {.Resonance, 12}, {.Sweep, 22}, {.Follow, 40}, {.Tone_Attack, 1200}, {.Tone_Decay, 3000}, {.Tone_Sustain, 50},
		{.Chorus, 60}, {.Room, 45}, {.Volume, 95},
	}},
	{"Glass bells", {
		{.Wave_A, 0}, {.Bend, 45}, {.Tune, 19}, {.Fine, 4}, {.Decay, 4500}, {.Sustain, 0}, {.Release, 2200},
		{.Tone_Decay, 2500}, {.Tone_Sustain, 5}, {.Echo, 25}, {.Room, 50}, {.Volume, 72},
	}},
	{"Pluck", {
		{.Wave_A, 3}, {.Wave_B, 2}, {.Mix, 40}, {.Width, 25}, {.Fine, 6}, {.Decay, 900}, {.Sustain, 0}, {.Release, 250},
		{.Filter, 1}, {.Cutoff, 350}, {.Resonance, 25}, {.Sweep, 62}, {.Follow, 60}, {.Tone_Decay, 260}, {.Tone_Sustain, 0},
		{.Echo, 30}, {.Room, 22}, {.Volume, 88},
	}},
	{"Round bass", {
		{.Wave_A, 2}, {.Wave_B, 1}, {.Mix, 45}, {.Octave, -1}, {.Decay, 700}, {.Sustain, 60}, {.Release, 90},
		{.Filter, 1}, {.Cutoff, 220}, {.Resonance, 20}, {.Sweep, 45}, {.Follow, 50}, {.Tone_Decay, 220}, {.Tone_Sustain, 20},
		{.Solo, 1}, {.Volume, 95},
	}},
	{"Acid", {
		{.Wave_A, 2}, {.Octave, -1}, {.Decay, 600}, {.Sustain, 55}, {.Release, 60},
		{.Filter, 1}, {.Cutoff, 260}, {.Resonance, 82}, {.Sweep, 60}, {.Follow, 30}, {.Tone_Decay, 280}, {.Tone_Sustain, 5},
		{.Solo, 1}, {.Glide, 60}, {.Echo, 22}, {.Volume, 88},
	}},
	{"Lead", {
		{.Wave_A, 3}, {.Wave_B, 2}, {.Mix, 50}, {.Width, 35}, {.Fine, 8}, {.Attack, 8}, {.Decay, 800}, {.Sustain, 75}, {.Release, 180},
		{.Filter, 1}, {.Cutoff, 1800}, {.Resonance, 20}, {.Sweep, 25}, {.Follow, 60}, {.Vibrato, 12},
		{.Solo, 1}, {.Glide, 45}, {.Echo, 32}, {.Room, 18}, {.Volume, 92},
	}},
	{"Strings", {
		{.Wave_A, 2}, {.Wave_B, 2}, {.Mix, 50}, {.Fine, -7}, {.Attack, 140}, {.Decay, 1000}, {.Sustain, 85}, {.Release, 450},
		{.Filter, 1}, {.Cutoff, 2600}, {.Resonance, 5}, {.Follow, 40}, {.Vibrato, 6}, {.Vibrato_Rate, 50},
		{.Chorus, 70}, {.Room, 40}, {.Volume, 76},
	}},
	{"Organ", {
		{.Wave_A, 0}, {.Wave_B, 3}, {.Mix, 28}, {.Tune, 12}, {.Attack, 4}, {.Sustain, 100}, {.Release, 40},
		{.Vibrato, 4}, {.Vibrato_Rate, 65}, {.Chorus, 80}, {.Room, 25}, {.Volume, 74},
	}},
	{"Brass", {
		{.Wave_A, 2}, {.Wave_B, 2}, {.Mix, 45}, {.Fine, 5}, {.Attack, 45}, {.Decay, 700}, {.Sustain, 80}, {.Release, 140},
		{.Filter, 1}, {.Cutoff, 600}, {.Resonance, 10}, {.Sweep, 40}, {.Follow, 50}, {.Tone_Attack, 90}, {.Tone_Decay, 900}, {.Tone_Sustain, 60},
		{.Vibrato, 5}, {.Chorus, 20}, {.Room, 25}, {.Volume, 84},
	}},
	{"Flute", {
		{.Wave_A, 1}, {.Wave_B, 4}, {.Mix, 9}, {.Attack, 70}, {.Decay, 500}, {.Sustain, 85}, {.Release, 160},
		{.Filter, 1}, {.Cutoff, 1500}, {.Follow, 100}, {.Vibrato, 14}, {.Vibrato_Rate, 50}, {.Room, 35}, {.Volume, 84},
	}},
	{"Bass drum", {
		{.Wave_A, 0}, {.Octave, -2}, {.Drop, 36}, {.Drop_Time, 90}, {.Decay, 420}, {.Sustain, 0}, {.Release, 420}, {.Volume, 100},
	}},
	{"Snare drum", {
		{.Wave_A, 1}, {.Wave_B, 4}, {.Mix, 72}, {.Drop, 12}, {.Drop_Time, 40}, {.Decay, 260}, {.Sustain, 0}, {.Release, 260},
		{.Filter, 3}, {.Cutoff, 180}, {.Room, 15}, {.Volume, 92},
	}},
	{"Hi-hat", {
		{.Wave_A, 4}, {.Decay, 90}, {.Sustain, 0}, {.Release, 90}, {.Filter, 3}, {.Cutoff, 7500}, {.Resonance, 20}, {.Volume, 80},
	}},
}

PRESETS :: len(g_presets)

preset :: proc "contextless" (number: int) -> (p: Patch) {
	p = patch_default()
	from := &g_presets[clamp(number, 0, PRESETS - 1)]
	patch_name_set(&p, from.name)
	for setting in from.settings {
		param_set(&p, setting.param, setting.value)
	}
	return
}
