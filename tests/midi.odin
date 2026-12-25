package tests

import "core:math/rand"
import "core:testing"
import "lib:midi"
import "lib:synth"

@(private = "file")
g_player: midi.Player
@(private = "file")
g_part: [4096]synth.Frame

@(private = "file")
file_of :: proc(format, division: int, tracks: ..[]u8) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	append(&out, "MThd\x00\x00\x00\x06")
	append(&out, 0, u8(format), 0, u8(len(tracks)), u8(division >> 8), u8(division))
	for t in tracks {
		append(&out, "MTrk\x00\x00")
		append(&out, u8(len(t) >> 8), u8(len(t)))
		append(&out, ..t)
	}
	return out[:]
}

@(private = "file")
events_of :: proc(t: ^testing.T, bytes: []u8) -> []midi.Event {
	@(static) song: midi.Song
	testing.expect_value(t, midi.song_open(&song, bytes), midi.Error.None)
	events := make([dynamic]midi.Event, context.temp_allocator)
	for event in midi.song_next(&song) {
		append(&events, event)
	}
	return events[:]
}

// Two tracks at once, a changed tempo, a status that is left out, a velocity of 0, and messages that are passed over.
@(test)
midi_times :: proc(t: ^testing.T) {
	conductor := []u8 {
		0, 0xFF, 0x03, 4, 'S', 'o', 'n', 0xE9, // a title that is not UTF-8
		0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20, // 500000 microseconds
		96, 0xFF, 0x51, 3, 0x03, 0xD0, 0x90, // 250000 from the second quarter note on
		0, 0xFF, 0x2F, 0,
	}
	notes := []u8 {
		0, 0xC2, 40,
		0, 0xF0, 5, 0x7E, 0, 9, 1, 0xF7,
		0, 0x92, 60, 100,
		96, 60, 0, // the end of it, a quarter note later
		0x81, 0x40, 62, 90, // 192 ticks after that
		0, 0xFF, 0x2F, 0,
	}
	events := events_of(t, file_of(1, 96, conductor, notes))
	testing.expect_value(t, len(events), 4)
	testing.expect_value(t, events[0], midi.Event{0, .Program, 2, 40, 0})
	testing.expect_value(t, events[1], midi.Event{0, .Note_On, 2, 60, 100})
	testing.expect_value(t, events[2], midi.Event{24000, .Note_Off, 2, 60, 0})
	testing.expect_value(t, events[3], midi.Event{48000, .Note_On, 2, 62, 90})

	testing.expect_value(t, midi.open(&g_player, file_of(1, 96, conductor, notes)), midi.Error.None)
	testing.expect_value(t, midi.title_text(&g_player.song), "Soné")
	testing.expect_value(t, g_player.total, 48000 + midi.TAIL)

	// 25 pictures a second with 40 parts are milliseconds, whatever the tempo is.
	exact := events_of(t, file_of(0, 0xE728, {0, 0xFF, 0x51, 3, 1, 0, 0, 0x87, 0x68, 0x90, 60, 1}))
	testing.expect_value(t, exact[0].frame, 48000)
	// Of format 2, one track after the other
	turns := events_of(t, file_of(2, 96, {96, 0x90, 60, 1}, {96, 0x90, 61, 1}))
	testing.expect_value(t, len(turns), 2)
	testing.expect_value(t, turns[1].frame, 48000)
}

