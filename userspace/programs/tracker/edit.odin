package tracker

import "lib:song"
import "lib:synth"
import "lib:ui"

// Where the cursor is, what the keys write there, and the changes for undo and redo.

// The digits of a cell, from left to right
Field :: enum {
	Note,
	Instrument_10, Instrument_1,
	Volume_10, Volume_1,
	Effect, Value_16, Value_1,
}

STEPS_MOST :: 8

g_place: int // in the order
g_row: int
g_track: int
g_field: Field
g_instrument: int
g_octave := 3 // of the lowest letter key
g_step := 1 // rows that a note moves the cursor down

pattern_here :: proc "contextless" () -> int {
	return int(g_song.order[g_place])
}

cell_here :: proc "contextless" () -> song.Cell {
	return g_song.patterns[pattern_here()][g_row][g_track]
}

// -- Moving --

row_move :: proc "contextless" (by: int) {
	if abs(by) == 1 {
		g_row = (g_row + by) %% song.ROWS
	} else {
		g_row = clamp(g_row + by, 0, song.ROWS - 1)
	}
}

field_move :: proc "contextless" (by: int) {
	field := int(g_field) + by
	if field < 0 || field >= len(Field) {
		track_move(by)
	}
	g_field = Field(field %% len(Field))
}

track_move :: proc "contextless" (by: int) {
	g_track = (g_track + by) %% song.TRACKS
}

place_set :: proc "contextless" (place: int) {
	g_place = clamp(place, 0, g_song.order_count - 1)
}

instrument_set :: proc "contextless" (number: int) {
	g_instrument = number %% song.INSTRUMENTS
}

octave_set :: proc "contextless" (octave: int) {
	g_octave = clamp(octave, 0, 8)
}

step_next :: proc "contextless" () {
	g_step = g_step * 2 if g_step < STEPS_MOST else 1
}

// While the cursor goes with the song, that moves it.
@(private="file")
written_move :: proc "contextless" (by: int) {
	if !(g_plays && g_follows) {
		g_row = (g_row + by) %% song.ROWS
	}
}

// -- Writing --

note_write :: proc "contextless" (key: u8) {
	cell := cell_here()
	cell.key = key
	cell.instrument = u8(g_instrument + 1) if key != song.KEY_OFF else 0
	change_begin()
	cell_set(pattern_here(), g_row, g_track, cell)
	written_move(g_step)
}

digit_write :: proc "contextless" (c: u8) {
	digit, ok := song.hex_read(c)
	decimal := g_field < .Effect
	if !ok || decimal && digit > 9 {
		return
	}
	cell := cell_here()
	volume := cell.volume - 1 if cell.volume != 0 else 0
	field := g_field
	#partial switch field {
	case .Instrument_10: cell.instrument = min(digit * 10 + cell.instrument % 10, song.INSTRUMENTS)
	case .Instrument_1:  cell.instrument = min(cell.instrument / 10 * 10 + digit, song.INSTRUMENTS)
	case .Volume_10:     cell.volume = min(digit * 10 + volume % 10, song.VOLUME_MOST) + 1
	case .Volume_1:      cell.volume = min(volume / 10 * 10 + digit, song.VOLUME_MOST) + 1
	case .Effect:        cell.effect = digit
	case .Value_16:      cell.value = digit << 4 | cell.value & 15
	case .Value_1:       cell.value = cell.value & 0xF0 | digit
	}
	change_begin()
	cell_set(pattern_here(), g_row, g_track, cell)
	#partial switch field { // from the last digit to the first one of the next row
	case .Instrument_1: g_field = .Instrument_10
	case .Volume_1:     g_field = .Volume_10
	case .Value_1:      g_field = .Effect
	case:
		g_field = Field(int(field) + 1)
		return
	}
	written_move(g_step)
}

// Clears what the cursor is on: a note with all that belongs to it, or one of its parts.
field_clear :: proc "contextless" (then: int) {
	cell := cell_here()
	switch g_field {
	case .Note:                         cell = {}
	case .Instrument_10, .Instrument_1: cell.instrument = 0
	case .Volume_10, .Volume_1:         cell.volume = 0
	case .Effect, .Value_16, .Value_1:  cell.effect, cell.value = 0, 0
	}
	change_begin()
	cell_set(pattern_here(), g_row, g_track, cell)
	written_move(then)
}

g_copied: [song.ROWS]song.Cell
g_copied_is_there: bool

track_copy :: proc "contextless" () {
	for &cell, row in g_copied {
		cell = g_song.patterns[pattern_here()][row][g_track]
	}
	g_copied_is_there = true
	message_set("Copied this track of the pattern")
}

