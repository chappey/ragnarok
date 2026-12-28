#+vet !unused-procedures
package midi

import "lib:media/synth"

/*
What General MIDI wants for each program and drum, by the list in https://en.wikipedia.org/wiki/General_MIDI. Here they are
families, made from the patches of lib:media/synth, and only resemble what they stand for.
*/

Family :: enum u8 {
	Piano, Electric, Harpsichord, Bells, Vibraphone, Mallets, Organ, Reed_Organ,
	Guitar, Distorted, Bass, Synth_Bass, Strings, Plucked, Timpani, Choir, Hit,
	Brass, Reed, Flute, Square, Saw, Pad, Glitter, Sitar, Steel, Tom, Reverse, Noise,
}

// Of 8 programs each
@(private="file", rodata)
g_programs := [128]Family {
	.Piano, .Piano, .Piano, .Piano, .Electric, .Electric, .Harpsichord, .Harpsichord,
	.Bells, .Bells, .Bells, .Vibraphone, .Mallets, .Mallets, .Bells, .Plucked,
	.Organ, .Organ, .Organ, .Organ, .Reed_Organ, .Reed_Organ, .Reed_Organ, .Reed_Organ,
	.Guitar, .Guitar, .Guitar, .Guitar, .Plucked, .Distorted, .Distorted, .Guitar,
	.Bass, .Bass, .Bass, .Bass, .Bass, .Bass, .Synth_Bass, .Synth_Bass,
	.Strings, .Strings, .Strings, .Strings, .Strings, .Plucked, .Guitar, .Timpani,
	.Strings, .Strings, .Strings, .Strings, .Choir, .Choir, .Choir, .Hit,
	.Brass, .Brass, .Brass, .Brass, .Brass, .Brass, .Brass, .Brass,
	.Reed, .Reed, .Reed, .Reed, .Reed, .Reed, .Reed, .Reed,
	.Flute, .Flute, .Flute, .Flute, .Flute, .Flute, .Flute, .Flute,
	.Square, .Saw, .Flute, .Square, .Distorted, .Choir, .Saw, .Saw,
	.Pad, .Pad, .Pad, .Choir, .Pad, .Pad, .Choir, .Pad,
	.Glitter, .Pad, .Glitter, .Guitar, .Glitter, .Pad, .Glitter, .Pad,
	.Sitar, .Plucked, .Sitar, .Sitar, .Mallets, .Reed, .Strings, .Reed,
	.Bells, .Mallets, .Steel, .Mallets, .Tom, .Tom, .Tom, .Reverse,
	.Noise, .Noise, .Noise, .Noise, .Bells, .Noise, .Noise, .Noise,
}

@(private="file")
Setting :: struct {
	param: synth.Param,
	value: i32,
}

// A patch of lib:media/synth by its number there, and what is different
@(private="file")
Recipe :: struct {
	from:     u8,
	settings: []Setting,
}

