#+vet !unused-procedures
/*
Instruments: from notes to samples, for programs that make their own music. The caller owns all memory and says when; nothing
here takes more time than the frames it is asked for. Services 82

  synth.odin   the voices together: beginning and ending notes
  voice.odin   one note: waves, samples, envelopes, a filter
  wave.odin    waves without aliases
  effect.odin  chorus, echo, room, and a limiter
  patch.odin   what an instrument sounds like, also as text
  bank.odin    instruments that are there from the start
  fm.odin      the chip of the AdLib card, which stands for itself
*/
// [doc:services/82#82]
package synth

RATE        :: 48_000 // samples in a second, as they are played
VOICES_MOST :: 32 // our choice: notes at once
@(private)
LOUD        :: 0.3 // our choice: of the loudest note, so that about four sound at once before the limiter has to do anything
DELAY       :: 2 * LIMITER_FRAMES // frames that everything is late, for the limiter
@(private)
VOICES_SPARE :: 8 // more, in which those fade away that had to stop for another

Frame :: [2]i16 // the same as in lib:ipc, which only runs on Ragnarök

Note :: distinct u32 // one that sounds. 0 is none, and an old one does nothing

Synth :: struct {
	volume:  f32, // of all, 0 to 1
	pitch:   f32, // of all, in semitones: what the wheel of a keyboard bends
	// The rest is ours.
	voices:  [VOICES_MOST + VOICES_SPARE]Voice,
	last:    Note,
	chorus:  Chorus,
	echo:    Echo,
	room:    Room,
	limiter: Limiter,
	loud:    i64, // the volume as it is, of 1 << 16
	silent:  int, // frames since anything sounded
	block:   int, // frames that were made of the one of now
}

// Before anything else. The first call in a program takes some milliseconds for the waves.
open :: proc "contextless" (s: ^Synth) {
	waves_make()
	s^ = {volume = 1, loud = 1 << 16}
	s.limiter.from, s.limiter.to, s.limiter.fits = 1 << 16, 1 << 16, 1 << 16
	echo_set(s, RATE * 3 / 8, 45)
	room_set(s, 1.8)
}

// How far one echo is from the next, and how much of each comes back.
echo_set :: proc "contextless" (s: ^Synth, frames, percent: int) {
	s.echo.frames = clamp(frames, 64, ECHO_MOST)
	s.echo.back = i32(clamp(percent, 0, 80) * 65536 / 100)
}

// How long a sound stays in the room until it is 60 dB softer.
room_set :: proc "contextless" (s: ^Synth, seconds: f32) {
	room_tune(&s.room, clamp(seconds, 0.2, 10))
}

/*
Begins a note. `key` is that of a piano, 69 the A of 440 Hz, and may lie between two; `loud` is 0 to 1. The patch and the
sample stay with the caller and must be there as long as the note sounds. If an instrument is `Solo`, its last note ends. `from`: the frame
of the sample that it begins with.
*/
note_start :: proc "contextless" (s: ^Synth, patch: ^Patch, key: f32, loud: f32 = 1, sample: ^Sample = nil, from := 0) -> Note {
	slid := clamp(key, 0, 127)
	latest: ^Voice
	sounding := 0
	for &v in s.voices {
		if v.number == 0 || v.level.stage == .Cut {
			continue
		}
		sounding += 1
		if v.patch == patch && (latest == nil || v.number > latest.number) {
			latest = &v
		}
	}
	if latest != nil && patch.values[.Glide] > 0 {
		slid = latest.slid
	}
	if patch.values[.Solo] != 0 {
		for &v in s.voices {
			if v.number != 0 && v.patch == patch && v.level.stage != .Cut {
				v.level.stage = .Cut
				sounding -= 1
			}
		}
	}
	if sounding >= VOICES_MOST {
		voice_worst(s, false).level.stage = .Cut
	}
	free: ^Voice
	for &v in s.voices {
		if v.number == 0 {
			free = &v
			break
		}
	}
	if free == nil { // many at the same moment: one of those that fade away does not get to its end
		free = voice_worst(s, true)
	}
	s.last += 1
	s.last = max(s.last, 1)
	free^ = {
		number = s.last,
		patch  = patch,
		sample = sample if sample != nil && len(sample.frames) > 0 else nil,
		key    = clamp(key, 0, 127),
		slid   = slid,
		fallen = 1 if patch.values[.Drop] != 0 else 0,
		loud   = clamp(loud, 0, 1) * LOUD,
		sample_at = u64(max(from, 0)) << 32,
		level  = {stage = .Attack},
		tone   = {stage = .Attack},
		noise  = u32(s.last) * 0x9E3779B9 | 1,
	}
	return s.last
}

