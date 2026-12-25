package synth_app

import "lib:app"
import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:synth"
import "lib:wave"

/*
A .synth file has the instruments that were changed and the loops with theirs, as text (Services 38), and is written whole.
The loops can also be written as a WAV file. Both go only where the user says.
*/

ENDING  :: ".synth"
VERSION :: "1"

g_file: app.Folder // what Ctrl+S writes to
g_file_is_there: bool
g_changed: bool
g_save: ipc.Save
g_wav_asked: bool // the place that the user is asked for is for a WAV file
g_text: [ini.BYTES_MOST]u8

file_name :: proc "contextless" () -> string {
	return name_of(string(g_file.root[:g_file.root_count])) if g_file_is_there else "New"
}

name_of :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return path[i + 1:]
		}
	}
	return path
}

file_leave :: proc "contextless" () {
	if g_file_is_there {
		ipc.files_leave(&g_file.files)
	}
	g_file_is_there = false
}

// All as at the start, but for the sound that is picked.
all_reset :: proc "contextless" () {
	piano_release()
	synth.notes_end(&g_synth, now = true)
	loops_clear()
	for &patch, i in g_patches {
		patch = synth.preset(i)
	}
	g_changed = false
}

// -- Writing --

song_save :: proc "contextless" () {
	if !g_file_is_there || !g_file.writable {
		song_save_as()
		return
	}
	w := ini.Writer{into = g_text[:]}
	error := song_write(&w)
	if error != .None {
		message_set("Not saved: the loops have too many notes for a file", wrong = true)
		return
	}
	failed := ipc.save_begin(&g_save, &g_file.files, "")
	if failed == .None {
		ipc.save_put(&g_save, g_text[:w.count])
		failed = ipc.save_keep(&g_save)
	}
	if failed != .None {
		message_set("Not saved: ", ipc.fs_error_text(failed), wrong = true)
		return
	}
	g_changed = false
	message_set("Saved ", file_name())
}

song_save_as :: proc "contextless" () {
	g_wav_asked = false
	app.choose_save(file_name() if g_file_is_there else "my sounds" + ENDING, ENDING)
}

@(private="file")
song_write :: proc "contextless" (w: ^ini.Writer) -> ini.Error {
	number :: proc "contextless" (w: ^ini.Writer, section, key: string, value: int) -> ini.Error {
		@(static) text: [24]u8
		return ini.put(w, section, key, fmt.bprintf(text[:], "%i", value))
	}
	ini.put(w, "song", "version", VERSION) or_return
	number(w, "song", "beat", g_beat) or_return
	number(w, "song", "round", g_round) or_return
	number(w, "song", "picked", g_slot) or_return
	@(static) section: [24]u8
	for &patch, i in g_patches {
		if patch != synth.preset(i) {
			synth.patch_write(w, fmt.bprintf(section[:], "instrument %i", i + 1), &patch) or_return
		}
	}
	for &t, i in g_tracks {
		if t.length == 0 {
			continue
		}
		title := fmt.bprintf(section[:], "loop %i", i + 1)
		number(w, title, "length", t.length) or_return
		ini.put(w, title, "muted", "yes" if t.muted else "no") or_return
		synth.patch_write(w, title, &t.patch) or_return
		for n in t.notes[:t.count] {
			@(static) text: [40]u8
			ini.put(w, title, "note", fmt.bprintf(text[:], "%i %i %i", n.key, n.start, n.length)) or_return
		}
	}
	return .None
}

// -- Reading --

// Takes over that file, and leaves what was there if it is none.
song_open :: proc "contextless" (file: app.Folder) {
	file := file
	size: int
	error := ipc.fs_call(&file.files, .Open)
	if error == .None {
		if file.channel.is_directory || file.channel.size > len(g_text) {
			message_set("Not opened: this is no ", ENDING, " file", wrong = true)
			ipc.files_leave(&file.files)
			return
		}
		size, error = ipc.fs_load(&file.files, g_text[:])
	}
	if error != .None {
		message_set("Not opened: ", ipc.fs_error_text(error), wrong = true)
		ipc.files_leave(&file.files)
		return
	}
	if !song_check(string(g_text[:size])) {
		message_set("Not opened: this is no ", ENDING, " file, or from a later version", wrong = true)
		ipc.files_leave(&file.files)
		return
	}
	all_reset()
	song_read(string(g_text[:size]))
	file_leave()
	g_file, g_file_is_there = file, true
	message_set("")
}

@(private="file")
song_check :: proc "contextless" (text: string) -> bool {
	r := ini.reader(text)
	section, key, value := ini.next(&r) or_return
	return section == "song" && key == "version" && value == VERSION
}

// Nothing in it is trusted: what is out of bounds is left out or cut.
@(private="file")
song_read :: proc "contextless" (text: string) {
	for &t in g_tracks { // for what a file does not say
		t.patch = synth.patch_default()
	}
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		number, is_number := ini.parse_i64(value)
		number = clamp(number, 0, 1 << 31)
		if section == "song" {
			switch key {
			case "beat":   g_beat = clamp(int(number), BEAT_LEAST, BEAT_MOST) if is_number else g_beat
			case "round":
				if loops_count() == 0 && number >= ROUND_LEAST && number <= ROUND_MOST {
					g_round = int(number)
				}
			case "picked": g_slot = clamp(int(number), 0, len(g_patches) - 1)
			}
			continue
		}
		if i, ok := section_number(section, "instrument ", len(g_patches)); ok {
			synth.patch_read(&g_patches[i], key, value)
		} else if i, ok = section_number(section, "loop ", TRACKS); ok {
			t := &g_tracks[i]
			switch key {
			case "length":
				if t.length == 0 && g_round != 0 && number > 0 && int(number) % g_round == 0 && int(number) <= ROUNDS_MOST * g_round {
					t.length = int(number)
				}
			case "muted": t.muted, _ = ini.parse_bool(value)
			case "note":
				if n, good := note_read(value, t.length); good && t.count < NOTES_MOST {
					t.notes[t.count] = n
					t.count += 1
				}
			case: synth.patch_read(&t.patch, key, value)
			}
		}
	}
	for &t in g_tracks {
		notes_sort(t.notes[:t.count])
	}
	if loops_count() == 0 {
		g_round = 0
	}
	beat_changed()
	song_begin()
}

