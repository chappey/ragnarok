#+vet !unused-procedures
/*
FLAC: from a file to samples and back, and from samples of any rate to those of the sound card. The caller owns all
memory and reads the file, of which nothing is trusted. Whole numbers only. RFC 9639, Services 27

  flac.odin      what is in front of the frames, going through them, and finding a place
  frame.odin     one frame
  packet.odin    frames that come one by one out of another kind of file
  input.odin     bits and sums
  write.odin     from samples to frames
  resample.odin  two channels at 48 kHz from whatever there is
*/
// [spec:rfc-9639] [doc:services/27#27]
package flac

import "base:intrinsics"

CHANNELS_MOST :: 8 // [spec:rfc-9639#9.1.3]
BLOCK_MOST    :: 65535 // samples of each channel in a frame. [spec:rfc-9639#9.1.6]
SAMPLES_MOST  :: CHANNELS_MOST * BLOCK_MOST // what is enough for every file

@(private)
METADATA_MOST :: 1024 // our choice: blocks in front of the frames
@(private)
FIELDS_MOST :: 1024 // our choice: comments that are looked at
@(private)
NAME_BYTES :: 8 // the longest name of a field that we look for, with its "="
@(private)
FRAME_BYTES :: 1 << 24 // more than the start of a file can say a frame has. [spec:rfc-9639#8.2]

TEXT_BYTES :: 120 // our choice
Text :: struct {
	bytes: [TEXT_BYTES]u8, // UTF-8, if whoever wrote it kept to that
	count: int,
}

Decoder :: struct {
	rate, channels, depth: int, // samples a second, and bits of each
	total:                 u64, // samples of each channel; 0 if the file does not say
	title, artist, album:  Text,
	samples:               []i64, // by the caller. See channel_samples
	sample:                u64, // the number of the one after the last block
	// The rest is ours.
	block_most: int,
	size:       u64, // of the file
	frames:     u64, // where the first is in the file
	number:     u64, // of its first sample, as a file can be cut out of a longer one
	seeks:      u64, // where the seek table is, and its points
	seek_count: u64,
	lost:       bool, // the last frame was damaged, so the next one has to be found
	packet:     []u8, // of whoever uses open_header and decode_packet: all that `input` can read
	input:      Input,
}

Status :: enum {
	Ok,
	Damaged, // some was left out. The next call goes on behind it
	End,
}

// The samples of a channel, of which a block has the first ones.
channel_samples :: proc "contextless" (d: ^Decoder, channel: int) -> []i64 {
	return d.samples[channel * d.block_most:][:d.block_most]
}

Error :: enum u8 {
	None,
	Not_Flac,
	Cut_Off,
	Damaged, // what is in front of the sound
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None     = "",
		.Not_Flac = "This is not a FLAC file",
		.Cut_Off  = "The file ends before any sound",
		.Damaged  = "The start of the file is damaged",
	}
	return texts[error]
}

// Reads all that is in front of the frames. [spec:rfc-9639#8]
open :: proc "contextless" (d: ^Decoder, read: Read, user_ptr: rawptr, size: u64, samples: ^[SAMPLES_MOST]i64) -> Error {
	crc_begin()
	// Field by field, as the input is large.
	f := &d.input
	f.read, f.user_ptr, f.base, f.count = read, user_ptr, 0, 0
	d.rate, d.channels, d.depth, d.total = 0, 0, 0, 0
	d.title.count, d.artist.count, d.album.count = 0, 0, 0
	d.samples, d.sample, d.size, d.lost = samples[:], 0, size, false
	d.seeks, d.seek_count, d.number = 0, 0, 0

	input_seek(f, 0)
	if string(input_look(f, 4)) != "fLaC" {
		return .Not_Flac
	}
	place := u64(4)
	for block := 0; ; block += 1 {
		input_seek(f, place)
		head := input_look(f, 4)
		if len(head) < 4 || block == METADATA_MOST {
			return .Cut_Off
		}
		type, last := head[0] & 0x7F, head[0] & 0x80 != 0
		bytes := u64(head[1]) << 16 | u64(head[2]) << 8 | u64(head[3])
		place += 4
		if (type == 0) != (block == 0) || type == 127 {
			return .Damaged
		}
		switch type {
		case 0:
			if bytes < 34 || !streaminfo_read(d, place) {
				return .Damaged
			}
		case 3: d.seeks, d.seek_count = place, bytes / SEEK_POINT_BYTES
		case 4: comments_read(d, place, place + bytes)
		}
		place += bytes
		if last {
			break
		}
	}
	d.frames = place
	input_seek(f, place)
	if first, ok := header_read(d, input_look(f, HEADER_BYTES_MOST)); ok {
		d.number = first.sample
	}
	input_seek(f, place)
	return .None
}

// [spec:rfc-9639#8.2]
@(private)
streaminfo_read :: proc "contextless" (d: ^Decoder, place: u64) -> bool {
	f := &d.input
	input_seek(f, place)
	bits_take(f, 16)
	d.block_most = int(bits_take(f, 16))
	bits_take(f, 48) // the sizes of frames
	d.rate = int(bits_take(f, 20))
	d.channels = int(bits_take(f, 3)) + 1
	d.depth = int(bits_take(f, 5)) + 1
	d.total = bits_take(f, 36)
	return !f.over && d.block_most >= 16 && d.rate > 0 && d.depth >= 4
}

