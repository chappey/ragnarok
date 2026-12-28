package synth_app

import "lib:media/drums"
import "lib:media/synth"

/*
Phrases that repeat while one plays over them. All of them run on one clock, the song, which counts frames. The first one says
how long a round is, and each of the others is one or more whole rounds long, so they stay together for ever.
*/

TRACKS      :: 4 // our choice, as are the next ones
NOTES_MOST  :: 400 // in a loop
ROUND_LEAST :: synth.RATE / 4
ROUND_MOST  :: 60 * synth.RATE
ROUNDS_MOST :: 16 // that a loop can be long

Loop_Note :: struct {
	start, length: u32, // frames
	key:           u8,
}

Track :: struct {
	patch:  synth.Patch, // as it was when it was played
	notes:  [NOTES_MOST]Loop_Note, // by `start`
	count:  int,
	length: int, // 0: there is nothing on it
	muted:  bool,
}

// Plays the tracks. There is one for what is heard, and one that writes a file.
Player :: struct {
	voices: ^synth.Synth,
	song:  int, // the frame that comes next
	next:  [TRACKS]int, // the note of each track that comes next
	held:  [TRACKS][16]struct {
		note: synth.Note, // 0: a free row
		left: int, // frames until it ends
	},
	beat:       ^drums.Beat, // nil: they are off
	kit:        drums.Player,
	drums_from: int, // where in the song their chain begins
	drums_beat: int, // frames of a beat
}

// Goes to where the song is now. `late` begins the notes that should sound there already.
player_seek :: proc "contextless" (p: ^Player, tracks: ^[TRACKS]Track, number: int, late := false) {
	t := &tracks[number]
	p.next[number] = 0
	if t.length == 0 {
		return
	}
	at := p.song % t.length
	for p.next[number] < t.count && int(t.notes[p.next[number]].start) < at {
		n := &t.notes[p.next[number]]
		if late && int(n.start + n.length) > at {
			note_begin(p, t, number, n, at - int(n.start))
		}
		p.next[number] += 1
	}
}

@(private="file")
note_begin :: proc "contextless" (p: ^Player, t: ^Track, number: int, n: ^Loop_Note, late: int) {
	for &held in p.held[number] {
		if held.note == 0 {
			held = {synth.note_start(p.voices, &t.patch, f32(n.key)), int(n.length) - late}
			return
		}
	}
}

// Ends what sounds of a track, softly.
player_hush :: proc "contextless" (p: ^Player, number: int) {
	for &held in p.held[number] {
		synth.note_end(p.voices, held.note)
		held = {}
	}
}

// The next frames of all tracks, each note at its frame, and of all else that sounds in this synth.
player_run :: proc "contextless" (p: ^Player, tracks: ^[TRACKS]Track, frames: []synth.Frame) {
	left := frames
	for len(left) > 0 {
		until := len(left)
		for &t, number in tracks {
			if t.length == 0 || t.muted {
				continue
			}
			for &held in p.held[number] {
				if held.note != 0 && held.left <= 0 {
					synth.note_end(p.voices, held.note)
					held = {}
				}
			}
			at := p.song % t.length
			if at == 0 {
				p.next[number] = 0
			}
			for p.next[number] < t.count && int(t.notes[p.next[number]].start) <= at {
				note_begin(p, &t, number, &t.notes[p.next[number]], 0)
				p.next[number] += 1
			}
			for held in p.held[number] {
				if held.note != 0 {
					until = min(until, held.left)
				}
			}
			until = min(until, t.length - at)
			if p.next[number] < t.count {
				until = min(until, int(t.notes[p.next[number]].start) - at)
			}
		}
		if p.beat != nil {
			until = min(until, drums.run(&p.kit, p.beat, p.voices, p.song - p.drums_from, p.drums_beat))
		}
		until = max(until, 1)
		synth.run(p.voices, left[:until])
		left = left[until:]
		p.song += until
		for &row in p.held {
			for &held in row {
				held.left -= until
			}
		}
	}
}

// In the order of their starts, by insertion, as they mostly are already.
notes_sort :: proc "contextless" (notes: []Loop_Note) {
	for i in 1 ..< len(notes) {
		n, at := notes[i], i
		for ; at > 0 && notes[at - 1].start > n.start; at -= 1 {
			notes[at] = notes[at - 1]
		}
		notes[at] = n
	}
}

// -- Recording --

Recording :: enum {
	Off,
	Waits, // for the first note
	On,
}

g_tracks: [TRACKS]Track
g_player: Player
g_round: int // frames of the shortest loop. 0: there is none
g_beat := synth.RATE * 60 / 100 // frames
g_recording: Recording
g_taken: Track // what is being recorded
g_taken_at: [NOTES_MOST]int // where in the song each note began
g_taken_open: [NOTES_MOST]bool // its key is still down
g_taken_from: int // the song at the first note
g_taken_slot: int // the instrument that it is played with
g_lost: Track // the last one that was cleared, for Ctrl+Z
g_lost_number := -1
g_lost_round: int

loops_count :: proc "contextless" () -> (count: int) {
	for t in g_tracks {
		count += int(t.length > 0)
	}
	return
}

// Whether something counts beats already, so that the first loop has to fit them.
beats_run :: proc "contextless" () -> bool {
	return g_metronome || g_arpeggio != .Off || g_drums_play
}

