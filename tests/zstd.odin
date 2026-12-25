package tests

import "core:slice"
import "core:strings"
import "core:testing"
import "lib:zstd"

// The lines of the other tests 40 times, as libzstd 1.5.7 packs them at level 19: with a checksum, and a window that needs
// a larger ring.
LINES_ZSTD :: `
	28b52ffd0468dc0800f2ce2714802f0e24263ec7136082f0976437d979a10cb4b379cfa6817fe3f3faba5ea732f6d9daa63ea77f23f2deba9e6590fad8676e
	9afdccfe8dcbabeb7a998ad867679986c1f3fb373a6fafeb71ea629fa961e633fa371eafddbadea73af6595ff2f3fa372a6faeeb61ea611f30504d003541e2
	485122058640462020ce145d54151d4600450d653c53a4404d405050f2405362454b903054a044810509d414017aa8219459ebec6c07c0a364590312881078
	05c13860c1ff337bbf03e0ec20d392935184c7c9c1904f5c07ffbf0bfec3ff701d1614bd0c9293cf9d00f9e274f8d7ce80fc8bd4fc06e2cc81c86ebc83f990
	1bdf42f8a1a86278d387fb41a8cd456e38c6ec7f1d63e2af1e691a53c3ef236da04a33ffca94540155000000010085fc7a785d0301d9ef5267`

@(private="file")
Source :: struct {
	rest: []u8,
	most: int, // bytes at a time
	room: int, // for the ring
	turn: int,
}

@(private="file")
source_read :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	s := (^Source)(user_ptr)
	part := s.rest[:min(s.most, len(s.rest))]
	s.rest = s.rest[len(part):]
	return part
}

@(private="file")
ring_more :: proc "contextless" (user_ptr: rawptr, ring: []u8, bytes: int) -> []u8 {
	s := (^Source)(user_ptr)
	if bytes > s.room {
		return nil
	}
	@(static) more_room: [2][zstd.RING_MOST]u8 // the old one may be the other
	s.turn ~= 1
	more := more_room[s.turn][:bytes]
	copy(more, ring)
	return more
}

@(private="file")
unzstd :: proc(input: []u8, limit := 1 << 20, most := 1000, room := zstd.RING_MOST) -> (text: string, error: zstd.Error) {
	d := new(zstd.Decoder, context.temp_allocator)
	s := Source{rest = input, most = most, room = room}
	zstd.decode_begin(d, nil, make([]u8, zstd.RING_LEAST, context.temp_allocator), limit, source_read, ring_more, &s)
	out := make([dynamic]u8, context.temp_allocator)
	for chunk in zstd.decode_next(d) {
		append(&out, ..chunk)
	}
	return string(out[:]), d.error
}

@(test)
zstd_unpacks :: proc(t: ^testing.T) {
	want := strings.repeat(lines_text(), 40, context.temp_allocator)
	good := unhex(LINES_ZSTD)
	for most in ([]int{1, 7, 1 << 20}) {
		text, error := unzstd(good, most = most)
		testing.expect(t, error == .None && text == want)
	}
	_, error := unzstd(good, limit = len(want) - 1)
	testing.expect_value(t, error, zstd.Error.Too_Long)
	_, error = unzstd(good, room = zstd.RING_LEAST)
	testing.expect_value(t, error, zstd.Error.No_Memory)
	good[len(good) - 1] ~= 1 // the checksum
	_, error = unzstd(good)
	testing.expect_value(t, error, zstd.Error.Bad_Data)
}

// Frames made by hand from https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1
@(test)
zstd_reads_frames :: proc(t: ^testing.T) {
	MAGIC :: "\x28\xB5\x2F\xFD"
	RAW :: MAGIC + "\x20\x03\x19\x00\x00abc" // a single segment of 3 bytes, in one raw block
	SKIP :: "\x5F\x2A\x4D\x18\x02\x00\x00\x00hi"
	Case :: struct {
		data, text: string,
		error:      zstd.Error,
	}
	for c in ([]Case {
		{RAW, "abc", .None},
		{RAW + SKIP + RAW, "abcabc", .None},
		{SKIP, "", .None},
		{MAGIC + "\x20\x05\x2B\x00\x00z", "zzzzz", .None}, // one byte again and again
		{MAGIC + "\x20\x04\x10\x00\x00ab\x11\x00\x00cd", "abcd", .None}, // two blocks
		{MAGIC + "\x00\x00\x01\x00\x00", "", .None}, // an empty one, in a frame that does not tell its size
		{MAGIC + "\x20\x00\x01\x00\x00", "", .None},
		{MAGIC + "\x20\x03\x1D\x00\x00\x10ab", "", .Bad_Data}, // literals without anything behind them
		{MAGIC + "\x20\x04\x25\x00\x00\x10ab\x00", "ab", .Bad_Data}, // two of them, where the frame wants four
		{MAGIC + "\x20\x04\x25\x00\x00\x10ab", "", .Truncated},
		{MAGIC + "\x20\x02\x25\x00\x00\x10ab\x00", "", .Bad_Data}, // more than the window
		{MAGIC + "\x00\x00\x25\x00\x00\x10ab\x00", "ab", .None},
		{MAGIC + "\x20\x04\x19\x00\x00abc", "abc", .Bad_Data}, // it told another size
		{MAGIC + "\x28\x03\x19\x00\x00abc", "", .Bad_Data}, // the reserved bit
		{MAGIC + "\x20\x03\x1F\x00\x00abc", "", .Bad_Data}, // the reserved kind of a block
		{MAGIC + "\x21\x07\x03\x19\x00\x00abc", "", .Dictionary},
		{MAGIC + "\x21\x00\x03\x19\x00\x00abc", "abc", .None}, // 0 is none
		{MAGIC + "\x00\x70\x19\x00\x00abc", "", .No_Memory}, // a window of 16 MiB
		{RAW + "more", "abc", .Bad_Data},
		{RAW + "m", "abc", .Truncated},
		{"", "", .Truncated},
	}) {
		text, error := unzstd(transmute([]u8)c.data)
		testing.expectf(t, error == c.error && (text == c.text || error != .None && strings.has_prefix(c.text, text)), "%q: %q, %v", c.data, text, error)
	}
}

@(test)
zstd_survives_damage :: proc(t: ^testing.T) {
	good := unhex(LINES_ZSTD)
	for length in 0 ..< len(good) {
		_, error := unzstd(good[:length])
		testing.expectf(t, error == .Truncated, "%d bytes: %v", length, error)
		free_all(context.temp_allocator)
		good = unhex(LINES_ZSTD)
	}
	good = slice.clone(good)
	defer delete(good)
	dice: Dice
	for _ in 0 ..< 300 {
		bad := slice.clone(good)
		defer delete(bad)
		damage(&dice, bad)
		text, _ := unzstd(bad)
		testing.expect(t, len(text) <= 1 << 20)
		free_all(context.temp_allocator)
	}
}
