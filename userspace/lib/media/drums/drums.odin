#+vet !unused-procedures
/*
A drum machine: 8 drums on a grid of 16 or 32 steps, four patterns of them, and a chain that says which comes when. It runs on
the clock of whoever plays it, and each step begins at its frame. Services 95

  drums.odin what a beat is, when its steps are, and playing them
  text.odin  reading and writing it as text
  song.odin  a beat as a song of the tracker
*/
// [doc:services/95#95]
package drums

import "lib:media/midi"
import "lib:media/synth"

// Our choices
DRUMS       :: 8
STEPS_MOST  :: 32 // four are a beat
PATTERNS    :: 4
CHAIN_MOST  :: 16
SWING_LEAST :: 50 // percent of two steps that the first one takes: even
SWING_MOST  :: 75
LEVEL_MOST  :: 100

Hit :: enum u8 {
	None,
	Plain,
	Loud,
}

Pattern :: struct {
	steps: int, // 16 or 32
	hits:  [DRUMS][STEPS_MOST]Hit,
}

Beat :: struct {
	patterns:    [PATTERNS]Pattern,
	chain:       [CHAIN_MOST]u8, // patterns, from 0
	chain_count: int, // at least 1
	swing:       int,
	levels:      [DRUMS]int,
	muted:       bit_set[0 ..< DRUMS; u8],
}

Drum :: struct {
	name: string,
	key:  string, // in a file
	midi: u8, // its number in General MIDI
}

@(rodata)
g_drums := [DRUMS]Drum {
	{"Bass drum", "bass", 36}, {"Snare drum", "snare", 38}, {"Clap", "clap", 39}, {"Closed hat", "closed", 42},
	{"Open hat", "open", 46}, {"Low tom", "tom", 45}, {"Cowbell", "cowbell", 56}, {"Crash", "crash", 49},
}

CLOSED_HAT :: 3 // ends the open one, as it is the same cymbal
OPEN_HAT   :: 4

// One that is there from the start, so that there is something to hear
start :: proc "contextless" (b: ^Beat) {
	b^ = {chain_count = 1, swing = SWING_LEAST}
	for &p in b.patterns {
		p.steps = 16
	}
	for &level in b.levels {
		level = 80
	}
	LINES := [?]struct {drum: int, steps: string} {
		{0, "X..x..x...x....."}, {1, "....X.......X..x"}, {3, "x.x.x.x.x.x.x.x."}, {4, "..............x."},
	}
	for line in LINES {
		steps_read(&b.patterns[0], line.drum, line.steps)
	}
}

is_empty :: proc "contextless" (p: ^Pattern) -> bool {
	return p.hits == {}
}

// -- Time --

// Frames from the start of a pattern, or of the chain, to one of its steps. `beat` is the frames of a beat.
step_frame :: proc "contextless" (b: ^Beat, step, beat: int) -> int {
	return step / 2 * beat / 2 + step % 2 * beat * b.swing / 200
}

chain_steps :: proc "contextless" (b: ^Beat) -> (steps: int) {
	for number in b.chain[:b.chain_count] {
		steps += b.patterns[number].steps
	}
	return
}

// How long the chain is, in frames
chain_frames :: proc "contextless" (b: ^Beat, beat: int) -> int {
	return step_frame(b, chain_steps(b), beat)
}

Place :: struct {
	link: int, // of the chain
	step: int, // of its pattern
	since, left: int, // frames since that step began, and until the next one does
}

// What is played at that frame of the chain, which begins anew behind its end
place_at :: proc "contextless" (b: ^Beat, frame, beat: int) -> (at: Place) {
	all := chain_frames(b, beat)
	in_chain := frame %% all
	step := in_chain * 2 / beat * 2
	for step > 0 && step_frame(b, step, beat) > in_chain {
		step -= 1
	}
	for step_frame(b, step + 1, beat) <= in_chain {
		step += 1
	}
	at.since, at.left = in_chain - step_frame(b, step, beat), step_frame(b, step + 1, beat) - in_chain
	for step >= b.patterns[b.chain[at.link]].steps {
		step -= b.patterns[b.chain[at.link]].steps
		at.link += 1
	}
	at.step = step
	return
}

// -- Playing --

Player :: struct {
	kit:  [DRUMS]midi.Drum_Sound,
	hat:  synth.Note, // the open one
}

open :: proc "contextless" (p: ^Player) {
	p^ = {}
	for &sound, i in p.kit {
		sound = midi.drum_sound(g_drums[i].midi)
	}
}

// How loud a hit is, up to 1
loudness :: proc "contextless" (b: ^Beat, drum: int, hit: Hit) -> f32 {
	return f32(b.levels[drum]) / LEVEL_MOST * (1 if hit == .Loud else 0.6 if hit == .Plain else 0)
}

// Drums end by themselves.
drum_hit :: proc "contextless" (p: ^Player, b: ^Beat, voices: ^synth.Synth, drum: int, hit := Hit.Loud) {
	if drum == CLOSED_HAT || drum == OPEN_HAT {
		synth.note_end(voices, p.hat)
		p.hat = 0
	}
	sound := &p.kit[drum]
	note := synth.note_start(voices, &sound.patch, sound.key, loudness(b, drum, hit))
	if drum == OPEN_HAT {
		p.hat = note
	}
}

// Begins what begins at that frame of the chain, and returns how many frames can go by until this is needed again.
run :: proc "contextless" (p: ^Player, b: ^Beat, voices: ^synth.Synth, frame, beat: int) -> int {
	at := place_at(b, frame, beat)
	if at.since == 0 {
		hits := &b.patterns[b.chain[at.link]].hits
		for drum in 0 ..< DRUMS {
			if hit := hits[drum][at.step]; hit != .None && drum not_in b.muted {
				drum_hit(p, b, voices, drum, hit)
			}
		}
	}
	return at.left
}
