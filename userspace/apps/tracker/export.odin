package tracker

import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:media/wave"
import "lib:ui/app"

// The song as a WAV or FLAC file, written in short parts while one goes on.

EXPORT_TAIL_MOST :: 12 * synth.RATE // our choice: for the last notes

// The head of a WAV file cannot say more than 4 GiB, which no song needs.
#assert((song.FRAMES_MOST + EXPORT_TAIL_MOST + STEP) * size_of(synth.Frame) + wave.HEAD_BYTES <= max(u32))

@(private="file")
STEP :: 512 // frames that are made at once

g_export: struct {
	out:    music_ui.Export,
	copied: song.Song, // as it was
	voices: synth.Synth,
	player: song.Player,
	tail:   int, // frames since its end
}
g_export_asked: bool

// Asks where to, or gives up the one that is being written.
export_begin :: proc "contextless" () {
	if g_export.out.runs {
		music_ui.export_stop(&g_export.out)
		message_set("The file was given up")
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
	if app.choose_save(string(name[:count]), music_ui.EXPORT_ENDINGS) { // or the user is still to choose something else
		g_export_asked = true
	}
}

// From the start to where it would play a row again, without the tracks that are off
export_write :: proc "contextless" (file: app.Folder) {
	w := &g_export
	w.copied, w.tail = g_song, 0
	synth.open(&w.voices)
	w.player = {muted = g_player.muted}
	song.start(&w.player, &w.copied, &w.voices, 0, 0)
	w.player.once = true
	if wrong := music_ui.export_begin(&w.out, file); wrong != "" {
		message_set("Not written: ", wrong, wrong = true)
	}
}

// A short part of the work
export_step :: proc "contextless" () {
	w := &g_export
	if !w.out.runs {
		return
	}
	frames: [STEP]synth.Frame
	for until := ipc.now_us() + 8000; ipc.now_us() < until; {
		song.run(&w.player, frames[:])
		w.tail += len(frames) if w.player.ended else 0
		if !music_ui.export_put(&w.out, frames[:]) || w.player.ended && (synth.is_silent(&w.voices) || w.tail >= EXPORT_TAIL_MOST) {
			if error := music_ui.export_end(&w.out); error != .None {
				message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
			} else {
				message_set("Wrote ", music_ui.folder_name(&w.out.file))
			}
			return
		}
	}
}

export_percent :: proc "contextless" () -> int {
	p := &g_export.player
	return 100 if p.ended else (p.place * song.ROWS + p.row) * 100 / (g_export.copied.order_count * song.ROWS)
}
