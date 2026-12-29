package browse

import "base:intrinsics"
import "lib:draw"
import "lib:draw/image"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/mkv"
import "lib:media/wave"
import "lib:ui/app"
import "lib:web/dom"

/*
What the <audio> and <video> elements of the page play, for dom.Hooks: their files, and the mixer for all of them, as a window has
one stream. Without a stream the sounds go on by the clock and nobody hears them, as in other browsers on a machine without a
sound card. To the mixer a film is a sound that is silent, which tells how far it is.
*/

SOUND_BYTES_MOST :: 48 << 20 // our choice: of all files together, and of the pictures of films
FILM_PACKETS     :: 4096 // our choice: looked at before something else gets its turn
SOUND_LEAD       :: ipc.AUDIO_RATE // our choice: frames that wait at most, as laying out a large page takes a while
SOUND_PART       :: 256 // our choice: frames mixed at once
#assert(SOUND_LEAD <= ipc.STREAM_FRAMES)

@(private = "file")
Sound :: struct {
	serial: u32, // 0: this place is free
	file:   []u8,
	film:   ^Film, // or nil
	wave:   wave.Wave, // without channels for a film
	wish:   dom.Sound_Wish,
	at:     f64, // the next sample to mix. It goes on behind the end, with silence, until all was heard
}

// The pictures of a Matroska file. One is only unpacked when it is looked at, so those that nobody sees cost nothing.
@(private = "file")
Film :: struct {
	demuxer:       mkv.Demuxer,
	track:         int,
	now, next:     mkv.Packet, // the picture for now, if it has a size, and the one after it, if has_next
	has_next:      bool,
	is_lost:       bool, // it goes on at another time
	is_behind:     bool, // there was too much to look at
	shown:         u64, // where in the file the one in `pixels` is
	pixels:        []u32, // a row begins every `width` of the track
	width, height: int, // of the one in `pixels`, or 0
	sight:         u32, // g_sight when it was last painted
}

@(private = "file")
g_film_decoder: ^image.Jpeg_Decoder // once there is a film
@(private = "file")
g_sounds: [dom.PLAYERS_MOST]Sound
@(private = "file")
g_sound_bytes: int
@(private = "file")
g_sound_samples: [^]i64 // one block of all channels, once something is played
@(private = "file")
g_sound_us: u64 // without a stream: up to when the sounds have gone on

@(private = "file")
sound_of :: proc "contextless" (serial: u32) -> ^Sound {
	for &s in g_sounds {
		if serial != 0 && s.serial == serial {
			return &s
		}
	}
	return nil
}

@(private = "file")
sounds_play :: proc "contextless" () -> bool {
	for s in g_sounds {
		if s.serial != 0 && s.wish.plays {
			return true
		}
	}
	return false
}

// Samples of the file for each frame of the stream
@(private = "file")
sound_pace :: proc "contextless" (s: ^Sound) -> f64 {
	return f64(s.wave.rate) * s.wish.speed / ipc.AUDIO_RATE
}

// -- For dom.Hooks --

@(private = "file")
file_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
	file := (^[]u8)(user_ptr)^
	return copy(into, file[min(offset, u64(len(file))):])
}

sound_open :: proc "contextless" (_: rawptr, serial: u32, file: []u8, is_video: bool) -> (seconds: f64, size: [2]int, ok: bool) {
	place: ^Sound
	for &s in g_sounds {
		if s.serial == 0 {
			place = &s
			break
		}
	}
	(place != nil && len(file) > 0 && g_sound_bytes + len(file) <= SOUND_BYTES_MOST) or_return
	memory := memory_try(len(file))
	(memory != nil) or_return
	copy(memory[:len(file)], file)
	g_sound_bytes += len(file)
	place^ = {serial = serial, file = memory[:len(file)]}
	if is_video {
		size, ok = film_open(place)
	}
	if !ok && !wave_open(place) {
		sound_close(nil, serial)
		return 0, 0, false
	}
	return f64(place.wave.total) / f64(place.wave.rate), size, true
}

@(private = "file")
wave_open :: proc "contextless" (s: ^Sound) -> bool {
	w := &s.wave
	if wave.open(w, file_read, &s.file, u64(len(s.file)), nil) != "" { // the samples are only for wave.next
		return false
	}
	w.read, w.user_ptr = nil, nil
	if g_sound_samples == nil {
		g_sound_samples = ([^]i64)(memory_try(wave.BLOCK * flac.CHANNELS_MOST * size_of(i64)))
	}
	return g_sound_samples != nil
}

sound_play :: proc "contextless" (_: rawptr, serial: u32, wish: dom.Sound_Wish) {
	s := sound_of(serial)
	if s == nil {
		return
	}
	sounds_rewind()
	if !sounds_play() {
		g_sound_us = ipc.now_us()
	}
	if !wish.plays {
		s.at = sound_heard(s)
	}
	s.wish = wish
	if wish.plays && s.film == nil && app.g_sound == nil {
		wrong_add("The page plays something, but this window has no sound")
	}
	sounds_step()
}

