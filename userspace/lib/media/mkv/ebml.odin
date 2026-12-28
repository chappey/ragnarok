#+private
package mkv

import "base:intrinsics"

// Elements: a number that says what it is, one that says how long, and what is in it. RFC 8794

WINDOW_BYTES :: 4096 // our choice: of the file at once. A picture that is passed over costs one of these
HEAD_BYTES :: 4 + 8 // the longest there is in front of what is in an element. RFC 9559, 4.3
UNKNOWN :: max(u64) // the end of an element that does not say it. RFC 8794, 6.2

// RFC 8794, 11.2, and RFC 9559, 5.1
EBML                 :: 0x1A45DFA3
READ_VERSION         :: 0x42F7
ID_LENGTH            :: 0x42F2
SIZE_LENGTH          :: 0x42F3
DOC_TYPE             :: 0x4282
SEGMENT              :: 0x18538067
SEEK_HEAD            :: 0x114D9B74
SEEK                 :: 0x4DBB
SEEK_ID              :: 0x53AB
SEEK_POSITION        :: 0x53AC
INFO                 :: 0x1549A966
TIMESTAMP_SCALE      :: 0x2AD7B1
DURATION             :: 0x4489
CLUSTER              :: 0x1F43B675
TIMESTAMP            :: 0xE7
SIMPLE_BLOCK         :: 0xA3
BLOCK_GROUP          :: 0xA0
BLOCK                :: 0xA1
REFERENCE_BLOCK      :: 0xFB
TRACKS               :: 0x1654AE6B
TRACK_ENTRY          :: 0xAE
TRACK_NUMBER         :: 0xD7
TRACK_TYPE           :: 0x83
DEFAULT_DURATION     :: 0x23E383
CODEC_ID             :: 0x86
CODEC_PRIVATE        :: 0x63A2
CONTENT_ENCODINGS    :: 0x6D80
VIDEO                :: 0xE0
PIXEL_WIDTH          :: 0xB0
PIXEL_HEIGHT         :: 0xBA
DISPLAY_WIDTH        :: 0x54B0
DISPLAY_HEIGHT       :: 0x54BA
AUDIO                :: 0xE1
SAMPLING_FREQUENCY   :: 0xB5
CHANNELS             :: 0x9F
BIT_DEPTH            :: 0x6264
CUES                 :: 0x1C53BB6B
CUE_POINT            :: 0xBB
CUE_TIME             :: 0xB3
CUE_TRACK_POSITIONS  :: 0xB7
CUE_TRACK            :: 0xF7
CUE_CLUSTER_POSITION :: 0xF1
CHAPTERS             :: 0x1043A770
TAGS                 :: 0x1254C367
ATTACHMENTS          :: 0x1941A469

Element :: struct {
	id:      u32,
	start:   u64,
	at, end: u64, // what is in it
}

// Goes through what is in an element. How deep that can go is only how deep the calls here do.
Walk :: struct {
	at, end: u64,
	error:   Error,
}

inside :: proc "contextless" (e: Element) -> Walk {
	return {at = e.at, end = e.end}
}

// The bytes there, as many as the file and the window have. Only good until the next call.
bytes_at :: proc "contextless" (d: ^Demuxer, at: u64, wanted: int) -> []u8 {
	count := min(wanted, WINDOW_BYTES)
	if at < d.window_at || at - d.window_at + u64(count) > u64(d.window_count) {
		d.window_at, d.window_count = at, 0
		if at >= d.size {
			return nil
		}
		room := d.window[:min(WINDOW_BYTES, d.size - at)]
		for d.window_count < min(count, len(room)) {
			got := d.read(d.user_ptr, at + u64(d.window_count), room[d.window_count:])
			if got <= 0 {
				break
			}
			d.window_count += min(got, len(room) - d.window_count)
		}
	}
	from := d.window[at - d.window_at:d.window_count]
	return from[:min(count, len(from))]
}

