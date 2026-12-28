package vid

import "lib:media/mkv"
import "lib:system/utility"

/*
Out of black at the start of a video, and into black at its end, with the sound. Pictures between the two stay as they
are. One that stays for long while it fades, as in recordings of a screen, becomes several. Services 53.10
*/

FADE_STEP :: 40_000 // our choice, in microseconds: how long a picture stays at most while it fades
FULL      :: 1 << 16 // as bright, or as loud, as it was

g_fade: struct {
	in_us, out_us: u64, // how long they take
	end:           u64, // of the sound
}

fade :: proc "contextless" () {
	f := &g_fade
	f.in_us, f.out_us = ms_option("in"), ms_option("out")
	if f.in_us == 0 && f.out_us == 0 {
		utility.fail("needs --in or --out, or both, and how many milliseconds")
	}
	quality := quality_option()
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	ending: Ending
	for p in input_next(i) {
		ending_add(&ending, i, p)
	}
	f.end = ending_us(&ending, i)
	input_open(i, g_words[0]) // from the start again
	has_sound := i.sound >= 0
	if has_sound {
		voice_open(g_words[0])
	}
	i.sound = -1
	t := &i.demuxer.tracks[i.picture]
	pixels_open(t.width, t.height)
	if t.frame_ns / 1000 > FADE_STEP {
		t.frame_ns = 0 // some will be shorter
	}
	out_open()
	tracks_copy(i)
	if has_sound {
		voice_begin()
	}
	out_begin()
	held: mkv.Packet
	for {
		p, more := input_next(i)
		if held.size > 0 {
			fade_picture(i, held, p.pts_us if more else f.end, quality, has_sound)
		}
		if !more {
			break
		}
		held = p
	}
	if has_sound {
		voice_put(f.end, last = true)
	}
	out_end(f.end)
}

// The picture that is there until a time.
fade_picture :: proc "contextless" (i: ^Input, p: mkv.Packet, until: u64, quality: int, has_sound: bool) {
	f := &g_fade
	black := max(f.end, FADE_STEP) - FADE_STEP // so that the last picture is
	us := p.pts_us
	for {
		if has_sound {
			voice_put(us)
		}
		if level := fade_level(us, black); level < FULL {
			t := &i.demuxer.tracks[i.picture]
			picture_decode(i, p, {t.width, t.height})
			levels: [256]u32
			for &to, from in levels {
				to = u32((from * level + FULL / 2) / FULL)
			}
			for &pixel in g_pixels {
				pixel = levels[pixel >> 16 & 255] << 16 | levels[pixel >> 8 & 255] << 8 | levels[pixel & 255]
			}
			out_picture(g_pixels, t.width, t.width, t.height, quality, us)
		} else {
			packet_copy(i, p, us)
			if f.out_us == 0 {
				break
			}
			us = max(us, black - min(f.out_us, black)) // it stays like that until then
		}
		next := us + FADE_STEP
		if us < black && next > black {
			next = black
		}
		if next >= until || (next != black && next + FADE_STEP / 2 >= until) {
			break
		}
		us = next
	}
}

// How much is left of a picture or a sound at a time, if all is gone at `end`.
fade_level :: proc "contextless" (us, end: u64) -> int {
	f := &g_fade
	level := FULL
	if us < f.in_us {
		level = int(us * FULL / f.in_us)
	}
	if f.out_us > 0 && us + f.out_us > end {
		level = level * int((max(end, us) - us) * FULL / f.out_us) / FULL
	}
	return level
}

ms_option :: proc "contextless" (name: string) -> u64 {
	word, given := utility.option(name)
	return time_read(word.text) if given else 0
}
