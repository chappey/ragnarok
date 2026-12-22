// The monitor's tone command: a quiet 440 Hz sine for one second. Drivers 9.4
package kernel

import "kernel:arch"
import "kernel:audio"
import "kernel:display"

TONE_FRAMES    :: audio.RATE // a second
TONE_FADE      :: audio.RATE / 100 // 10 ms in and out, so that it does not click
TONE_AMPLITUDE :: 4096 // an eighth of full scale
TONE_STEP      :: 61_834_542 // 2 sin(pi * 440 / RATE), times 2^30

monitor_tone :: proc "contextless" (_: []string) {
	if !audio.present() {
		complain("No audio output\n")
		return
	}
	@(static) chunk: [4096]audio.Frame // 85 ms, so that one push gets well ahead
	// Two numbers that turn around each other draw a circle, so one of them is a sine.
	sine, cosine := i64(0), i64(TONE_AMPLITUDE) << 16
	for start := 0; start < TONE_FRAMES; start += len(chunk) {
		frames := chunk[:min(len(chunk), TONE_FRAMES - start)]
		for &frame, i in frames {
			at := start + i
			loud := min(at, TONE_FRAMES - 1 - at, TONE_FADE)
			frame = i16((sine >> 16) * i64(loud) / TONE_FADE)
			sine += cosine * TONE_STEP >> 30
			cosine -= sine * TONE_STEP >> 30
		}
		for sent := audio.push(frames); sent < len(frames); sent += audio.push(frames[sent:]) {
			if !audio.room_wait(arch.tsc_us() + 1_000_000) {
				display.out_puts("The audio output does not take any more\n")
				return
			}
		}
	}
}
