package doom

import "lib:ipc"
import "lib:math"
import "lib:media/synth"
import "lib:ui/game"

/*
Music: a list of notes in the MUS format, played on what a sound card of 1993 had. GENMIDI has the settings of its
chip for each instrument, and lib:media/synth has that chip.
https://moddingwiki.shikadi.net/wiki/MUS_Format and https://moddingwiki.shikadi.net/wiki/OP2_Bank_Format
*/

MUSIC_RATE :: 140 // of the clock of a song, in a second
DRUMS      :: 15 // the channel of them

@(private="file")
Mus_Header :: struct #packed {
	magic:            [4]u8,
	length, start:    u16le,
	primary, second:  u16le,
	instruments, _:   u16le,
}
#assert(size_of(Mus_Header) == 16)

Instrument_Voice :: struct #packed {
	using patch: synth.Fm_Patch,
	_:           u8,
	note:        i16le, // added to each
}

Instrument :: struct #packed {
	flags:  u16le, // 1: always the same note. 4: two voices
	tune:   u8, // of the second voice, 128: none
	note:   u8,
	voices: [2]Instrument_Voice,
}
#assert(size_of(Instrument) == 36)

@(private="file")
Channel :: struct {
	instrument: int,
	volume:     i32,
	expression: i32,
	pan:        i32,
	bend:       i32, // 128: none
	loud:       i32, // of the last note
}

// What each voice of the chip plays
@(private="file")
Note :: struct {
	channel, key: i32, // channel -1: nothing
	since:        u32,
	released:     bool,
	pitch:        f32, // without the bend
	loud:         i32,
	voice:        ^Instrument_Voice,
}

@(private="file")
g_chip: synth.Fm_Chip
@(private="file")
g_song: []u8
@(private="file")
g_song_repeats: bool
@(private="file")
g_song_at: int
@(private="file")
g_wait: int // clocks until the next event
@(private="file")
g_frames_left: int // until the next clock
@(private="file")
g_clock_rest: int
@(private="file")
g_channels: [16]Channel
@(private="file")
g_notes: [synth.FM_VOICES]Note
@(private="file")
g_note_count: u32
@(private="file")
g_instruments: []Instrument

music_open :: proc "contextless" () {
	if lump, ok := lump_find(&g_wad, "GENMIDI"); ok && len(lump.bytes) > 8 {
		rest := Lump{bytes = lump.bytes[8:]}
		g_instruments = lump_table(&rest, Instrument)
	}
}

// From its beginning, and again and again if it repeats. One that is not there is silence.
music_start :: proc "contextless" (name: string, repeats := true) {
	g_song = nil
	synth.fm_reset(&g_chip)
	for &note in g_notes {
		note = {channel = -1}
	}
	for &channel in g_channels {
		channel = {volume = 100, expression = 127, pan = 64, bend = 128, loud = 100}
	}
	lump, ok := lump_find(&g_wad, name)
	if !ok || len(lump.bytes) < size_of(Mus_Header) || len(g_instruments) < 175 {
		game.music_play(nil)
		return
	}
	header := (^Mus_Header)(raw_data(lump.bytes))^
	start := int(header.start)
	if string(header.magic[:3]) != "MUS" || start >= len(lump.bytes) {
		game.music_play(nil)
		return
	}
	g_song, g_song_repeats = lump.bytes[start:], repeats
	g_song_at, g_wait, g_frames_left, g_clock_rest = 0, 0, 0, 0
	music_volume_set()
}

music_volume_set :: proc "contextless" () {
	game.music_play(music_fill if g_song != nil else nil, f32(g_music_volume) / 15)
}

@(private="file")
music_fill :: proc "contextless" (frames: []ipc.Frame) {
	frames := frames
	for len(frames) > 0 {
		if g_frames_left == 0 {
			clock_tick()
			// 48000 is not a multiple of 140: what is left over goes to the next one.
			g_clock_rest += ipc.AUDIO_RATE
			g_frames_left = g_clock_rest / MUSIC_RATE
			g_clock_rest %= MUSIC_RATE
		}
		count := min(g_frames_left, len(frames))
		synth.fm_run(&g_chip, frames[:count])
		g_frames_left -= count
		frames = frames[count:]
	}
}

@(private="file")
song_byte :: proc "contextless" () -> u8 {
	if g_song_at >= len(g_song) {
		return 0
	}
	g_song_at += 1
	return g_song[g_song_at - 1]
}

// What still sounds of one that does not repeat fades away.
@(private="file")
song_end :: proc "contextless" () {
	g_song_at = 0
	if !g_song_repeats {
		g_song = nil
		for number in 0 ..< i32(len(g_channels)) {
			channel_silence(number)
		}
	}
}

