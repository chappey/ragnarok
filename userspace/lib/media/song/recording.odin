#+vet !unused-procedures
package song

import "lib:encoding/ini"
import "lib:encoding/json"
import "lib:fmt"
import "lib:media/flac"
import "lib:media/synth"

/*
Recordings as sounds. All of a song are in one piece of memory that the caller gets once there is one, and a sound has a
part of it. In a file each is a section behind the patterns, with blocks of FLAC in base64 as its lines.
*/

RECORDED_MOST :: 2 << 20 // our choice: frames of all of them together. 4 MiB, or 44 s at 48 kHz
TAKES_MOST    :: 128 // our choice: more than there are sounds, for those that undo can bring back

RATE_LEAST :: 1000 // our choice
RATE_MOST  :: 1 << 20 - 1 // what a WAV file can have here

@(private="file")
BLOCK :: flac.WRITE_BLOCK
@(private="file")
BLOCK_BYTES :: BLOCK * 2 + 64 // of FLAC at most, as both sides are the same: one as it is, and the other nothing
BLOCK_TEXT  :: (BLOCK_BYTES + 2) / 3 * 4 + 16 // of a line. The caller needs room for one more of these when it writes
@(private="file")
TITLE_TEXT :: 160 // of what is said about a recording

// Of a file with recordings. Every song fits, as one without them does.
RECORDED_BYTES_MOST :: BYTES_MOST + INSTRUMENTS * (TITLE_TEXT + BLOCK_TEXT) + RECORDED_MOST / BLOCK * BLOCK_TEXT

Take :: struct {
	at, count: int, // in `frames`
	rate:      int,
}

Recordings :: struct {
	takes:   [TAKES_MOST]Take, // by where they are. One without frames is free
	count:   int,
	used:    int, // frames
	encoder: flac.Encoder,
	frames:  [RECORDED_MOST]i16,
}

// What it takes to read them, which nobody needs afterwards
Unpacker :: struct {
	decoder: flac.Decoder,
	samples: [flac.SAMPLES_MOST]i64,
}

// Room for a new one, which is silent so far.
take_new :: proc "contextless" (r: ^Recordings, count, rate: int) -> (take: int, ok: bool) {
	if r.count == TAKES_MOST || count < 1 || count > RECORDED_MOST - r.used {
		return
	}
	take = r.count
	r.takes[take] = {r.used, count, clamp(rate, RATE_LEAST, RATE_MOST)}
	r.count += 1
	r.used += count
	for &frame in take_frames(r, take) {
		frame = 0
	}
	return take, true
}

// The last one gets shorter. Without any frames it is gone.
take_cut :: proc "contextless" (r: ^Recordings, count: int) {
	t := &r.takes[r.count - 1]
	r.used -= t.count - count
	t.count = count
	r.count -= 1 if count == 0 else 0
}

take_frames :: proc "contextless" (r: ^Recordings, take: int) -> []i16 {
	t := r.takes[take]
	return r.frames[t.at:][:t.count]
}

// As a sound that is as high as it was at C-4
take_sample :: proc "contextless" (r: ^Recordings, take: int) -> synth.Sample {
	return {frames = take_frames(r, take), rate = r.takes[take].rate, key = 60}
}

// Which one that is, or -1
take_of :: proc "contextless" (r: ^Recordings, s: synth.Sample) -> int {
	if r != nil && len(s.frames) > 0 {
		for t, i in r.takes[:r.count] {
			if raw_data(s.frames) == &r.frames[t.at] {
				return i
			}
		}
	}
	return -1
}

has_recordings :: proc "contextless" (s: ^Song) -> bool {
	for &sample in s.samples {
		if len(sample.frames) > 0 {
			return true
		}
	}
	return false
}

// Moves together those that are in `keep`, for these songs too, and forgets the others. `moved` says which one each is then.
takes_pack :: proc "contextless" (r: ^Recordings, keep: bit_set[0 ..< TAKES_MOST; u128], songs: ..^Song) -> (moved: [TAKES_MOST]u8) {
	count, used := 0, 0
	for i in 0 ..< r.count {
		if i not_in keep {
			continue
		}
		t := r.takes[i]
		from := take_frames(r, i)
		copy(r.frames[used:], from)
		for s in songs {
			for &sample in s.samples {
				if len(sample.frames) > 0 && raw_data(sample.frames) == raw_data(from) {
					sample.frames = r.frames[used:][:t.count]
				}
			}
		}
		t.at = used
		r.takes[count] = t
		moved[i] = u8(count)
		count += 1
		used += t.count
	}
	r.count, r.used = count, used
	return
}

// -- As text --

// How many lines it takes, the first of which says all but the sound.
recording_lines :: proc "contextless" (s: ^Song, number: int) -> int {
	count := len(s.samples[number].frames)
	return 1 + blocks_of(count) if count > 0 else 0
}

@(private="file")
blocks_of :: proc "contextless" (frames: int) -> int {
	return (frames + BLOCK - 1) / BLOCK
}