@(private="file", rodata)
g_families := [Family]Recipe {
	.Piano       = {3, {{.Wave_A, 2}, {.Wave_B, 1}, {.Mix, 50}, {.Fine, 3}, {.Decay, 3500}, {.Release, 220}, {.Cutoff, 900}, {.Resonance, 0}, {.Sweep, 35}, {.Tone_Decay, 1200}, {.Echo, 0}}},
	.Electric    = {0, nil},
	.Harpsichord = {3, {{.Width, 12}, {.Decay, 1400}, {.Cutoff, 2500}, {.Resonance, 5}, {.Sweep, 30}, {.Echo, 0}}},
	.Bells       = {2, {{.Release, 900}, {.Echo, 0}, {.Room, 35}}},
	.Vibraphone  = {0, {{.Bend, 14}, {.Tune, 24}, {.Decay, 3500}, {.Release, 600}, {.Vibrato, 6}}},
	.Mallets     = {0, {{.Bend, 24}, {.Tune, 24}, {.Decay, 380}, {.Release, 250}, {.Tone_Decay, 120}, {.Tone_Sustain, 0}}},
	.Organ       = {8, nil},
	.Reed_Organ  = {8, {{.Wave_A, 3}, {.Wave_B, 3}, {.Mix, 45}, {.Tune, 0}, {.Fine, 8}, {.Width, 22}, {.Attack, 40}, {.Release, 90}, {.Volume, 58}}},
	.Guitar      = {3, {{.Decay, 1700}, {.Release, 180}, {.Cutoff, 700}, {.Sweep, 45}, {.Echo, 0}}},
	.Distorted   = {6, {{.Solo, 0}, {.Glide, 0}, {.Echo, 0}, {.Vibrato, 0}, {.Fine, 12}, {.Cutoff, 1500}, {.Sustain, 90}, {.Volume, 74}}},
	.Bass        = {4, {{.Solo, 0}, {.Octave, 0}, {.Room, 0}}},
	.Synth_Bass  = {5, {{.Solo, 0}, {.Glide, 0}, {.Octave, 0}, {.Echo, 0}, {.Resonance, 50}}},
	.Strings     = {7, nil},
	.Plucked     = {3, {{.Wave_A, 2}, {.Decay, 480}, {.Release, 200}, {.Cutoff, 900}, {.Resonance, 5}, {.Sweep, 40}, {.Echo, 0}}},
	.Timpani     = {11, {{.Octave, 0}, {.Drop, 5}, {.Drop_Time, 60}, {.Decay, 900}, {.Release, 700}, {.Room, 25}}},
	.Choir       = {1, {{.Attack, 120}, {.Release, 350}, {.Cutoff, 1100}, {.Sweep, 5}, {.Vibrato, 8}, {.Chorus, 70}}},
	.Hit         = {9, {{.Attack, 5}, {.Decay, 450}, {.Sustain, 0}, {.Tone_Attack, 5}}},
	.Brass       = {9, nil},
	.Reed        = {6, {{.Solo, 0}, {.Glide, 0}, {.Echo, 0}, {.Mix, 20}, {.Width, 25}, {.Fine, 0}, {.Attack, 30}, {.Release, 100}, {.Cutoff, 1300}, {.Vibrato, 8}, {.Room, 25}, {.Volume, 80}}},
	.Flute       = {10, nil},
	.Square      = {6, {{.Solo, 0}, {.Glide, 0}, {.Echo, 0}, {.Mix, 0}, {.Width, 50}, {.Volume, 92}}},
	.Saw         = {6, {{.Solo, 0}, {.Glide, 0}, {.Echo, 0}, {.Wave_A, 2}, {.Volume, 80}}},
	.Pad         = {1, {{.Release, 900}}},
	.Glitter     = {2, {{.Attack, 20}, {.Chorus, 40}}},
	.Sitar       = {3, {{.Width, 10}, {.Decay, 1300}, {.Resonance, 50}, {.Sweep, 50}, {.Echo, 0}}},
	.Steel       = {0, {{.Bend, 30}, {.Tune, 12}, {.Decay, 900}, {.Release, 400}, {.Tone_Decay, 300}}},
	.Tom         = {11, {{.Octave, 0}, {.Drop, 9}, {.Drop_Time, 80}, {.Decay, 380}, {.Release, 380}}},
	.Reverse     = {13, {{.Attack, 900}, {.Decay, 60}, {.Cutoff, 4000}}},
	.Noise       = {13, {{.Attack, 60}, {.Decay, 700}, {.Release, 400}, {.Filter, 1}, {.Cutoff, 2500}, {.Volume, 100}}},
}

@(private="file")
patch_make :: proc "contextless" (recipe: Recipe) -> synth.Patch {
	p := synth.preset(int(recipe.from))
	for s in recipe.settings {
		synth.param_set(&p, s.param, s.value)
	}
	return p
}

instrument :: proc "contextless" (program: u8) -> synth.Patch {
	return patch_make(g_families[g_programs[program & 127]])
}

Drum :: enum u8 {
	Bass, Snare, Stick, Clap, Tom, Closed_Hat, Open_Hat, Crash, Ride, Shaker, Cowbell, Hand, Wood, Whistle, Triangle,
}

g_drums: [Drum]synth.Patch

