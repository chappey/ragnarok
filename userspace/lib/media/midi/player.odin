#+vet !unused-procedures
package midi

import "lib:media/synth"

BLOCK       :: 64 // our choice, frames. What happens within one begins with it, at most 1.3 ms too soon
TAIL        :: 2 * RATE // our choice: for the last notes to fade away
STARTS_MOST :: 64 // our choice: notes that begin in one block. The synth has 32 voices, so nobody misses the rest
SOUND_MOST  :: 64 // notes that are followed
DRUMS       :: 9 // the channel whose keys are drums, in General MIDI

/*
A file can have any number of messages at one moment, so what they set is only kept, and the work it makes is done once: before
a note of the channel begins or ends, or at the end of the block. All else that goes through the notes does so only if there are any.
*/
Channel :: struct {
	program:    u8, // that the file wants
	made:       u8, // that `patch` is
	volume, expression, pan, wheel: u8,
	bend:       f32, // -1 to 1
	range:      f32, // of that, in half tones
	pedal:      bool,
	parameter:  [2]u8, // the one that Data Entry means
	patches:    [2]synth.Patch, // the second one is for the next program, while notes of the first still fade
	patch:      int,
	patch_old:  bool, // it is not yet as the controllers want it
	bend_old:   bool, // nor are its notes
	keys:       bit_set[0 ..< 128; u128], // that are down and have a note
	holds:      bool, // the pedal holds a note
	sounds:     bool, // a note has begun since all were cut off
}

// A note that somebody has to end
Sound :: struct {
	note:         synth.Note, // 0: a free row
	channel, key: u8,
	held:         bool, // its key is up, but the pedal is down
}

Player :: struct {
	song:     Song,
	voices:   synth.Synth,
	channels: [16]Channel,
	sounds:   [SOUND_MOST]Sound,
	hat:      synth.Note, // an open one, which a closed one ends
	next:     Event, // it has been read, but is still to come
	has_next: bool,
	at:       int, // the frame that comes next
	total:    int, // frames of the whole song
	starts:   int, // notes that have begun in this block
	settled:  int, // how often a channel was put in order
}

// Gets ready to play the file, whose bytes have to stay.
open :: proc "contextless" (p: ^Player, bytes: []u8) -> Error {
	if error := song_open(&p.song, bytes); error != .None {
		return error
	}
	notes, end := 0, 0
	for event in song_next(&p.song) {
		notes += int(event.kind == .Note_On)
		if event.kind == .Note_On || event.kind == .Note_Off {
			end = event.frame
		}
	}
	if notes == 0 {
		return .No_Notes
	}
	p.total = end + TAIL
	drums_make()
	seek(p, 0)
	return .None
}

// Goes there. Notes that began before are not heard, but all settings are those of the place.
seek :: proc "contextless" (p: ^Player, frame: int) {
	synth.open(&p.voices)
	p.sounds, p.hat = {}, 0
	channels_reset(p)
	song_restart(&p.song)
	p.at = clamp(frame, 0, p.total) / BLOCK * BLOCK
	p.next, p.has_next = song_next(&p.song)
	for p.has_next && p.next.frame < p.at {
		if p.next.kind != .Note_On && p.next.kind != .Note_Off {
			event_take(p, p.next)
		}
		p.next, p.has_next = song_next(&p.song)
	}
	channels_settle(p)
}

// The next frames, a multiple of BLOCK of them. Behind the end there is silence.
run :: proc "contextless" (p: ^Player, frames: []synth.Frame) {
	for from := 0; from < len(frames); from += BLOCK {
		part := frames[from:min(from + BLOCK, len(frames))]
		p.starts = 0
		for p.has_next && p.next.frame < p.at + BLOCK {
			event_take(p, p.next)
			p.next, p.has_next = song_next(&p.song)
		}
		channels_settle(p)
		if !p.has_next && p.at + TAIL >= p.total { // whatever nobody has ended
			synth.notes_end(&p.voices)
		}
		synth.run(&p.voices, part)
		p.at += len(part)
	}
}

@(private="file")
channels_reset :: proc "contextless" (p: ^Player) {
	for &c in p.channels {
		c = {volume = 100, range = 2, pan = 64, patch_old = true}
		controllers_reset(&c)
	}
}

@(private="file")
controllers_reset :: proc "contextless" (c: ^Channel) {
	c.expression, c.wheel, c.bend, c.pedal, c.parameter = 127, 0, 0, false, {127, 127}
}

@(private="file")
channels_settle :: proc "contextless" (p: ^Player) {
	for channel in u8(0) ..< 16 {
		channel_settle(p, channel)
	}
}

// Does what the messages since the last time have asked for. Notes that sound follow it.
@(private="file")
channel_settle :: proc "contextless" (p: ^Player, channel: u8) {
	c := &p.channels[channel]
	if c.patch_old {
		if c.program != c.made {
			c.patch ~= 1
			synth.notes_end(&p.voices, &c.patches[c.patch], now = true) // from two programs ago
			c.made = c.program
		}
		patch_settle(c)
		c.patch_old = false
		p.settled += 1
	}
	bend_settle(p, channel)
}

@(private="file")
bend_settle :: proc "contextless" (p: ^Player, channel: u8) {
	c := &p.channels[channel]
	if !c.bend_old {
		return
	}
	for &s in p.sounds {
		if s.note != 0 && s.channel == channel {
			synth.note_tune(&p.voices, s.note, f32(s.key) + c.bend * c.range)
		}
	}
	c.bend_old = false
	p.settled += 1
}

