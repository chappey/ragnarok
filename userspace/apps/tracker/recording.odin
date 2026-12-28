package tracker

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:media/wave"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// Recordings as sounds: from WAV and FLAC files into the song, and their part of the page of a sound. The memory for them is
// only there while a song has any.

g_recordings: ^song.Recordings

RECORDING_ENDINGS :: ".wav .flac"

// False if there is not enough memory.
recordings_open :: proc "contextless" () -> bool {
	if g_recordings == nil {
		if at, error := ipc.memory_try(size_of(song.Recordings)); error == .None {
			g_recordings = (^song.Recordings)(at)
		}
	}
	return g_recordings != nil
}

// The song has none any more, and undo cannot bring one back.
recordings_close :: proc "contextless" () {
	g_song.samples = {}
	if g_recordings != nil {
		ipc.memory_free(([^]u8)(g_recordings), size_of(song.Recordings))
		g_recordings = nil
	}
}

// While a file is written with the recordings of this song, no other can take its place.
recordings_are_held :: proc "contextless" () -> bool {
	if g_export.out.runs && song.has_recordings(&g_export.copied) {
		message_set("Wait until the file is written, or give it up with Ctrl+E", wrong = true)
		return true
	}
	return false
}

is_recording :: proc "contextless" (name: string) -> bool {
	return strings.ends_fold(name, ".wav") || strings.ends_fold(name, ".flac")
}

// -- Loading --

@(private="file")
Loader :: struct {
	unpacker: song.Unpacker,
	wave:     wave.Wave,
	file:     app.Folder,
	error:    ipc.Fs_Error,
}

@(private="file")
loading_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
	l := (^Loader)(user_ptr)
	data, error := ipc.fs_read(&l.file.files, offset, min(len(into), ipc.FILE_BYTES))
	if error != .None {
		l.error = error
	}
	app.g_meanwhile()
	return copy(into, data)
}

// Makes a sound of the file: the one that is shown, or else the first that nobody has touched yet.
recording_load :: proc "contextless" (file: app.Folder) {
	file := file
	defer ipc.files_leave(&file.files)
	number := g_instrument
	if !g_shows_sound {
		for number = synth.PRESETS; number < song.INSTRUMENTS; number += 1 {
			if len(g_song.samples[number].frames) == 0 && g_song.patches[number] == song.patch_start(number) {
				break
			}
		}
		if number == song.INSTRUMENTS {
			message_set("All sounds are taken. F3 shows one, and what is dropped then takes its place", wrong = true)
			return
		}
	}
	at, failed := ipc.memory_try(size_of(Loader))
	defer if failed == .None {
		ipc.memory_free(at, size_of(Loader))
	}
	if failed != .None || !recordings_open() {
		message_set("Not taken: not enough memory", wrong = true)
		return
	}
	music_ui.work_begin()
	defer music_ui.work_end()
	l := (^Loader)(at)
	l.file = file
	take, damaged, wrong := take_load(l)
	file = l.file // it may have been opened anew
	if wrong != "" {
		if g_recordings.count == 0 {
			recordings_close()
		}
		message_set("Not taken: ", wrong, wrong = true)
		return
	}

	heard_end_all()
	name := music_ui.folder_name(&file)
	name = name[:len(name) - (5 if strings.ends_fold(name, ".flac") else 4 if strings.ends_fold(name, ".wav") else 0)]
	g_instrument = number
	p := synth.patch_default()
	synth.param_set(&p, .Attack, 1)
	synth.param_set(&p, .Sustain, 100)
	recorded_set({.Take = i32(take) + 1, .Key = 6000, .Loop_Start = 0, .Loop_End = 0}, together = false)
	sound_set(p.values, together = false)
	synth.patch_name_set(&g_song.patches[number], name)
	message_set(synth.patch_name(&g_song.patches[number]), " is sound ", number_of(number + 1), ". Its file is damaged, and some is left out" if damaged else ". The letters play it, and F3 shows it")
}