@(private="file", rodata)
g_drum_recipes := [Drum]Recipe {
	.Bass       = {11, nil},
	.Snare      = {12, nil},
	.Stick      = {12, {{.Mix, 30}, {.Decay, 45}, {.Release, 45}, {.Cutoff, 900}, {.Room, 10}, {.Volume, 75}}},
	.Clap       = {13, {{.Decay, 160}, {.Release, 160}, {.Filter, 2}, {.Cutoff, 1500}, {.Resonance, 30}, {.Room, 30}, {.Volume, 100}}},
	.Tom        = {11, {{.Octave, 0}, {.Drop, 9}, {.Drop_Time, 80}, {.Decay, 380}, {.Release, 380}, {.Volume, 92}}},
	.Closed_Hat = {13, {{.Pan, 20}}},
	.Open_Hat   = {13, {{.Decay, 500}, {.Release, 60}, {.Pan, 20}}},
	.Crash      = {13, {{.Decay, 1700}, {.Release, 1700}, {.Cutoff, 4500}, {.Resonance, 5}, {.Pan, -25}, {.Room, 20}, {.Volume, 78}}},
	.Ride       = {13, {{.Decay, 700}, {.Release, 700}, {.Cutoff, 8500}, {.Resonance, 35}, {.Pan, -30}, {.Volume, 60}}},
	.Shaker     = {13, {{.Attack, 8}, {.Decay, 70}, {.Release, 70}, {.Cutoff, 6000}, {.Pan, 35}, {.Volume, 65}}},
	.Cowbell    = {0, {{.Bend, 30}, {.Tune, 9}, {.Decay, 260}, {.Release, 260}, {.Tone_Decay, 200}, {.Pan, 25}, {.Volume, 70}}},
	.Hand       = {11, {{.Octave, 0}, {.Drop, 4}, {.Drop_Time, 30}, {.Decay, 200}, {.Release, 200}, {.Pan, -20}, {.Volume, 80}}},
	.Wood       = {0, {{.Bend, 10}, {.Tune, 19}, {.Decay, 70}, {.Release, 70}, {.Tone_Decay, 40}, {.Pan, 30}, {.Volume, 75}}},
	.Whistle    = {10, {{.Attack, 5}, {.Decay, 180}, {.Sustain, 0}, {.Vibrato, 40}, {.Volume, 55}}},
	.Triangle   = {2, {{.Decay, 900}, {.Release, 900}, {.Echo, 0}, {.Pan, 35}, {.Volume, 45}}},
}

@(private)
drums_make :: proc "contextless" () {
	for &p, drum in g_drums {
		p = patch_make(g_drum_recipes[drum])
	}
}

@(private)
Drum_Key :: struct {
	kind: Drum,
	key:  f32, // how high it is
}

// Those of General MIDI are 35 to 81. All others are a stick.
@(private)
drum_of :: proc "contextless" (key: u8) -> Drum_Key {
	@(static, rodata) KEYS := [?]Drum_Key {
		{.Bass, 58}, {.Bass, 61}, {.Stick, 72}, {.Snare, 58}, {.Clap, 60}, {.Snare, 62}, // from 35 on
		{.Tom, 41}, {.Closed_Hat, 60}, {.Tom, 44}, {.Closed_Hat, 57}, {.Tom, 47}, {.Open_Hat, 60}, // 41
		{.Tom, 50}, {.Tom, 53}, {.Crash, 60}, {.Tom, 57}, {.Ride, 60}, {.Crash, 55}, // 47
		{.Ride, 67}, {.Shaker, 67}, {.Crash, 67}, {.Cowbell, 79}, {.Crash, 62}, {.Shaker, 50}, // 53
		{.Ride, 62}, {.Hand, 67}, {.Hand, 62}, {.Hand, 63}, {.Hand, 60}, {.Hand, 55}, // 59
		{.Hand, 65}, {.Hand, 60}, {.Cowbell, 86}, {.Cowbell, 81}, {.Shaker, 62}, {.Shaker, 65}, // 65
		{.Whistle, 100}, {.Whistle, 98}, {.Shaker, 60}, {.Shaker, 55}, {.Wood, 91}, {.Wood, 84}, // 71
		{.Wood, 79}, {.Hand, 72}, {.Hand, 67}, {.Triangle, 100}, {.Triangle, 100}, // 77 to 81
	}
	#assert(len(KEYS) == 47)
	if key < 35 || int(key) - 35 >= len(KEYS) {
		return {.Stick, 72}
	}
	return KEYS[key - 35]
}

// A drum by its number in General MIDI, for whoever plays it without a file
Drum_Sound :: struct {
	patch: synth.Patch,
	key:   f32,
}

drum_sound :: proc "contextless" (number: u8) -> Drum_Sound {
	drum := drum_of(number)
	return {patch_make(g_drum_recipes[drum.kind]), drum.key}
}
