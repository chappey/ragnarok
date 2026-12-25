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

// What somebody typed as a name can always be saved.
@(test)
ini_value_fit :: proc(t: ^testing.T) {
	testing.expect_value(t, ini.value_fit(" \tBig bass ", 32), "Big bass")
	testing.expect_value(t, ini.value_fit("Big bass", 4), "Big")
	testing.expect_value(t, ini.value_fit("Snö", 3), "Sn")
	testing.expect_value(t, ini.value_fit("  ", 32), "")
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

@(test)
ini_keeps_what_belongs_to_others :: proc(t: ^testing.T) {
	into: [512]u8
	old := "# mine\r\ntop = 1\r\n\r\n[a]\nk = 1\n[ b ]\nx = 1\n# of b\n\n[bad\nk = 3\n[c]\nk = 2\n\n\n"
	w := ini.Writer{into = into[:]}
	testing.expect_value(t, ini.put_others(&w, old, "b"), ini.Error.None)
	testing.expect_value(t, ini.put(&w, "b", "x", "2"), ini.Error.None)
	testing.expect_value(t, string(into[:w.count]), "# mine\r\ntop = 1\r\n\r\n[a]\nk = 1\n[bad\nk = 3\n[c]\nk = 2\n\n[b]\nx = 2\n")

	// The end of a last line without one, and no room
	w = {into = into[:]}
	testing.expect_value(t, ini.put_others(&w, "[a]\nk = 1", "b"), ini.Error.None)
	testing.expect_value(t, ini.put(&w, "b", "x", "2"), ini.Error.None)
	testing.expect_value(t, string(into[:w.count]), "[a]\nk = 1\n\n[b]\nx = 2\n")
	w = {into = into[:8]}
	testing.expect_value(t, ini.put_others(&w, "[a]\nk = 1", "b"), ini.Error.Full)
	testing.expect_value(t, w.count, 0)
}

@(test)
ini_merges_and_leaves_the_rest :: proc(t: ^testing.T) {
	Case :: struct {
		old, new, want: string,
	}
	for c in ([]Case {
		{"", "[a]\nk = 1\n", "[a]\nk = 1\n"},
		{"[a]\nk = 1\n", "[a]\nk = 1\n", "[a]\nk = 1\n"},
		{"[a]\n  k=1\r\n", "[a]\nk = 1\n", "[a]\n  k=1\r\n"}, // as it was typed
		{"[a]\nk = 1", "[a]\nk = 1\nl = 2\n", "[a]\nk = 1\nl = 2\n"},
		{"# c\n[a]\n# about k\nk = 1\nmine = 5\n\n# about b\n[b]\nm = 1\n", "[a]\nk = 2\nl = 3\n\n[b]\nm = 1\n\n[d]\nn = 4\n", "# c\n[a]\n# about k\nk = 2\nmine = 5\nl = 3\n\n# about b\n[b]\nm = 1\n\n[d]\nn = 4\n"},
		{"[a]\nk = 1\n[b]\nm = 1\n[a]\nk = 3\n", "[a]\nk = 2\nl = 1\n", "[a]\nk = 2\n[b]\nm = 1\n[a]\nk = 2\nl = 1\n"}, // twice
		{"[open]\nx = 1\ny = 2\n[a]\ny = 2\n", "[open]\nx = 1\n", "[open]\nx = 1\n[a]\ny = 2\n"}, // only there what is gone goes
		{"[open]\nx = 1\n", "[a]\nk = 1\n", "[open]\n\n[a]\nk = 1\n"},
		{"[a\nk = 1\n[a]\n", "[a]\nk = 2\n", "[a\nk = 1\n[a]\nk = 2\n"}, // nobody knows whose the first is
	}) {
		into: [512]u8
		w := ini.Writer{into = into[:]}
		testing.expect_value(t, ini.put_merged(&w, c.old, c.new, "open"), ini.Error.None)
		testing.expect_value(t, string(into[:w.count]), c.want)
		w = {into = into[:len(c.want) - 1]}
		testing.expect_value(t, ini.put_merged(&w, c.old, c.new, "open"), ini.Error.Full)
		testing.expect_value(t, w.count, 0)
	}
}