// How many bytes such a number has, by the zeros in front of its first one: up to 8, or 9 if there is none.
// RFC 8794, 4.1
number_width :: proc "contextless" (first: u8) -> int {
	return int(intrinsics.count_leading_zeros(first)) + 1
}

// A number without its marker, or a `width` of 0. If all of its bits are set it is not known. RFC 8794, 4, 6.1
number_read :: proc "contextless" (from: []u8) -> (value: u64, width: int, known: bool) {
	if len(from) == 0 || number_width(from[0]) > min(len(from), 8) {
		return
	}
	width = number_width(from[0])
	value = u64(from[0]) & (0xFF >> uint(width))
	for b in from[1:width] {
		value = value << 8 | u64(b)
	}
	return value, width, value != 1 << uint(7 * width) - 1
}

// The number that says what an element is keeps its marker. It has to be the shortest form of it, with bits
// that are neither all set nor all clear. RFC 8794, 5
id_read :: proc "contextless" (from: []u8) -> (id: u32, width: int) {
	value, used, known := number_read(from)
	if used == 0 || used > 4 || !known || value == 0 || value < 1 << uint(7 * (used - 1)) - 1 {
		return
	}
	return u32(value) | 1 << uint(7 * used), used
}

// The element at `at`, in one that ends at `end`.
element_read :: proc "contextless" (d: ^Demuxer, at, outer_end: u64) -> (e: Element, error: Error) {
	if d.steps <= 0 {
		return e, .Damaged
	}
	d.steps -= 1
	end := min(outer_end, d.size)
	head := bytes_at(d, at, HEAD_BYTES)
	if at >= end || len(head) < 2 {
		return e, .Cut_Off
	}
	head = head[:min(u64(len(head)), end - at)]
	id, id_width := id_read(head)
	if id_width == 0 {
		return e, .Damaged
	}
	count, width, known := number_read(head[id_width:])
	if width == 0 {
		return e, .Damaged
	}
	e.id, e.start, e.at = id, at, at + u64(id_width + width)
	whole := known && count <= end - e.at
	switch {
	case whole:                              e.end = e.at + count
	case id != SEGMENT && id != CLUSTER:     return e, .Cut_Off if known else .Damaged
	case known:                              e.end = end // what there is of a file that was cut off
	case:                                    e.end = UNKNOWN // RFC 9559, 4.5
	}
	return
}

// For `for e in element_next(d, &walk)`. Look at walk.error afterwards.
element_next :: proc "contextless" (d: ^Demuxer, w: ^Walk) -> (e: Element, ok: bool) {
	if w.at >= min(w.end, d.size) || w.error != .None {
		return
	}
	e, w.error = element_read(d, w.at, w.end)
	w.at = e.end
	return e, w.error == .None
}

// Whole numbers of up to 8 bytes. RFC 8794, 7.2
uint_of :: proc "contextless" (d: ^Demuxer, e: Element) -> (value: u64, error: Error) {
	if e.end - e.at > 8 {
		return 0, .Damaged
	}
	count := int(e.end - e.at)
	from := bytes_at(d, e.at, count)
	if len(from) < count {
		return 0, .Cut_Off
	}
	for b in from {
		value = value << 8 | u64(b)
	}
	return
}

// Those with a point, of 0, 4 or 8 bytes. RFC 8794, 7.3
float_of :: proc "contextless" (d: ^Demuxer, e: Element) -> (value: f64, error: Error) {
	bits := uint_of(d, e) or_return
	switch e.end - e.at {
	case 0: return 0, .None
	case 4: return f64(transmute(f32)u32(bits)), .None
	case 8: return transmute(f64)bits, .None
	}
	return 0, .Damaged
}

// If the text there is that one. Zeros may follow it. RFC 8794, 7.4
text_is :: proc "contextless" (d: ^Demuxer, e: Element, text: string) -> bool {
	from := bytes_at(d, e.at, int(min(e.end - e.at, WINDOW_BYTES)))
	for len(from) > 0 && from[len(from) - 1] == 0 {
		from = from[:len(from) - 1]
	}
	return string(from) == text
}
