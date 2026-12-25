package tests

import "core:testing"
import "lib:unicode"

// The forms of a text, without a script around them. tests/js_unicode_test.odin has more of what comes out.
@(test)
unicode_forms :: proc(t: ^testing.T) {
	Case :: struct {
		text, nfc, nfd, nfkc, nfkd: string,
	}
	for c in ([]Case {
		{"abc", "abc", "abc", "abc", "abc"},
		{"é", "é", "e\u0301", "é", "e\u0301"},
		{"a\u0301\u0323", "ạ\u0301", "a\u0323\u0301", "ạ\u0301", "a\u0323\u0301"}, // in the order of their classes
		{"\u212B", "Å", "A\u030A", "Å", "A\u030A"},
		{"ﬁ", "ﬁ", "ﬁ", "fi", "fi"},
		{"각", "각", "\u1100\u1161\u11A8", "각", "\u1100\u1161\u11A8"},
		{"\u0958", "\u0915\u093C", "\u0915\u093C", "\u0915\u093C", "\u0915\u093C"}, // which is never put together
	}) {
		for want, form in ([4]string{c.nfc, c.nfd, c.nfkc, c.nfkd}) {
			text, room: [16]u32
			count := 0
			for r in c.text {
				text[count] = u32(r)
				count += 1
			}
			size, ok := unicode.normalize(room[:], text[:count], composes = form & 1 == 0, compatible = form & 2 != 0)
			at := 0
			for r in want {
				testing.expectf(t, ok && at < size && room[at] == u32(r), "%s in form %d has %X at %d", c.text, form, room[at], at)
				at += 1
			}
			testing.expect_value(t, size, at)
		}
	}

	// Whoever gives too little room is told so, and nothing behind it is written.
	text := [1]u32{0xFDFA}
	room: [unicode.PARTS_MOST + 1]u32
	room[unicode.PARTS_MOST - 1] = 7
	_, ok := unicode.normalize(room[:unicode.PARTS_MOST - 1], text[:], true, true)
	testing.expect(t, !ok && room[unicode.PARTS_MOST - 1] == 7)
	testing.expect_value(t, unicode.decompose(nil, 0xFDFA, true), unicode.PARTS_MOST)
	testing.expect_value(t, unicode.class_of(0x323), 220)
	testing.expect_value(t, unicode.class_of('a'), 0)
}
