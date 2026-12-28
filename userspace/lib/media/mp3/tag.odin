package mp3

import "lib:text/utf8"

/*
What is around the sound: ID3v2 in front of it, ID3v1 and APEv2 behind it, and in the first frame, which is silent then,
what the encoder says about the whole file. Of all these only the title, artist and album are kept, and what it takes to
know the length.
*/

@(private)
TAGS_MOST :: 16 // our choice: in a row
@(private)
TAG_HEAD :: 10 // ID3v2.4.0 structure, "ID3v2 header"
@(private)
TAG_FRAMES_MOST :: 1024 // our choice
@(private)
TAG_BYTES_MOST :: 1 << 20 // our choice: that are read one by one
@(private)
FIELD_BYTES :: 512 // our choice: of a text that are looked at

// How long the ID3v2 tag is that begins like that, or 0 if it is none. ID3v2.4.0 structure, "ID3v2 header"
@(private)
tag_size :: proc "contextless" (head: []u8) -> u64 {
	if len(head) < TAG_HEAD || string(head[:3]) != "ID3" || head[3] == 0xFF || head[4] == 0xFF || (head[6] | head[7] | head[8] | head[9]) >= 0x80 {
		return 0
	}
	footer := u64(TAG_HEAD if head[3] >= 4 && head[5] & 0x10 != 0 else 0)
	return TAG_HEAD + u64(synchsafe(head[6:])) + footer
}

// Seven bits in each byte. ID3v2.4.0 structure, "Synchsafe integers"
@(private)
synchsafe :: proc "contextless" (b: []u8) -> int {
	return int(b[0] & 0x7F) << 21 | int(b[1] & 0x7F) << 14 | int(b[2] & 0x7F) << 7 | int(b[3] & 0x7F)
}

// Reads all tags in front, and returns where the first of the rest is.
@(private)
heads_read :: proc "contextless" (d: ^Decoder) -> (place: u64) {
	for _ in 0 ..< TAGS_MOST {
		head: [TAG_HEAD]u8
		size := tag_size(head[:copy(head[:], input_look(&d.input, place, TAG_HEAD))])
		if size == 0 {
			break
		}
		tag_read(d, place, head)
		place += size
	}
	return
}

@(private)
Tag :: struct {
	place, end: u64,
	apart:      bool, // a 0 that follows a 255 does not belong to it. ID3v2.3.0, 5
	after_255:  bool,
	left:       int, // of TAG_BYTES_MOST
}

@(private)
tag_take :: proc "contextless" (d: ^Decoder, t: ^Tag, into: []u8) -> (count: int) {
	for count < len(into) && t.place < t.end && t.left > 0 {
		b := input_look(&d.input, t.place, 1)
		if len(b) == 0 {
			break
		}
		t.place += 1
		t.left -= 1
		dropped := t.apart && t.after_255 && b[0] == 0
		t.after_255 = b[0] == 0xFF
		if !dropped {
			into[count] = b[0]
			count += 1
		}
	}
	return
}

@(private)
tag_pass :: proc "contextless" (d: ^Decoder, t: ^Tag, count: int) {
	if !t.apart {
		t.place += u64(count)
		return
	}
	some: [64]u8
	for left := count; left > 0; {
		got := tag_take(d, t, some[:min(left, len(some))])
		if got == 0 {
			t.place = t.end
			return
		}
		left -= got
	}
}