// The recording as it is, but with one channel and 16 bits
@(private="file")
take_load :: proc "contextless" (l: ^Loader) -> (take: int, damaged: bool, wrong: string) {
	if error := ipc.fs_call(&l.file.files, .Open); error != .None {
		return 0, false, ipc.fs_error_text(error)
	}
	if l.file.channel.is_directory {
		return 0, false, "it is a folder"
	}
	size := l.file.channel.size
	d := &l.unpacker.decoder
	rate, channels, depth, stride := 0, 0, 0, 0
	total := u64(0)
	head: [4]u8
	loading_read(l, 0, head[:])
	is_wave := string(head[:]) == "RIFF"
	if is_wave {
		w := &l.wave
		if wrong = wave.open(w, loading_read, l, size, &l.unpacker.samples); wrong != "" {
			return
		}
		rate, channels, depth, total, stride = w.rate, w.channels, w.depth, w.total, wave.BLOCK
	} else {
		if error := flac.open(d, loading_read, l, size, &l.unpacker.samples); error != .None {
			return 0, false, "only WAV and FLAC files can be sounds" if error == .Not_Flac else flac.error_text(error)
		}
		rate, channels, depth, total, stride = d.rate, d.channels, d.depth, d.total, len(flac.channel_samples(d, 0))
	}

	r := g_recordings
	needed := int(min(total, song.RECORDED_MOST + 1)) if total > 0 else song.RECORDED_MOST
	room_make(needed)
	left := song.RECORDED_MOST - r.used
	if total > 0 && needed > left || left == 0 || r.count == song.TAKES_MOST {
		return 0, false, no_room_text(rate)
	}
	made := false
	take, made = song.take_new(r, left, rate)
	if !made {
		return 0, false, no_room_text(rate)
	}
	into := song.take_frames(r, take)
	at := 0
	for {
		count := 0
		if is_wave {
			count = wave.next(&l.wave)
			if count == 0 {
				break
			}
		} else {
			status: flac.Status
			count, status = flac.next(d)
			if status == .End {
				break
			}
			damaged |= status == .Damaged
		}
		if count > len(into) - at { // the file did not say, or not the truth
			song.take_cut(r, 0)
			return 0, false, no_room_text(rate)
		}
		mix(l.unpacker.samples[:], stride, min(channels, 2), depth, into[at:][:count])
		at += count
		app.g_meanwhile()
	}
	song.take_cut(r, at)
	if l.error != .None {
		if at > 0 {
			song.take_cut(r, 0)
		}
		return 0, false, ipc.fs_error_text(l.error)
	}
	return take, damaged, "" if at > 0 else "there is no sound in the file"
}

@(private="file")
mix :: proc "contextless" (samples: []i64, stride, channels, depth: int, into: []i16) {
	for &frame, i in into {
		sum := samples[i]
		if channels == 2 {
			sum += samples[stride + i]
		}
		shift := depth - 16 + channels - 1
		if shift > 0 {
			sum = (sum + 1 << uint(shift - 1)) >> uint(shift)
		} else {
			sum <<= uint(-shift)
		}
		frame = i16(clamp(sum, -0x8000, 0x7FFF))
	}
}

// Forgets the takes that nobody has any more if that many frames do not fit, and then also what undo could bring back.
@(private="file")
room_make :: proc "contextless" (count: int) {
	r := g_recordings
	for forgets in ([2]bool{false, true}) {
		if count <= song.RECORDED_MOST - r.used && r.count < song.TAKES_MOST {
			return
		}
		if forgets {
			history_clear()
		}
		keep := takes_in_history()
		for s in ([2]^song.Song{&g_song, &g_export.copied}) {
			if s == &g_song || g_export.out.runs {
				for sample in s.samples {
					if take := song.take_of(r, sample); take >= 0 {
						keep += {take}
					}
				}
			}
		}
		if g_export.out.runs {
			history_takes_move(song.takes_pack(r, keep, &g_song, &g_export.copied))
		} else {
			history_takes_move(song.takes_pack(r, keep, &g_song))
		}
	}
}

@(private="file")
no_room_text :: proc "contextless" (rate: int) -> string {
	@(static) text: ui.Phrase
	text = {}
	ui.phrase_add(&text, "a song has room for ")
	ui.phrase_number(&text, u64(song.RECORDED_MOST / max(rate, 1)))
	ui.phrase_add(&text, " s like this, and ")
	ui.phrase_number(&text, u64((song.RECORDED_MOST - g_recordings.used) / max(rate, 1)))
	ui.phrase_add(&text, " s are free")
	return ui.phrase_text(&text)
}

