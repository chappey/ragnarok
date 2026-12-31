#+vet !unused-procedures
package song

import "lib:math"
import "lib:media/synth"

/*
Songs of other trackers: MOD files (mod.odin) and XM files (xm.odin) become songs like ours, with the recordings that a note
needs. Nothing in them is trusted. What has no place here is left out, and `lost` says so. Services 88.7

Patterns with more rows than ours become several, and shorter ones end with a Break. The players of these files work with
things that a cell does not say, such as the volume that a sound begins with. So the song is gone through in its order, and
each pattern is written as it is when it comes for the first time.
*/
// [doc:services/88#88]

MODULE_BYTES_MOST :: 16 << 20 // our choice

Module_Error :: enum u8 {
	None,
	Unknown, // it is none of these files
	Old_Version, // of XM, which had another layout
	Damaged, // what is in front of the patterns
}

Module_Loss :: enum u8 {
	Tracks, // only those with the most notes are there
	Patterns, // the song ends earlier
	Sounds,
	Recordings, // some did not fit or are damaged, and are silent
	Effects,
}

@(private="file")
CHANNELS_MOST :: 64 // more than the 32 of the formats, as some files have them
@(private)
SOURCES_MOST :: 512 // our choice

@(private)
NOTE_OFF :: 97
@(private)
NOTES :: 96 // from 1 on, and 49 is C-4 here and in XM

@(private)
Raw_Cell :: struct {
	note:       u8, // 0: nothing
	instrument: u8, // from 1 on
	volume:     u8, // as the column of XM has it
	effect:     u8,
	value:      u8,
}

@(private)
Source_Sample :: struct {
	at, bytes:  int, // in the file
	is_wide:    bool, // 16 bits
	is_delta:   bool, // each is what is added to the one before
	is_unknown: bool, // packed in a way that is not read here
	loop_at, loop_count: int, // frames
	turns:      bool, // the loop goes back and forth
	volume:     int,
	relative:   f32, // half tones that it sounds higher
	name:       [22]u8,
	instrument: u8, // from 0
	sound:      u8, // the one that it became, from 1 on
}

@(private)
Source_Instrument :: struct {
	first, count: int, // of its samples
	map_at:       int, // where the file says which sample a note has. 0: there is only one
	patch:        synth.Patch,
}

@(private)
Source_Pattern :: struct {
	at, end, rows: int,
	first, parts:  int, // of ours. No parts: it is not written yet
}

@(private="file")
Channel :: struct {
	sample:     int, // -1: none yet
	instrument: int, // from 1 on
	volume:     int,
	key, goal:  f32, // as the file means it
	ours:       f32, // and where our slides, which are rounded, have brought it
	slide_to, up, down, volume_slide, fine_up, fine_down, fine_louder, fine_softer: u8, // what these effects had last
}

Module :: struct {
	bytes:         []u8,
	title:         [20]u8,
	speed, tempo:  int, // of its start, and the speed also while it is written
	is_xm:         bool,
	is_linear:     bool, // slides are the same at each pitch
	channels:      int,
	order:         [256]u8,
	order_count:   int,
	restart:       int,
	pattern_count: int,
	patterns:      [256]Source_Pattern,
	instruments:   [128]Source_Instrument,
	samples:       [SOURCES_MOST]Source_Sample,
	sample_count:  int,
	lost:          bit_set[Module_Loss],
	// While it is written
	song:       ^Song,
	recordings: ^Recordings,
	keep:       [TRACKS]int, // the channel of each track
	states:     [TRACKS]Channel,
	used:       int, // patterns of ours
	empty:      Source_Pattern, // for places with a pattern that is not there
	places:     [256]u8, // where a place of the order went
}

// Reads what is in front of the notes. The bytes have to stay until it is a song.
module_open :: proc "contextless" (m: ^Module, bytes: []u8) -> Module_Error {
	m^ = {}
	m.bytes, m.speed, m.tempo = bytes, 6, 125
	return xm_read(m) if xm_is(m) else mod_read(m)
}

