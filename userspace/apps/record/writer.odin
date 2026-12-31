package record

import "lib:ipc"
import "lib:media/mkv"
import "lib:strconv"
import "lib:strings"
import "lib:time"
import "lib:ui"

/*
A file of what is kept, written a little at a time while everything goes on. It is behind by the time that the sound
needs until it is known. A replay is the same with an end that is known from the start.
[doc:services/54-record#54] (54.4)
*/

MUX_BYTES :: 1 << 20 // our choice
PIECE     :: ipc.AUDIO_RATE / 20 // our choice: sound in one packet, 50 ms
STEP_US   :: u64(20_000) // our choice: written between two looks at the keys
NAMES     :: 100 // our choice: that are tried

Writer :: struct {
	active:    bool,
	is_placed: bool, // it has its first picture, so all below is known
	from_us:   u64, // where the file starts
	end_us:    u64, // 0: not known yet
	frame:     u64, // the next picture
	sound:     u64, // the place of the next piece
	wrong:     string,
	files:     ^ipc.Files,
	name:      ipc.Record_Name,
	work:      ^Work,
}

Work :: struct {
	muxer:  mkv.Muxer,
	save:   ipc.Save,
	buffer: [MUX_BYTES]u8,
}

g_recording, g_replay: Writer

// Without a `wish` the name is the time in UTC.
writer_begin :: proc "contextless" (w: ^Writer, files: ^ipc.Files, kind, wish: string) -> (wrong: string) {
	if files == nil {
		return "There is no folder for it"
	}
	w^ = {files = files}
	if error := name_find(w, kind, wish); error != .None {
		return ipc.fs_error_text(error)
	}
	w.work = (^Work)(ipc.memory_new(size_of(Work)))
	if error := ipc.save_begin(&w.work.save, files, name_text(&w.name)); error != .None {
		ipc.memory_free(([^]u8)(w.work), size_of(Work))
		return ipc.fs_error_text(error)
	}
	w.active = true
	g_note = {}
	return ""
}

name_text :: proc "contextless" (n: ^ipc.Record_Name) -> string {
	return string(n.bytes[:min(n.count, len(n.bytes))])
}

name_find :: proc "contextless" (w: ^Writer, kind, wish: string) -> ipc.Fs_Error {
	stem: ui.Phrase
	ending := ".mkv"
	if wish != "" {
		ending = "" if strings.ends_fold(wish, ".mkv") else ".mkv"
	} else {
		ui.phrase_add(&stem, kind)
		for part, i in time.date(ipc.now_unix()) {
			ui.phrase_add(&stem, "" if i == 0 else "_" if i == 3 else "-")
			ui.phrase_number(&stem, u64(part), 2)
		}
	}
	n := &w.name
	for number in 1 ..= NAMES {
		digits: [20]u8
		n.count = 0
		for part in ([5]string{wish, ui.phrase_text(&stem), "_" if number > 1 else "", strconv.format_u64(&digits, u64(number)) if number > 1 else "", ending}) {
			n.count += u32(copy(n.bytes[n.count:], part))
		}
		if error := ipc.fs_call(w.files, .Open, name_text(n)); error != .None {
			return .None if error == .Not_Found else error
		}
		if wish != "" {
			break // whoever has chosen a name wants that one, and nothing replaced
		}
	}
	return .Exists
}

// The first picture is there: from now on it is known what the file holds.
writer_place :: proc "contextless" (w: ^Writer) -> bool {
	if !w.is_placed {
		at := g_frame_first
		for at < g_frame_end && g_frame[at % FRAMES_MOST].at_us < w.from_us {
			at += 1
		}
		if at == g_frame_end {
			return false
		}
		w.frame, w.from_us, w.is_placed = at, g_frame[at % FRAMES_MOST].at_us, true
		w.sound = ipc.tap_place(w.from_us)
	}
	return true
}

writers_step :: proc "contextless" (now: u64) -> (busy: bool) {
	for w in ([2]^Writer{&g_recording, &g_replay}) {
		if !w.active {
			continue
		}
		if w == &g_recording && !w.is_placed && w.from_us == 0 {
			w.from_us = now // pictures from before that are of a replay
		}
		if !writer_place(w) {
			if w.end_us != 0 {
				w.wrong = "Nothing was recorded"
				writer_end(w)
			}
			continue
		}
		if w.work.muxer.track_count == 0 {
			writer_head(w)
		}
		until, more := now + STEP_US, true
		for more && ipc.now_us() < until {
			more = writer_step(w)
		}
		busy |= more
	}
	return
}