// Keeps the first title, artist and album. [spec:rfc-9639#8.6]
@(private)
comments_read :: proc "contextless" (d: ^Decoder, place, end: u64) {
	number :: proc "contextless" (d: ^Decoder, place: ^u64, end: u64) -> (value: u64, ok: bool) {
		input_seek(&d.input, place^)
		bytes := input_look(&d.input, 4)
		if len(bytes) < 4 || end - place^ < 4 {
			return
		}
		place^ += 4
		return u64(intrinsics.unaligned_load((^u32le)(&bytes[0]))), true
	}
	place := place
	maker, ok := number(d, &place, end)
	if !ok || maker > end - place {
		return
	}
	place += maker
	count: u64
	if count, ok = number(d, &place, end); !ok {
		return
	}
	for _ in 0 ..< min(count, FIELDS_MOST) {
		length: u64
		if length, ok = number(d, &place, end); !ok || length > end - place {
			return
		}
		input_seek(&d.input, place)
		field := input_look(&d.input, int(min(length, NAME_BYTES + TEXT_BYTES)))
		text_keep(&d.title, field, "TITLE=")
		text_keep(&d.artist, field, "ARTIST=")
		text_keep(&d.album, field, "ALBUM=")
		place += length
	}
}

@(private)
text_keep :: proc "contextless" (text: ^Text, field: []u8, name: string) {
	if text.count > 0 || len(field) < len(name) {
		return
	}
	for i in 0 ..< len(name) {
		c := field[i]
		if (c - 32 if c >= 'a' && c <= 'z' else c) != name[i] {
			return
		}
	}
	value := field[len(name):]
	text.count = copy(text.bytes[:], value)
	if text.count < len(value) {
		for text.count > 0 && value[text.count] & 0xC0 == 0x80 { // no half characters
			text.count -= 1
		}
	}
}

// Decodes the next block, of `count` samples for each channel. Each call does a limited amount of work.
next :: proc "contextless" (d: ^Decoder) -> (count: int, status: Status) {
	f := &d.input
	if d.total != 0 && d.sample >= d.total {
		return 0, .End
	}
	place := input_place(f)
	h: Header
	ok: bool
	if d.lost {
		end := place + FRAME_BYTES
		if h, place, ok = header_find(d, place, end); !ok {
			input_seek(f, place)
			return 0, .End if place < end else .Damaged
		}
	} else {
		input_seek(f, place)
		bytes := input_look(f, HEADER_BYTES_MOST)
		if len(bytes) == 0 {
			return 0, .End
		}
		h, ok = header_read(d, bytes)
	}
	if !ok || !frame_read(d, h, place) {
		input_seek(f, place + 1)
		d.lost = true
		return 0, .Damaged
	}
	if d.lost { // only now is its number worth something
		d.sample = max(d.sample, h.sample - min(d.number, h.sample))
		d.lost = false
	}
	count = h.size
	if d.total != 0 {
		count = int(min(u64(count), d.total - min(d.sample, d.total)))
	}
	d.sample += u64(count)
	return count, .Ok
}

@(private)
SEEK_POINT_BYTES :: 18 // [spec:rfc-9639#8.5.1]
@(private)
SEEK_CLOSE :: 1024 // our choice: bytes that are not worth halving again

/*
Goes to the block with that sample and decodes it; the sample is at `at` in it. The seek table gives a start,
if it tells the truth. From there on the numbers in the headers lead there, by halving what is left. A header
counts only if its number lies between those that are known already, so each step gets closer. RFC 9639, 11
*/
// [spec:rfc-9639#11]
seek :: proc "contextless" (d: ^Decoder, sample: u64) -> (at, count: int, status: Status) {
	if d.total != 0 && sample >= d.total {
		d.sample = d.total
		return 0, 0, .End
	}
	low, low_sample := d.frames, u64(0)
	high, high_sample := d.size, d.total if d.total != 0 else max(u64)
	if place, first, ok := seek_point(d, sample); ok {
		low, low_sample = place, first
	}
	for high > low && high - low > SEEK_CLOSE {
		middle := low + (high - low) / 2
		h, place, ok := header_find(d, middle, min(high, middle + FRAME_BYTES))
		for ok && (h.sample <= d.number + low_sample || h.sample - d.number >= high_sample) { // a false one
			h, place, ok = header_find(d, place + 1, min(high, middle + FRAME_BYTES))
		}
		if !ok {
			high = middle
		} else if first := h.sample - d.number; first > sample {
			high, high_sample = middle, first
		} else {
			low, low_sample = place, first
		}
	}
	input_seek(&d.input, low)
	d.sample, d.lost = low_sample, false
	for {
		count, status = next(d)
		if status != .Ok {
			return
		}
		if d.sample > sample {
			first := d.sample - u64(count)
			return int(sample - min(first, sample)), count, .Ok
		}
		if place := input_place(&d.input); place >= high && place < d.size {
			return 0, 0, .Damaged // the sample has to begin before `high`, so the numbers are false
		}
	}
}

// The last point of the seek table that is not behind that sample, if a frame begins there. [spec:rfc-9639#8.5]
@(private)
seek_point :: proc "contextless" (d: ^Decoder, sample: u64) -> (place, first: u64, ok: bool) {
	low, high := u64(0), d.seek_count
	for low < high {
		middle := low + (high - low) / 2
		input_seek(&d.input, d.seeks + middle * SEEK_POINT_BYTES)
		bytes := input_look(&d.input, SEEK_POINT_BYTES)
		if len(bytes) < SEEK_POINT_BYTES {
			return
		}
		number := u64(intrinsics.unaligned_load((^u64be)(&bytes[0])))
		if number > sample {
			high = middle
			continue
		}
		low = middle + 1
		first, place = number, u64(intrinsics.unaligned_load((^u64be)(&bytes[8])))
		ok = true
	}
	if !ok || place >= d.size - min(d.frames, d.size) {
		return 0, 0, false
	}
	place += d.frames
	input_seek(&d.input, place)
	h: Header
	h, ok = header_read(d, input_look(&d.input, HEADER_BYTES_MOST))
	return place, first, ok && h.sample == d.number + first
}