// The softest that is released, or else the oldest one. With `cut` the softest of those that are cut off already.
@(private)
voice_worst :: proc "contextless" (s: ^Synth, cut: bool) -> (worst: ^Voice) {
	for &v in s.voices {
		if v.number == 0 || (v.level.stage == .Cut) != cut {
			continue
		}
		if worst == nil {
			worst = &v
			continue
		}
		released, other := v.level.stage == .Release, worst.level.stage == .Release
		if released != other {
			worst = &v if released else worst
		} else if released || cut {
			worst = &v if v.level.value < worst.level.value else worst
		} else {
			worst = &v if v.number < worst.number else worst
		}
	}
	return worst if worst != nil else &s.voices[0]
}

// The key goes up: the note fades away as its instrument says.
note_end :: proc "contextless" (s: ^Synth, note: Note) {
	if v := voice_of(s, note); v != nil && v.level.stage != .Cut {
		v.level.stage, v.tone.stage = .Release, .Release
	}
}

// Goes to another key without beginning again.
note_tune :: proc "contextless" (s: ^Synth, note: Note, key: f32) {
	if v := voice_of(s, note); v != nil {
		v.key = clamp(key, 0, 127)
	}
}

// How loud it is from now on, 0 to 1 as in `note_start`.
note_loud :: proc "contextless" (s: ^Synth, note: Note, loud: f32) {
	if v := voice_of(s, note); v != nil {
		v.loud = clamp(loud, 0, 1) * LOUD
	}
}

note_is_there :: proc "contextless" (s: ^Synth, note: Note) -> bool {
	return voice_of(s, note) != nil
}

@(private)
voice_of :: proc "contextless" (s: ^Synth, note: Note) -> ^Voice {
	for &v in s.voices {
		if note != 0 && v.number == note {
			return &v
		}
	}
	return nil
}

// All notes, or those of one patch. `now` leaves them 4 ms, as when the patch goes away.
notes_end :: proc "contextless" (s: ^Synth, patch: ^Patch = nil, now := false) {
	for &v in s.voices {
		if v.number != 0 && (patch == nil || v.patch == patch) && v.level.stage != .Cut {
			v.level.stage, v.tone.stage = .Cut if now else .Release, .Release
		}
	}
}

// How many notes sound, those that fade away included.
notes_count :: proc "contextless" (s: ^Synth) -> (count: int) {
	for v in s.voices {
		count += int(v.number != 0)
	}
	return
}

// Whether nothing would be heard until the next note, so nobody needs to call `run`.
is_silent :: proc "contextless" (s: ^Synth) -> bool {
	return s.silent > 2 * DELAY && notes_count(s) == 0
}

// The next frames, as many as are wanted. A note that is to begin or end at a frame needs a call up to there.
// Blocks end at each BLOCK frames since `open`, so calls that end at such places make the same as one for all of it.
run :: proc "contextless" (s: ^Synth, frames: []Frame) {
	left := frames
	for len(left) > 0 {
		part := left[:min(len(left), BLOCK - s.block)]
		left = left[len(part):]
		s.block = (s.block + len(part)) % BLOCK
		sums: [BLOCK][2]i32
		sends: [Send][BLOCK]i32
		sounds := false
		for &v in s.voices {
			if v.number == 0 {
				continue
			}
			sounds = true
			voice: [BLOCK]i32
			gains := voice_run(&v, voice[:len(part)], s.pitch)
			voice_mix(&v, voice[:len(part)], gains, &sums, &sends)
			if v.level.stage == .Off {
				v = {}
			}
		}
		chorus_run(&s.chorus, sends[.Chorus][:len(part)], &sums)
		echo_run(&s.echo, sends[.Echo][:len(part)], &sums)
		room_run(&s.room, sends[.Room][:len(part)], &sums)
		if sounds || s.chorus.left > 0 || s.echo.left > 0 || s.room.left > 0 {
			s.silent = 0
		} else {
			s.silent = min(s.silent + len(part), RATE)
		}
		wanted := i64(clamp(s.volume, 0, 1) * (1 << 16))
		s.loud += (wanted - s.loud) / 32 if abs(wanted - s.loud) > 32 else wanted - s.loud
		limiter_run(&s.limiter, sums[:len(part)], part, s.loud)
	}
}