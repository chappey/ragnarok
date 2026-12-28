package play

import "lib:draw"
import "lib:draw/image"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/mkv"
import "lib:media/wave"

/*
Matroska files. The sound sets the pace: to keep the mixer supplied the file is read well ahead, and of each
picture on the way there only its place is kept. When the time of one has come it is read and decoded, so those
that are late cost nothing.
*/

RING_MOST    :: 64 // our choice: pictures that wait, 2 s at 30 a second
PACKET_BYTES :: 2 << 20 // our choice: the largest packet, of a picture or of sound
PIXELS_MOST  :: 4096 * 2304 // our choice: 36 MiB
PACKETS_MOST :: 256 // our choice: passed over between two looks at the keys
LAND_MOST    :: 1 << 12 // our choice: packets looked at for the picture of one place
JOIN         :: 20 // of a second: sound that is off by less than such a part just goes on
TIME_US_MOST :: 1 << 40 // our choice: 12 days

Frame :: struct {
	file_offset, size, pts_us: u64,
	due:                       u64, // the frame of the stream that it comes with
}
#assert(size_of(Frame) == 32)

Video :: struct {
	demuxer:       mkv.Demuxer,
	sound:         int, // tracks, or -1
	picture:       int,
	pending:       mkv.Packet, // the next one, if is_pending
	is_pending:    bool,
	over:          bool, // there are no more
	landing:       bool, // no sound came since the last seek
	from_us:       u64, // where that went
	sound_at:      u64, // the sample that is made next
	end_us:        u64, // of the last picture so far
	ring:          [RING_MOST]Frame,
	first, count:  int,
	memory:        [^]u8, // for the two below
	memory_bytes:  int,
	packet:        []u8,
	pixels:        []u32,
	width, height: int, // of the picture in `pixels`, or 0
	shown_us:      u64, // when that begins
	decoder:       image.Jpeg_Decoder,
}

g_video: Video

video_shown :: proc "contextless" () -> bool {
	return g_ready && g_source.format == .Matroska && g_video.picture >= 0
}

matroska_close :: proc "contextless" () {
	v := &g_video
	if v.memory != nil {
		ipc.memory_free(v.memory, v.memory_bytes)
	}
	v.memory, v.packet, v.pixels, v.width, v.height, v.shown_us = nil, nil, nil, 0, 0, 0
}

matroska_open :: proc "contextless" (t: ^Track, size: u64) -> (wrong: string) {
	v, s := &g_video, &g_source
	d := &v.demuxer
	if error := mkv.open(d, source_read, t, size); error != .None {
		return mkv.error_text(error)
	}
	v.sound, v.picture = mkv.track_first(d, .Audio), mkv.track_first(d, .Video)
	count := 0
	if v.picture >= 0 {
		count = d.tracks[v.picture].width * d.tracks[v.picture].height
		if count > PIXELS_MOST {
			return "The picture is too large"
		}
	}
	v.memory_bytes = PACKET_BYTES + count * size_of(u32)
	v.memory = ipc.memory_new(v.memory_bytes)
	v.packet = v.memory[:PACKET_BYTES]
	v.pixels = ([^]u32)(v.memory[PACKET_BYTES:])[:count]

	s.rate, s.channels, s.depth, s.stride = ipc.AUDIO_RATE, 1, 16, wave.BLOCK // silence
	if v.sound >= 0 {
		if wrong = track_sound_open(&d.tracks[v.sound]); wrong != "" {
			if v.picture < 0 {
				return
			}
			g_message = wrong
			v.sound = -1
		}
	}
	s.total = sample_of(d.duration_ns / 1000)
	video_land(0)
	matroska_seek(0)
	return ""
}

@(private)
track_sound_open :: proc "contextless" (t: ^mkv.Track) -> (wrong: string) {
	s := &g_source
	if t.codec == .Flac {
		d := &s.decoder
		if error := flac.open_header(d, packet_read(t.private_at, t.private_size), g_samples); error != .None {
			return flac.error_text(error)
		}
		s.rate, s.channels, s.depth, s.stride = d.rate, d.channels, d.depth, len(flac.channel_samples(d, 0))
		return ""
	}
	if t.channels > flac.CHANNELS_MOST || t.depth % 8 != 0 || t.depth < 8 || t.depth > 32 {
		return "The sound is of an unknown kind"
	}
	s.rate, s.channels, s.depth = t.rate, t.channels, t.depth
	return ""
}

// The sample that is heard then.
@(private)
sample_of :: proc "contextless" (us: u64) -> u64 {
	return min(us, TIME_US_MOST) * u64(g_source.rate) / 1_000_000
}