// "loop 3" is 2.
@(private="file")
section_number :: proc "contextless" (section, name: string, most: int) -> (number: int, ok: bool) {
	if len(section) <= len(name) || section[:len(name)] != name {
		return
	}
	n := ini.parse_i64(section[len(name):]) or_return
	return int(n) - 1, n >= 1 && n <= i64(most)
}

// The key, where it begins, and how long it is, with a blank between them
@(private="file")
note_read :: proc "contextless" (value: string, length: int) -> (n: Loop_Note, ok: bool) {
	numbers: [3]i64
	rest := value
	for &number, i in numbers {
		end := 0
		for end < len(rest) && rest[end] != ' ' {
			end += 1
		}
		if i < 2 && end == len(rest) {
			return
		}
		number = ini.parse_i64(rest[:end]) or_return
		rest = rest[min(end + 1, len(rest)):]
	}
	if numbers[0] < 0 || numbers[0] > 127 || numbers[1] < 0 || numbers[1] >= i64(length) || numbers[2] <= 0 || numbers[2] > i64(length) {
		return
	}
	return {key = u8(numbers[0]), start = u32(numbers[1]), length = u32(numbers[2])}, true
}

// -- The loops as sound --

WAV_MOST      :: 5 * 60 * synth.RATE // our choice: frames in front of the last sounds
WAV_TAIL_MOST :: 12 * synth.RATE

g_wav: struct {
	runs:       bool,
	file:       app.Folder,
	synth:      synth.Synth, // of its own, so one can go on playing
	player:     Player,
	tracks:     [TRACKS]Track, // as they were
	at, length: int, // frames
	save:       ipc.Save,
}

// Asks where to. As many rounds as it takes until all loops are at their start again.
wav_begin :: proc "contextless" () {
	if loops_count() == 0 {
		message_set("There is no loop to write yet: Space records one", wrong = true)
		return
	}
	if g_wav.runs {
		return
	}
	g_wav_asked = true
	app.choose_save("my loops.wav", ".wav")
}

wav_write :: proc "contextless" (file: app.Folder) {
	w := &g_wav
	w.file, w.tracks = file, g_tracks
	w.player = {voices = &w.synth}
	synth.open(&w.synth)
	synth.echo_set(&w.synth, g_beat * 3 / 4, 45)
	rounds, longest := 1, 1
	for t in g_tracks {
		if t.length > 0 && !t.muted {
			each := t.length / g_round
			all := rounds
			for all % each != 0 {
				all += rounds
			}
			rounds, longest = all, max(longest, each)
		}
	}
	w.at, w.length = 0, rounds * g_round
	if w.length > WAV_MOST {
		w.length = longest * g_round
	}
	head: [wave.HEAD_BYTES]u8
	if error := ipc.save_begin(&w.save, &w.file.files, ""); error != .None {
		message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
		ipc.files_leave(&w.file.files)
		return
	}
	ipc.save_put(&w.save, head[:]) // how long it is comes at the end
	w.runs = true
}

// A short part of the work. The last sounds are let fade away.
wav_step :: proc "contextless" () {
	w := &g_wav
	if !w.runs {
		return
	}
	until := ipc.now_us() + 8000
	frames: [512]synth.Frame
	for ipc.now_us() < until && w.save.error == .None {
		part := frames[:]
		if w.at < w.length {
			part = part[:min(len(part), w.length - w.at)]
			player_run(&w.player, &w.tracks, part)
			if w.at + len(part) == w.length {
				for number in 0 ..< TRACKS {
					player_hush(&w.player, number)
				}
			}
		} else {
			if synth.is_silent(&w.synth) || w.at >= w.length + WAV_TAIL_MOST {
				wav_end()
				return
			}
			synth.run(&w.synth, part)
		}
		ipc.save_put(&w.save, ([^]u8)(raw_data(part))[:len(part) * size_of(synth.Frame)])
		w.at += len(part)
	}
	if w.save.error != .None {
		wav_end()
	}
}

@(private="file")
wav_end :: proc "contextless" () {
	w := &g_wav
	w.runs = false
	head: [wave.HEAD_BYTES]u8
	wave.head_make(&head, synth.RATE, 2, w.at)
	ipc.save_patch(&w.save, 0, head[:])
	if error := ipc.save_keep(&w.save); error != .None {
		message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
	} else {
		message_set("Wrote ", name_of(string(w.file.root[:w.file.root_count])))
	}
	ipc.files_leave(&w.file.files)
}

wav_stop :: proc "contextless" () {
	if g_wav.runs {
		g_wav.runs = false
		ipc.save_forget(&g_wav.save)
		ipc.files_leave(&g_wav.file.files)
	}
}