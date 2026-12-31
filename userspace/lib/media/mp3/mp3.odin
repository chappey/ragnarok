#+vet !unused-procedures
/*
MP3: MPEG-1, 2 and 2.5 Layer III, from a file to samples. The caller owns all memory and reads the file, of which
nothing is trusted. No document of ISO was at hand: Services 81 says what this was built from.

  mp3.odin        opening, going through the frames, and finding a place
  tag.odin        ID3 and APE tags, and what encoders say about the whole file in its first frame
  header.odin     headers of frames, and finding one
  input.odin      the file, and bits
  granule.odin    from the bits of a granule to its 576 frequencies
  synthesis.odin  from frequencies to samples
  table.odin      numbers that the format fixes
*/
// [doc:services/81#81]
package mp3

import "base:intrinsics"

FRAME_SAMPLES :: 1152 // of each channel in a frame of MPEG-1. The others have half as many
SAMPLES_MOST  :: 2 * FRAME_SAMPLES // what is enough for every file
DEPTH         :: 24 // our choice: bits of a sample that comes out, of which the format itself knows none

@(private)
WALK_MOST :: 16 << 20 // our choice: bytes in which one seek looks for headers. In QEMU without hardware help that takes 1 to 2 s
@(private)
WARM_BYTES_MOST :: 1 << 20 // our choice: bytes behind that in which it decodes. All frames that it needs have far less
@(private)
WARM_LOW, WARM_HIGH :: 88, 11 // frames that one can depend on: it reaches back 255 bytes in frames that have 3 of their own, or 511 in those that have 58, and a granule sounds on in the two behind it
@(private)
INDEX_MOST :: 1024 // our choice
@(private)
DECODER_DELAY :: 529 // samples that every decoder is late, which LAME does not count in its delay

TEXT_BYTES :: 120 // our choice
Text :: struct {
	bytes: [TEXT_BYTES]u8, // UTF-8
	count: int,
}

Decoder :: struct {
	rate, channels:       int, // samples a second
	bit_rate:             int, // in kbit/s, on average
	total:                u64, // samples of each channel. Only an estimate if the file does not say it: see `counted`
	counted:              bool,
	title, artist, album: Text,
	samples:              []i64, // by the caller. See channel_samples
	sample:               u64, // the number of the one after the last block
	// The rest is ours.
	kind:                 u32, // what the headers of all frames have in common
	low:                  bool, // MPEG-2 or 2.5, with one granule in a frame
	bands:                int, // of BANDS_LONG and BANDS_SHORT
	frame_samples:        int,
	free_size:            int, // of a frame without its padding, if the headers do not say a bit rate
	first, end:           u64, // where the sound is in the file
	mean, mean_of:        u64, // so many bytes have so many frames, if all have the same bit rate
	constant:             bool, // they do, and lie where they have to
	skip:                 u64, // samples in front of the music
	place:                u64, // of the next frame
	frame:                u64, // and its number
	exact:                bool, // it was counted and not estimated
	last_size:            int, // of the frame before
	lost:                 bool, // since `lost_at` there was no frame
	lost_at:              u64,
	contents:             [100]u8, // where each hundredth of the time is, in parts of 256
	contents_at:          u64, // from where on, and of how many bytes; 0 if there are none
	contents_size:        u64,
	index:                [INDEX_MOST]Point,
	index_count:          int,
	index_step:           u64, // frames from one to the next
	main:                 [RESERVOIR + FRAME_MOST + 8]u8, // what is left of the frames before, and this one
	main_count:           int, // of the former
	factors:              [2][FACTORS_MOST]u8,
	granules:             [2][2]Granule, // for each channel, in this frame
	lines:                [2][LINES]f32,
	moments:              [20][32]f32, // of the subbands. The last two only fill the lanes
	overlap:              [2][8][18]Lane, // for each four subbands
	waves:                [2][16][16]Lane, // the last 16 outputs of the cosine transform, in a ring
	wave_at:              [2]int,
	input:                Input,
}

