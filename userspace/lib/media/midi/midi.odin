#+vet !unused-procedures
/*
Standard MIDI Files: what is in them, in the order of its time, and playing it with lib:media/synth. Services 84

  midi.odin        events from all tracks, one after the other
  player.odin      from events to notes
  instruments.odin what the 128 programs and the drums of General MIDI sound like here

What a file has, by the description of Somascape, http://www.somascape.org/midi/tech/mfile.html, as the specification itself
is not free. A file is not trusted: a track ends at the first byte that makes no sense, and the others go on.
*/
// [doc:services/84#84]
package midi

import "lib:text/utf8"

RATE :: 48000 // frames of a second, as in lib:media/synth

// Our choice, all of these.
FILE_MOST   :: 2 << 20 // bytes
TRACKS_MOST :: 64 // of a file with more, those are left out
LENGTH_MOST :: 6 * 60 * 60 * RATE // frames. What comes later is left out
TITLE_BYTES :: 96

Error :: enum u8 {
	None,
	Not_Midi,
	Too_Large,
	No_Notes,
}

@(rodata)
g_error_texts := [Error]string {
	.None      = "",
	.Not_Midi  = "Not a MIDI file",
	.Too_Large = "This MIDI file is too large",
	.No_Notes  = "There are no notes in it",
}

error_text :: proc "contextless" (error: Error) -> string {
	return g_error_texts[error]
}

Kind :: enum u8 { // the upper half of the first byte, from 8 on
	Note_Off,
	Note_On, // with a velocity of 0 it is a Note_Off, and comes as one
	Key_Pressure,
	Controller,
	Program,
	Pressure,
	Bend,
}

Event :: struct {
	frame:   int,
	kind:    Kind,
	channel: u8, // 0 to 15
	a, b:    u8, // the bytes that belong to it, 0 to 127
}

Track :: struct {
	start, end: int, // of its events in the file
	at:         int, // the event that comes next
	tick:       u64, // when that is
	status:     u8, // of the last event, which the next one may leave out. 0: it may not
	ended:      bool,
}

Song :: struct {
	bytes:       []u8, // the whole file, which has to stay
	tracks:      [TRACKS_MOST]Track,
	track_count: int,
	in_turn:     bool, // the tracks are pieces of their own, and come one after the other
	now:         int, // which one then
	division:    int, // ticks of a quarter note, or 0 if they have a length of their own
	per_tick:    f64, // frames
	base:        f64, // the frame of `base_tick`, where the tempo was changed last
	base_tick:   u64,
	title:       [TITLE_BYTES]u8,
	title_count: int,
	damaged:     bool, // something was left out
}

title_text :: proc "contextless" (s: ^Song) -> string {
	return string(s.title[:s.title_count])
}

// Takes the file apart, and looks for its title. The first event comes next.
song_open :: proc "contextless" (s: ^Song, bytes: []u8) -> Error {
	s^ = {bytes = bytes}
	if len(bytes) > FILE_MOST {
		return .Too_Large
	}
	if len(bytes) < 14 || string(bytes[:4]) != "MThd" {
		return .Not_Midi
	}
	head := int(number_read(bytes[4:8]))
	format, division := number_read(bytes[8:10]), number_read(bytes[12:14])
	if head < 6 || head > len(bytes) - 8 || format > 2 {
		return .Not_Midi
	}
	s.in_turn = format == 2
	if division < 0x8000 {
		s.division = int(division)
		if division == 0 {
			return .Not_Midi
		}
	} else { // pictures of a film a second, as a negative number, and parts of each
		pictures, parts := 256 - int(division >> 8), int(division & 0xFF)
		if parts == 0 {
			return .Not_Midi
		}
		s.per_tick = RATE / (f64(parts) * (30000.0 / 1001 if pictures == 29 else f64(pictures)))
	}
	for at := 8 + head; at + 8 <= len(bytes); {
		length := int(number_read(bytes[at + 4:at + 8]))
		start := at + 8
		if length > len(bytes) - start {
			length = len(bytes) - start
			s.damaged = true
		}
		if string(bytes[at:at + 4]) == "MTrk" {
			if s.track_count == TRACKS_MOST {
				s.damaged = true
				break
			}
			s.tracks[s.track_count] = {start = start, end = start + length}
			s.track_count += 1
		}
		at = start + length
	}
	song_restart(s)
	return .None if s.track_count > 0 else .Not_Midi
}

// The first event comes next.
song_restart :: proc "contextless" (s: ^Song) {
	for &t in s.tracks[:s.track_count] {
		t.at, t.tick, t.status, t.ended = t.start, 0, 0, false
		track_wait(s, &t)
	}
	s.now, s.base, s.base_tick = 0, 0, 0
	tempo_set(s, 500_000) // 120 quarter notes a minute, until the file says something else
}

// The next event of a channel, from whichever track has it. False at the end.
song_next :: proc "contextless" (s: ^Song) -> (event: Event, ok: bool) {
	for {
		t: ^Track
		if s.in_turn {
			for s.now < s.track_count && s.tracks[s.now].ended {
				s.base, s.base_tick = tick_frame(s, s.tracks[s.now].tick), 0
				s.now += 1
				tempo_set(s, 500_000)
			}
			if s.now < s.track_count {
				t = &s.tracks[s.now]
			}
		} else {
			for &other in s.tracks[:s.track_count] { // of two at once the one that is first in the file
				if !other.ended && (t == nil || other.tick < t.tick) {
					t = &other
				}
			}
		}
		if t == nil {
			return
		}
		frame := tick_frame(s, t.tick)
		if frame > LENGTH_MOST {
			s.damaged = true
			return
		}
		event, ok = track_next(s, t)
		event.frame = int(frame)
		if ok {
			return
		}
	}
}

