package gift

import "lib:dsa"
import "lib:ipc"
import "lib:math"

/*
The music, and what the picture goes by. A beat is 30,000 frames, so there are 96 in a minute, and a bar has four.
The tunes are "Veni Emmanuel", as it was sung in France in the 15th century, and "In dulci jubilo", of the 14th. All that
is around them was made for this program.
*/

BEAT_FRAMES :: 30_000
BEAT        :: f32(BEAT_FRAMES) / ipc.AUDIO_RATE // seconds
BAR         :: 4 * BEAT
NOTES_MOST  :: 4000

// Bars at which a part begins
CODE   :: 0
FLIGHT :: 8
WOLF   :: 20
DARK   :: 28
GROWTH :: 32
REVEAL :: 44
DAWN   :: 60
REST   :: 76 // from here on the bars of REST ..< REST_END go round and round
REST_END :: 92

Note :: struct {
	at:   u32, // frames
	long: f32, // seconds
	note, loud, pan: f32,
	kind: Instrument,
}

g_notes: [NOTES_MOST]Note
g_note_count: int
g_note_at: int // the next one
g_frame: u64 // of the piece, up to which there is music
@(private="file")
g_ready: [BLOCK]ipc.Frame // made, but not written yet
@(private="file")
g_ready_count: int

@(private="file")
note_add :: proc "contextless" (kind: Instrument, beat, long, note, loud: f32, pan: f32 = 0) {
	if g_note_count < NOTES_MOST && beat >= 0 {
		g_notes[g_note_count] = {u32(beat * BEAT_FRAMES), long * BEAT, note, loud, pan, kind}
		g_note_count += 1
	}
}

/*
Notes one after the other, as in "e4 g4:2 -": a letter, # or b, the octave, and behind a colon how many `unit` beats it
takes. - is silence. With + in front it begins together with the one before.
*/
@(private="file")
notes_add :: proc "contextless" (kind: Instrument, beat, unit: f32, text: string, loud: f32, pan: f32 = 0, up: f32 = 0, held: f32 = 0.96) {
	at, last := beat, f32(0)
	i := 0
	for i < len(text) {
		if text[i] == ' ' {
			i += 1
			continue
		}
		together := text[i] == '+'
		if together {
			i += 1
		}
		note := f32(-1)
		if text[i] != '-' {
			@(static, rodata) KEYS := [7]f32{9, 11, 0, 2, 4, 5, 7}
			note = KEYS[text[i] - 'a']
			i += 1
			if text[i] == '#' {
				note += 1
				i += 1
			} else if text[i] == 'b' {
				note -= 1
				i += 1
			}
			note += f32(text[i] - '0' + 1) * 12
		}
		i += 1
		long := unit
		if i < len(text) && text[i] == ':' {
			i += 1
			number: f32
			for i < len(text) && text[i] >= '0' && text[i] <= '9' {
				number = number * 10 + f32(text[i] - '0')
				i += 1
			}
			long = number * unit
		}
		if together {
			at -= last
		}
		if note >= 0 {
			note_add(kind, at, long * held, note + up, loud, pan)
		}
		at += long
		last = long
	}
}

// The verse, with the first note one beat before `beat`. Each line takes 12 beats, and half a beat is the unit.
VENI := [6]string {
	"e4:2 g4:2 b4:2 b4:2 b4:2 a4 c5 b4 a4 g4:10",
	"a4:2 b4:2 g4:2 e4:2 g4:2 a4 f#4 d4:2 e4:10",
	"a4:2 a4:2 e4:2 e4:2 f#4:2 g4 f#4 e4:2 d4:10",
	"g4:2 a4:2 b4:2 b4:2 b4:2 a4 c5 b4 a4 g4:10",
	"-:2 d5:2 d5:6 b4:2 b4:6 b4:2 a4 c5 b4 a4 g4:2",
	"a4:2 b4:2 g4:2 e4:2 g4:2 a4 f#4 d4:2 e4:8",
}

