package synth_app

import "lib:app"
import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:studio"
import "lib:synth"

/*
A .synth file has the instruments that were changed and the loops with theirs, as text (Services 38), and is written whole.
The loops can also be written as a WAV or FLAC file. Both go only where the user says.
*/

ENDING  :: ".synth"
VERSION :: "1"

g_file: app.Folder // what Ctrl+S writes to
g_file_is_there: bool
g_changed: bool
g_save: ipc.Save
g_export_asked: bool // the place that the user is asked for is for one with sound
g_text: [ini.BYTES_MOST]u8
g_mixed: app.Folder // only its path counts: the last file that had lost titles. Nothing is written there

file_name :: proc "contextless" () -> string {
	return studio.folder_name(&g_file) if g_file_is_there else "New"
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
	if failed := studio.text_save(&g_save, &g_file, g_text[:w.count]); failed != .None {
		message_set("Not saved: ", ipc.fs_error_text(failed), wrong = true)
		return
	}
	g_changed = false
	message_set("Saved ", file_name())
}

song_save_as :: proc "contextless" () {
	name := "my sounds" + ENDING
	if g_file_is_there {
		name = file_name()
	} else if g_mixed.root_count > 0 {
		name = "my sounds 2" + ENDING
	}
	if app.choose_save(name, ENDING) {
		g_export_asked = false
	}
}

// Whether that is the file that still has more in it than could be read.
is_mixed :: proc "contextless" (file: ^app.Folder) -> bool {
	return g_mixed.root_count > 0 && string(file.root[:file.root_count]) == string(g_mixed.root[:g_mixed.root_count])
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
	text, failed, error := studio.text_load(&file, g_text[:], "song", VERSION)
	switch error {
	case .None:
	case .Not_Read:
		message_set("Not opened: ", ipc.fs_error_text(failed), wrong = true)
		return
	case .Not_Ours:
		if fmt.ends_fold(studio.folder_name(&file), ".song") { // for its patterns and recordings there is no place here
			message_set("Not opened: a .song is for tracker. Only its sounds would fit in here", wrong = true)
			return
		}
		message_set("Not opened: this is no ", ENDING, " file, or from a later version", wrong = true)
		return
	}
	all_reset()
	mixed := song_read(text)
	file_leave()
	g_mixed.root_count = 0
	if mixed == {} {
		g_file, g_file_is_there = file, true
		message_set("")
		return
	}
	g_mixed.root, g_mixed.root_count = file.root, file.root_count
	ipc.files_leave(&file.files)
	g_changed = true // what was put in order is in no file yet
	message_set(
		"Numbers were lost: ", "loops put in order" if .Loops in mixed else "", ", " if mixed == {.Loops, .Instruments} else "",
		"some sounds left out" if .Instruments in mixed else "", ". Save as a new file", wrong = true,
	)
}

/*
A file whose titles were not all written, as an earlier synth did: what follows a title belongs to more than one loop or
instrument. A loop begins with its length, so the pieces are known, and only their numbers are not: they take the places behind
the first one, in their order. Of the instruments only the first one is certain, and the others stay as they came.
*/
@(private="file")
Mixed :: enum {
	Loops,
	Instruments,
}

// Nothing in it is trusted: what is out of bounds is left out or cut.
@(private="file")
song_read :: proc "contextless" (text: string) -> (mixed: bit_set[Mixed]) {
	for &t in g_tracks { // for what a file does not say
		t.patch = synth.patch_default()
	}
	has_length: [TRACKS]bool
	has_keys: [synth.PRESETS]bit_set[0 ..< len(synth.Param) + 1; u64]
	is_over: [synth.PRESETS]bool // what comes there now belongs to another instrument
	titled, place := -1, 0 // the loop of the title, and the one that takes what comes: TRACKS for none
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
		if i, ok := studio.section_number(section, "instrument ", len(g_patches)); ok {
			number := patch_key(key) or_continue
			if number in has_keys[i] {
				is_over[i] = true
				mixed += {.Instruments}
			}
			has_keys[i] += {number}
			if !is_over[i] {
				synth.patch_read(&g_patches[i], key, value)
			}
		} else if i, ok = studio.section_number(section, "loop ", TRACKS); ok {
			if i != titled {
				titled, place = i, i
			}
			if key == "length" {
				if place < TRACKS && has_length[place] {
					mixed += {.Loops}
					for place < TRACKS && has_length[place] {
						place += 1
					}
				}
				if place < TRACKS {
					has_length[place] = true
				}
			}
			if place == TRACKS {
				continue
			}
			t := &g_tracks[place]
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
	return
}

// A number for each key of an instrument. The last one is for its name.
@(private="file")
patch_key :: proc "contextless" (key: string) -> (number: int, ok: bool) {
	for param in synth.Param {
		if synth.param_info(param).key == key {
			return int(param), true
		}
	}
	return len(synth.Param), key == "name"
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

EXPORT_MOST      :: 5 * 60 * synth.RATE // our choice: frames in front of the last sounds
EXPORT_TAIL_MOST :: 12 * synth.RATE

g_export: struct {
	out:    studio.Export,
	synth:  synth.Synth, // of its own, so one can go on playing
	player: Player,
	tracks: [TRACKS]Track, // as they were
	length: int, // frames in front of the last sounds
}

// Asks where to. As many rounds as it takes until all loops are at their start again.
export_begin :: proc "contextless" () {
	if loops_count() == 0 {
		message_set("There is no loop to write yet: Space records one", wrong = true)
		return
	}
	if g_export.out.runs {
		return
	}
	if app.choose_save("my loops.wav", studio.EXPORT_ENDINGS) {
		g_export_asked = true
	}
}

export_write :: proc "contextless" (file: app.Folder) {
	w := &g_export
	w.tracks = g_tracks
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
	w.length = rounds * g_round
	if w.length > EXPORT_MOST {
		w.length = longest * g_round
	}
	if wrong := studio.export_begin(&w.out, file); wrong != "" {
		message_set("Not written: ", wrong, wrong = true)
	}
}

// A short part of the work. The last sounds are let fade away.
export_step :: proc "contextless" () {
	w := &g_export
	if !w.out.runs {
		return
	}
	until := ipc.now_us() + 8000
	frames: [512]synth.Frame
	for ipc.now_us() < until {
		part := frames[:]
		if w.out.at < w.length {
			part = part[:min(len(part), w.length - w.out.at)]
			player_run(&w.player, &w.tracks, part)
			if w.out.at + len(part) == w.length {
				for number in 0 ..< TRACKS {
					player_hush(&w.player, number)
				}
			}
		} else {
			if synth.is_silent(&w.synth) || w.out.at >= w.length + EXPORT_TAIL_MOST {
				export_end()
				return
			}
			synth.run(&w.synth, part)
		}
		if !studio.export_put(&w.out, part) {
			export_end()
			return
		}
	}
}

@(private="file")
export_end :: proc "contextless" () {
	if error := studio.export_end(&g_export.out); error != .None {
		message_set("Not written: ", ipc.fs_error_text(error), wrong = true)
	} else {
		message_set("Wrote ", studio.folder_name(&g_export.out.file))
	}
}
