package play

import "lib:ipc"
import "lib:media/mkv"
import "lib:strconv"
import "lib:ui"
import "lib:ui/app"

/*
Two marks in a track. What is between them can be played over and over, and for a video it can be saved: as a file of
its own, in the folder for that which whoever started the program has given. Its packets are copied as they are, a few
between two looks at the keys. Nothing plays meanwhile. [doc:services/28-play#28] (28.11)
*/

MUX_BYTES   :: 1 << 20 // our choice
CLIP_US     :: u64(20_000) // our choice: copied between two looks at the keys
CLIPS_MOST  :: 1000 // our choice: names that are tried
LOOP_LEAST  :: ipc.AUDIO_RATE / 4 // our choice: each time around is another seek

g_clips: ^ipc.Files // the folder, or nil. What was dropped is never that

// Of what the program was started with, it is the last, and the only folder that can be written: all others are given only
// to read. [doc:services/28-play#28] (28.11)
clips_find :: proc "contextless" () {
	if app.g_folder_count == 0 {
		return
	}
	last := &app.g_folders[app.g_folder_count - 1].files
	if last.writable && ipc.fs_call(last, .Open) == .None && last.channel.is_directory {
		g_clips = last
	}
}

Mark :: struct {
	place: u64,
	set:   bool,
}

g_marks: [2]Mark // the start and the end
g_looping: bool // what is between them, as soon as it plays there

// While one is made
Clip :: struct {
	cut:    mkv.Cut,
	save:   ipc.Save,
	memory: [MUX_BYTES + PACKET_BYTES]u8,
}

g_clip: ^Clip
g_clip_name: struct {
	bytes: [ipc.NAME_BYTES_MOST]u8,
	count: int,
}
g_note: ui.Phrase // that it is there

mark_set :: proc "contextless" (side: int) {
	if !g_ready {
		return
	}
	g_marks[side] = {place_heard(), true}
	other := &g_marks[1 - side]
	if other.set && g_marks[0].place >= g_marks[1].place {
		other.set = false
	}
	if g_looping {
		loop_apply()
	}
}

// From where to where. Without a mark for the end that is wherever the track ends.
loop_part :: proc "contextless" () -> (start, end: u64) {
	return g_marks[0].place if g_marks[0].set else 0, g_marks[1].place if g_marks[1].set else max(u64)
}

loop_toggle :: proc "contextless" () {
	if !g_ready {
		return
	}
	if !g_looping && !g_marks[0].set && !g_marks[1].set {
		g_message = "Set where the loop starts with [ and where it ends with ]"
		return
	}
	g_looping = !g_looping
	if !g_looping && g_playing {
		place_set(place_now()) // the next times around may wait in the stream already
	}
	if !g_looping || loop_apply() {
		overlay_show(.Loop)
	}
}

// Brings what plays, and what waits to be heard, in line with the marks.
@(private="file")
loop_apply :: proc "contextless" () -> bool {
	start, end := loop_part()
	if whole := place_end(); whole != 0 {
		end = min(end, whole)
	}
	if end < start + LOOP_LEAST {
		g_looping = false
		g_message = "The loop is too short"
	}
	place := place_now()
	if g_looping && (place < start || place >= end) {
		place_set(start)
	} else if g_playing {
		place_set(place)
	}
	return g_looping
}

clip_begin :: proc "contextless" () {
	switch {
	case !video_shown():
		g_message = "Only a part of a video can be saved"
		return
	case !g_marks[0].set && !g_marks[1].set:
		g_message = "Set where it starts with [ and where it ends with ]"
		return
	case g_clips == nil || !g_clips.writable:
		g_message = "Not saved: there is no folder for it"
		return
	}
	if g_playing {
		play_toggle()
	}
	if error := name_find(); error != .None {
		g_message = ipc.fs_error_text(error)
		return
	}
	from := g_marks[0].place if g_marks[0].set else 0
	to := g_marks[1].place if g_marks[1].set else place_end()
	g_clip = (^Clip)(ipc.memory_new(size_of(Clip)))
	c := g_clip
	if error := ipc.save_begin(&c.save, g_clips, clip_name()); error != .None {
		clip_end(ipc.fs_error_text(error))
		return
	}
	put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		return ipc.save_put(&g_clip.save, bytes)
	}
	patch :: proc "contextless" (_: rawptr, offset: u64, bytes: []u8) -> bool {
		return ipc.save_patch(&g_clip.save, offset, bytes)
	}
	us :: proc "contextless" (place: u64) -> u64 {
		return place * 1_000_000 / ipc.AUDIO_RATE
	}
	mkv.cut_begin(&c.cut, us(from), max(us(to), us(from) + 1), g_video.demuxer.size, c.memory[:MUX_BYTES], c.memory[MUX_BYTES:], g_source.track, source_read, put, patch)
}

// Goes on with it for a while. At its end g_clip is nil.
clip_step :: proc "contextless" () {
	c := g_clip
	for until := ipc.now_us() + CLIP_US; mkv.cut_next(&c.cut); {
		if ipc.now_us() >= until {
			return
		}
	}
	switch {
	case c.save.error != .None: clip_drop(ipc.fs_error_text(c.save.error))
	case c.cut.error != .None:  clip_drop(mkv.cut_error_text(&c.cut))
	case ipc.save_keep(&c.save) != .None: clip_end(ipc.fs_error_text(c.save.error))
	case:                       clip_end("")
	}
}

clip_drop :: proc "contextless" (wrong: string) {
	ipc.save_forget(&g_clip.save)
	clip_end(wrong)
}

@(private="file")
clip_end :: proc "contextless" (wrong: string) {
	ipc.memory_free(([^]u8)(g_clip), size_of(Clip))
	g_clip = nil
	if wrong != "" {
		g_message = wrong
	} else {
		ui.phrase_add(&g_note, "Saved ", clip_name())
	}
}

clip_name :: proc "contextless" () -> string {
	return string(g_clip_name.bytes[:g_clip_name.count])
}

// The next free one like that of the video.
@(private="file")
name_find :: proc "contextless" () -> ipc.Fs_Error {
	name := track_name(&g_tracks[g_now])
	stem := len(name)
	for i in 0 ..< len(name) {
		if name[i] == '.' {
			stem = i
		}
	}
	n := &g_clip_name
	for number in 1 ..= CLIPS_MOST {
		digits: [20]u8
		tail := [3]string{"_clip", strconv.format_u64(&digits, u64(number)) if number > 1 else "", ".mkv"}
		n.count = copy(n.bytes[:len(n.bytes) - 16], name[:stem])
		for part in tail {
			n.count += copy(n.bytes[n.count:], part)
		}
		if error := ipc.fs_call(g_clips, .Open, clip_name()); error != .None {
			return .None if error == .Not_Found else error
		}
	}
	return .Exists
}