// The other one, in thirds of a beat, with its first note one third before `beat`. Each line takes 4 beats.
DULCI := [2]string {
	"g4 g4:2 g4 b4:2 c5 d5:2 e5 d5:2 d5 g4:2 g4 b4:2 c5 d5:2 e5 d5:3 d5:2 e5 d5:2 c5 b4:3 g4:2 a4 a4:2 b4 a4:2 g4 a4:3 b4:2",
	"d5 d5:2 e5 d5:2 c5 b4:3 g4:2 a4 a4:2 b4 a4:2 g4 a4:3 b4:3 e4:2 e4 f#4:2 f#4 g4:3 d5:3 b4:2 b4 a4:2 a4 g4:6",
}

@(private="file")
chord :: proc "contextless" (kind: Instrument, beat, long: f32, notes: string, loud: f32, spread: f32 = 0.5) {
	// All of them at once, from the left to the right
	count := 1
	for c in notes {
		count += 1 if c == ' ' else 0
	}
	from, number := 0, 0
	for i in 0 ..= len(notes) {
		if i == len(notes) || notes[i] == ' ' {
			pan := (f32(number) / f32(max(count - 1, 1)) * 2 - 1) * spread
			notes_add(kind, beat, long, notes[from:i], loud, pan)
			from = i + 1
			number += 1
		}
	}
}

// Broken chords in quarters of a beat, over the notes of `notes`
@(private="file")
broken :: proc "contextless" (kind: Instrument, bar: f32, notes: [4]f32, loud: f32, beats := 4) {
	ORDER :: [8]int{0, 1, 2, 3, 2, 1, 3, 2}
	order := ORDER
	for i in 0 ..< beats * 2 {
		note_add(kind, bar * 4 + f32(i) * 0.5, 0.9, notes[order[i % 8]], loud * (1 if i % 4 == 0 else 0.7), 0.5 if i % 2 == 0 else -0.5)
	}
}