// ID3v2.2.0 and ID3v2.4.0 structure, "ID3v2 header" and what follows it; ID3v2.3.0, 3
@(private)
tag_read :: proc "contextless" (d: ^Decoder, place: u64, head: [TAG_HEAD]u8) {
	head := head
	version, flags := head[3], head[5]
	if version < 2 || version > 4 || version == 2 && flags & 0x40 != 0 { // the last is a compression that never was defined
		return
	}
	t := Tag{place = place + TAG_HEAD, end = min(place + TAG_HEAD + u64(synchsafe(head[6:])), d.end), left = TAG_BYTES_MOST}
	t.apart = flags & 0x80 != 0 && version < 4 // in the last version each frame says it
	if version > 2 && flags & 0x40 != 0 {
		size: [4]u8
		if tag_take(d, &t, size[:]) < 4 {
			return
		}
		tag_pass(d, &t, max(synchsafe(size[:]) - 4, 0) if version == 4 else big_endian(size[:]))
	}
	name_bytes, head_bytes := 3 if version == 2 else 4, 6 if version == 2 else 10
	for _ in 0 ..< TAG_FRAMES_MOST {
		frame: [10]u8
		if tag_take(d, &t, frame[:head_bytes]) < head_bytes || frame[0] == 0 {
			return
		}
		size := big_endian(frame[name_bytes:][:name_bytes])
		if version == 4 {
			size = tag_frame_size(d, &t, frame[4:8], size)
		}
		if size < 0 || u64(size) > t.end - t.place {
			return
		}
		text: ^Text
		switch string(frame[:name_bytes]) {
		case "TIT2", "TT2": text = &d.title
		case "TPE1", "TP1": text = &d.artist
		case "TALB", "TAL": text = &d.album
		}
		skipped, apart, readable := 0, t.apart, true
		if version == 3 {
			readable = frame[9] & 0xC0 == 0 // not compressed, and no secret
			skipped = 1 if frame[9] & 0x20 != 0 else 0
		} else if version == 4 {
			readable = frame[9] & 0x0C == 0
			skipped = (1 if frame[9] & 0x40 != 0 else 0) + (4 if frame[9] & 0x01 != 0 else 0)
			apart = frame[9] & 0x02 != 0 || flags & 0x80 != 0
		}
		if text == nil || text.count > 0 || !readable || size <= skipped {
			tag_pass(d, &t, size)
			continue
		}
		field: [FIELD_BYTES]u8
		if version == 4 { // its size counts what was put between, so the frame is a tag of its own
			own := Tag{place = t.place + u64(skipped), end = t.place + u64(size), apart = apart, left = FIELD_BYTES * 2}
			text_read(text, field[:tag_take(d, &own, field[:])])
			t.place += u64(size)
			continue
		}
		tag_pass(d, &t, skipped)
		count := tag_take(d, &t, field[:min(size - skipped, FIELD_BYTES)])
		text_read(text, field[:count])
		tag_pass(d, &t, size - skipped - count)
	}
}

// Version 4 has seven bits in each byte here, but some programs write eight. What follows shows which it was.
@(private)
tag_frame_size :: proc "contextless" (d: ^Decoder, t: ^Tag, bytes: []u8, plain: int) -> int {
	size := synchsafe(bytes)
	if size == plain {
		return size
	}
	fits :: proc "contextless" (d: ^Decoder, t: ^Tag, size: int) -> bool {
		at := t.place + u64(size)
		if at + 10 > t.end {
			return at <= t.end
		}
		for c in input_look(&d.input, at, 4) {
			if !(c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == 0) {
				return false
			}
		}
		return true
	}
	return plain if !fits(d, t, size) && fits(d, t, plain) else size
}

@(private)
big_endian :: proc "contextless" (bytes: []u8) -> (value: int) {
	for b in bytes {
		value = value << 8 | int(b)
	}
	return
}

// The first byte says how the text is written. ID3v2.4.0 structure, "ID3v2 frame overview". Only the first of several texts is kept.
@(private)
text_read :: proc "contextless" (text: ^Text, field: []u8) {
	if len(field) < 2 {
		return
	}
	how, rest := field[0], field[1:]
	big := how == 2
	if how == 1 && len(rest) >= 2 && (rest[0] == 0xFE && rest[1] == 0xFF || rest[0] == 0xFF && rest[1] == 0xFE) {
		big = rest[0] == 0xFE
		rest = rest[2:]
	}
	for len(rest) > 0 {
		c, count := rune(rest[0]), 1
		switch how {
		case 0:
		case 1, 2:
			if len(rest) < 2 {
				return
			}
			c, count = utf_16_unit(rest, big), 2
			if c >= 0xD800 && c < 0xDC00 && len(rest) >= 4 {
				if low := utf_16_unit(rest[2:], big); low >= 0xDC00 && low < 0xE000 {
					c, count = 0x10000 + (c - 0xD800) << 10 + (low - 0xDC00), 4
				}
			}
			if c >= 0xD800 && c < 0xE000 {
				c = 0xFFFD
			}
		case 3:
			if c, count = utf8.decode_rune(rest); count == 0 {
				c, count = 0xFFFD, 1
			}
		case:
			return
		}
		if c == 0 || !text_put(text, c) {
			return
		}
		rest = rest[count:]
	}
}

@(private)
utf_16_unit :: proc "contextless" (b: []u8, big: bool) -> rune {
	return rune(b[0]) << 8 | rune(b[1]) if big else rune(b[1]) << 8 | rune(b[0])
}

// Adds a character. False if there is no more room.
@(private)
text_put :: proc "contextless" (text: ^Text, c: rune) -> bool {
	bytes, count := utf8.encode_rune(c if c >= ' ' && c != 0x7F else ' ')
	if text.count + count > len(text.bytes) {
		return false
	}
	text.count += copy(text.bytes[text.count:], bytes[:count])
	return true
}

