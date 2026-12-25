#+vet !unused-procedures
package song

import "lib:synth"

// A row takes `speed` ticks. Notes begin with the first one, and what an effect moves it moves with the others.

HEARD_ROWS :: 64 // our choice: the longest delay of the sound (Services 6.3) is some 20 of the shortest rows

// Of a song that is played once, as no row comes twice then: 5.5 hours
FRAMES_MOST :: ORDER_MOST * ROWS * SPEED_MOST * (synth.RATE * 5 / (2 * TEMPO_LEAST))

Track :: struct {
	note:       synth.Note, // 0: none
	key, goal:  f32,
	instrument: int, // from 0
	volume:     int,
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
		cell_tick(p, cell, &p.tracks[number])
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
	if number in p.muted {
		return
	}
	switch {
	case cell.key == KEY_OFF:
		synth.note_end(p.voices, t.note)
		t.note = 0
	case cell.key >= KEY_LEAST:
		t.goal = f32(cell.key)
		if Effect(cell.effect) == .Slide_To && synth.note_is_there(p.voices, t.note) {
			break
		}
		synth.note_end(p.voices, t.note)
		t.key, t.volume = t.goal, int(cell.volume) - 1 if cell.volume != 0 else VOLUME_MOST
		t.note = synth.note_start(p.voices, &p.song.patches[t.instrument], t.key, loudness(t.volume), &p.song.samples[t.instrument])
		return
	}
	if cell.volume != 0 {
		t.volume = int(cell.volume) - 1
		synth.note_loud(p.voices, t.note, loudness(t.volume))
	}
}

@(private="file")
cell_tick :: proc "contextless" (p: ^Player, cell: Cell, t: ^Track) {
	if t.note == 0 {
		return
	}
	above := 0
	step := f32(cell.value) / 16
	later := p.tick > 0
	#partial switch Effect(cell.effect) {
	case .Arpeggio:
		switch p.tick % 3 {
		case 1: above = int(cell.value >> 4)
		case 2: above = int(cell.value & 15)
		}
	case .Slide_Up:   t.key += step if later else 0
	case .Slide_Down: t.key -= step if later else 0
	case .Slide_To:
		if later {
			t.key = min(t.key + step, t.goal) if t.key < t.goal else max(t.key - step, t.goal)
		}
	case .Volume_Slide:
		if later {
			up, down := int(cell.value >> 4), int(cell.value & 15)
			t.volume = clamp(t.volume + (up if up != 0 else -down), 0, VOLUME_MOST)
			synth.note_loud(p.voices, t.note, loudness(t.volume))
		}
	}
	t.key = clamp(t.key, 0, KEY_MOST)
	synth.note_tune(p.voices, t.note, t.key + f32(above))
}

@(private="file")
loudness :: proc "contextless" (volume: int) -> f32 {
	return f32(volume) / VOLUME_MOST
}