music_open :: proc "contextless" () {
	r := math.Random{state = 25}
	// -- Code: somebody types, and the wind comes --
	chord(.Choir, 2, 18, "e2 b2", 0.35)
	chord(.Choir, 18, 14, "e2 b2 g3", 0.5)
	for i in 0 ..< 118 {
		beat := 1.6 + f32(i) * 0.115 + math.random_float(&r, -0.03, 0.03)
		note_add(.Tick, beat, 0.1, 88 + f32(math.random_int(&r, 0, 9)), math.random_float(&r, 0.4, 1), math.random_float(&r, -0.4, 0.4))
	}
	notes_add(.Lyre, 8, 1, "e4:2 b4:2 g4:4", 0.4)
	notes_add(.Lyre, 16, 1, "e4:2 b4:2 a4:4 g4:2 e5:2 b4:4", 0.45)
	loose := [5]f32{76, 79, 83, 86, 88}
	for i in 0 ..< 26 { // letters that come loose
		note_add(.Bell, 17 + f32(i) * 0.55, 1, loose[math.random_int(&r, 0, 5)], math.random_float(&r, 0.05, 0.16), math.random_float(&r, -0.8, 0.8))
	}

	// -- Flight: the verse --
	for line in 0 ..< 4 {
		beat := f32(FLIGHT * 4 + line * 12)
		notes_add(.Whistle, beat - 1, 0.5, VENI[line], 0.75, 0, 12)
		if line >= 2 {
			notes_add(.Strings, beat - 1, 0.5, VENI[line], 0.55, -0.3)
			note_add(.Taiko, beat, 1, 40, 0.35)
			note_add(.Taiko, beat + 4, 1, 40, 0.3)
			note_add(.Taiko, beat + 8, 1, 40, 0.35)
		}
	}
	chord(.Choir, 32, 4, "e2 b2 g3", 0.5); chord(.Choir, 36, 2, "a2 e3 c4", 0.5); chord(.Choir, 38, 6, "g2 d3 b3", 0.5)
	chord(.Choir, 44, 2, "g2 d3 b3", 0.5); chord(.Choir, 46, 2, "c3 e3 g3", 0.5); chord(.Choir, 48, 2, "d3 f#3 a3", 0.5); chord(.Choir, 50, 6, "e2 b2 g3", 0.5)
	chord(.Strings, 56, 3, "a2 e3 c4", 0.5); chord(.Strings, 59, 2, "e3 g3 b3", 0.5); chord(.Strings, 61, 1, "c3 g3", 0.5); chord(.Strings, 62, 5, "d3 f#3 a3", 0.55)
	chord(.Strings, 68, 4, "e2 b2 g3", 0.6); chord(.Strings, 72, 2, "a2 e3 c4", 0.6); chord(.Strings, 74, 6, "g2 d3 b3", 0.65)
	for bar in 11 ..< 20 {
		CHORDS :: [9][4]f32{{55, 62, 67, 71}, {52, 59, 64, 67}, {52, 59, 64, 67}, {57, 60, 64, 69}, {52, 59, 64, 67}, {50, 57, 62, 66}, {52, 59, 64, 67}, {57, 60, 64, 69}, {55, 62, 67, 71}}
		chords := CHORDS
		broken(.Lyre, f32(bar), chords[bar - 11] + 12, 0.24)
	}

	// -- The wolf --
	for bar in 0 ..< 8 {
		ROOTS :: [8]f32{40, 40, 36, 36, 45, 45, 47, 47}
		roots := ROOTS
		root := roots[bar]
		beat := f32(WOLF * 4 + bar * 4)
		grows := 0.55 + 0.45 * f32(bar) / 7
		OFF :: [16]f32{0, 0, 7, 0, 12, 0, 7, 0, 15, 0, 12, 0, 7, 0, 3, 0}
		off := OFF
		for i in 0 ..< 16 {
			third := off[i]
			if third == 15 && (root == 36 || root == 47) {
				third = 16
			}
			if third == 3 && (root == 36 || root == 47) {
				third = 4
			}
			note_add(.Chug, beat + f32(i) * 0.25, 0.22, root + third, (1 if i % 4 == 0 else 0.62) * grows, 0.35 if i % 2 == 0 else -0.35)
			if bar >= 4 {
				note_add(.Chug, beat + f32(i) * 0.25, 0.22, root + third + 12, (0.8 if i % 4 == 0 else 0.45) * grows, -0.5)
			}
		}
		note_add(.Bass, beat, 3.8, root - 12, 0.9 * grows)
		HITS :: [6]f32{0, 0.75, 1.5, 2, 2.75, 3.5}
		for hit, i in HITS {
			note_add(.Taiko, beat + hit, 1, 38 if i % 3 == 0 else 43, (0.95 if i == 0 else 0.55) * grows, 0.2 if i % 2 == 0 else -0.2)
		}
		if bar >= 4 {
			for i in 0 ..< 16 {
				note_add(.Drum, beat + f32(i) * 0.25, 0.2, 55, (0.5 if i % 4 == 2 else 0.22) * grows, 0.4)
			}
		}
	}
	notes_add(.Horn, WOLF * 4 + 8, 1, "e3:3 g3 b3:4 c4:3 b3 a3:4", 0.65, -0.2)
	notes_add(.Horn, WOLF * 4 + 16, 1, "a3:2 c4:2 e4:4 d#4:2 f#4:2 b4:4", 0.8, 0.2)
	chord(.Strings, WOLF * 4 + 16, 8, "a3 c4 e4", 0.5)
	chord(.Strings, WOLF * 4 + 24, 7.6, "b3 d#4 f#4 a4", 0.65)
	note_add(.Riser, WOLF * 4 + 24, 7.7, 60, 0.8)
	note_add(.Boom, DARK * 4, 1, 28, 0.9)

	// -- Dark: one bell --
	notes_add(.Bell, DARK * 4 + 6, 1, "e5:3 g5:3 b5:6", 0.34)
	chord(.Choir, DARK * 4 + 8, 9, "e3 b3", 0.22)

	// -- Growth: it gathers --
	for bar in 0 ..< 12 {
		CHORDS :: [12][4]f32{{52, 59, 64, 67}, {52, 59, 64, 67}, {55, 62, 67, 71}, {55, 62, 67, 71}, {48, 55, 60, 64}, {52, 59, 64, 67}, {57, 60, 64, 69}, {52, 59, 64, 67}, {50, 57, 62, 66}, {52, 59, 64, 67}, {48, 55, 60, 64}, {50, 57, 62, 66}}
		chords := CHORDS
		notes := chords[bar]
		beat := f32((GROWTH + bar) * 4)
		grows := 0.35 + 0.65 * f32(bar) / 11
		broken(.Lyre, f32(GROWTH + bar), notes + 12, 0.45 * grows + 0.1)
		if bar >= 2 {
			for i in 0 ..< 8 {
				note_add(.Chug, beat + f32(i) * 0.5, 0.3, notes[0] - 12, 0.75 * grows, 0.1)
			}
		}
		if bar >= 4 {
			for i in 0 ..< 16 {
				note_add(.Lyre, beat + f32(i) * 0.25, 0.5, notes[(i * 3) % 4] + 24, 0.20 * grows, -0.6 if i % 2 == 0 else 0.6)
			}
			note_add(.Bass, beat, 3.8, notes[0] - 24 if notes[0] > 50 else notes[0] - 12, 0.8 * grows)
			note_add(.Taiko, beat, 1, 40, 0.8 * grows)
			note_add(.Taiko, beat + 2.5, 1, 43, 0.5 * grows)
		}
		if bar >= 6 {
			for i in 0 ..< 4 {
				note_add(.Strings, beat, 3.9, notes[i] + 12, 0.42 * grows, f32(i) * 0.4 - 0.6)
			}
			note_add(.Taiko, beat + 1, 1, 45, 0.45 * grows)
			note_add(.Taiko, beat + 3, 1, 45, 0.5 * grows)
		}
		if bar >= 8 {
			for i in 0 ..< 16 {
				note_add(.Drum, beat + f32(i) * 0.25, 0.2, 57, (0.55 if i % 4 == 0 else 0.25) * grows, -0.3)
			}
		}
	}
	notes_add(.Bell, GROWTH * 4 - 1, 0.5, VENI[0], 0.42, 0.2, 12)
	notes_add(.Bell, GROWTH * 4 + 11, 0.5, VENI[1], 0.42, -0.2, 12)
	notes_add(.Horn, GROWTH * 4 + 23, 0.5, VENI[2], 0.6, 0)
	notes_add(.Choir, GROWTH * 4 + 23, 0.5, VENI[2], 0.7, 0.2, 12)
	notes_add(.Horn, GROWTH * 4 + 35, 0.5, "e4:2 g4:2 b4:2 b4:2 d5:2 e5:2 d5:2 a4:6 b4:2 c5:2 d5:2", 0.75, 0)
	notes_add(.Choir, GROWTH * 4 + 35, 0.5, "e4:2 g4:2 b4:2 b4:2 d5:2 e5:2 d5:2 a4:6 b4:2 c5:2 d5:2", 0.8, 0, 12)
	note_add(.Riser, REVEAL * 4 - 8, 7.8, 60, 1)
	for i in 0 ..< 16 { // a roll up to the moment
		note_add(.Taiko, REVEAL * 4 - 4 + f32(i) * 0.25, 1, 41, 0.3 + 0.045 * f32(i), 0.4 if i % 2 == 0 else -0.4)
	}

	// -- The tree --
	note_add(.Boom, REVEAL * 4, 1, 31, 1)
	for time in 0 ..< 2 {
		beat := f32(REVEAL * 4 + time * 24)
		strong := f32(1) if time == 0 else 0.92
		notes_add(.Horn, beat - 1, 0.5, VENI[4], 0.95 * strong, -0.15)
		notes_add(.Choir, beat - 1, 0.5, VENI[4], 1.0 * strong, 0.15, 12)
		notes_add(.Bell, beat - 1, 0.5, VENI[4], 0.35, 0, 12)
		notes_add(.Horn, beat + 13, 0.5, VENI[5], 0.95 * strong, -0.15)
		notes_add(.Choir, beat + 13, 0.5, VENI[5], 1.0 * strong, 0.15, 12)
		notes_add(.Bell, beat + 13, 0.5, VENI[5], 0.35, 0, 12)
		Stay :: struct {from, long, bass: f32, notes: [4]f32}
		STAYS :: [8]Stay{
			{0, 4, 43, {55, 59, 62, 67}}, {4, 4, 40, {52, 59, 64, 67}}, {8, 2, 45, {57, 60, 64, 69}}, {10, 4, 43, {55, 59, 62, 67}},
			{14, 2, 43, {55, 59, 62, 67}}, {16, 2, 36, {55, 60, 64, 67}}, {18, 2, 38, {54, 57, 62, 66}}, {20, 4, 40, {52, 59, 64, 67}},
		}
		stays := STAYS
		stays[7].notes[3] = 68 if time == 1 else 67 // the second time it ends in major
		for stay in stays {
			note_add(.Bass, beat + stay.from, stay.long * 0.95, stay.bass - 12, 0.95)
			for note, i in stay.notes {
				note_add(.Strings, beat + stay.from, stay.long * 0.98, note, 0.62, f32(i) * 0.4 - 0.6)
				note_add(.Strings, beat + stay.from, stay.long * 0.98, note + 12, 0.36, 0.6 - f32(i) * 0.4)
			}
			for i in 0 ..< int(stay.long * 4) {
				note_add(.Lyre, beat + stay.from + f32(i) * 0.25, 0.5, stay.notes[(i * 3) % 4] + 24, 0.17, -0.6 if i % 2 == 0 else 0.6)
			}
		}
		for bar in 0 ..< 6 {
			b := beat + f32(bar) * 4
			note_add(.Taiko, b, 1, 38, 1)
			note_add(.Taiko, b + 1.5, 1, 43, 0.6, 0.2)
			note_add(.Taiko, b + 2, 1, 40, 0.8)
			note_add(.Taiko, b + 3, 1, 43, 0.6, -0.2)
			note_add(.Taiko, b + 3.5, 1, 45, 0.5, 0.2)
			for i in 0 ..< 8 {
				note_add(.Drum, b + f32(i) * 0.5, 0.2, 57, 0.5 if i % 2 == 1 else 0.2, 0.3)
				note_add(.Jingle, b + f32(i) * 0.5, 0.2, 90, 0.8 if i % 2 == 0 else 0.45, -0.3)
			}
		}
	}
	// The hunt: a gallop
	for bar in 0 ..< 4 {
		CHORDS :: [4][4]f32{{48, 55, 60, 64}, {55, 59, 62, 67}, {48, 55, 60, 64}, {50, 57, 62, 66}}
		chords := CHORDS
		notes := chords[bar]
		beat := f32((REVEAL + 12 + bar) * 4)
		note_add(.Bass, beat, 3.9, notes[0] - 12, 0.95)
		for i in 0 ..< 4 {
			note_add(.Strings, beat, 3.95, notes[i], 0.6, f32(i) * 0.4 - 0.6)
			note_add(.Strings, beat, 3.95, notes[i] + 12, 0.45, 0.6 - f32(i) * 0.4)
			b := beat + f32(i)
			note_add(.Taiko, b, 1, 40, 0.85)
			note_add(.Drum, b + 1.0 / 3, 0.2, 50, 0.7, 0.3)
			note_add(.Drum, b + 2.0 / 3, 0.2, 53, 0.9, -0.3)
			for third in 0 ..< 3 {
				note_add(.Chug, b + f32(third) / 3, 0.3, notes[third * 2 % 3], 0.8 if third == 0 else 0.5, 0.3)
				note_add(.Jingle, b + f32(third) / 3, 0.2, 90, 0.9 if third == 0 else 0.4, -0.3)
			}
		}
	}
	notes_add(.Horn, (REVEAL + 12) * 4, 1.0 / 3, "g4:6 g4:2 g4 c5:3 b4:9 d5:2 b4 g4:6 g4:2 g4 e5:3 d5:12", 0.9, 0)
	notes_add(.Choir, (REVEAL + 12) * 4, 1, "e5:4 d5:4 g5:4 f#5:4", 0.8, 0.2)

	// -- Morning: the other tune, twice, and once more for as long as anybody looks --
	for time in 0 ..< 4 {
		beat := f32(DAWN * 4 + time * 32)
		rests := time >= 2
		loud := f32(0.5) if time == 0 else 0.62 if time == 1 else 0.40
		notes_add(.Bell, beat - 1.0 / 3, 1.0 / 3, DULCI[0], loud * (0.55 if time == 3 else 1), 0.15, 12)
		notes_add(.Bell, beat + 16 - 1.0 / 3, 1.0 / 3, DULCI[1], loud * (0.55 if time == 3 else 1), 0.15, 12)
		if time == 1 {
			notes_add(.Whistle, beat - 1.0 / 3, 1.0 / 3, DULCI[0], 0.8, -0.2, 12)
			notes_add(.Whistle, beat + 16 - 1.0 / 3, 1.0 / 3, DULCI[1], 0.8, -0.2, 12)
			notes_add(.Horn, beat + 16 - 1.0 / 3, 1.0 / 3, DULCI[1], 0.55, 0)
		} else if time == 3 {
			notes_add(.Whistle, beat - 1.0 / 3, 1.0 / 3, DULCI[0], 0.38, -0.2, 0)
			notes_add(.Whistle, beat + 16 - 1.0 / 3, 1.0 / 3, DULCI[1], 0.38, -0.2, 0)
		}
		G :: [4]f32{55, 59, 62, 67}
		C :: [4]f32{55, 60, 64, 67}
		D :: [4]f32{54, 57, 62, 66}
		E :: [4]f32{55, 59, 64, 67}
		TWOS :: [16][4]f32{G, G, G, G, D, G, D, G, D, G, D, E, C, E, D, G} // for two beats each
		BASS :: [16]f32{43, 47, 43, 47, 38, 43, 38, 43, 38, 40, 38, 40, 36, 40, 38, 43}
		twos, bass := TWOS, BASS
		for notes, i in twos {
			b := beat + f32(i) * 2
			for note, j in notes {
				note_add(.Choir if time != 1 else .Strings, b, 1.95, note, (0.55 if time < 2 else 0.35), f32(j) * 0.4 - 0.6)
			}
			note_add(.Bass if !rests else .Lyre, b, 1.8, bass[i] - (12 if time == 1 else 0), 0.7 if time == 1 else 0.4)
			order := [6]int{0, 2, 1, 3, 2, 1}
			for k in 0 ..< 6 {
				note_add(.Lyre, b + f32(k) / 3, 0.8, notes[order[k]] + 12, 0.30 if !rests else 0.2, 0.5 if k % 2 == 0 else -0.5)
				if !rests {
					note_add(.Jingle, b + f32(k) / 3, 0.2, 90, (0.75 if k % 3 == 0 else 0.3) * (1 if time == 1 else 0.6), -0.4)
				}
			}
			if time == 1 {
				note_add(.Taiko, b, 1, 41, 0.6)
				note_add(.Taiko, b + 1, 1, 45, 0.4)
				note_add(.Drum, b + 5.0 / 3, 0.2, 55, 0.45, 0.3)
			}
		}
	}
	dsa.sort(g_notes[:g_note_count], proc "contextless" (a, b: ^Note) -> bool { return a.at < b.at })
}