// A track ends where it makes no sense, and the other one goes on.
@(test)
midi_damaged :: proc(t: ^testing.T) {
	good := []u8{0, 0x90, 60, 1, 0, 61, 1, 0, 0xFF, 0x2F, 0}
	for bad in ([][]u8 {
		{0, 60, 1}, // nothing says what these are
		{0, 0x90, 60}, // breaks off
		{0, 0x90, 60, 0x91}, // no data
		{0, 0xF1, 0}, // not for files
		{0x80, 0x80, 0x80, 0x80, 0, 0x90, 60, 1}, // a number that is too long
		{0, 0xFF, 1, 100, 0}, // a text that is longer than the track
		{0, 0xFF, 1, 0, 0, 60, 1}, // what stands between them ends the status, too
		{},
	}) {
		testing.expect_value(t, len(events_of(t, file_of(1, 96, bad, good))), 2)
	}
	song: midi.Song
	for bytes in ([][]u8{nil, {'M', 'T', 'h', 'd'}, file_of(0, 0, good), file_of(3, 96, good), file_of(1, 96)}) {
		testing.expect_value(t, midi.song_open(&song, bytes), midi.Error.Not_Midi)
	}
	testing.expect_value(t, midi.open(&g_player, file_of(0, 96, {0, 0xC0, 1})), midi.Error.No_Notes)

	// Whatever is wrong, it comes to an end, and nothing crashes.
	whole := file_of(1, 96, {0, 0xC0, 5, 0, 0x90, 60, 100, 0, 0xE0, 0, 0x50, 48, 0x80, 60, 0}, good, {0, 0x99, 42, 90, 0, 46, 80, 9, 0xB9, 7, 10, 0, 0xFF, 0x2F, 0})
	broken := make([]u8, len(whole), context.temp_allocator)
	for _ in 0 ..< 300 {
		copy(broken, whole)
		for _ in 0 ..< 1 + rand.int_max(4) {
			broken[14 + rand.int_max(len(broken) - 14)] = u8(rand.int_max(256))
		}
		if midi.open(&g_player, broken[:len(broken) - rand.int_max(8)]) == .None {
			midi.run(&g_player, g_part[:512])
			midi.seek(&g_player, g_player.total)
			midi.run(&g_player, g_part[:512])
		}
	}
}

// A note begins and ends when it should, and it is as if nothing had been played after going back.
@(test)
midi_plays :: proc(t: ^testing.T) {
	bytes := file_of(0, 96, {96, 0x90, 69, 100, 96, 0x80, 69, 0})
	testing.expect_value(t, midi.open(&g_player, bytes), midi.Error.None)
	peak_of :: proc(from, count: int) -> (peak: int) {
		midi.seek(&g_player, 0)
		for at := 0; at < from + count; at += len(g_part) {
			midi.run(&g_player, g_part[:])
			for frame, i in g_part {
				if at + i >= from && at + i < from + count {
					peak = max(peak, abs(int(frame.x)))
				}
			}
		}
		return
	}
	testing.expect_value(t, peak_of(0, 24000 - midi.BLOCK), 0)
	loud := peak_of(24000, 24000)
	testing.expect(t, loud > 1000)
	testing.expect_value(t, peak_of(24000, 24000), loud)
	testing.expect(t, peak_of(48000 + midi.TAIL - 4800, 4800) < loud / 100)
}

// Any number of messages at one moment changes a channel only once, and what the last of them say counts.
@(test)
midi_many :: proc(t: ^testing.T) {
	track := make([dynamic]u8, context.temp_allocator)
	append(&track, 0, 0x90, 60, 100)
	for i in 0 ..< 4000 {
		value := u8(i & 127)
		append(&track, 0, 0xB0, 7, value, 0, 0xE0, value, 64, 0, 0xC0, value, 0, 0xB0, 123, 0)
	}
	append(&track, 0, 0xB0, 7, 90, 0, 0xE0, 0, 64, 0, 0xC0, 5, 96, 0x90, 69, 100, 96, 69, 0)
	testing.expect_value(t, midi.open(&g_player, file_of(0, 96, track[:])), midi.Error.None)
	before := g_player.settled
	midi.run(&g_player, g_part[:midi.BLOCK])
	testing.expect_value(t, g_player.settled - before, 3) // the bend as the note ends, then the instrument and the bend
	before = g_player.settled
	midi.seek(&g_player, g_player.total)
	testing.expect(t, g_player.settled - before <= 2 * 16)

	// From there on it is as if only the last ones had been there.
	parts: [2][4096]synth.Frame
	for &part, i in parts {
		if i == 1 {
			few := file_of(0, 96, {0, 0xB0, 7, 90, 0, 0xC0, 5, 96, 0x90, 69, 100, 96, 69, 0})
			testing.expect_value(t, midi.open(&g_player, few), midi.Error.None)
		}
		midi.seek(&g_player, 24000)
		midi.run(&g_player, part[:])
	}
	testing.expect(t, parts[0] != {})
	testing.expect(t, parts[0] == parts[1])
}
