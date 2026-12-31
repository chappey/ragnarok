#+vet !unused-procedures
package song

import "lib:media/synth"

// A row takes `speed` ticks. Notes begin with the first one, and what an effect moves it moves with the others.

// our choice: the longest delay of the sound (Services 6.3 [doc:services/06#6]) is some 20 of the shortest rows
HEARD_ROWS :: 64

// Of a song that is played once, as no row comes twice then: 5.5 hours
FRAMES_MOST :: ORDER_MOST * ROWS * SPEED_MOST * (synth.RATE * 5 / (2 * TEMPO_LEAST))

Track :: struct {
	note:       synth.Note, // 0: none
	key, goal:  f32,
	instrument: int, // from 0
	volume:     int,
	slide:      int, // of the last Slide_To
	swing:      u8, // speed and depth of the last Vibrato
	turn:       int, // of it, 64 are a whole one
}

Row_Start :: struct {
	at:         int, // the frame it began with
	place, row: int,
}

Player :: struct {
	song:   ^Song,
	voices: ^synth.Synth,
	place:  int, // in the order
	row:    int,
	tick:   int, // that comes next
	left:   int, // frames until then
	tempo, speed: int, // effects change them
	stays:  bool, // plays this pattern over and over
	once:   bool, // ends instead of coming to a row again, by its effects or as the order is over. Set it after start
	ended:  bool, // what sounds then fades away
	seen:   [ORDER_MOST]u64, // a bit for each row
	muted:  bit_set[0 ..< TRACKS; u16],
	tracks: [TRACKS]Track,
	jump:   struct {
		wanted:     bool,
		place, row: int,
	},
	at:     int, // frames since the start
	starts: [HEARD_ROWS]Row_Start, // the last rows, for whoever shows what is heard now
	rows:   int, // so many have begun
}

// Begins there.
start :: proc "contextless" (p: ^Player, s: ^Song, voices: ^synth.Synth, place, row: int, stays := false) {
	muted := p.muted
	p^ = {song = s, voices = voices, place = clamp(place, 0, s.order_count - 1), row = clamp(row, 0, ROWS - 1), stays = stays, muted = muted}
	p.tempo, p.speed = s.tempo, s.speed
}

// Ends all its notes, softly.
stop :: proc "contextless" (p: ^Player) {
	for &t in p.tracks {
		synth.note_end(p.voices, t.note)
		t.note = 0
	}
}

mute :: proc "contextless" (p: ^Player, track: int) {
	p.muted ~= {track}
	if track in p.muted && p.voices != nil {
		synth.note_end(p.voices, p.tracks[track].note)
		p.tracks[track].note = 0
	}
}

// The next frames, and of all else that sounds in this synth. At the end the song begins again.
run :: proc "contextless" (p: ^Player, frames: []synth.Frame) {
	left := frames
	for len(left) > 0 {
		if p.left == 0 {
			tick_take(p)
			p.left = tick_frames(p.tempo)
		}
		count := min(len(left), p.left)
		synth.run(p.voices, left[:count])
		left = left[count:]
		p.left -= count
		p.at += count
	}
}

// The row that is heard at that frame. Not ok before the first one.
row_heard :: proc "contextless" (p: ^Player, at: int) -> (start: Row_Start, ok: bool) {
	for i := p.rows - 1; i >= max(p.rows - HEARD_ROWS, 0); i -= 1 {
		if r := p.starts[i % HEARD_ROWS]; r.at <= at {
			return r, true
		}
	}
	return
}

// 125 beats a minute are 50 ticks in a second.
tick_frames :: proc "contextless" (tempo: int) -> int {
	return synth.RATE * 5 / (2 * clamp(tempo, TEMPO_LEAST, TEMPO_MOST))
}

@(private="file")
tick_take :: proc "contextless" (p: ^Player) {
	p.place = clamp(p.place, 0, p.song.order_count - 1) // somebody may have changed the order
	row := &p.song.patterns[p.song.order[p.place]][p.row]
	if p.tick == 0 {
		if p.once && p.seen[p.place] & (1 << uint(p.row)) != 0 {
			p.ended = true
			stop(p)
		}
		if p.ended {
			return
		}
		p.seen[p.place] |= 1 << uint(p.row)
		p.starts[p.rows % HEARD_ROWS] = {p.at, p.place, p.row}
		p.rows += 1
		p.jump = {}
		for &cell, number in row {
			cell_begin(p, &cell, number)
		}
	}
	for cell, number in row {
		cell_tick(p, cell, number)
	}
	p.tick += 1
	if p.tick < p.speed {
		return
	}
	p.tick = 0
	switch {
	case p.stays: p.row = (p.row + 1) % ROWS
	case p.jump.wanted:
		p.place, p.row = p.jump.place, p.jump.row
	case:
		p.row += 1
		if p.row == ROWS {
			p.row = 0
			p.place += 1
		}
	}
	if p.place >= p.song.order_count {
		p.place = 0
	}
}

