#+vet !unused-procedures
/*
Songs as trackers have them: patterns of notes on 16 tracks, an order in which they are played, and the instruments. Services 88

  song.odin       what a song is
  text.odin       reading and writing it as text
  recording.odin  recordings as sounds, and those as text
  player.odin     from a song to frames
*/
package song

import "lib:ini"
import "lib:synth"

// Our choices
TRACKS        :: 16
ROWS          :: 64 // of a pattern
PATTERNS_MOST :: 64
ORDER_MOST    :: 128
INSTRUMENTS   :: 64 // the first ones begin as those of lib:synth
VOLUME_MOST   :: 64 // as trackers have it
TITLE_BYTES   :: 32
TEMPO_LEAST   :: 32
TEMPO_MOST    :: 255
SPEED_MOST    :: 31

KEY_OFF   :: 1 // ends the note of the track
KEY_LEAST :: 12 // C-0. The others are those of lib:synth: 60 is C-4, the middle one of a piano
KEY_MOST  :: 127

Cell :: struct {
	key:        u8, // 0: nothing
	instrument: u8, // from 1 on. 0: the one before
	volume:     u8, // one more than it is. 0: nothing
	effect:     u8, // see `Effect`. There is none if both of these are 0
	value:      u8,
}

// The numbers are those that MOD files have used since the Amiga.
Effect :: enum u8 {
	Arpeggio     = 0x0, // two more notes, so many half tones above it, each a third of the time
	Slide_Up     = 0x1, // sixteenths of a half tone in each tick but the first
	Slide_Down   = 0x2,
	Slide_To     = 0x3, // the same, to the note beside it, which does not begin anew
	Volume_Slide = 0xA, // up by the first digit in each tick but the first, or down by the second one
	Order_Jump   = 0xB, // goes on there in the order, from 0
	Break        = 0xD, // goes on with the next pattern, in that row
	Speed        = 0xF, // ticks in a row up to 31, and above that the tempo
}

Pattern :: [ROWS][TRACKS]Cell

Song :: struct {
	title:       [TITLE_BYTES]u8,
	title_count: int,
	tempo:       int, // beats a minute, if a beat is 4 rows of 6 ticks
	speed:       int, // ticks in a row
	order:       [ORDER_MOST]u8, // patterns, from 0
	order_count: int, // at least 1
	patterns:    [PATTERNS_MOST]Pattern,
	patches:     [INSTRUMENTS]synth.Patch,
	samples:     [INSTRUMENTS]synth.Sample, // without frames: the instrument has none. See Recordings
}

// An empty one
reset :: proc "contextless" (s: ^Song) {
	s^ = {}
	s.tempo, s.speed, s.order_count = 125, 6, 1
	for &p, i in s.patches {
		p = patch_start(i)
	}
}

// What a sound is before anybody changes it
patch_start :: proc "contextless" (number: int) -> synth.Patch {
	return synth.preset(number) if number < synth.PRESETS else synth.patch_default()
}

title_text :: proc "contextless" (s: ^Song) -> string {
	return string(s.title[:s.title_count])
}

// As it can stand in a file
title_set :: proc "contextless" (s: ^Song, text: string) {
	s.title = {}
	s.title_count = copy(s.title[:], ini.value_fit(text, len(s.title)))
}

pattern_is_empty :: proc "contextless" (s: ^Song, number: int) -> bool {
	for &row in s.patterns[number] {
		if row != {} {
			return false
		}
	}
	return true
}

// The first one that is empty and that the order does not have, or -1.
pattern_free :: proc "contextless" (s: ^Song) -> int {
	for number in 0 ..< PATTERNS_MOST {
		used := false
		for in_order in s.order[:s.order_count] {
			used |= int(in_order) == number
		}
		if !used && pattern_is_empty(s, number) {
			return number
		}
	}
	return -1
}