writer_head :: proc "contextless" (w: ^Writer) {
	m := &w.work.muxer
	mkv.mux_open(m, w.work.buffer[:])
	mkv.mux_track_add(m, {codec = .Mjpeg, width = g_size.x, height = g_size.y})
	if g_tap != nil {
		mkv.mux_track_add(m, {codec = .Pcm, rate = ipc.AUDIO_RATE, channels = 1, depth = 16})
	}
	put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		return ipc.save_put((^ipc.Save)(user_ptr), bytes)
	}
	patch :: proc "contextless" (user_ptr: rawptr, offset: u64, bytes: []u8) -> bool {
		return ipc.save_patch((^ipc.Save)(user_ptr), offset, bytes)
	}
	mkv.mux_begin(m, put, &w.work.save, patch)
}

// Writes the next packet, whichever is due first. False if there is none now, or if that was the end.
writer_step :: proc "contextless" (w: ^Writer) -> (more: bool) {
	m := &w.work.muxer
	if m.error != .None {
		writer_end(w)
		return false
	}
	f: Frame
	has_frame := w.frame < g_frame_end
	if has_frame {
		f = g_frame[w.frame % FRAMES_MOST]
		has_frame = w.end_us == 0 || f.at_us < w.end_us
	}
	sound_end := ipc.tap_place(w.end_us) if w.end_us != 0 else max(u64)
	if g_tap != nil && w.sound < sound_end && (!has_frame || w.sound <= ipc.tap_place(f.at_us)) {
		count := int(min(sound_end - w.sound, PIECE))
		if w.sound + u64(count) > g_sound_end {
			return false // not known yet
		}
		bytes: [PIECE * 2]u8
		for i in 0 ..< count {
			value := g_memory.sounds[(w.sound + u64(i)) % SOUNDS_MOST]
			bytes[2 * i], bytes[2 * i + 1] = u8(value), u8(value >> 8)
		}
		at := w.sound - ipc.tap_place(w.from_us)
		mkv.mux_packet(m, 1, (at * 1000 + ipc.AUDIO_RATE / 2) / ipc.AUDIO_RATE, bytes[:2 * count])
		w.sound += u64(count)
		return true
	}
	if has_frame {
		mkv.mux_packet(m, 0, (max(f.at_us, w.from_us) - w.from_us + 500) / 1000, g_memory.bytes[f.at:][:f.size])
		w.frame += 1
		return true
	}
	if w.end_us != 0 {
		writer_end(w)
	}
	return false
}

// Puts the file in its place. A disk that is full keeps what fitted: that can be played, only not searched as fast.
writer_end :: proc "contextless" (w: ^Writer) {
	save := &w.work.save
	if w.wrong == "" && w.work.muxer.error == .None {
		mkv.mux_end(&w.work.muxer, (w.end_us - w.from_us + 500) / 1000)
	}
	switch {
	case w.wrong != "": ipc.save_forget(save)
	case save.error == .Full:
		w.wrong = "The disk is full: the file ends early"
		if error := ipc.fs_call(w.files, .Keep); error != .None {
			w.wrong = ipc.fs_error_text(error)
		}
	case save.error != .None:
		w.wrong = ipc.fs_error_text(save.error)
		ipc.save_forget(save)
	case w.work.muxer.error != .None:
		w.wrong = mkv.mux_error_text(w.work.muxer.error)
		ipc.save_forget(save)
	case ipc.save_keep(save) != .None: w.wrong = ipc.fs_error_text(save.error)
	}
	if w.wrong != "" {
		g_message = w.wrong
		ipc.window_note(w.wrong, failed = true)
	} else {
		g_note = {}
		ui.phrase_add(&g_note, "Saved ", name_text(&w.name))
		g_capture.status.last = w.name
		ipc.window_note("Saved videos/", name_text(&w.name))
	}
	ipc.memory_free(([^]u8)(w.work), size_of(Work))
	w.active = false
	keeping_end()
}