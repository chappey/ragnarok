package synth_app

import "lib:synth"

/*
From keys to notes. The two rows of letters are the white keys of a piano, as all music programs have them, and the row above
each has the black ones. It goes by where a key is on the keyboard and not by what it types: HID Usage Tables 1.7, 10.
*/

PIANO_KEYS :: 32 // from a C on, two octaves and a half
MIDDLE     :: 48 // the note of the first one, the C below the middle one

// What each key plays: its usage, how many notes above the first one, and what it says on the keyboard.
Letter :: struct {
	usage: u8,
	above: u8,
	text:  string,
}

@(rodata)
g_letters := [?]Letter {
	{0x1D, 0, "Z"}, {0x16, 1, "S"}, {0x1B, 2, "X"}, {0x07, 3, "D"}, {0x06, 4, "C"}, {0x19, 5, "V"}, {0x0A, 6, "G"},
	{0x05, 7, "B"}, {0x0B, 8, "H"}, {0x11, 9, "N"}, {0x0D, 10, "J"}, {0x10, 11, "M"},
	{0x14, 12, "Q"}, {0x1F, 13, "2"}, {0x1A, 14, "W"}, {0x20, 15, "3"}, {0x08, 16, "E"}, {0x15, 17, "R"}, {0x22, 18, "5"},
	{0x17, 19, "T"}, {0x23, 20, "6"}, {0x1C, 21, "Y"}, {0x24, 22, "7"}, {0x18, 23, "U"},
	{0x0C, 24, "I"}, {0x26, 25, "9"}, {0x12, 26, "O"}, {0x27, 27, "0"}, {0x13, 28, "P"}, {0x2F, 29, "["}, {0x2E, 30, "="}, {0x30, 31, "]"},
	// The rest of the lower row are notes that the upper one has as well.
	{0x36, 12, ""}, {0x0F, 13, ""}, {0x37, 14, ""}, {0x33, 15, ""}, {0x38, 16, ""},
}

Chords :: enum {
	Off,
	In_C, // three notes of the white keys, so they always fit each other
	Major,
	Minor,
}

@(rodata)
g_chord_names := [Chords]string{.Off = "One note", .In_C = "Chords in C", .Major = "Major chords", .Minor = "Minor chords"}

Arpeggio :: enum {
	Off,
	Up,
	Down,
	Up_Down,
}

@(rodata)
g_arpeggio_names := [Arpeggio]string{.Off = "Arpeggio off", .Up = "Arpeggio up", .Down = "Arpeggio down", .Up_Down = "Arpeggio both"}

CHORD_MOST :: 3
POINTER    :: 0xFF // stands for the pointer in the place of a usage
HELD_MOST  :: 16

// A key that is down, or that the pedal holds
Held :: struct {
	usage: u8, // 0: a free row
	above: u8,
	up:    bool, // only the pedal holds it
	since: int,
	keys:  [CHORD_MOST]u8,
	count: int,
	notes: [CHORD_MOST]synth.Note,
	taken: [CHORD_MOST]int, // their numbers in the recording
}

g_held: [HELD_MOST]Held
g_held_last: int
g_octave: int
g_chords: Chords
g_arpeggio: Arpeggio
g_pedal: bool // Shift is down
g_arp: struct {
	note:  synth.Note,
	taken: int,
	left:  int, // frames until it ends
	step:  int, // which of the notes comes next
}

// The number of a piano key for a key of the keyboard
letter_find :: proc "contextless" (usage: u8) -> (above: u8, ok: bool) {
	for letter in g_letters {
		if letter.usage == usage {
			return letter.above, true
		}
	}
	return
}

piano_note :: proc "contextless" (above: int) -> int {
	return MIDDLE + 12 * g_octave + above
}