track_clear :: proc "contextless" () {
	change_begin()
	for row in 0 ..< song.ROWS {
		cell_set(pattern_here(), row, g_track, {})
	}
	message_set("Cut this track of the pattern")
}

track_paste :: proc "contextless" () {
	if !g_copied_is_there {
		message_set("Nothing is copied yet: Ctrl+C copies a track", wrong = true)
		return
	}
	change_begin()
	for cell, row in g_copied {
		cell_set(pattern_here(), row, g_track, cell)
	}
}

// -- The order --

@(private="file")
place_add :: proc "contextless" (pattern: int) {
	record_add({kind = .Insert, place = u8(g_place + 1), after = {value = u8(pattern)}})
	place_set(g_place + 1)
}

@(private="file")
place_fits :: proc "contextless" () -> bool {
	if g_song.order_count == song.ORDER_MOST {
		message_set("The order is full", wrong = true)
		return false
	}
	return true
}

pattern_new :: proc "contextless" () {
	number := song.pattern_free(&g_song)
	if number < 0 {
		message_set("All patterns are taken", wrong = true)
	} else if place_fits() {
		change_begin()
		place_add(number)
	}
}

pattern_again :: proc "contextless" () {
	if place_fits() {
		change_begin()
		place_add(pattern_here())
	}
}

pattern_copy :: proc "contextless" () {
	number, from := song.pattern_free(&g_song), pattern_here()
	if number < 0 {
		message_set("All patterns are taken", wrong = true)
		return
	}
	if !place_fits() {
		return
	}
	change_begin()
	for row in 0 ..< song.ROWS {
		for track in 0 ..< song.TRACKS {
			cell_set(number, row, track, g_song.patterns[from][row][track])
		}
	}
	place_add(number)
}

// The pattern stays, for as long as undo can bring it back or another place has it.
place_remove :: proc "contextless" () {
	if g_song.order_count == 1 {
		message_set("A song has at least one pattern", wrong = true)
		return
	}
	change_begin()
	record_add({kind = .Remove, place = u8(g_place), before = {value = u8(pattern_here())}})
	place_set(g_place)
}

// With keys, for a window that has no room for the slider
speeds_step :: proc "contextless" (tempo, speed: int) {
	speeds_set(clamp(g_song.tempo + tempo, song.TEMPO_LEAST, song.TEMPO_MOST), clamp(g_song.speed + speed, 1, song.SPEED_MOST))
	text: ui.Phrase
	ui.phrase_add(&text, "Tempo ")
	ui.phrase_number(&text, u64(g_song.tempo))
	ui.phrase_add(&text, " with Ctrl+Shift+Up and Down, speed ")
	ui.phrase_number(&text, u64(g_song.speed))
	ui.phrase_add(&text, " with Left and Right")
	message_set(ui.phrase_text(&text))
}

// Many of these in a row are one change.
speeds_set :: proc "contextless" (tempo, speed: int) {
	now := song.Cell{value = u8(tempo), effect = u8(speed)}
	if g_done > g_oldest && g_done == g_newest {
		if last := &g_records[(g_done - 1) % RECORDS_MOST]; last.kind == .Speeds {
			last.after = now
			record_apply(last^, now)
			return
		}
	}
	change_begin()
	record_add({kind = .Speeds, before = {value = u8(g_song.tempo), effect = u8(g_song.speed)}, after = now})
}

// Sets what is different in the sound that is picked. As long as the mouse holds a slider, all of it is one change.
sound_set :: proc "contextless" (values: [synth.Param]i32, together: bool) {
	goes_on := together && g_done > g_oldest && g_done == g_newest && g_records[(g_done - 1) % RECORDS_MOST].change == g_pull.change &&
		g_pull.press == g_ui.pressed_event && g_pull.instrument == g_instrument
	if !goes_on {
		change_begin()
		g_pull = {g_change, g_ui.pressed_event, g_instrument}
	}
	for value, param in values {
		now := g_song.patches[g_instrument].values[param]
		if value == now {
			continue
		}
		last: ^Record
		for i := g_done; i > g_oldest && g_records[(i - 1) % RECORDS_MOST].change == g_change; i -= 1 {
			if r := &g_records[(i - 1) % RECORDS_MOST]; r.row == u8(param) {
				last = r
			}
		}
		if goes_on && last != nil {
			last.is = value
			record_apply(last^, {})
		} else {
			record_add({kind = .Sound, place = u8(g_instrument), row = u8(param), was = now, is = value})
		}
	}
}

