package mp3

/*
A frame begins with 32 bits: 11 ones, 2 bits for the version, 2 for the layer, 1 that is 0 if there is a CRC, 4 for the bit
rate, 2 for the sampling rate, 1 for a byte of padding, 1 private, 2 for the channels, 2 for how these are joined, 2 for
copyright, and 2 for emphasis. RFC 5219, 3 and Appendix A, says what a frame has behind that.
*/
// [spec:rfc-5219#3]

@(private)
FRAME_MOST :: 2304 // our choice for frames without a bit rate. Others have at most 1441 bytes
@(private)
SEARCH_MOST :: 256 * 1024 // our choice: bytes in which one call looks for a frame
@(private)
FIRST_MOST :: 1 << 20 // our choice: the same for the first frame, behind all tags
@(private)
KIND :: 0xFFFE_0C00 // the bits of the header that all frames of a file share
@(private)
KIND_FREE :: 1 // that they do not say a bit rate is one more

@(private)
Header :: struct {
	kind:           u32,
	size:           int, // in bytes, with all that belongs to the frame
	bit_rate:       int, // in kbit/s, or 0
	channels:       int,
	middle:         bool, // the channels are their sum and their difference
	intensity:      bool, // the upper part has one channel, and where it stands between the two
	side, contents: int, // where in the frame the side information is, and what follows it
}

@(private)
header_at :: proc "contextless" (d: ^Decoder, place: u64) -> (h: Header, ok: bool) {
	bytes := input_look(&d.input, place, 4)
	if len(bytes) < 4 {
		return
	}
	return header_read(load_u32be(bytes), d.free_size)
}

@(private)
header_read :: proc "contextless" (word: u32, free_size: int) -> (h: Header, ok: bool) {
	@(static, rodata) RATES_HIGH := [15]u16{0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320}
	@(static, rodata) RATES_LOW := [15]u16{0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}
	version, layer, rate := word >> 19 & 3, word >> 17 & 3, word >> 12 & 15
	if word >> 21 != 0x7FF || version == 1 || layer != 1 || rate == 15 || word >> 10 & 3 == 3 {
		return
	}
	low := version != 3
	h.kind = word & KIND | (KIND_FREE if rate == 0 else 0)
	h.bit_rate = int(RATES_LOW[rate] if low else RATES_HIGH[rate])
	h.size = free_size if rate == 0 else (72_000 if low else 144_000) * h.bit_rate / sampling_rate(word)
	h.size += int(word >> 9 & 1)
	mode := word >> 6 & 3
	h.channels = 1 if mode == 3 else 2
	h.middle = mode == 1 && word >> 5 & 1 != 0
	h.intensity = mode == 1 && word >> 4 & 1 != 0
	h.side = 4 if word >> 16 & 1 != 0 else 6
	h.contents = h.side + (17 if low == (h.channels == 2) else 32 if h.channels == 2 else 9)
	return h, h.size >= h.contents && h.size <= FRAME_MOST
}

@(private)
sampling_rate :: proc "contextless" (word: u32) -> int {
	@(static, rodata) RATES := [3]int{44100, 48000, 32000}
	version := word >> 19 & 3
	return RATES[min(word >> 10 & 3, 2)] >> uint(0 if version == 3 else 1 if version == 2 else 2)
}

// If there is a frame of that kind, and so many follow it, or the file ends before that.
@(private)
chain_check :: proc "contextless" (d: ^Decoder, place: u64, kind: u32, follow: int) -> bool {
	at := place
	for n in 0 ..= follow {
		if at + 4 > d.end {
			return n > 0
		}
		h, ok := header_at(d, at)
		if !ok || h.kind != kind {
			return n > 0 && tag_size(input_look(&d.input, at, TAG_HEAD)) > 0
		}
		at += u64(h.size)
	}
	return true
}

// So much is looked at in one go that all headers of a chain are in it, and nothing is read twice.
@(private)
FIND_BYTES :: 3 * FRAME_MOST + 1024

// The first frame of the kind of this file from there on.
@(private)
frame_find :: proc "contextless" (d: ^Decoder, from, until: u64) -> (place: u64, ok: bool) {
	for at := from; at < until; {
		word, found := candidate_next(d, &at, until)
		if !found {
			break
		}
		if h, fits := header_read(word, d.free_size); fits && h.kind == d.kind && chain_check(d, at, d.kind, 1) {
			return at, true
		}
		at += 1
	}
	return
}

// Moves `at` to the next place that begins like a frame.
@(private)
candidate_next :: proc "contextless" (d: ^Decoder, at: ^u64, until: u64) -> (word: u32, ok: bool) {
	for at^ < until {
		bytes := input_look(&d.input, at^, FIND_BYTES)
		if len(bytes) < 4 {
			return
		}
		count := min(len(bytes) - 3, int(until - at^))
		for i in 0 ..< count {
			if bytes[i] == 0xFF && bytes[i + 1] >= 0xE0 {
				at^ += u64(i)
				return load_u32be(bytes[i:]), true
			}
		}
		at^ += u64(count)
	}
	return
}

// The first frame of the file. All that is the same in every frame is taken from it.
@(private)
first_find :: proc "contextless" (d: ^Decoder, from: u64) -> (place: u64, error: Error) {
	free_left := 64 // our choice: how often a size is looked for that the headers do not say
	until := min(d.end, from + FIRST_MOST)
	for at := from; at < until; at += 1 {
		word, found := candidate_next(d, &at, until)
		if !found {
			break
		}
		d.free_size = 0
		if word >> 12 & 15 == 0 && word >> 17 & 3 == 1 && word >> 10 & 3 != 3 && free_left > 0 {
			free_left -= 1
			d.free_size = free_size_find(d, at, word)
		}
		h, ok := header_read(word, d.free_size)
		if !ok || !chain_check(d, at, h.kind, 2) {
			continue
		}
		d.kind, d.low, d.channels, d.rate = h.kind, word >> 19 & 3 != 3, h.channels, sampling_rate(word)
		d.frame_samples = FRAME_SAMPLES / 2 if d.low else FRAME_SAMPLES
		d.bands = bands_of(d.rate)
		return at, .None
	}
	return 0, .Not_Mp3
}

// The way from there to the next header like it, without padding, if the one after that is as far away.
@(private)
free_size_find :: proc "contextless" (d: ^Decoder, place: u64, word: u32) -> int {
	alike :: proc "contextless" (a, b: u32) -> bool {
		return (a ~ b) & (KIND | 0xF000) == 0
	}
	bytes := input_look(&d.input, place, 2 * FRAME_MOST + 8)
	for size in 24 ..= FRAME_MOST {
		if size + 4 > len(bytes) {
			break
		}
		if bytes[size] != 0xFF {
			continue
		}
		next := load_u32be(bytes[size:])
		if !alike(word, next) {
			continue
		}
		bare := size - int(word >> 9 & 1)
		third := size + bare + int(next >> 9 & 1)
		if third + 4 <= len(bytes) && alike(word, load_u32be(bytes[third:])) {
			return bare
		}
	}
	return 0
}