sound_seek :: proc "contextless" (_: rawptr, serial: u32, seconds: f64) {
	if s := sound_of(serial); s != nil {
		sounds_rewind()
		s.at = seconds * f64(s.wave.rate)
		if s.film != nil {
			s.film.is_lost = true
		}
		sounds_step()
	}
}

sound_at :: proc "contextless" (_: rawptr, serial: u32) -> (seconds: f64) {
	s := sound_of(serial)
	if s == nil {
		return 0
	}
	sounds_step()
	return sound_heard(s) / f64(s.wave.rate)
}

sound_close :: proc "contextless" (_: rawptr, serial: u32) {
	if s := sound_of(serial); s != nil {
		if s.wish.plays {
			sounds_rewind()
		}
		film_close(s)
		g_sound_bytes -= len(s.file)
		ipc.memory_free(raw_data(s.file), len(s.file))
		s^ = {}
	}
}

// With the page
sounds_drop :: proc "contextless" () {
	for s in g_sounds {
		sound_close(nil, s.serial)
	}
}

// -- Films --

// Opens the file as Matroska, up to its first picture. If it is not ok, there is no film.
@(private = "file")
film_open :: proc "contextless" (s: ^Sound) -> (size: [2]int, ok: bool) {
	defer if !ok {
		film_close(s)
	}
	if g_film_decoder == nil {
		g_film_decoder = (^image.Jpeg_Decoder)(memory_try(size_of(image.Jpeg_Decoder)))
	}
	s.film = (^Film)(memory_try(size_of(Film)))
	f := s.film
	(f != nil && g_film_decoder != nil) or_return
	d := &f.demuxer
	(mkv.open(d, file_read, &s.file, u64(len(s.file))) == .None) or_return
	f.track = mkv.track_first(d, .Video)
	(f.track >= 0) or_return
	s.wave = {rate = ipc.AUDIO_RATE, total = u64(f64(d.duration_ns) / 1e9 * ipc.AUDIO_RATE)}
	(s.wave.total > 0) or_return

	t := &d.tracks[f.track]
	count := t.width * t.height
	(count <= (SOUND_BYTES_MOST - g_sound_bytes) / size_of(u32)) or_return
	pixels := memory_try(count * size_of(u32))
	(pixels != nil) or_return
	f.pixels = ([^]u32)(pixels)[:count]
	g_sound_bytes += count * size_of(u32)
	film_look(s)
	(f.width > 0) or_return
	for other in d.tracks[:d.track_count] {
		if other.kind == .Audio {
			wrong_add("The sound of a video is not played")
			break
		}
	}
	// As high as it is, and as wide as the file wants it shown
	return {clamp(t.height * int(t.shown_w) / int(t.shown_h), 1, 1 << 16), t.height}, true
}

@(private = "file")
film_close :: proc "contextless" (s: ^Sound) {
	f := s.film
	if f == nil {
		return
	}
	if len(f.pixels) > 0 {
		g_sound_bytes -= len(f.pixels) * size_of(u32)
		ipc.memory_free(([^]u8)(raw_data(f.pixels)), len(f.pixels) * size_of(u32))
	}
	ipc.memory_free(([^]u8)(f), size_of(Film))
	s.film = nil
}

// Finds the picture for now, and unpacks it if it is another one than before.
@(private = "file")
film_look :: proc "contextless" (s: ^Sound) {
	f := s.film
	now := u64(sound_heard(s) / f64(s.wave.rate) * 1e6 + 0.5)
	if f.is_lost || now < f.now.pts_us {
		mkv.seek(&f.demuxer, now)
		f.is_lost, f.has_next, f.now = false, false, {}
	}
	f.is_behind = true
	for _ in 0 ..< FILM_PACKETS {
		if !f.has_next {
			p, status := mkv.next_packet(&f.demuxer)
			if status == .End {
				f.is_behind = false
				break
			}
			if status != .Ok || p.track != f.track || p.size == 0 {
				continue
			}
			f.next, f.has_next = p, true
		}
		if f.now.size != 0 && f.next.pts_us > now {
			f.is_behind = false
			break
		}
		f.now, f.has_next = f.next, false
	}
	if f.is_behind || f.now.size == 0 || f.now.file_offset == f.shown {
		return
	}
	f.shown = f.now.file_offset
	bytes := u64(len(s.file))
	from := min(f.shown, bytes)
	pitch := f.demuxer.tracks[f.track].width
	// What is damaged is there as far as it is good.
	width, height, error := image.jpeg_decode_bgra(g_film_decoder, s.file[from:][:min(f.now.size, bytes - from)], f.pixels, pitch)
	if error == .Too_Large || width <= 0 || height <= 0 {
		return
	}
	f.width, f.height = width, height
	for &pixel in f.pixels[:(height - 1) * pitch + width] {
		pixel |= 0xFF00_0000
	}
}