record_toggle :: proc "contextless" () {
	switch g_recording {
	case .Off:
		if loops_count() == TRACKS {
			message_set("All four loops are taken: clear one first", wrong = true)
			return
		}
		g_recording, g_taken.count = .Waits, 0
		message_set("It begins with your first note, and ends with Space")
	case .Waits:
		g_recording = .Off
		message_set("")
	case .On:
		record_end()
	}
}

// A note has begun there in the song. Returns its number for `record_note_end`, or -1.
record_note :: proc "contextless" (key: u8, song: int) -> int {
	if g_recording == .Off {
		return -1
	}
	if g_recording == .Waits {
		g_recording, g_taken_from, g_taken_slot = .On, song, g_slot
		taken_forget()
		message_set("")
	}
	if g_taken.count == NOTES_MOST {
		return -1
	}
	number := g_taken.count
	g_taken.count += 1
	g_taken.notes[number] = {key = key}
	g_taken_at[number], g_taken_open[number] = song, true
	return number
}

record_note_end :: proc "contextless" (number, song: int) {
	if g_recording == .On && number >= 0 && number < g_taken.count && g_taken_open[number] {
		g_taken_open[number] = false
		g_taken.notes[number].length = u32(max(song - g_taken_at[number], synth.RATE / 100))
	}
}

// A loop that nobody ends does so by itself.
record_check :: proc "contextless" () {
	if g_recording == .On && song_heard() - g_taken_from >= (ROUND_MOST if g_round == 0 else (ROUNDS_MOST - 1) * g_round) {
		record_end()
	}
}

@(private="file")
record_end :: proc "contextless" () {
	now := song_heard()
	for i in 0 ..< g_taken.count {
		record_note_end(i, now)
	}
	g_recording = .Off
	number := 0
	for number < TRACKS && g_tracks[number].length > 0 {
		number += 1
	}
	t := &g_taken
	if number == TRACKS || t.count == 0 {
		return
	}
	t.patch = g_patches[g_taken_slot]
	end: int // of what is kept, as a frame like those in `g_taken_at`
	if g_round == 0 { // the first one makes the round, and begins it
		from, length := g_taken_from, clamp(now - g_taken_from, ROUND_LEAST, ROUND_MOST)
		beats := max((length + g_beat / 2) / g_beat, 1)
		if beats_run() {
			from = (from + g_beat / 2) / g_beat * g_beat
			g_round = beats * g_beat
			g_player.song += g_round - from
			g_player.drums_from += g_round - from
		} else { // here the beat fits the round, which begins where the next note would have been heard
			g_beat = clamp(length / beats, BEAT_LEAST, BEAT_MOST)
			g_round = beats * g_beat
			beat_changed()
			song_begin()
		}
		t.length = g_round
		for &at in g_taken_at[:t.count] {
			at = max(at - from, 0)
		}
		end = t.length
	} else { // whoever ends it a little too late means the round before
		late := min(g_beat / 2, g_round / 4)
		t.length = clamp((now - late) / g_round - g_taken_from / g_round + 1, 1, ROUNDS_MOST) * g_round
		end = min(g_taken_from / g_round * g_round + t.length, now)
	}
	count := 0
	for n, i in t.notes[:t.count] {
		if g_taken_at[i] < end { // what comes later belongs to the next round, or was not heard yet
			t.notes[count] = {u32(g_taken_at[i] % t.length), min(n.length, u32(t.length)), n.key}
			count += 1
		}
	}
	t.count = count
	notes_sort(t.notes[:count])
	g_tracks[number] = t^
	g_tracks[number].muted = false
	player_seek(&g_player, &g_tracks, number, late = true)
	g_changed = true
	message_set("It repeats. Space records another one over it" if loops_count() < TRACKS else "It repeats")
}

track_clear :: proc "contextless" (number: int) {
	if g_tracks[number].length == 0 {
		return
	}
	g_lost, g_lost_number, g_lost_round = g_tracks[number], number, g_round
	track_empty(number)
	g_changed = true
	message_set("Cleared. Ctrl+Z brings it back")
}

@(private="file")
track_empty :: proc "contextless" (number: int) {
	player_hush(&g_player, number)
	synth.notes_end(&g_synth, &g_tracks[number].patch, now = true) // what comes next there has another patch
	g_tracks[number].length, g_tracks[number].count, g_tracks[number].muted = 0, 0, false
	if loops_count() == 0 {
		g_round = 0
	}
}

track_restore :: proc "contextless" () {
	if g_lost_number < 0 {
		message_set("There is nothing to bring back")
		return
	}
	fits := g_round == 0 || g_lost.length % g_round == 0 && g_lost.length / g_round <= ROUNDS_MOST
	if g_tracks[g_lost_number].length > 0 || !fits {
		message_set("Other loops have taken its place", wrong = true)
		return
	}
	if g_round == 0 && g_recording == .On { // that one is about to say how long a round is
		message_set("End the recording first", wrong = true)
		return
	}
	g_tracks[g_lost_number] = g_lost
	if g_round == 0 {
		g_round = g_lost_round
		song_begin()
	}
	player_seek(&g_player, &g_tracks, g_lost_number)
	g_lost_number = -1
	g_changed = true
	message_set("")
}

track_mute :: proc "contextless" (number: int) {
	t := &g_tracks[number]
	if t.length == 0 {
		return
	}
	t.muted = !t.muted
	if t.muted {
		player_hush(&g_player, number)
	} else {
		player_seek(&g_player, &g_tracks, number)
	}
	g_changed = true
}

loops_clear :: proc "contextless" () {
	for number in 0 ..< TRACKS {
		track_empty(number)
	}
	g_recording, g_lost_number = .Off, -1
}