// The bytes of a packet until the next call, or none if it is too large or cannot be read.
@(private)
packet_read :: proc "contextless" (offset, size: u64) -> []u8 {
	v := &g_video
	if size > PACKET_BYTES {
		return nil
	}
	count := 0
	for count < int(size) {
		got := source_read(g_source.track, offset + u64(count), v.packet[count:size])
		if got == 0 {
			break
		}
		count += got
	}
	return v.packet[:count]
}

// With `again`, the pictures that wait are still to be shown before.
matroska_seek :: proc "contextless" (sample: u64, again := false) {
	v := &g_video
	if !again {
		v.first, v.count = 0, 0
	}
	v.end_us = 0
	v.is_pending, v.over, v.landing = false, false, true
	v.sound_at, v.from_us = sample, sample * 1_000_000 / u64(g_source.rate)
	mkv.seek(&v.demuxer, v.from_us)
}

// The next block of sound, as block_next. Where the file has none there is silence, so that time goes on.
matroska_next :: proc "contextless" () -> bool {
	v, s := &g_video, &g_source
	for _ in 0 ..< PACKETS_MOST {
		if !v.is_pending && !v.over {
			status: mkv.Status
			v.pending, status = mkv.next_packet(&v.demuxer)
			switch status {
			case .Ok:  v.is_pending = true
			case .End: v.over = true
			case .Damaged, .Again:
				if status == .Damaged {
					g_message = DAMAGED
				}
				s.skipped = true
				return false
			}
		}
		if v.over {
			end := sample_of(v.end_us) // the last picture stays as long as any other
			s.ended = end <= v.sound_at
			return !s.ended && silence_make(end)
		}
		p := &v.pending
		due := sample_of(p.pts_us)
		switch p.track {
		case v.picture:
			// Its sound may still follow, but not much later.
			ahead := u64(s.rate) if v.sound >= 0 else 0
			if due > v.sound_at + ahead {
				return silence_make(due - ahead)
			}
			if !frame_put({file_offset = p.file_offset, size = p.size, pts_us = min(p.pts_us, TIME_US_MOST)}) {
				s.held = true
				return false
			}
			v.is_pending = false
		case v.sound:
			if due + 2 * u64(s.rate) < v.sound_at { // longer than any packet
				v.is_pending = false
				continue
			}
			if due > v.sound_at + u64(s.rate) / JOIN {
				return silence_make(due)
			}
			if packet_decode(due) {
				return true
			}
		case:
			v.is_pending = false
		}
	}
	s.skipped = true
	return false
}

// A block without a sound, at most up to that sample.
@(private)
silence_make :: proc "contextless" (until: u64) -> bool {
	v, s := &g_video, &g_source
	s.count = int(min(until - v.sound_at, u64(s.stride)))
	for channel in 0 ..< s.channels {
		for &sample in g_samples[channel * s.stride:][:s.count] {
			sample = 0
		}
	}
	v.sound_at += u64(s.count)
	return true
}

// Decodes the pending packet, or as much of it as fits, and leaves out what was already heard. False if
// nothing is left.
@(private)
packet_decode :: proc "contextless" (due: u64) -> bool {
	v, s := &g_video, &g_source
	p := &v.pending
	count := 0
	if v.demuxer.tracks[v.sound].codec == .Flac {
		v.is_pending = false
		ok: bool
		if count, ok = flac.decode_packet(&s.decoder, packet_read(p.file_offset, p.size)); !ok {
			g_message = DAMAGED
			return false
		}
	} else {
		frame := s.channels * s.depth / 8
		count = min(int(min(p.size, PACKET_BYTES)) / frame, wave.BLOCK)
		bytes := u64(count * frame)
		count = len(packet_read(p.file_offset, bytes)) / frame
		if count == 0 {
			v.is_pending = false
			return false
		}
		wave.unpack(v.packet, s.channels, s.depth, count, g_samples[:])
		p.file_offset += bytes
		p.size -= bytes
		p.pts_us += u64(count) * 1_000_000 / u64(s.rate)
	}
	heard := 0
	if v.sound_at > due && (v.landing || v.sound_at > due + u64(s.rate) / JOIN) {
		heard = int(min(v.sound_at - due, u64(count)))
	}
	if heard == count {
		return false
	}
	v.landing = false
	s.at, s.count = heard, count
	v.sound_at += u64(count - heard)
	return true
}

// Lets a picture wait for its time. False if there is no room for now.
@(private)
frame_put :: proc "contextless" (f: Frame) -> bool {
	v, f := &g_video, f
	f.due = clock_count(&g_clock, place_of_us(f.pts_us))
	if f.pts_us <= v.from_us { // so those before it are never seen
		frames_forget(f.due)
	}
	if v.count == RING_MOST {
		if sound_waiting() > LAST {
			return false
		}
		v.first += 1 // the sound is so far behind in the file that it would never come
		v.count -= 1
	}
	v.ring[(v.first + v.count) % RING_MOST] = f
	v.count += 1
	frame_us := v.demuxer.tracks[v.picture].frame_ns / 1000
	v.end_us = max(v.end_us, f.pts_us + (frame_us if frame_us != 0 else 1_000_000 / 24))
	return true
}