@(private="file")
g_pull: struct {
	change:     u32,
	press:      u64, // of the mouse
	instrument: int,
}

// -- Undo and redo --

RECORDS_MOST :: 16 * 1024 // our choice. A change has at most one for each cell of a pattern, and one more

Record :: struct {
	change: u32, // those with the same number belong together
	kind:   enum u8 {
		Cell,
		Insert, // into the order: the pattern is `after.value`
		Remove, // `before.value`
		Speeds, // tempo and speed as `value` and `effect`
		Sound, // the parameter `row` of the instrument `place`, as `was` and `is`
	},
	place, row, track: u8, // `place` is the pattern of a cell
	before, after: song.Cell,
	was, is: i32,
}

g_records: [RECORDS_MOST]Record // a ring. The numbers only rise
g_oldest, g_done, g_newest: u64 // from the first to the second for undo, from there to the last for redo
g_change: u32

history_clear :: proc "contextless" () {
	g_oldest, g_done, g_newest = 0, 0, 0
}

@(private="file")
change_begin :: proc "contextless" () {
	g_change += 1
}

@(private="file")
cell_set :: proc "contextless" (pattern, row, track: int, cell: song.Cell) {
	if before := g_song.patterns[pattern][row][track]; before != cell {
		record_add({kind = .Cell, place = u8(pattern), row = u8(row), track = u8(track), before = before, after = cell})
	}
}

// Does it, too.
@(private="file")
record_add :: proc "contextless" (r: Record) {
	r := r
	r.change = g_change
	if g_done - g_oldest == RECORDS_MOST { // the oldest change makes room, all of it
		change := g_records[g_oldest % RECORDS_MOST].change
		for g_oldest < g_done && g_records[g_oldest % RECORDS_MOST].change == change {
			g_oldest += 1
		}
	}
	g_records[g_done % RECORDS_MOST] = r
	g_done += 1
	g_newest = g_done
	record_apply(r, r.after)
}

@(private="file")
record_apply :: proc "contextless" (r: Record, cell: song.Cell, back := false) {
	s := &g_song
	kind := r.kind
	if back && kind == .Insert {
		kind = .Remove
	} else if back && kind == .Remove {
		kind = .Insert
	}
	switch kind {
	case .Cell: s.patterns[r.place][r.row][r.track] = cell
	case .Insert:
		copy(s.order[r.place + 1:], s.order[r.place:s.order_count])
		s.order[r.place] = cell.value
		s.order_count += 1
	case .Remove:
		copy(s.order[r.place:], s.order[r.place + 1:s.order_count])
		s.order_count -= 1
	case .Speeds:
		s.tempo, s.speed = int(cell.value), int(cell.effect)
		if g_plays {
			g_player.tempo, g_player.speed = s.tempo, s.speed
		}
	case .Sound: synth.param_set(&s.patches[r.place], synth.Param(r.row), r.was if back else r.is)
	}
	g_changed = true
}

undo :: proc "contextless" () {
	if g_done == g_oldest {
		message_set("There is nothing to undo")
		return
	}
	change := g_records[(g_done - 1) % RECORDS_MOST].change
	for g_done > g_oldest && g_records[(g_done - 1) % RECORDS_MOST].change == change {
		g_done -= 1
		r := g_records[g_done % RECORDS_MOST]
		record_apply(r, r.before, back = true)
		record_show(r)
	}
}

redo :: proc "contextless" () {
	if g_done == g_newest {
		message_set("There is nothing to redo")
		return
	}
	change := g_records[g_done % RECORDS_MOST].change
	for g_done < g_newest && g_records[g_done % RECORDS_MOST].change == change {
		r := g_records[g_done % RECORDS_MOST]
		g_done += 1
		record_apply(r, r.after)
		record_show(r)
	}
}

// The cursor goes to what has changed.
@(private="file")
record_show :: proc "contextless" (r: Record) {
	#partial switch r.kind {
	case .Cell:
		if pattern_at := place_of(int(r.place)); pattern_at >= 0 {
			g_place, g_row, g_track = pattern_at, int(r.row), int(r.track)
		}
	case .Insert, .Remove: g_place = int(r.place)
	case .Sound:           g_instrument = int(r.place)
	}
	place_set(g_place)
}

// Where the order has that pattern: here, or the first time. -1: nowhere
@(private="file")
place_of :: proc "contextless" (pattern: int) -> int {
	if g_place < g_song.order_count && pattern_here() == pattern {
		return g_place
	}
	for number, place in g_song.order[:g_song.order_count] {
		if int(number) == pattern {
			return place
		}
	}
	return -1
}
