#+vet !unused-procedures
package game

import "base:intrinsics"
import "lib:ipc"
import "lib:ui/app"

// Up to 16 sounds at once and music, mixed a little ahead of what is heard. `next` does that, so a game that is late
// by more than LEAD is heard to be. Without --audio or without a card all of these do nothing.

VOICES_MOST :: 16 // our choice: the oldest one stops for another
@(private)
LEAD        :: ipc.AUDIO_RATE / 10 // frames, our choice: more than the service takes at once
@(private)
LEAD_US     :: 1_000_000 * LEAD / ipc.AUDIO_RATE
@(private)
CHUNK       :: 512

Sound :: struct {
	samples: []i16, // one channel. They belong to the program
	rate:    int, // in a second
}

Voice :: distinct u32 // one sound that plays. 0 is none, and an old one does nothing

@(private)
g_voices: [VOICES_MOST]struct {
	sound:    Sound,
	at, step: u64, // samples, 32.32
	loud:     [2]i32, // left and right, of 1 << 16
	loops:    bool,
	number:   Voice, // 0: it is free
}
@(private)
g_voice_last: Voice
@(private)
g_music: proc "contextless" (frames: []ipc.Frame)
@(private)
g_music_loud: i32
@(private)
g_silent: bool // what was written ahead is taken back

// `pan` is from -1, left, to 1. `speed` changes the pitch with it.
sound_play :: proc "contextless" (sound: Sound, volume: f32 = 1, pan: f32 = 0, speed: f32 = 1, loops := false) -> Voice {
	if app.g_sound == nil || len(sound.samples) == 0 || sound.rate <= 0 {
		return 0
	}
	free := &g_voices[0]
	for &voice in g_voices {
		if voice.number == 0 {
			free = &voice
			break
		}
		if voice.number < free.number {
			free = &voice
		}
	}
	g_voice_last += 1
	free^ = {
		sound  = sound,
		step   = u64(f64(sound.rate) * f64(max(speed, 0)) / ipc.AUDIO_RATE * (1 << 32)),
		loud   = loud_of(volume, pan),
		loops  = loops,
		number = g_voice_last,
	}
	return g_voice_last
}

// For something that moves
sound_move :: proc "contextless" (voice: Voice, volume, pan: f32) {
	for &v in g_voices {
		if voice != 0 && v.number == voice {
			v.loud = loud_of(volume, pan)
		}
	}
}

sound_stop :: proc "contextless" (voice: Voice) {
	for &v in g_voices {
		if voice != 0 && v.number == voice {
			v.number = 0
		}
	}
}

sound_is_playing :: proc "contextless" (voice: Voice) -> bool {
	for v in g_voices {
		if voice != 0 && v.number == voice {
			return true
		}
	}
	return false
}

// Whoever makes music fills frames when asked, such as a synthesizer. nil: none
music_play :: proc "contextless" (fill: proc "contextless" (frames: []ipc.Frame), volume: f32 = 1) {
	g_music, g_music_loud = fill, i32(clamp(volume, 0, 1) * (1 << 16))
}

@(private)
loud_of :: proc "contextless" (volume, pan: f32) -> [2]i32 {
	loud := clamp(volume, 0, 1) * (1 << 16)
	return {i32(loud * clamp(1 - pan, 0, 1)), i32(loud * clamp(1 + pan, 0, 1))}
}

// Mixes as much as is missing of LEAD. True if there will be more.
@(private)
sound_fill :: proc "contextless" () -> (plays: bool) {
	s := app.g_sound
	if s == nil {
		return
	}
	if is_paused() {
		if !g_silent {
			ipc.audio_take_back(s)
			g_silent = true
		}
		return
	}
	g_silent = false
	plays = g_music != nil
	for voice in g_voices {
		plays |= voice.number != 0
	}
	if !plays {
		return
	}
	waits := int(s.written.count - intrinsics.atomic_load(&s.read.count))
	frames: [CHUNK]ipc.Frame
	for waits < LEAD {
		chunk := frames[:min(LEAD - waits, CHUNK)]
		mix(chunk)
		if ipc.audio_write(s, app.g_sound_peer, chunk) < len(chunk) {
			return
		}
		waits += len(chunk)
	}
	return
}

@(private)
mix :: proc "contextless" (frames: []ipc.Frame) {
	for &frame in frames {
		frame = 0
	}
	if g_music != nil {
		g_music(frames)
	}
	sums: [CHUNK][2]i32
	for frame, i in frames {
		sums[i] = {i32(frame.x) * g_music_loud >> 16, i32(frame.y) * g_music_loud >> 16}
	}
	for &v in g_voices {
		if v.number == 0 {
			continue
		}
		count := u64(len(v.sound.samples))
		for &sum in sums[:len(frames)] {
			at := v.at >> 32
			if at >= count {
				if !v.loops {
					v.number = 0
					break
				}
				v.at -= count << 32
				at = v.at >> 32 % count
			}
			// Between two samples: linear interpolation
			a, b := i32(v.sound.samples[at]), i32(v.sound.samples[min(at + 1, count - 1)])
			sample := a + (b - a) * i32(u32(v.at) >> 18) >> 14
			sum += {sample * (v.loud.x >> 4) >> 12, sample * (v.loud.y >> 4) >> 12}
			v.at += v.step
		}
	}
	for &frame, i in frames {
		frame = {i16(clamp(sums[i].x, -32768, 32767)), i16(clamp(sums[i].y, -32768, 32767))}
	}
}