@(private="file")
clock_tick :: proc "contextless" () {
	if len(g_song) == 0 {
		return // it is over
	}
	if g_wait > 0 {
		g_wait -= 1
		return
	}
	for _ in 0 ..< 1000 { // more at once is not music
		if g_song_at >= len(g_song) {
			song_end()
			return
		}
		event := song_byte()
		number := i32(event & 15)
		channel := &g_channels[number]
		switch event >> 4 & 7 {
		case 0: note_release(number, i32(song_byte() & 127))
		case 1:
			key := song_byte()
			if key & 128 != 0 {
				channel.loud = i32(song_byte() & 127)
			}
			note_play(number, i32(key & 127))
		case 2:
			channel.bend = i32(song_byte())
			for &note, i in g_notes {
				if note.channel == number {
					note_tune(&note, i)
				}
			}
		case 3:
			switch song_byte() & 127 {
			case 10, 11: channel_silence(number)
			case 14:     channel.volume, channel.expression, channel.pan, channel.bend = 100, 127, 64, 128
			}
		case 4:
			what, value := song_byte() & 127, i32(song_byte() & 127)
			switch what {
			case 0: channel.instrument = int(value)
			case 3: channel.volume = value
			case 4: channel.pan = value
			case 5: channel.expression = value
			}
			if what == 3 || what == 4 || what == 5 {
				for &note, i in g_notes {
					if note.channel == number {
						note_loud(&note, i)
					}
				}
			}
		case 6:
			song_end()
			return
		case 7: song_byte()
		}
		if event & 128 != 0 {
			wait := 0
			for _ in 0 ..< 4 {
				c := song_byte()
				wait = wait * 128 + int(c & 127)
				if c & 128 == 0 {
					break
				}
			}
			g_wait = max(wait - 1, 0)
			return
		}
	}
}

@(private="file")
note_release :: proc "contextless" (channel, key: i32) {
	for &note, i in g_notes {
		if note.channel == channel && note.key == key && !note.released {
			note.released = true
			synth.fm_key(&g_chip, i, false)
		}
	}
}

@(private="file")
channel_silence :: proc "contextless" (channel: i32) {
	for &note, i in g_notes {
		if note.channel == channel {
			note.released = true
			synth.fm_key(&g_chip, i, false)
		}
	}
}

@(private="file")
note_play :: proc "contextless" (number, key: i32) {
	channel := &g_channels[number]
	index := channel.instrument
	if number == DRUMS {
		if key < 35 || key > 81 {
			return
		}
		index = 128 + int(key) - 35
	}
	if index >= len(g_instruments) {
		return
	}
	instrument := &g_instruments[index]
	fixed := instrument.flags & 1 != 0
	for &voice, second in instrument.voices {
		if second == 1 && instrument.flags & 4 == 0 {
			break
		}
		at := voice_free()
		note := &g_notes[at]
		g_note_count += 1
		note^ = {channel = number, key = key, since = g_note_count, loud = channel.loud, voice = &voice}
		if fixed || number == DRUMS {
			note.pitch = f32(instrument.note)
		} else {
			tone := key + i32(voice.note)
			for tone < 0 {
				tone += 12
			}
			for tone > 95 {
				tone -= 12
			}
			note.pitch = f32(tone)
		}
		if second == 1 {
			note.pitch += f32(i32(instrument.tune) / 2 - 64) / 32
		}
		synth.fm_set(&g_chip, at, &voice.patch)
		note_loud(note, at)
		note_tune(note, at)
		synth.fm_key(&g_chip, at, true)
	}
}

// One that is silent, or else the one that was let go first, or else the oldest one
@(private="file")
voice_free :: proc "contextless" () -> (best: int) {
	for note, i in g_notes {
		if note.channel < 0 || note.released && synth.fm_is_silent(&g_chip, i) {
			return i
		}
		if note.released != g_notes[best].released {
			if note.released {
				best = i
			}
		} else if note.since < g_notes[best].since {
			best = i
		}
	}
	return
}

@(private="file")
note_tune :: proc "contextless" (note: ^Note, at: int) {
	bend := f32(g_channels[note.channel].bend - 128) / 64
	synth.fm_tune(&g_chip, at, 440 * math.exp2((note.pitch + bend - 69) / 12))
}

@(private="file")
note_loud :: proc "contextless" (note: ^Note, at: int) {
	channel := &g_channels[note.channel]
	loud := f32(note.loud) / 127 * f32(channel.volume) / 127 * f32(channel.expression) / 127
	synth.fm_loud(&g_chip, at, loud, f32(channel.pan - 64) / 64)
}
