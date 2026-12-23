package play

import "base:intrinsics"
import "lib:app"
import "lib:draw"
import "lib:flac"
import "lib:image"
import "lib:ipc"
import "lib:mkv"
import "lib:wave"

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
}
#assert(size_of(Frame) == 24)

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
	v.memory, v.packet, v.pixels, v.width, v.height = nil, nil, nil, 0, 0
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
		if error := flac.open_header(d, packet_read(t.private_at, t.private_size), &g_samples); error != .None {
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

matroska_seek :: proc "contextless" (sample: u64) {
	v := &g_video
	v.first, v.count, v.end_us = 0, 0, 0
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
			if !frame_put({p.file_offset, p.size, min(p.pts_us, TIME_US_MOST)}) {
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
	v := &g_video
	if f.pts_us <= v.from_us { // so those before it are never seen
		v.count = 0
	}
	if v.count == RING_MOST {
		if app.g_sound.written.count - intrinsics.atomic_load(&app.g_sound.read.count) > LAST {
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

place_us :: proc "contextless" () -> u64 {
	return place_heard() * 1_000_000 / ipc.AUDIO_RATE
}

// Decodes the picture whose time it is, and leaves out those before it. False if that is still the old one.
video_step :: proc "contextless" (now_us: u64) -> bool {
	v := &g_video
	if v.count == 0 || v.ring[v.first % RING_MOST].pts_us > now_us {
		return false
	}
	for v.count > 1 && v.ring[(v.first + 1) % RING_MOST].pts_us <= now_us {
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
	now, next := place_us(), v.ring[v.first % RING_MOST].pts_us
	return next - now if next > now else 0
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
		frame_decode({found.file_offset, found.size, found.pts_us})
	}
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