// `s` becomes that song, once for each `module_open`. The recordings come behind those that are there, and nil is for no room
// for them.
module_write :: proc "contextless" (m: ^Module, s: ^Song, r: ^Recordings) {
	reset(s)
	m.song, m.recordings = s, r
	s.speed, s.tempo = m.speed, m.tempo
	title_set(s, name_at(m, 17 if m.is_xm else 0, m.title[:]))
	channels_pick(m)
	for &state in m.states {
		state = {sample = -1, volume = VOLUME_MOST, key = 60, goal = 60, ours = 60}
	}
	m.empty.rows = ROWS
	count := 0
	for place in 0 ..< m.order_count {
		m.places[place] = u8(count)
		number := int(m.order[place])
		goes_back := place == m.order_count - 1 && m.restart > 0 && m.restart < m.order_count
		known := &m.patterns[number] if number < m.pattern_count else &m.empty
		p := known^
		if p.parts == 0 || goes_back {
			p.first, p.parts = m.used, 0
			depends := pattern_write(m, &p, place, goes_back)
			if p.parts == 0 {
				m.lost += {.Patterns}
				break
			}
			if !depends {
				known^ = p
			}
		}
		if count + p.parts > ORDER_MOST {
			m.lost += {.Patterns}
			break
		}
		for part in 0 ..< p.parts {
			s.order[count] = u8(p.first + part)
			count += 1
		}
	}
	s.order_count = max(count, 1)
	for &pattern in s.patterns[:m.used] {
		for &row in pattern {
			for &cell in row {
				if Effect(cell.effect) == .Order_Jump {
					to := m.places[cell.value] if int(cell.value) < m.order_count else 0
					cell.value = to if int(to) < s.order_count else 0
				}
			}
		}
	}
}

// -- Numbers and names in the file --

// What is behind its end is 0.
@(private)
byte_at :: #force_inline proc "contextless" (m: ^Module, at: int) -> u8 {
	return m.bytes[at] if at >= 0 && at < len(m.bytes) else 0
}

@(private)
u16_at :: proc "contextless" (m: ^Module, at: int) -> int {
	return int(byte_at(m, at)) | int(byte_at(m, at + 1)) << 8
}

@(private)
u32_at :: proc "contextless" (m: ^Module, at: int) -> int {
	return u16_at(m, at) | u16_at(m, at + 2) << 16
}

// The letters that everybody has, as nobody says what the others are
@(private)
name_at :: proc "contextless" (m: ^Module, at: int, into: []u8) -> string {
	count := 0
	for &c, i in into {
		c = byte_at(m, at + i)
		if c == 0 {
			break
		}
		if c < ' ' || c > '~' {
			c = ' '
		}
		count = i + 1
	}
	return string(into[:count])
}

// -- Patterns --

// Those with the most notes, in the order in which they are.
@(private="file")
channels_pick :: proc "contextless" (m: ^Module) {
	notes: [CHANNELS_MOST]int
	if m.channels > TRACKS {
		seen: [256]bool
		row: [CHANNELS_MOST]Raw_Cell
		for number in m.order[:m.order_count] {
			if seen[number] || int(number) >= m.pattern_count {
				continue
			}
			seen[number] = true
			at := m.patterns[number].at
			for _ in 0 ..< m.patterns[number].rows {
				at = row_read(m, &m.patterns[number], at, &row)
				for cell, channel in row[:m.channels] {
					notes[channel] += 1 if cell.note != 0 else 0
				}
			}
		}
	}
	kept := min(m.channels, TRACKS)
	picked: [CHANNELS_MOST]bool
	for _ in 0 ..< kept {
		best := -1
		for channel in 0 ..< m.channels {
			if !picked[channel] && (best < 0 || notes[channel] > notes[best]) {
				best = channel
			}
		}
		picked[best] = true
	}
	track := 0
	for channel in 0 ..< CHANNELS_MOST {
		if picked[channel] {
			m.keep[track] = channel
			track += 1
		} else if notes[channel] > 0 {
			m.lost += {.Tracks}
		}
	}
	for ; track < TRACKS; track += 1 {
		m.keep[track] = -1
	}
}

@(private="file")
row_read :: proc "contextless" (m: ^Module, p: ^Source_Pattern, at: int, row: ^[CHANNELS_MOST]Raw_Cell) -> (next: int) {
	return xm_row(m, p, at, row[:m.channels]) if m.is_xm else mod_row(m, at, row[:m.channels])
}