// The instrument as the controllers want it
@(private="file")
patch_settle :: proc "contextless" (c: ^Channel) {
	base := &c.patches[c.patch]
	base^ = instrument(c.program)
	// The loudness is the square of all of these, as it is of the volume of a patch.
	base.values[.Volume] = i32(f32(base.values[.Volume]) * f32(c.volume) * f32(c.expression) / (127 * 127) + 0.5)
	synth.param_set(base, .Pan, base.values[.Pan] + (i32(c.pan) - 64) * 100 / 63)
	synth.param_set(base, .Vibrato, base.values[.Vibrato] + i32(c.wheel) * 50 / 127)
}

@(private="file")
event_take :: proc "contextless" (p: ^Player, e: Event) {
	c := &p.channels[e.channel]
	switch e.kind {
	case .Note_On:
		note_begin(p, e)
	case .Note_Off:
		if int(e.a) not_in c.keys {
			return
		}
		c.keys -= {int(e.a)}
		for &s in p.sounds {
			if s.note != 0 && !s.held && s.channel == e.channel && s.key == e.a {
				if c.pedal {
					s.held, c.holds = true, true
				} else {
					sound_end(p, &s)
				}
				break
			}
		}
	case .Program:
		if e.channel != DRUMS {
			c.program, c.patch_old = e.a, c.patch_old || e.a != c.made
		}
	case .Bend:
		c.bend = (f32(int(e.b) << 7 | int(e.a)) - 8192) / 8192
		c.bend_old = true
	case .Controller:
		controller_take(p, e)
	case .Key_Pressure, .Pressure: // not heard
	}
}

@(private="file")
sound_end :: proc "contextless" (p: ^Player, s: ^Sound) {
	bend_settle(p, s.channel) // it fades with the bend that it has now
	synth.note_end(&p.voices, s.note)
	s^ = {}
}

@(private="file")
note_begin :: proc "contextless" (p: ^Player, e: Event) {
	if p.starts == STARTS_MOST {
		return
	}
	p.starts += 1
	c := &p.channels[e.channel]
	loud := f32(e.b) * f32(e.b) / (127 * 127)
	if e.channel == DRUMS {
		drum := drum_of(e.a)
		all := f32(c.volume) * f32(c.expression) / (127 * 127)
		if drum.kind == .Closed_Hat || drum.kind == .Open_Hat {
			synth.note_end(&p.voices, p.hat)
			p.hat = 0
		}
		note := synth.note_start(&p.voices, &g_drums[drum.kind], drum.key, loud * all * all) // it ends by itself
		if drum.kind == .Open_Hat {
			p.hat = note
		}
		return
	}
	channel_settle(p, e.channel)
	free: ^Sound
	for &s in p.sounds {
		if s.note != 0 && s.channel == e.channel && s.key == e.a { // the same key once more
			sound_end(p, &s)
		}
		if free == nil && (s.note == 0 || !synth.note_is_there(&p.voices, s.note)) {
			free = &s
		}
	}
	if free == nil { // cannot be, as there are more rows than voices
		return
	}
	if free.note != 0 && !free.held { // it was cut off for another one
		p.channels[free.channel].keys -= {int(free.key)}
	}
	c.keys += {int(e.a)}
	c.sounds = true
	free^ = {note = synth.note_start(&p.voices, &c.patches[c.patch], f32(e.a) + c.bend * c.range, loud), channel = e.channel, key = e.a}
}

// By the overview of the MIDI Association, https://midi.org/midi-1-0-control-change-messages
@(private="file")
controller_take :: proc "contextless" (p: ^Player, e: Event) {
	c := &p.channels[e.channel]
	switch e.a {
	case 1:
		c.wheel = e.b
		c.patch_old = true
	case 6: // Data Entry
		if c.parameter == {0, 0} { // how far a bend goes
			c.range = f32(min(e.b, 24))
			c.bend_old = true
		}
	case 7:
		c.volume = e.b
		c.patch_old = true
	case 10:
		c.pan = e.b
		c.patch_old = true
	case 11:
		c.expression = e.b
		c.patch_old = true
	case 64:
		c.pedal = e.b >= 64
		if !c.pedal {
			pedal_lift(p, e.channel)
		}
	case 98, 99: // a parameter that only some instruments have
		c.parameter = {127, 127}
	case 100: c.parameter[1] = e.b
	case 101: c.parameter[0] = e.b
	case 120, 123 ..= 127: // all sound off, or all notes
		if c.keys != {} || c.holds {
			for &s in p.sounds {
				if s.note != 0 && s.channel == e.channel {
					sound_end(p, &s)
				}
			}
			c.keys, c.holds = {}, false
		}
		if e.a == 120 && c.sounds {
			synth.notes_end(&p.voices, &c.patches[c.patch], now = true)
			c.sounds = false
		}
	case 121:
		controllers_reset(c)
		pedal_lift(p, e.channel)
		c.patch_old = true
		c.bend_old = true
	}
}

@(private="file")
pedal_lift :: proc "contextless" (p: ^Player, channel: u8) {
	if c := &p.channels[channel]; c.holds {
		for &s in p.sounds {
			if s.note != 0 && s.held && s.channel == channel {
				sound_end(p, &s)
			}
		}
		c.holds = false
	}
}