@(private="file")
cell_begin :: proc "contextless" (p: ^Player, cell: ^Cell, number: int) {
	t := &p.tracks[number]
	if cell.instrument != 0 {
		t.instrument = min(int(cell.instrument), INSTRUMENTS) - 1
	}
	#partial switch Effect(cell.effect) {
	case .Order_Jump:
		p.jump.wanted, p.jump.place = true, int(cell.value)
	case .Break:
		if !p.jump.wanted {
			p.jump.place = p.place + 1
		}
		p.jump.wanted, p.jump.row = true, min(int(cell.value), ROWS - 1)
	case .Speed:
		if cell.value > SPEED_MOST {
			p.tempo = int(cell.value)
		} else if cell.value > 0 {
			p.speed = int(cell.value)
		}
	}
	if Effect(cell.effect) != .Extended || Extended(cell.value >> 4) != .Delay || cell.value & 15 == 0 {
		note_take(p, cell^, number)
	}
}

// What a cell says about its note
@(private="file")
note_take :: proc "contextless" (p: ^Player, cell: Cell, number: int) {
	t := &p.tracks[number]
	if number in p.muted {
		return
	}
	switch {
	case cell.key == KEY_OFF:
		synth.note_end(p.voices, t.note)
		t.note = 0
	case cell.key >= KEY_LEAST:
		t.goal = f32(cell.key)
		if effect := Effect(cell.effect); (effect == .Slide_To || effect == .Slide_To_And_Volume) && synth.note_is_there(p.voices, t.note) {
			break
		}
		t.key, t.volume, t.turn = t.goal, int(cell.volume) - 1 if cell.volume != 0 else VOLUME_MOST, 0
		note_begin(p, t, int(cell.value) * 256 if Effect(cell.effect) == .Offset else 0)
		return
	}
	if cell.volume != 0 {
		t.volume = int(cell.volume) - 1
	}
}

@(private="file")
note_begin :: proc "contextless" (p: ^Player, t: ^Track, from: int) {
	synth.note_end(p.voices, t.note)
	t.note = synth.note_start(p.voices, &p.song.patches[t.instrument], t.key, loudness(t.volume), &p.song.samples[t.instrument], from)
}

@(private="file")
cell_tick :: proc "contextless" (p: ^Player, cell: Cell, number: int) {
	t := &p.tracks[number]
	effect, low := Effect(cell.effect), int(cell.value & 15)
	if effect == .Extended && Extended(cell.value >> 4) == .Delay && low == p.tick && low > 0 {
		note_take(p, cell, number)
	}
	if t.note == 0 {
		return
	}
	step := f32(cell.value) / 16
	later := p.tick > 0
	if later && (effect == .Volume_Slide || effect == .Slide_To_And_Volume || effect == .Vibrato_And_Volume) {
		up := int(cell.value >> 4)
		t.volume += up if up != 0 else -low
	}
	above, louder := f32(0), 0
	#partial switch effect {
	case .Arpeggio:
		switch p.tick % 3 {
		case 1: above = f32(cell.value >> 4)
		case 2: above = f32(low)
		}
	case .Slide_Up:   t.key += step if later else 0
	case .Slide_Down: t.key -= step if later else 0
	case .Slide_To, .Slide_To_And_Volume:
		if effect == .Slide_To && cell.value != 0 {
			t.slide = int(cell.value)
		}
		if by := f32(t.slide) / 16; later {
			t.key = min(t.key + by, t.goal) if t.key < t.goal else max(t.key - by, t.goal)
		}
	case .Vibrato, .Vibrato_And_Volume, .Tremolo:
		if effect != .Vibrato_And_Volume && cell.value != 0 {
			t.swing = cell.value
		}
		swing := wave_at(t.turn) * f32(t.swing & 15)
		if effect == .Tremolo {
			louder = int(swing * 4)
		} else {
			above = swing / 16
		}
		t.turn += int(t.swing >> 4) if later else 0
	case .Extended:
		#partial switch Extended(cell.value >> 4) {
		case .Fine_Up:     t.key += f32(low) / 16 if !later else 0
		case .Fine_Down:   t.key -= f32(low) / 16 if !later else 0
		case .Volume_Up:   t.volume += low if !later else 0
		case .Volume_Down: t.volume -= low if !later else 0
		case .Cut:         t.volume = 0 if p.tick == low else t.volume
		case .Again:
			if later && low > 0 && p.tick % low == 0 {
				note_begin(p, t, 0)
			}
		}
	}
	t.key, t.volume = clamp(t.key, 0, KEY_MOST), clamp(t.volume, 0, VOLUME_MOST)
	synth.note_tune(p.voices, t.note, t.key + above)
	synth.note_loud(p.voices, t.note, loudness(clamp(t.volume + louder, 0, VOLUME_MOST)))
}

// Nearly a sine: each half of it is a parabola.
@(private="file")
wave_at :: proc "contextless" (turn: int) -> f32 {
	x := f32(turn % 32)
	half := x * (32 - x) / 256
	return half if turn / 32 % 2 == 0 else -half
}

@(private="file")
loudness :: proc "contextless" (volume: int) -> f32 {
	return f32(volume) / VOLUME_MOST
}
