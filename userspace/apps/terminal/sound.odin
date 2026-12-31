package terminal

import "lib:ipc"
import "lib:math"
import "lib:strconv"

// A note, through this terminal's own stream. [doc:services/06-audio#6]

TONE_FRAMES    :: ipc.AUDIO_RATE // a second
TONE_FADE      :: ipc.AUDIO_RATE / 100 // 10 ms in and out, so that it does not click
TONE_LEAD      :: ipc.AUDIO_RATE / 6 // what still plays when the prompt comes back
TONE_AMPLITUDE :: 4096 // an eighth of full scale

audio_there :: proc "contextless" () -> bool {
	return g_audio.stream != nil || error_write("There is no sound card\n")
}

// Plays them, and waits for room as long as it takes. False if it was cancelled.
play_frames :: proc "contextless" (frames: []ipc.Frame) -> bool {
	for sent := 0; sent < len(frames); {
		count := ipc.audio_write(g_audio.stream, g_audio.peer, frames[sent:], TONE_LEAD)
		sent += count
		if g_cancelled {
			return false
		}
		if count == 0 {
			wait()
		}
	}
	return true
}

command_tone :: proc "contextless" (args: []string) {
	hertz := u64(440)
	if len(args) == 1 {
		ok: bool
		if hertz, ok = strconv.parse_u64(args[0]); !ok || hertz < 20 || hertz > 4000 {
			error_write("From 20 to 4000 hertz\n")
			return
		}
	}
	if !audio_there() {
		return
	}
	turn := i64(2 * math.sin(math.PI * f64(hertz) / ipc.AUDIO_RATE) * (1 << 30))
	chunk: [1024]ipc.Frame
	// Two numbers that turn around each other draw a circle, so one of them is a sine.
	sine, cosine := i64(0), i64(TONE_AMPLITUDE) << 16
	for start := 0; start < TONE_FRAMES; start += len(chunk) {
		frames := chunk[:min(len(chunk), TONE_FRAMES - start)]
		for &frame, i in frames {
			at := start + i
			loud := min(at, TONE_FRAMES - 1 - at, TONE_FADE)
			frame = i16((sine >> 16) * i64(loud) / TONE_FADE)
			sine += cosine * turn >> 30
			cosine -= sine * turn >> 30
		}
		play_frames(frames) or_break
	}
}

command_vol :: proc "contextless" (args: []string) {
	percent, ok := strconv.parse_u64(args[0])
	if !ok || percent > 100 {
		error_write("From 0 to 100\n")
		return
	}
	if audio_there() && (g_audio.loud || error_write("Only the user can do that, at a prompt\n")) {
		g_audio.stream.volume = u32(percent) + 1
		ipc.audio_write(g_audio.stream, g_audio.peer, nil)
	}
}
