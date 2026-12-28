#+vet !unused-procedures
package lib_alarms

import "lib:ipc"
import "lib:math"
import "lib:sys"

// Three soft bells going up, and a rest. Rings again and again until chime_stop, or until RING_US are over. All of these do
// nothing with a sound of nil, as there may be no sound card.

RING_US :: u64(60_000_000) // our choice

CHIME_FRAMES :: 2 * ipc.AUDIO_RATE // our choice, as is all of how it sounds
CHIME_LOUD   :: 5500
CHIME_FADE   :: 0.35 // seconds until a note is at 1/e
CHIME_APART  :: ipc.AUDIO_RATE / 5

g_chime: [CHIME_FRAMES]ipc.Frame
g_chime_made: bool
g_chime_at: int // frames written since it began
g_chime_end: int // so many are to be

// `rang` is whether it does already, for another one. `once`: only the three bells
chime_start :: proc "contextless" (sound: ^ipc.Audio_Stream, peer: sys.Handle, rang := false, once := false) {
	g_chime_at = g_chime_at % CHIME_FRAMES if rang else 0 // it goes on, and for a whole minute from here
	g_chime_end = CHIME_FRAMES if once else int(RING_US / 1_000_000) * ipc.AUDIO_RATE
	#assert(int(RING_US / 1_000_000) * ipc.AUDIO_RATE % CHIME_FRAMES == 0)
	if sound != nil && !g_chime_made {
		g_chime_made = true
		for hz, i in ([3]f64{783.99, 987.77, 1174.66}) { // G5, B5, D6
			bell_add(g_chime[i * CHIME_APART:], hz, CHIME_LOUD)
			bell_add(g_chime[i * CHIME_APART:], 2 * hz, CHIME_LOUD / 4)
		}
	}
	chime_feed(sound, peer)
}

// A sine that fades away, each sample from the two before it: y[n] = 2 r cos(w) y[n-1] - r^2 y[n-2]. It begins and
// ends at 0, so there is no click.
@(private)
bell_add :: proc "contextless" (frames: []ipc.Frame, hz, loud: f64) {
	turn := math.TAU * hz / ipc.AUDIO_RATE
	fade := math.exp(-1 / (CHIME_FADE * ipc.AUDIO_RATE))
	last, sample := 0.0, loud * fade * math.sin(turn)
	for i in 1 ..< len(frames) {
		frames[i] += i16(sample * f64(len(frames) - i) / f64(len(frames)))
		last, sample = sample, 2 * fade * math.cos(turn) * sample - fade * fade * last
	}
}

// Call it whenever the program wakes. The sound service wakes it as often as it has taken something.
chime_feed :: proc "contextless" (sound: ^ipc.Audio_Stream, peer: sys.Handle) {
	for sound != nil && g_chime_at < g_chime_end {
		written := ipc.audio_write(sound, peer, g_chime[g_chime_at % CHIME_FRAMES:])
		if written == 0 {
			break
		}
		g_chime_at += written
	}
}

chime_stop :: proc "contextless" (sound: ^ipc.Audio_Stream) {
	g_chime_at = g_chime_end
	if sound != nil {
		ipc.audio_take_back(sound)
	}
}