@(private)
Point :: struct {
	frame, place: u64,
}

Status :: enum {
	Ok,
	Damaged, // some was left out. The next call goes on behind it
	End,
}

Error :: enum u8 {
	None,
	Not_Mp3,
}

error_text :: proc "contextless" (error: Error) -> string {
	return "There is no MP3 sound in this file" if error == .Not_Mp3 else ""
}

// The samples of a channel, of which a block has the first ones.
channel_samples :: proc "contextless" (d: ^Decoder, channel: int) -> []i64 {
	return d.samples[channel * FRAME_SAMPLES:][:FRAME_SAMPLES]
}

// Reads the tags, and finds the first frame.
open :: proc "contextless" (d: ^Decoder, read: Read, user_ptr: rawptr, size: u64, samples: ^[SAMPLES_MOST]i64) -> Error {
	tables_make()
	intrinsics.mem_zero(d, size_of(Decoder))
	d.input.read, d.input.user_ptr = read, user_ptr
	d.samples, d.end = samples[:], size
	place := heads_read(d)
	tail_read(d)
	place = first_find(d, place) or_return
	h, _ := header_at(d, place)
	d.first = place
	frames, counted := info_read(d, place, h)
	d.place, d.exact, d.index_step = d.first, true, 1
	d.last_size = h.size
	if d.first + 4 >= d.end { // it is only what an encoder says about the rest
		return .Not_Mp3
	}

	bytes := d.end - d.first
	if d.free_size != 0 {
		d.mean, d.mean_of = u64(d.free_size), 1
	} else {
		d.mean, d.mean_of = u64(d.frame_samples / 8 * h.bit_rate * 1000), u64(d.rate)
	}
	d.constant = constant_check(d, h.bit_rate)
	if !counted {
		frames = (bytes * d.mean_of + d.mean / 2) / d.mean
		if !d.constant {
			frames = frames_count(d)
		}
	}
	samples_all := frames * u64(d.frame_samples)
	d.bit_rate = int(bytes * 8 * u64(d.rate) / max(samples_all, 1) + 500) / 1000 if !d.constant || d.free_size != 0 else h.bit_rate
	if counted {
		d.total, d.counted = min(d.total, samples_all - min(d.skip, samples_all)), true
	} else {
		d.total = samples_all - min(d.skip, samples_all)
	}
	start_again(d)
	return .None
}

@(private)
start_again :: proc "contextless" (d: ^Decoder) {
	d.place, d.frame, d.exact, d.lost, d.sample = d.first, 0, true, false, 0
	sound_forget(d)
}

// If the bit rate is the same all over, each frame lies where it has to. Looks at a few places.
@(private)
constant_check :: proc "contextless" (d: ^Decoder, bit_rate: int) -> bool {
	PLACES :: 12 // our choice
	frames := (d.end - d.first) * d.mean_of / d.mean
	for n in 0 ..< u64(PLACES) {
		frame := frames * n / PLACES
		place := frame_near(d, frame) or_return
		h := header_at(d, place) or_return
		if h.bit_rate != bit_rate {
			return false
		}
	}
	return true
}

// Where that frame is if all have the same bit rate, give or take the byte that some have more than others.
@(private)
frame_near :: proc "contextless" (d: ^Decoder, frame: u64) -> (place: u64, ok: bool) {
	about := d.first + frame * d.mean / d.mean_of
	for off in ([?]u64{2, 3, 1, 4, 0}) {
		if place = about + off - 2; about + off >= d.first + 2 && chain_check(d, place, d.kind, 1) {
			return place, true
		}
	}
	return
}

// Counts the frames, or as many as there are in the first part of a large file, and takes the rest to be like them.
@(private)
frames_count :: proc "contextless" (d: ^Decoder) -> u64 {
	status := walk(d, max(u64))
	if status == .End || d.place >= d.end || d.place <= d.first {
		return d.frame
	}
	return u64(f64(d.frame) * f64(d.end - d.first) / f64(d.place - d.first))
}