// No parts if there is no room for all of it. `depends`: it is only right for that place in the order.
@(private="file")
pattern_write :: proc "contextless" (m: ^Module, p: ^Source_Pattern, place: int, goes_back: bool) -> (depends: bool) {
	parts := (p.rows + ROWS - 1) / ROWS
	if m.used + parts > PATTERNS_MOST {
		return
	}
	p.parts = parts
	m.used += parts
	depends = goes_back
	at := p.at
	for number in 0 ..< p.rows {
		raw: [CHANNELS_MOST]Raw_Cell
		if p.end > p.at {
			at = row_read(m, p, at, &raw)
		}
		for cell in raw[:m.channels] { // the slides beside it go with that speed
			if cell.effect == 0xF && cell.value > 0 && cell.value <= SPEED_MOST {
				m.speed = int(cell.value)
			}
		}
		row := &m.song.patterns[p.first + number / ROWS][number % ROWS]
		jumps, breaks := false, false
		for channel, track in m.keep {
			if channel < 0 {
				break
			}
			row[track] = cell_convert(m, &m.states[track], raw[channel])
			jumps |= Effect(row[track].effect) == .Order_Jump
			breaks |= Effect(row[track].effect) == .Break
		}
		if breaks && !jumps && number / ROWS < parts - 1 { // or it would only go on with the next part
			effect_put(m, row, .Order_Jump, u8(place + 1 if place + 1 < m.order_count else m.restart))
			depends = true
		}
		if number == p.rows - 1 && !jumps && !breaks {
			if goes_back {
				effect_put(m, row, .Order_Jump, u8(m.restart))
			} else if p.rows % ROWS != 0 {
				effect_put(m, row, .Break, 0)
			}
		}
	}
	return
}

// Where nothing else is, if there is such a cell
@(private="file")
effect_put :: proc "contextless" (m: ^Module, row: ^[TRACKS]Cell, effect: Effect, value: u8) {
	to := &row[TRACKS - 1]
	for &cell in row {
		if cell.effect == 0 && cell.value == 0 {
			to = &cell
			break
		}
	}
	if to.effect != 0 || to.value != 0 {
		m.lost += {.Effects}
	}
	to.effect, to.value = u8(effect), value
}

@(private="file")
cell_convert :: proc "contextless" (m: ^Module, state: ^Channel, raw: Raw_Cell) -> (cell: Cell) {
	if raw.instrument != 0 {
		state.instrument = int(raw.instrument)
	}
	is_note := raw.note >= 1 && raw.note <= NOTES
	if is_note {
		state.sample = sample_for(m, state.instrument, int(raw.note))
		cell.key = raw.note + KEY_LEAST - 1
		cell.instrument = sound_for(m, state.sample)
		state.goal = f32(cell.key)
		if raw.effect != 0x3 && raw.effect != 0x5 {
			state.key, state.ours = state.goal, state.goal
		}
	} else if raw.note == NOTE_OFF || m.is_xm && raw.effect == 0x14 && raw.value == 0 {
		cell.key = KEY_OFF
	}

	// A sound that is named begins with its own volume, and a note without one keeps what was there.
	says := false
	if raw.instrument != 0 && state.sample >= 0 {
		state.volume = m.samples[state.sample].volume
		says = true
	}
	if raw.volume >= 0x10 && raw.volume <= 0x50 {
		state.volume = int(raw.volume) - 0x10
		says = true
	}
	if raw.effect == 0xC {
		state.volume = min(int(raw.value), VOLUME_MOST)
		says = true
	}
	if (says || is_note) && cell.key != KEY_OFF && !(is_note && state.volume == VOLUME_MOST) {
		cell.volume = u8(state.volume) + 1
	}
	effect_convert(m, state, raw, &cell)
	return
}