// One of these. `w` needs room for BLOCK_TEXT more.
recording_write :: proc "contextless" (s: ^Song, e: ^flac.Encoder, w: ^ini.Writer, number, line: int) -> ini.Error {
	sample := &s.samples[number]
	section, text: [24]u8
	title := fmt.bprintf(section[:], "recording %i", number + 1)
	if line == 0 {
		ini.put(w, title, "rate", fmt.bprintf(text[:], "%i", sample.rate)) or_return
		ini.put(w, title, "key", fmt.bprintf(text[:], "%i", int(sample.key * 100 + 0.5))) or_return
		if sample.loop_end > 0 {
			ini.put(w, title, "loop", fmt.bprintf(text[:], "%i %i", sample.loop_start, sample.loop_end)) or_return
		}
		return ini.put(w, title, "length", fmt.bprintf(text[:], "%i", len(sample.frames)))
	}
	rest := sample.frames[(line - 1) * BLOCK:]
	both: [BLOCK][2]i16
	count := min(len(rest), BLOCK)
	for frame, i in rest[:count] {
		both[i] = frame
	}
	bytes: [flac.WRITE_BYTES_MOST]u8
	letters: [BLOCK_TEXT]u8
	e.rate, e.number = synth.RATE, 0 // each stands for itself. The rate they have is said above
	packed := bytes[:min(flac.frame_write(e, both[:count], bytes[:]), BLOCK_BYTES)]
	at := 0
	for i := 0; i < len(packed); i += 3 {
		three: [3]u8
		n := copy(three[:], packed[i:])
		four := json.base64_four(three)
		for &c in four[n + 1:] {
			c = '='
		}
		at += copy(letters[at:], four[:])
	}
	return ini.put(w, title, fmt.bprintf(text[:], "%i", line - 1), string(letters[:at]))
}

// How many the file says it has, for whoever has to find memory for them first
recordings_promised :: proc "contextless" (text: string) -> int {
	r := ini.reader(text, RECORDED_BYTES_MOST)
	for section, key, value in ini.next(&r) {
		if section != HEAD {
			break
		}
		if key == "recordings" {
			number, ok := ini.parse_i64(value)
			return int(clamp(number, 0, INSTRUMENTS)) if ok else 0
		}
	}
	return 0
}

@(private)
Recordings_Reader :: struct {
	to:      ^Recordings,
	u:       ^Unpacker,
	blocks:  [INSTRUMENTS]int, // that came
	damaged: bool,
}

@(private)
recordings_begin :: proc "contextless" (r: ^Recordings_Reader) {
	e := &r.to.encoder
	e^ = {}
	e.rate = synth.RATE
	head: [flac.WRITE_HEAD_BYTES]u8
	flac.head_write(e, &head)
	r.damaged = flac.open_header(&r.u.decoder, head[:], &r.u.samples) != .None
}

@(private)
recording_read :: proc "contextless" (r: ^Recordings_Reader, s: ^Song, number: int, key, value: string) {
	if r.to == nil || r.u == nil {
		r.damaged = true
		return
	}
	sample := &s.samples[number]
	n, is_number := ini.parse_i64(value)
	switch key {
	case "rate": sample.rate = int(clamp(n, RATE_LEAST, RATE_MOST)) if is_number else 0
	case "key":  sample.key = f32(clamp(n, 0, KEY_MOST * 100)) / 100 if is_number else 60
	case "loop":
		rest := value
		first, _ := ini.parse_i64(word_next(&rest, ' ') or_else "")
		end, _ := ini.parse_i64(word_next(&rest, ' ') or_else "")
		sample.loop_start, sample.loop_end = int(clamp(first, 0, RECORDED_MOST)), int(clamp(end, 0, RECORDED_MOST))
	case "length":
		take, ok := take_new(r.to, int(clamp(n, 0, RECORDED_MOST + 1)), sample.rate if sample.rate > 0 else synth.RATE)
		if !is_number || !ok || len(sample.frames) > 0 {
			r.damaged = true
			return
		}
		sample.frames = take_frames(r.to, take)
	case:
		n, is_number = ini.parse_i64(key)
		at := r.blocks[number] * BLOCK
		if !is_number || n != i64(r.blocks[number]) || at >= len(sample.frames) {
			r.damaged = true // the others come where they belong
			if !is_number || n <= i64(r.blocks[number]) || n >= i64(blocks_of(len(sample.frames))) {
				return
			}
			at = int(n) * BLOCK
			r.blocks[number] = int(n)
		}
		r.blocks[number] += 1
		bytes: [BLOCK_BYTES + 2]u8
		packed, good := json.base64_bytes(value, bytes[:])
		into := sample.frames[at:][:min(len(sample.frames) - at, BLOCK)]
		count := 0
		if good {
			count, good = flac.decode_packet(&r.u.decoder, packed)
		}
		if !good || count != len(into) {
			r.damaged = true
			return
		}
		for &frame, i in into {
			frame = i16(flac.channel_samples(&r.u.decoder, 0)[i])
		}
	}
}

// What was said and did not come is missing.
@(private)
recordings_end :: proc "contextless" (r: ^Recordings_Reader, s: ^Song, promised: int) {
	count := 0
	for &sample, i in s.samples {
		if len(sample.frames) == 0 {
			sample = {}
			continue
		}
		count += 1
		r.damaged |= r.blocks[i] * BLOCK < len(sample.frames)
		if sample.rate == 0 {
			sample.rate = synth.RATE
			r.damaged = true
		}
		if sample.loop_end != 0 && (sample.loop_end > len(sample.frames) || sample.loop_start >= sample.loop_end) {
			sample.loop_start, sample.loop_end = 0, 0
			r.damaged = true
		}
	}
	r.damaged |= count != promised
}