piano_down :: proc "contextless" (usage, above: u8) {
	free: ^Held
	for &held in g_held {
		if held.usage == usage {
			held_end(&held)
		}
		if held.usage == 0 && free == nil {
			free = &held
		}
	}
	if free == nil {
		return
	}
	first := !arpeggio_holds()
	g_held_last += 1
	free^ = {usage = usage, above = above, since = g_held_last}
	key := piano_note(int(above))
	steps := [CHORD_MOST]int{0, 4, 7}
	#partial switch g_chords {
	case .Minor: steps[1] = 3
	case .In_C:
		@(static, rodata) THIRDS := [12]u8{4, 3, 3, 4, 3, 4, 3, 4, 3, 3, 4, 3}
		@(static, rodata) FIFTHS := [12]u8{7, 7, 7, 7, 7, 7, 6, 7, 7, 7, 7, 6}
		steps = {0, int(THIRDS[key %% 12]), int(FIFTHS[key %% 12])}
	}
	free.count = 1 if g_chords == .Off else CHORD_MOST
	for i in 0 ..< free.count {
		free.keys[i] = u8(clamp(key + steps[i], 0, 127))
		free.taken[i] = -1
		if g_arpeggio == .Off {
			free.notes[i] = synth.note_start(&g_synth, &g_patches[g_slot], f32(free.keys[i]))
			free.taken[i] = record_note(free.keys[i], song_heard())
		}
	}
	if g_arpeggio != .Off && first {
		g_arp.step = 0
		if g_round == 0 && !g_metronome && g_recording != .On { // nothing else counts, so the beat begins here
			song_begin()
		}
	}
}

piano_up :: proc "contextless" (usage: u8) {
	for &held in g_held {
		if held.usage == usage {
			if g_pedal {
				held.up = true
			} else {
				held_end(&held)
			}
		}
	}
}

pedal_set :: proc "contextless" (down: bool) {
	g_pedal = down
	for &held in g_held {
		if !down && held.usage != 0 && held.up {
			held_end(&held)
		}
	}
}

piano_release :: proc "contextless" () {
	g_pedal = false
	for &held in g_held {
		if held.usage != 0 {
			held_end(&held)
		}
	}
}

@(private="file")
held_end :: proc "contextless" (held: ^Held) {
	for i in 0 ..< held.count {
		synth.note_end(&g_synth, held.notes[i])
		record_note_end(held.taken[i], song_heard())
	}
	held^ = {}
}

// What is held now is not in the recording that begins.
taken_forget :: proc "contextless" () {
	for &held in g_held {
		held.taken = -1
	}
	g_arp.taken = -1
}

arpeggio_holds :: proc "contextless" () -> bool {
	for &held in g_held {
		if held.usage != 0 && g_arpeggio != .Off {
			return true
		}
	}
	return false
}

// Frames from one note to the next. Four in a beat are our choice.
arpeggio_step :: proc "contextless" () -> int {
	return max(g_beat / 4, 1)
}

// To be called at each step of the song: the next note of all that are held, from low to high or as wanted.
arpeggio_next :: proc "contextless" () {
	arpeggio_end()
	if g_arpeggio == .Off {
		return
	}
	keys: [HELD_MOST * CHORD_MOST]u8
	count := 0
	for &held in g_held {
		for key in held.keys[:held.count] {
			at := count
			for at > 0 && keys[at - 1] > key {
				at -= 1
			}
			if at > 0 && keys[at - 1] == key {
				continue
			}
			copy(keys[at + 1:], keys[at:count])
			keys[at] = key
			count += 1
		}
	}
	if count == 0 {
		return
	}
	at := g_arp.step
	switch g_arpeggio {
	case .Off, .Up: at %= count
	case .Down:     at = count - 1 - at % count
	case .Up_Down:
		round := max(2 * count - 2, 1)
		at %= round
		at = at if at < count else round - at
	}
	g_arp.step += 1
	g_arp.note = synth.note_start(&g_synth, &g_patches[g_slot], f32(keys[at]))
	g_arp.taken = record_note(keys[at], g_player.song)
	g_arp.left = arpeggio_step() * 3 / 4
}

arpeggio_end :: proc "contextless" () {
	if g_arp.note != 0 {
		synth.note_end(&g_synth, g_arp.note)
		record_note_end(g_arp.taken, g_player.song)
		g_arp.note = 0
	}
}