// Pictures that would only come with that frame or later do not come any more.
frames_forget :: proc "contextless" (count: u64) {
	v := &g_video
	for v.count > 0 && v.ring[(v.first + v.count - 1) % RING_MOST].due >= count {
		v.count -= 1
	}
}

// The first frame of ours that is not before that time.
place_of_us :: proc "contextless" (us: u64) -> u64 {
	return (min(us, TIME_US_MOST) * ipc.AUDIO_RATE + 999_999) / 1_000_000
}

// Decodes the picture whose time it is, and leaves out those before it. False if that is still the old one.
video_step :: proc "contextless" () -> bool {
	v, now := &g_video, count_heard()
	if v.count == 0 || v.ring[v.first % RING_MOST].due > now {
		return false
	}
	for v.count > 1 && v.ring[(v.first + 1) % RING_MOST].due <= now {
		v.first += 1
		v.count -= 1
	}
	f := v.ring[v.first % RING_MOST]
	v.first += 1
	v.count -= 1
	frame_decode(f)
	return true
}

// How long until the next picture.
video_wait_us :: proc "contextless" () -> u64 {
	v := &g_video
	if v.count == 0 {
		return PICTURE_US
	}
	now, next := count_heard(), v.ring[v.first % RING_MOST].due
	return (next - now) * 1_000_000 / ipc.AUDIO_RATE if next > now else 0
}

@(private)
frame_decode :: proc "contextless" (f: Frame) {
	v := &g_video
	width, height, error := image.jpeg_decode_bgra(&v.decoder, packet_read(f.file_offset, f.size), v.pixels, v.demuxer.tracks[v.picture].width)
	if error != .None {
		g_message = DAMAGED
	}
	if error != .Too_Large && width > 0 && height > 0 {
		v.width, v.height = width, height
	}
	v.shown_us = f.pts_us
}

// Shows the picture of a place while nothing plays. Wherever the file was read before is lost.
video_land :: proc "contextless" (place: u64) {
	v := &g_video
	if g_source.format != .Matroska || v.picture < 0 {
		return
	}
	at := place * 1_000_000 / ipc.AUDIO_RATE
	mkv.seek(&v.demuxer, at)
	found: mkv.Packet
	for _ in 0 ..< LAND_MOST {
		p, status := mkv.next_packet(&v.demuxer)
		if status == .End {
			break
		}
		if status != .Ok || p.track != v.picture {
			continue
		}
		if found.size != 0 && p.pts_us > at {
			break
		}
		found = p
	}
	if found.size != 0 {
		frame_decode({file_offset = found.file_offset, size = found.size, pts_us = found.pts_us})
	}
}

/*
Shows the picture behind the one that is shown, or the one before it. Packets only come from the start of a cluster on,
so a step back looks at the cluster of the time before, and further back if that has none of an earlier time. False if
there is none.
*/
video_single :: proc "contextless" (way: int) -> bool {
	v := &g_video
	at := v.shown_us
	back := u64(1)
	for _ in 0 ..< 4 {
		mkv.seek(&v.demuxer, at if way > 0 else at - min(at, back))
		found: mkv.Packet
		for _ in 0 ..< LAND_MOST {
			p, status := mkv.next_packet(&v.demuxer)
			if status == .End || status == .Ok && p.track == v.picture && p.pts_us >= at && way < 0 {
				break
			}
			if status != .Ok || p.track != v.picture || way > 0 && p.pts_us <= at {
				continue
			}
			found = p
			if way > 0 {
				break
			}
		}
		if found.size != 0 {
			frame_decode({file_offset = found.file_offset, size = found.size, pts_us = min(found.pts_us, TIME_US_MOST)})
			g_place = place_of_us(found.pts_us)
			return true
		}
		if way > 0 || back >= at {
			break
		}
		back = 1_000_000 if back == 1 else back * 4
	}
	return false
}

// As large as there is room for, in the middle, in the shape that the file asks for.
video_draw :: proc "contextless" (r: draw.Rect) {
	v := &g_video
	if v.width == 0 || r.w <= 0 || r.h <= 0 {
		return
	}
	t := &v.demuxer.tracks[v.picture]
	shown_w, shown_h := int(t.shown_w), int(t.shown_h)
	to := r
	to.h = max(r.w * shown_h / shown_w, 1)
	if to.h > r.h {
		to.w, to.h = max(r.h * shown_w / shown_h, 1), r.h
	}
	to.x += (r.w - to.w) / 2
	to.y += (r.h - to.h) / 2
	from := draw.surface(raw_data(v.pixels), t.width, v.width, v.height)
	draw.stretch(g_ui.surface, to, from, from.clip)
}
