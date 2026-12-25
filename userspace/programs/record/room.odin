package record

import "lib:ipc"
import "lib:ui"

// How long a recording still fits on the disk. Services 54.12

@(private="file")
ROOM_US :: u64(2_000_000) // our choice: between two looks while something is kept
ROOM_WARN_S :: u64(60) // our choice

g_room: ipc.Fs_Room // `total` 0: not known

room_read :: proc "contextless" () {
	if g_videos[1] != nil { // the one that has the right to ask
		g_room, _ = ipc.fs_room(g_videos[1])
	}
}

room_step :: proc "contextless" (now: u64) {
	@(static) next_us: u64
	if keeping() && now >= next_us {
		next_us = now + ROOM_US
		room_read()
	}
}

// At the rate of the pictures in memory, or without any how much is free.
room_text :: proc "contextless" (now: u64) -> (text: ui.Phrase, warns: bool) {
	if g_room.total == 0 {
		return
	}
	span := now - min(now, g_frame[g_frame_first % FRAMES_MOST].at_us) if keeping() && g_frame_first < g_frame_end else 0
	if span < 1_000_000 {
		tenths := g_room.free * 10 / (1 << 20)
		big := tenths >= 10240
		tenths = tenths / 1024 if big else tenths
		ui.phrase_number(&text, tenths / 10)
		ui.phrase_add(&text, ".")
		ui.phrase_number(&text, tenths % 10)
		ui.phrase_add(&text, " GiB free" if big else " MiB free")
		return
	}
	a_second := kept_bytes() * 1000 / (span / 1000) + (ipc.AUDIO_RATE * 2 if g_tap != nil else 0)
	seconds := g_room.free / max(a_second, 1)
	ui.phrase_add(&text, "Room for ")
	if seconds >= 3600 {
		ui.phrase_number(&text, min(seconds / 3600, 999))
		ui.phrase_add(&text, " h ")
		ui.phrase_number(&text, seconds / 60 % 60)
		ui.phrase_add(&text, " min")
	} else {
		seconds_add(&text, seconds * 1_000_000)
	}
	return text, seconds < ROOM_WARN_S
}