// -- On the page of its sound --

@(private="file")
LOOP_LEAST :: 16 // our choice

recording_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	sample := &g_song.samples[g_instrument]
	count := len(sample.frames)
	if count == 0 {
		return
	}
	line := ui.line_height(c)
	v := recorded_values(g_instrument)
	before := v

	picture := ui.panel(c, draw.split_top(area, 4 * line), theme.SURFACE)
	middle := picture.y + picture.h / 2
	for x in 0 ..< picture.w {
		at := x * count / picture.w
		step := max(count / picture.w / 32, 1) // our choice: that many places of it are enough for a picture
		low, high := i32(0), i32(0)
		for i := at; i < min(at + max(count / picture.w, 1), count); i += step {
			low, high = min(low, i32(sample.frames[i])), max(high, i32(sample.frames[i]))
		}
		top, bottom := middle - int(high) * picture.h / 0x10000, middle - int(low) * picture.h / 0x10000
		in_loop := sample.loop_end > 0 && at >= sample.loop_start && at < sample.loop_end
		draw.fill(c.surface, {picture.x + x, top, 1, bottom - top + 1}, theme.ACCENT if in_loop else theme.MUTED_HI)
	}
	draw.split_top(area, theme.GAP_IN)

	f: music_ui.Flow
	key: [3]u8
	if by := arrows_draw(c, music_ui.flow_next(c, &f, area, ui.columns(c, 22)), "Recorded at ", song.key_text(u8((v[.Key] + 50) / 100), &key)); by != 0 {
		v[.Key] = clamp(v[.Key] + i32(by) * 100, song.KEY_LEAST * 100, song.KEY_MOST * 100)
	}
	if music_ui.key_button(c, music_ui.flow_next(c, &f, area, ui.columns(c, 9)), "Loop", v[.Loop_End] > 0) {
		v[.Loop_Start], v[.Loop_End] = 0, i32(count) if v[.Loop_End] == 0 else 0
	}
	if music_ui.key_button(c, music_ui.flow_next(c, &f, area, ui.columns(c, 13)), "Take it out") {
		v = {}
	}
	text: ui.Phrase
	ui.phrase_number(&text, u64(count / sample.rate))
	ui.phrase_add(&text, ".")
	ui.phrase_number(&text, u64(count % sample.rate * 10 / sample.rate))
	ui.phrase_add(&text, " s at ")
	ui.phrase_number(&text, u64(sample.rate))
	ui.phrase_add(&text, " Hz")
	ui.label(c, music_ui.flow_next(c, &f, area, ui.columns(c, 20)), ui.phrase_text(&text), theme.MUTED)

	fine := (v[.Key] + 50) %% 100
	if now, moved := slider_draw(c, area, "Fine", int(fine), 99, low = -50); moved {
		v[.Key] += i32(now) - fine
	}
	if v[.Loop_End] > 0 && count > LOOP_LEAST {
		if now, moved := slider_draw(c, area, "Loop from", int(v[.Loop_Start]), count); moved {
			v[.Loop_Start] = i32(clamp(now, 0, int(v[.Loop_End]) - LOOP_LEAST))
		}
		if now, moved := slider_draw(c, area, "Loop to", int(v[.Loop_End]), count); moved {
			v[.Loop_End] = i32(clamp(now, int(v[.Loop_Start]) + LOOP_LEAST, count))
		}
	}
	draw.split_top(area, theme.GAP_OUT)
	if v != before {
		recorded_set(v, together = true)
	}
}

@(private="file")
slider_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, name: string, value, most: int, low := 0) -> (now: int, moved: bool) {
	row := ui.line_take(c, area)
	ui.label(c, draw.split_left(&row, ui.columns(c, 12)), name)
	text: [16]u8
	ui.label(c, draw.split_right(&row, ui.columns(c, 9)), fmt.bprintf(text[:], "%i", low + value), theme.FG_HI, .Right)
	draw.split_right(&row, theme.GAP_OUT)
	chosen, slide := ui.slider(c, row, u64(value), u64(most))
	return int(chosen), slide != .None && int(chosen) != value
}