video_frame :: proc "contextless" (_: rawptr, serial: u32) -> draw.Surface {
	s := sound_of(serial)
	if s == nil || s.film == nil {
		return {}
	}
	sounds_step()
	film_look(s)
	f := s.film
	if g_painting {
		f.sight = g_sight
	}
	return draw.surface(raw_data(f.pixels), f.demuxer.tracks[f.track].width, f.width, f.height)
}

// When one that is in sight has another picture, or 0
films_due :: proc "contextless" (now: u64) -> (due: u64) {
	if !g_sight_ok {
		return
	}
	for &s in g_sounds {
		f := s.film
		if f == nil || f.sight != g_sight {
			continue
		}
		at := now
		if !f.is_lost && !f.is_behind {
			if !s.wish.plays || !f.has_next || s.wish.speed <= 0 {
				continue
			}
			left := f64(f.next.pts_us) / 1e6 - sound_heard(&s) / f64(s.wave.rate)
			at += u64(max(left / s.wish.speed, 0) * 1e6)
		}
		due = min(due, at) if due != 0 else at
	}
	return
}

// -- The mixer --

// The sample that is heard now
@(private = "file")
sound_heard :: proc "contextless" (s: ^Sound) -> f64 {
	at := s.at
	if stream := app.g_sound; stream != nil && s.wish.plays {
		at -= f64(stream.written.count - ipc.audio_heard(stream)) * sound_pace(s)
	}
	return clamp(at, 0, f64(s.wave.total))
}

// Before a change: takes back what waits in the stream, so that it is heard soon.
@(private = "file")
sounds_rewind :: proc "contextless" () {
	stream := app.g_sound
	if stream == nil {
		sounds_step()
		return
	}
	if !sounds_play() {
		return
	}
	before := stream.written.count
	ipc.audio_take_back(stream)
	for &s in g_sounds {
		if s.serial != 0 && s.wish.plays {
			s.at = max(s.at - f64(before - stream.written.count) * sound_pace(&s), 0)
		}
	}
}

sounds_step :: proc "contextless" () {
	if !sounds_play() {
		return
	}
	stream := app.g_sound
	if stream == nil {
		now := ipc.now_us()
		for &s in g_sounds {
			if s.serial != 0 && s.wish.plays {
				s.at += f64(now - g_sound_us) / 1e6 * f64(s.wave.rate) * s.wish.speed
			}
		}
		g_sound_us = now
		return
	}
	for left := SOUND_LEAD - int(min(stream.written.count - intrinsics.atomic_load(&stream.read.count), SOUND_LEAD)); left > 0; {
		sums: [SOUND_PART][2]f32
		frames: [SOUND_PART]ipc.Frame
		count := min(left, SOUND_PART)
		for &s in g_sounds {
			if s.serial != 0 && s.wish.plays {
				sound_mix(&s, sums[:count])
			}
		}
		for sum, i in sums[:count] {
			frames[i] = {i16(clamp(sum.x, -0x8000, 0x7FFF)), i16(clamp(sum.y, -0x8000, 0x7FFF))}
		}
		ipc.audio_write(stream, app.g_sound_peer, frames[:count])
		left -= count
	}
}

// Adds the next frames of one, each from the two samples around it.
@(private = "file")
sound_mix :: proc "contextless" (s: ^Sound, sums: [][2]f32) {
	w, pace := &s.wave, sound_pace(s)
	bytes := w.channels * w.depth / 8
	mixed: [SOUND_PART + 2][2]i32
	done := 0
	for pace > 0 && w.channels > 0 && done < len(sums) && s.at < f64(w.total) {
		first := u64(s.at)
		there := int(min(w.total - first, u64(len(mixed))))
		wave.unpack(s.file[w.place + first * u64(bytes):], w.channels, w.depth, there, g_sound_samples[:wave.BLOCK * flac.CHANNELS_MOST])
		flac.stereo(g_sound_samples[:wave.BLOCK * flac.CHANNELS_MOST], wave.BLOCK, 0, w.channels, w.depth, mixed[:there])
		for done < len(sums) {
			whole := int(s.at - f64(first))
			if whole + 1 >= len(mixed) || whole >= there {
				break
			}
			part := f32(s.at - f64(first) - f64(whole))
			a := mixed[whole]
			b := mixed[whole + 1] if whole + 1 < there else {}
			for side in 0 ..< 2 {
				sums[done][side] += (f32(a[side]) * (1 - part) + f32(b[side]) * part) / (1 << (flac.DEPTH_OUT - 16)) * s.wish.volume
			}
			s.at += pace
			done += 1
		}
	}
	s.at += pace * f64(len(sums) - done) // what follows the end is silent
}

// When the stream needs more, or 0
sounds_due :: proc "contextless" (now: u64) -> u64 {
	stream := app.g_sound
	if stream == nil || !sounds_play() {
		return 0
	}
	waiting := int(stream.written.count - intrinsics.atomic_load(&stream.read.count))
	return now + u64(max(waiting - SOUND_LEAD / 2, ipc.AUDIO_RATE / 100)) * 1_000_000 / ipc.AUDIO_RATE
}