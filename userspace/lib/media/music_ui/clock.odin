#+vet !unused-procedures
/*
What the programs that make music have in common: when a sound is heard, a picture of it, the letter keys as a piano, sliders
for a patch of lib:media/synth, .synth files, and writing WAV and FLAC files. Services 85

  clock.odin    what is heard now
  letters.odin  from the keys of the keyboard to notes
  knobs.odin    sliders for all that makes up a sound, scrolling, and buttons in rows
  envelope.odin the envelopes of a sound, to pull
  file.odin     what programs write and read
*/
// [doc:services/85#85]
package music_ui

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:media/synth"
import "lib:ui/app"
import "lib:ui/theme"

/*
What is written into the stream now is heard some 170 ms later (Services 6.3), so whatever shows the sound, or asks what a player
has listened to, goes by `frame_heard`.
*/
// [doc:services/06#6]

AHEAD      :: 1024 // our choice: frames that wait for the mixer. It takes that many at once, so less would leave gaps
AHEAD_FILE :: 16 * 1024 // the same while a file is read or written, where one step can take 150 ms

@(private)
g_ahead := AHEAD

@(private="file")
g_taken_us: u64 // when the mixer took something last
@(private="file")
g_taken_count: u64 // and what it had by then

// The frame of the stream that is heard now. The mixer takes 21 ms at once, and in between the clock goes on.
frame_heard :: proc "contextless" () -> int {
	if app.g_sound == nil {
		return 0
	}
	taken, now := intrinsics.atomic_load(&app.g_sound.read.count), ipc.now_us()
	if taken != g_taken_count {
		g_taken_count, g_taken_us = taken, now
	}
	return int(taken) - ipc.MIX_FRAMES - ipc.CARD_FRAMES + int(min((now - g_taken_us) * synth.RATE / 1_000_000, AHEAD))
}

// How late the sound is behind the keys, in frames
delay :: proc "contextless" () -> int {
	return int(app.g_sound.written.count) - frame_heard() + synth.DELAY if app.g_sound != nil else 0
}

// How many frames should be written now, so that nothing is missing and no more waits than has to
frames_wanted :: proc "contextless" () -> int {
	s := app.g_sound
	return max(g_ahead - int(s.written.count - intrinsics.atomic_load(&s.read.count)), 0) if s != nil else 0
}

// The wave that is heard now, both sides together
scope_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, silent: bool) {
	middle := r.y + r.h / 2
	draw.hline(to, r.x, middle, r.w, theme.BORDER)
	s := app.g_sound
	if s == nil || silent || r.w < 2 {
		return
	}
	first := max(frame_heard() - synth.RATE / 10, 0)
	at := first
	for i in first ..< first + 1600 { // the picture stands still if it always begins where the wave rises
		if s.frames[i % ipc.STREAM_FRAMES].x < 0 && s.frames[(i + 1) % ipc.STREAM_FRAMES].x >= 0 {
			at = i
			break
		}
	}
	loudest := 6000 // our choice: what is softer than that looks so
	for x in 0 ..< r.w {
		frame := s.frames[(at + x * 2) % ipc.STREAM_FRAMES]
		loudest = max(loudest, abs(int(frame.x) + int(frame.y)))
	}
	clipped := draw.clipped(to, r)
	last := middle
	for x in 0 ..< r.w {
		frame := s.frames[(at + x * 2) % ipc.STREAM_FRAMES]
		y := middle - (int(frame.x) + int(frame.y)) * (r.h - 2) / (2 * loudest)
		if x > 0 {
			draw.line(clipped, {r.x + x - 1, last}, {r.x + x, y}, theme.ACCENT)
		}
		last = y
	}
}
