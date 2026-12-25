package tracker

import "lib:app"
import "lib:ipc"
import "lib:song"
import "lib:studio"
import "lib:synth"
import "lib:wave"

// The song as a WAV file, written in short parts while one goes on.

WAV_TAIL_MOST :: 12 * synth.RATE // our choice: for the last notes

// The head of a WAV file cannot say more than 4 GiB, which no song needs.
#assert((song.FRAMES_MOST + WAV_TAIL_MOST + STEP) * size_of(synth.Frame) + wave.HEAD_BYTES <= max(u32))

@(private="file")
STEP :: 512 // frames that are made at once

g_wav: struct {
	wav:    studio.Wav,
	copied: song.Song, // as it was
	voices: synth.Synth,
	player: song.Player,
	tail:   int, // frames since its end
}
g_wav_asked: bool

// Asks where to, or gives up the one that is being written.
wav_begin :: proc "contextless" () {
	if g_wav.wav.runs {
		studio.wav_stop(&g_wav.wav)
		message_set("The WAV file was given up")
		return
	}
	name: [song.TITLE_BYTES + 8]u8
	title := song.title_text(&g_song)
	count := copy(name[:], title if title != "" else "my song")
	for &c in name[:count] {
		switch c {
		case 0 ..< ' ', '/', '\\', ':', '*', '?', '"', '<', '>', '|': c = '-' // no file can be called that
		}
	}
	count += copy(name[count:], ".wav")
	if app.choose_save(string(name[:count]), ".wav") { // or the user is still to choose something else
		g_wav_asked = true
	}
}

// From the start to where it would play a row again, without the tracks that are off
wav_write :: proc "contextless" (file: app.Folder) {
	w := &g_wav
	w.copied, w.tail = g_song, 0
	synth.open(&w.voices)
	w.player = {muted = g_player.muted}
	song.start(&w.player, &w.copied, &w.voices, 0, 0)
	w.player.once = true
	if error := studio.wav_begin(&w.wav, file); error != .None {
		message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
	}
}

// A short part of the work
wav_step :: proc "contextless" () {
	w := &g_wav
	if !w.wav.runs {
		return
	}
	frames: [STEP]synth.Frame
	for until := ipc.now_us() + 8000; ipc.now_us() < until; {
		song.run(&w.player, frames[:])
		w.tail += len(frames) if w.player.ended else 0
		if !studio.wav_put(&w.wav, frames[:]) || w.player.ended && (synth.is_silent(&w.voices) || w.tail >= WAV_TAIL_MOST) {
			if error := studio.wav_end(&w.wav); error != .None {
				message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
			} else {
				message_set("Wrote ", studio.folder_name(&w.wav.file))
			}
			return
		}
	}
}

wav_percent :: proc "contextless" () -> int {
	p := &g_wav.player
	return 100 if p.ended else (p.place * song.ROWS + p.row) * 100 / (g_wav.copied.order_count * song.ROWS)
}