// Goes on to that frame without looking at more than the headers, but not further than WALK_MOST.
@(private)
walk :: proc "contextless" (d: ^Decoder, frame: u64) -> Status {
	until := d.place + WALK_MOST
	for d.frame < frame && d.place < until {
		if _, _, status := frame_next(d); status == .End {
			return .End
		}
	}
	return .Ok
}

/*
The next frame, which is the only thing that moves `place` and `frame`, so all who go through a file count the same. What
is not a frame is passed over, but at most SEARCH_MOST of it in one call. Frames that seem to be missing are counted too, as
the others would come too early without them.
*/
@(private)
frame_next :: proc "contextless" (d: ^Decoder) -> (h: Header, place: u64, status: Status) {
	for _ in 0 ..< TAGS_MOST {
		if d.lost || d.place >= d.end {
			break
		}
		ok: bool
		if h, ok = header_at(d, d.place); ok && h.kind == d.kind {
			if u64(h.size) > d.end - d.place {
				return h, d.place, .End // the last one is cut off
			}
			place = d.place
			if d.exact {
				index_add(d)
			}
			d.place += u64(h.size)
			d.frame += 1
			d.last_size = h.size
			return h, place, .Ok
		}
		size := tag_size(input_look(&d.input, d.place, TAG_HEAD)) // files that were joined have some in the middle
		if size == 0 {
			break
		}
		d.place += size
	}
	if d.place >= d.end {
		return h, d.place, .End
	}
	if !d.lost {
		d.lost, d.lost_at = true, d.place
	}
	d.main_count = 0
	until := min(d.end, d.place + SEARCH_MOST)
	if at, ok := frame_find(d, d.place, until); ok {
		missing := (at - d.lost_at + u64(d.last_size) / 2) / u64(d.last_size)
		d.place, d.frame, d.lost = at, d.frame + missing, false
		return h, at, .Damaged
	}
	d.place = until
	if until == d.end || len(input_look(&d.input, until, 1)) == 0 { // or it is shorter than it was said to be
		return h, until, .End
	}
	return h, until, .Damaged
}

@(private)
index_add :: proc "contextless" (d: ^Decoder) {
	if d.index_count > 0 && d.frame < d.index[d.index_count - 1].frame + d.index_step {
		return
	}
	if d.index_count == INDEX_MOST {
		for i in 0 ..< INDEX_MOST / 2 {
			d.index[i] = d.index[2 * i]
		}
		d.index_count /= 2
		d.index_step *= 2
		return // the next one comes soon enough
	}
	d.index[d.index_count] = {d.frame, d.place}
	d.index_count += 1
}

// Decodes the next block, of `count` samples for each channel. Each call does a limited amount of work.
next :: proc "contextless" (d: ^Decoder) -> (count: int, status: Status) {
	for {
		if d.counted && d.sample >= d.total {
			return 0, .End
		}
		h, place, found := frame_next(d)
		if found != .Ok {
			if found == .Damaged && !d.lost {
				d.sample = max(d.sample, sample_of(d, d.frame))
			}
			return 0, found
		}
		frame_decode(d, h, place, true)
		if count, status = block_cut(d, d.frame - 1); count > 0 || status == .End {
			return
		}
	}
}

// The first sample of the music in that frame.
@(private)
sample_of :: proc "contextless" (d: ^Decoder, frame: u64) -> u64 {
	first := frame * u64(d.frame_samples)
	return first - min(d.skip, first)
}

