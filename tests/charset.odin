package tests

import "core:testing"
import "lib:charset"

// https://encoding.spec.whatwg.org/#legacy-single-byte-encodings: 27 tables for 28 names, as two have the same letters.
@(test)
charset_loses_nothing :: proc(t: ^testing.T) {
	whole := 0
	for encoding in charset.Encoding {
		if encoding == .Unknown {
			continue
		}
		testing.expectf(t, charset.find(charset.names[encoding], .Unknown) == encoding, "%v is not found by its name", encoding)
		if encoding <= .Utf16_Be {
			continue
		}
		holes := 0
		for i in 0 ..< 256 {
			byte := [1]u8{u8(i)}
			text, back: [4]u8
			count, _ := charset.decode(text[:], byte[:], encoding, keeps_lines = true)
			size, wrong := charset.encode(back[:], text[:count], encoding)
			if string(text[:count]) == "\uFFFD" {
				holes += 1
				testing.expect(t, wrong == 0 && !charset.is_same(byte[:], text[:count], encoding))
			} else {
				testing.expectf(t, wrong == -1 && size == 1 && back[0] == byte[0] && charset.is_same(byte[:], text[:count], encoding), "%v: %x becomes %x", encoding, i, back[0])
			}
		}
		whole += int(holes == 0)
	}
	testing.expect_value(t, whole, 19)
	testing.expect_value(t, charset.find("utf-7", .Unknown), charset.Encoding.Unknown)
	testing.expect_value(t, charset.find("shift_jis"), charset.Encoding.Utf8)
	testing.expect_value(t, charset.find("logical"), charset.Encoding.Iso_8859_8)
}

// RFC 2781, 2.1 and 2.2
@(test)
charset_writes_utf_16 :: proc(t: ^testing.T) {
	TEXT :: "a\r\n\u20AC\U0001F600\U0010FFFF"
	for c in ([]struct{encoding: charset.Encoding, bytes: string}{
		{.Utf16_Le, "a\x00\r\x00\n\x00\xAC\x20\x3D\xD8\x00\xDE\xFF\xDB\xFF\xDF"}, {.Utf16_Be, "\x00a\x00\r\x00\n\x20\xAC\xD8\x3D\xDE\x00\xDB\xFF\xDF\xFF"},
	}) {
		data, text := transmute([]u8)c.bytes, transmute([]u8)string(TEXT)
		into: [64]u8
		count, wrong := charset.encode(into[:], text, c.encoding)
		testing.expectf(t, string(into[:count]) == c.bytes && wrong == -1, "%v: %x", c.encoding, into[:count])
		count, _ = charset.decode(into[:], data, c.encoding, keeps_lines = true)
		testing.expectf(t, string(into[:count]) == TEXT, "%v: %q", c.encoding, string(into[:count]))
		testing.expect(t, charset.is_same(data, text, c.encoding))
		testing.expect(t, !charset.is_same(data[:len(data) - 1], text, c.encoding) && !charset.is_same(data, text[:len(text) - 1], c.encoding))
	}
	// Half of a pair, and half of a unit, come out as U+FFFD, which is another text.
	for bytes in ([]string{"a\x00\x00\xD8", "\x00\xDCa\x00", "a\x00b"}) {
		into: [64]u8
		count, _ := charset.decode(into[:], transmute([]u8)bytes, .Utf16_Le)
		testing.expectf(t, !charset.is_same(transmute([]u8)bytes, into[:count], .Utf16_Le), "%q", bytes)
	}
	_, wrong := charset.encode({}, {0xFF}, .Utf8)
	testing.expect_value(t, wrong, 0)
}