/*
Takes the tags at the end away from the sound. ID3v1 are the last 128 bytes: "TAG", and 30 bytes each for title, artist and
album, which count only if there was no ID3v2 with them. It has no document that is still on the web; the places are those
that other programs read. APEv2 is in front of that, and is not read.
*/
@(private)
tail_read :: proc "contextless" (d: ^Decoder) {
	SIZE :: 128
	if d.end >= SIZE {
		if tag := input_look(&d.input, d.end - SIZE, SIZE); len(tag) == SIZE && string(tag[:3]) == "TAG" {
			d.end -= SIZE
			for text, i in ([?]^Text{&d.title, &d.artist, &d.album}) {
				if text.count > 0 {
					continue
				}
				field := tag[3 + 30 * i:][:30]
				for b in field {
					if b == 0 || !text_put(text, rune(b)) {
						break
					}
				}
				for text.count > 0 && text.bytes[text.count - 1] == ' ' {
					text.count -= 1
				}
			}
		}
	}
	FOOTER :: 32
	if d.end >= FOOTER {
		if foot := input_look(&d.input, d.end - FOOTER, FOOTER); len(foot) == FOOTER && string(foot[:8]) == "APETAGEX" {
			size := u64(foot[12]) | u64(foot[13]) << 8 | u64(foot[14]) << 16 | u64(foot[15]) << 24
			size += FOOTER if foot[23] & 0x80 != 0 else 0 // a header, which the size leaves out
			if size >= FOOTER && size <= d.end {
				d.end -= size
			}
		}
	}
}

/*
The first frame may be one without sound that has numbers in place of it: "Xing", or "Info" if the bit rate is constant, and
behind that what LAME adds; or "VBRI". Then `first` is the one behind it, and `counted` says that its number of frames is as
good as counted, as it fits the size of the file. No document of these is at hand; minimp3, which is in the public domain,
and FFmpeg read them so.
*/
@(private)
info_read :: proc "contextless" (d: ^Decoder, place: u64, h: Header) -> (frames: u64, counted: bool) {
	info: [160]u8
	at := h.contents
	bytes := input_look(&d.input, place, h.size)
	if h.side == 6 && len(bytes) > at + 2 && !info_name(bytes[at:]) {
		at -= 2 // some do as if there were no CRC
	}
	count := copy(info[:], bytes[min(at, len(bytes)):])
	padding, stated: u64
	if info_name(info[:]) {
		flags := info[7]
		rest := info[8:count] if count >= 8 else nil
		number_take :: proc "contextless" (rest: ^[]u8) -> u64 {
			if len(rest) < 4 {
				rest^ = nil
				return 0
			}
			value := load_u32be(rest^)
			rest^ = rest[4:]
			return u64(value)
		}
		frames = number_take(&rest) if flags & 1 != 0 else 0
		stated = number_take(&rest) if flags & 2 != 0 else 0
		if flags & 4 != 0 && len(rest) >= len(d.contents) {
			copy(d.contents[:], rest)
			rest = rest[len(d.contents):]
			d.contents_at, d.contents_size = place, stated
		}
		if flags & 8 != 0 {
			number_take(&rest)
		}
		if len(rest) >= 24 && (string(rest[:4]) == "LAME" || string(rest[:4]) == "Lavf" || string(rest[:4]) == "Lavc") {
			both := u64(big_endian(rest[21:24]))
			d.skip = both >> 12 + DECODER_DELAY
			padding = both & 0xFFF
			padding -= min(padding, DECODER_DELAY)
		}
	} else if len(bytes) >= 36 + 18 && string(bytes[36:40]) == "VBRI" {
		stated, frames = u64(load_u32be(bytes[46:])), u64(load_u32be(bytes[50:]))
	} else {
		d.first = place
		return
	}
	d.first = place + u64(h.size)
	sound := d.end - min(place, d.end)
	if stated > 0 && max(sound, stated) - min(sound, stated) > sound / 16 { // it was cut, or others were put behind it
		return 0, false
	}
	if frames == 0 || sound / frames > FRAME_MOST {
		return 0, false
	}
	d.total = frames * u64(d.frame_samples)
	d.total -= min(d.skip + padding, d.total)
	return frames, d.total > 0
}

@(private)
info_name :: proc "contextless" (bytes: []u8) -> bool {
	return len(bytes) >= 4 && (string(bytes[:4]) == "Xing" || string(bytes[:4]) == "Info")
}