@(private="file")
effect_convert :: proc "contextless" (m: ^Module, state: ^Channel, raw: Raw_Cell, cell: ^Cell) {
	// In XM an effect without a value does what it did the last time.
	last :: proc "contextless" (m: ^Module, value: u8, memory: ^u8) -> u8 {
		if m.is_xm && value == 0 {
			return memory^
		}
		memory^ = value
		return value
	}
	later := max(m.speed - 1, 1)
	effect, value := raw.effect, raw.value
	if effect == 0 && value == 0 || effect == 0xC || effect == 0x14 {
		effect, value = column_convert(raw.volume)
		if effect == 0 {
			return
		}
	} else if other, _ := column_convert(raw.volume); other != 0 {
		m.lost += {.Effects} // a cell has one here
	}
	switch effect {
	case 0x0, 0x4, 0x7, 0x9, 0xB:
	case 0x1, 0x2:
		value = last(m, value, &state.up if effect == 0x1 else &state.down)
		value = slide_convert(m, state, int(value), later, effect == 0x1, 255)
	case 0x3:
		if value != 0 {
			state.slide_to = value
		}
		value = slide_convert(m, state, int(state.slide_to), later, state.goal > state.key, 255, true)
	case 0x5, 0x6, 0xA:
		value = last(m, value, &state.volume_slide)
		up, down := int(value >> 4), int(value & 15)
		if up != 0 && down != 0 && !m.is_xm {
			value, up, down = 0, 0, 0
		}
		if effect == 0xA && value == 0 {
			effect = 0
		}
		if effect == 0x5 { // the player goes on with the last one
			slide_convert(m, state, int(state.slide_to), later, state.goal > state.key, 255, true)
		}
		state.volume = clamp(state.volume + (up if up != 0 else -down) * later, 0, VOLUME_MOST)
	case 0xD: value = u8(min(int(value >> 4) * 10 + int(value & 15), ROWS - 1))
	case 0xE:
		low := value & 15
		switch value >> 4 {
		case 0x1, 0x2:
			up := value >> 4 == 0x1
			low = last(m, low, &state.fine_up if up else &state.fine_down)
			low = slide_convert(m, state, int(low), 1, up, 15)
		case 0xA, 0xB:
			up := value >> 4 == 0xA
			low = last(m, low, &state.fine_louder if up else &state.fine_softer)
			state.volume = clamp(state.volume + int(low) * (1 if up else -1), 0, VOLUME_MOST)
		case 0x9, 0xD:
		case 0xC: state.volume = 0
		case 0x0: low = 0 // the filter of the Amiga
		case:
			m.lost += {.Effects}
			low = 0
		}
		if low == 0 && value >> 4 != 0xC {
			effect, value = 0, 0
		} else {
			value = value & 0xF0 | low
		}
	case 0xF:
		if value == 0 {
			effect = 0
		}
	case:
		m.lost += {.Effects}
		effect = 0
	}
	if effect != 0 || value != 0 && raw.effect == 0 {
		cell.effect, cell.value = effect, value
	}
}

// What the volume column of XM does beside setting it. 0: nothing that there is here
@(private="file")
column_convert :: proc "contextless" (volume: u8) -> (effect, value: u8) {
	low := volume & 15
	if low == 0 {
		return
	}
	switch volume >> 4 {
	case 0x6: return 0xA, low
	case 0x7: return 0xA, low << 4
	case 0x8: return 0xE, 0xB0 | low
	case 0x9: return 0xE, 0xA0 | low
	case 0xB: return 0x4, low
	case 0xF: return 0x3, low << 4
	}
	return
}

/*
From the steps of the file to sixteenths of a half tone. With `is_linear` both are the same. The Amiga adds them to the period,
which is 428 at C-4 here, so the higher the note, the further each of them goes. This is as far as they go together in the row,
and what the rounding of the rows before left out. `to_goal`: not further than that note.
*/
@(private="file")
slide_convert :: proc "contextless" (m: ^Module, state: ^Channel, steps, ticks: int, up: bool, most: int, to_goal := false) -> u8 {
	if steps == 0 {
		return 0
	}
	sign := f32(1 if up else -1)
	from := state.key
	if m.is_linear {
		state.key += f32(steps * ticks) / 16 * sign
	} else {
		more := m.samples[state.sample].relative if state.sample >= 0 else 0
		period := 428 * math.exp2((60 - from - more) / 12)
		state.key = 60 - more + 12 * math.log2(428 / max(period - f32(steps * ticks) * sign, 1))
	}
	way := state.key - state.ours
	if to_goal && (state.key >= state.goal) == up { // it arrives, and the player stops there by itself
		way = state.key - from
		state.key, state.ours = state.goal, state.goal
		return u8(clamp(int(way * sign * 16 / f32(ticks) + 0.99), 1, most))
	}
	state.key = clamp(state.key, 0, KEY_MOST)
	value := clamp(int(way * sign * 16 / f32(ticks) + 0.5), 1, most)
	state.ours = clamp(state.ours + f32(value * ticks) / 16 * sign, 0, KEY_MOST)
	return u8(value)
}

// -- Sounds --