// Goes to a place in the piece, in frames.
music_seek :: proc "contextless" (frame: u64) {
	synth_hush()
	g_frame, g_ready_count = frame / BLOCK * BLOCK, 0
	g_note_at = 0
	for g_note_at < g_note_count && u64(g_notes[g_note_at].at) < g_frame {
		g_note_at += 1
	}
}

@(private="file")
wind_of :: proc "contextless" (bar: f32) -> f32 {
	switch {
	case bar < 3:       return 0.12
	case bar < FLIGHT:  return 0.12 + (bar - 3) / 5 * 0.78
	case bar < WOLF:    return 0.40
	case bar < DARK:    return 0.25
	case bar < GROWTH:  return 0.55
	case bar < DAWN:    return 0
	}
	return 0.10
}

// The next frames of the music
music_fill :: proc "contextless" (frames: []ipc.Frame) {
	frames := frames
	for len(frames) > 0 {
		if g_ready_count == 0 {
			ROUND :: (REST_END - REST) * 4 * BEAT_FRAMES
			if g_frame >= REST_END * 4 * BEAT_FRAMES {
				g_frame -= ROUND
				for g_note_at > 0 && u64(g_notes[g_note_at - 1].at) >= g_frame {
					g_note_at -= 1
				}
			}
			for g_note_at < g_note_count && u64(g_notes[g_note_at].at) < g_frame + BLOCK {
				n := &g_notes[g_note_at]
				synth_play(n.kind, n.note, n.long, n.loud, n.pan)
				g_note_at += 1
			}
			g_wind = wind_of(f32(g_frame) / (4 * BEAT_FRAMES))
			synth_run(g_ready[:])
			g_frame += BLOCK
			g_ready_count = BLOCK
		}
		count := copy(frames, g_ready[BLOCK - g_ready_count:])
		g_ready_count -= count
		frames = frames[count:]
	}
}