@(private="file")
tick_frame :: proc "contextless" (s: ^Song, tick: u64) -> f64 {
	return s.base + f64(tick - s.base_tick) * s.per_tick
}

// In microseconds of a quarter note
@(private="file")
tempo_set :: proc "contextless" (s: ^Song, tempo: u32) {
	if s.division != 0 && tempo != 0 {
		s.per_tick = f64(tempo) * RATE / (1_000_000 * f64(s.division))
	}
}

// Takes one event off a track. False if it was none of a channel.
@(private="file")
track_next :: proc "contextless" (s: ^Song, t: ^Track) -> (event: Event, ok: bool) {
	if t.at >= t.end {
		track_break(s, t)
		return
	}
	first := s.bytes[t.at]
	switch {
	case first == 0xFF:
		t.at += 1
		t.status = 0
		if t.at >= t.end {
			track_break(s, t)
			return
		}
		type := s.bytes[t.at]
		t.at += 1
		data, good := data_take(s, t)
		if !good {
			return
		}
		switch type {
		case 0x03:
			if t == &s.tracks[0] && s.title_count == 0 {
				title_set(s, data)
			}
		case 0x2F:
			t.ended = true
			return
		case 0x51:
			if len(data) >= 3 {
				s.base, s.base_tick = tick_frame(s, t.tick), t.tick
				tempo_set(s, number_read(data[:3]))
			}
		}
	case first == 0xF0 || first == 0xF7: // for one certain instrument
		t.at += 1
		t.status = 0
		if _, good := data_take(s, t); !good {
			return
		}
	case first > 0xF0:
		track_break(s, t)
		return
	case:
		if first >= 0x80 {
			t.status = first
			t.at += 1
		}
		if t.status == 0 {
			track_break(s, t)
			return
		}
		event.kind, event.channel = Kind(t.status >> 4 - 8), t.status & 15
		count := 1 if event.kind == .Program || event.kind == .Pressure else 2
		if t.end - t.at < count || s.bytes[t.at] >= 0x80 || s.bytes[t.at + count - 1] >= 0x80 {
			track_break(s, t)
			return
		}
		event.a = s.bytes[t.at]
		event.b = s.bytes[t.at + 1] if count == 2 else 0
		t.at += count
		if event.kind == .Note_On && event.b == 0 {
			event.kind = .Note_Off
		}
		ok = true
	}
	track_wait(s, t)
	return
}

// It makes no sense from here on.
@(private="file")
track_break :: proc "contextless" (s: ^Song, t: ^Track) {
	t.ended = true
	s.damaged = true
}

// Reads how long it is until the next event. A track that has just ended without saying so is taken as it is.
@(private="file")
track_wait :: proc "contextless" (s: ^Song, t: ^Track) {
	if t.at >= t.end {
		t.ended = true
		return
	}
	if ticks, good := count_take(s, t); good {
		t.tick += u64(ticks)
	}
}

// A number of 1 to 4 bytes, of which each has 7 bits and says whether another one follows.
@(private="file")
count_take :: proc "contextless" (s: ^Song, t: ^Track) -> (value: u32, ok: bool) {
	for _ in 0 ..< 4 {
		if t.at >= t.end {
			break
		}
		byte := s.bytes[t.at]
		t.at += 1
		value = value << 7 | u32(byte & 0x7F)
		if byte < 0x80 {
			return value, true
		}
	}
	track_break(s, t)
	return
}

@(private="file")
data_take :: proc "contextless" (s: ^Song, t: ^Track) -> (data: []u8, ok: bool) {
	count := int(count_take(s, t) or_return)
	if count > t.end - t.at {
		track_break(s, t)
		return
	}
	data = s.bytes[t.at:t.at + count]
	t.at += count
	return data, true
}

// With the largest byte first
@(private="file")
number_read :: proc "contextless" (bytes: []u8) -> (value: u32) {
	for byte in bytes {
		value = value << 8 | u32(byte)
	}
	return
}

// A text should be ASCII. If it is not UTF-8 either, each byte stands for the character of its number.
@(private="file")
title_set :: proc "contextless" (s: ^Song, data: []u8) {
	utf_8 := true
	for rest := data; len(rest) > 0; {
		_, count := utf8.decode_rune(rest)
		if count == 0 {
			utf_8 = false
			break
		}
		rest = rest[count:]
	}
	for rest := data; len(rest) > 0; {
		c, count := rune(rest[0]), 1
		if utf_8 {
			c, count = utf8.decode_rune(rest)
		}
		rest = rest[max(count, 1):]
		bytes, size := utf8.encode_rune(c if c >= ' ' && c != 0x7F else ' ')
		if s.title_count + size > len(s.title) {
			break
		}
		s.title_count += copy(s.title[s.title_count:], bytes[:size])
	}
	for s.title_count > 0 && s.title[s.title_count - 1] == ' ' {
		s.title_count -= 1
	}
}