// Leaves of the frame that was decoded what belongs to the music. The encoder has put some in front of it, and behind it.
@(private)
block_cut :: proc "contextless" (d: ^Decoder, frame: u64) -> (count: int, status: Status) {
	first := frame * u64(d.frame_samples)
	from, to := u64(0), u64(d.frame_samples)
	if first < d.skip {
		from = min(d.skip - first, to)
	}
	if d.counted {
		end := d.skip + d.total
		if first >= end {
			d.sample = d.total
			return 0, .End
		}
		to = min(to, end - first)
	}
	if to <= from {
		return 0, .Ok
	}
	if from > 0 {
		for channel in 0 ..< d.channels {
			samples := channel_samples(d, channel)
			copy(samples, samples[from:to])
		}
	}
	d.sample = first + to - d.skip
	return int(to - from), .Ok
}

/*
Goes to the block with that sample and decodes it; the sample is at `at` in it. Frames have no numbers, so they are counted:
from the last place that is known, or, if all have the same size, by reckoning. Only in the far parts of a large file with
variable bit rate the place is an estimate, by the table that the encoder left. The samples are the same as if all before
them had been decoded.
*/
seek :: proc "contextless" (d: ^Decoder, sample: u64) -> (at, count: int, status: Status) {
	if d.counted && sample >= d.total {
		d.sample = d.total
		return 0, 0, .End
	}
	to := min(sample, 1 << 48) // no file is that long
	wanted := (to + d.skip) / u64(d.frame_samples)
	warm := u64(WARM_LOW if d.low else WARM_HIGH)
	from := wanted - min(wanted, warm)
	sound_forget(d)
	go_to(d, from)
	until := d.place + WARM_BYTES_MOST
	for _ in 0 ..< 4 * warm { // some may be damaged
		if d.place >= until { // there is more rubbish than sound
			break
		}
		h, place, found := frame_next(d)
		if found == .End {
			d.sample = max(sample_of(d, d.frame), to)
			return 0, 0, .End
		}
		if found == .Damaged {
			continue
		}
		frame := d.frame - 1
		frame_decode(d, h, place, frame + (2 if d.low else 1) >= wanted)
		if frame < wanted {
			continue
		}
		if count, status = block_cut(d, frame); count > 0 {
			first := d.sample - u64(count)
			return int(to - min(first, to)), count, .Ok
		}
		return
	}
	d.sample = sample_of(d, d.frame)
	return 0, 0, .Damaged
}

@(private)
go_to :: proc "contextless" (d: ^Decoder, frame: u64) {
	d.lost = false
	if d.constant && frame > 0 {
		if place, ok := frame_near(d, frame); ok {
			d.place, d.frame, d.exact = place, frame, true
			return
		}
	}
	if d.exact && d.frame <= frame && d.frame > 0 && frame - d.frame < d.index_step { // it goes on from here
	} else {
		d.place, d.frame, d.exact = d.first, 0, true
		low, high := 0, d.index_count
		for low < high {
			middle := (low + high) / 2
			if d.index[middle].frame <= frame {
				low = middle + 1
			} else {
				high = middle
			}
		}
		if low > 0 {
			d.place, d.frame = d.index[low - 1].place, d.index[low - 1].frame
		}
	}
	if walk(d, frame) == .End || d.frame >= frame {
		return
	}
	d.lost = false
	place := d.place
	all := (d.total + d.skip) / u64(d.frame_samples)
	if d.contents_size > 0 && all > 0 {
		hundredths := min(f64(frame) * 100 / f64(all), 99.99)
		n := int(hundredths)
		low := f64(d.contents[n])
		high := f64(d.contents[n + 1]) if n < 99 else 256
		place = d.contents_at + u64((low + max(high - low, 0) * (hundredths - f64(n))) / 256 * f64(d.contents_size))
	} else if all > d.frame {
		place += u64(f64(d.end - d.place) * f64(min(frame, all) - d.frame) / f64(all - d.frame))
	}
	place = clamp(place, d.place, d.end)
	d.exact = false
	if at, ok := frame_find(d, place, min(d.end, place + SEARCH_MOST)); ok {
		place = at
	}
	d.place, d.frame = place, frame
}