@(private="file")
sample_for :: proc "contextless" (m: ^Module, instrument, note: int) -> int {
	if instrument < 1 || instrument > len(m.instruments) {
		return -1
	}
	i := &m.instruments[instrument - 1]
	which := int(byte_at(m, i.map_at + note - 1)) if i.map_at > 0 else 0
	return i.first + which if which < i.count else -1
}

// Makes it one of ours when the first note needs it: the same number if that is free. 0: there is none.
@(private="file")
sound_for :: proc "contextless" (m: ^Module, number: int) -> u8 {
	if number < 0 {
		return silence_for(m)
	}
	source := &m.samples[number]
	if source.sound != 0 {
		return source.sound
	}
	s := m.song
	taken: [INSTRUMENTS]bool
	for &other in m.samples[:m.sample_count] {
		if other.sound != 0 {
			taken[other.sound - 1] = true
		}
	}
	free := int(source.instrument)
	if free >= INSTRUMENTS || taken[free] || free == INSTRUMENTS - 1 {
		free = 0
		for free < INSTRUMENTS - 1 && taken[free] {
			free += 1
		}
		if free == INSTRUMENTS - 1 { // that one is for notes without a sound
			m.lost += {.Sounds}
			return silence_for(m)
		}
	}
	source.sound = u8(free) + 1
	s.patches[free] = m.instruments[source.instrument].patch
	softer := math.sqrt(math.sqrt(4 / f32(clamp(m.channels, 4, TRACKS)))) // our choice, so that the limiter has little to do with many of them
	synth.param_set(&s.patches[free], .Volume, i32(f32(s.patches[free].values[.Volume]) * softer + 0.5))
	name := source.name
	text := string(name[:])
	for i in 0 ..< len(name) {
		if name[i] == 0 {
			text = string(name[:i])
			break
		}
	}
	synth.patch_name_set(&s.patches[free], text)
	if synth.patch_name(&s.patches[free]) == "" {
		synth.patch_name_set(&s.patches[free], synth.patch_name(&m.instruments[source.instrument].patch))
	}
	if !sample_unpack(m, source, &s.samples[free]) {
		synth.param_set(&s.patches[free], .Volume, 0)
	}
	return source.sound
}

// Notes that a file plays with a sound that is not there. They end the one before, as there.
@(private="file")
silence_for :: proc "contextless" (m: ^Module) -> u8 {
	p := &m.song.patches[INSTRUMENTS - 1]
	synth.patch_name_set(p, "Silence")
	synth.param_set(p, .Volume, 0)
	return INSTRUMENTS
}

@(private="file")
sample_unpack :: proc "contextless" (m: ^Module, source: ^Source_Sample, into: ^synth.Sample) -> bool {
	width := 2 if source.is_wide else 1
	count := min(source.bytes, max(len(m.bytes) - source.at, 0)) / width
	if source.bytes == 0 {
		return false // nobody hears that anywhere
	}
	if count < source.bytes / width || source.is_unknown || m.recordings == nil {
		m.lost += {.Recordings}
	}
	if count == 0 || source.is_unknown || m.recordings == nil {
		return false
	}
	loop_at := clamp(source.loop_at, 0, count)
	loop_end := min(loop_at + max(source.loop_count, 0), count)
	loops := loop_end - loop_at > 1
	needed := count
	if loops { // what is behind it is never heard
		count = loop_end
		needed = loop_end + (loop_end - loop_at if source.turns else 0)
	}

	// 8363 Hz are C-4. What a file moves it by goes into the key, as far as there are keys.
	key, rate := 60 - source.relative, 8363
	for key < 12 {
		key += 12
		rate *= 2
	}
	for key > 115 {
		key -= 12
		rate /= 2
	}
	take, ok := take_new(m.recordings, needed, rate)
	if !ok {
		m.lost += {.Recordings}
		return false
	}
	frames := take_frames(m.recordings, take)
	sum := i16(0)
	for &frame, i in frames[:count] {
		value: i16
		if source.is_wide {
			value = i16(u16_at(m, source.at + i * 2))
		} else {
			value = i16(u16(m.bytes[source.at + i]) << 8)
		}
		sum = sum + value if source.is_delta else value
		frame = sum
	}
	for &frame, i in frames[count:] {
		frame = frames[count - 1 - i]
	}
	into^ = take_sample(m.recordings, take)
	into.key = f32(int(key * 100 + 0.5)) / 100 // as a file of ours has it
	if loops {
		into.loop_start, into.loop_end = loop_at, needed
	}
	return true
}
