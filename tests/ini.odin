package tests

import "core:testing"
import "lib:ini"

@(test)
ini_reads_what_is_right_and_skips_the_rest :: proc(t: ^testing.T) {
	r := ini.reader("top = 1\r\n[a]\n# no\n b =  c d \nnonsense\n[bad\nlost = 1\n[e]\nf = g = h\n= nothing\nf = 2")
	wanted := [][3]string{{"", "top", "1"}, {"a", "b", "c d"}, {"e", "f", "g = h"}, {"e", "f", "2"}}
	for w in wanted {
		section, key, value, ok := ini.next(&r)
		testing.expect(t, ok)
		testing.expect_value(t, [3]string{section, key, value}, w)
	}
	_, _, _, ok := ini.next(&r)
	testing.expect(t, !ok)
}

@(test)
ini_reads_values :: proc(t: ^testing.T) {
	for text in ([]string{"", "-", "1x", " 1", "9223372036854775808", "99999999999999999999"}) {
		_, ok := ini.parse_i64(text)
		testing.expectf(t, !ok, "%q is no number", text)
	}
	number, number_ok := ini.parse_i64("-42")
	testing.expect(t, number_ok && number == -42)
	color, color_ok := ini.parse_color("#12aBcD")
	testing.expect(t, color_ok && color == 0x12ABCD)
	_, color_ok = ini.parse_color("#12345g")
	testing.expect(t, !color_ok)
	_, bool_ok := ini.parse_bool("yes")
	testing.expect(t, !bool_ok)
}

@(test)
ini_gives_back_what_it_wrote :: proc(t: ^testing.T) {
	into: [64]u8
	w := ini.Writer{into = into[:]}
	testing.expect_value(t, ini.put(&w, "a", "k", "v = w"), ini.Error.None)
	testing.expect_value(t, ini.put(&w, "b", "k", ""), ini.Error.None)
	testing.expect_value(t, ini.put(&w, "b", "k=", "v"), ini.Error.Bad_Key)
	testing.expect_value(t, ini.put(&w, "b", "k", "two\nlines"), ini.Error.Bad_Value)
	testing.expect_value(t, ini.put(&w, "b]", "k", "v"), ini.Error.Bad_Section)
	before := w.count
	testing.expect_value(t, ini.put(&w, "b", "long", "................................................"), ini.Error.Full)
	testing.expect_value(t, w.count, before)

	r := ini.reader(string(into[:w.count]))
	for wanted in ([][3]string{{"a", "k", "v = w"}, {"b", "k", ""}}) {
		section, key, value, ok := ini.next(&r)
		testing.expect(t, ok)
		testing.expect_value(t, [3]string{section, key, value}, wanted)
	}
}

// Titles that are made one after the other in the same place are still different ones.
@(test)
ini_sections :: proc(t: ^testing.T) {
	text: [64]u8
	title := [?]u8{'l', 'o', 'o', 'p', ' ', '1'}
	w := ini.Writer{into = text[:]}
	for digit in ([?]u8{'1', '1', '2'}) {
		title[5] = digit
		testing.expect_value(t, ini.put(&w, string(title[:]), "a", "b"), ini.Error.None)
	}
	testing.expect_value(t, string(text[:w.count]), "[loop 1]\na = b\na = b\n\n[loop 2]\na = b\n")
}
