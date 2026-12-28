package gen

import "core:fmt"
import "core:slice"
import "core:strings"

NAMES :: "userspace/lib/net/url/names.bin"

/*
Makes what lib:net/url needs for names of sites in all languages from files that lie side by side in one folder. From
https://www.unicode.org/Public/17.0.0/: idna/IdnaMappingTable.txt; UnicodeData.txt, Scripts.txt, ScriptExtensions.txt,
extracted/DerivedBidiClass.txt and extracted/DerivedJoiningType.txt in ucd/. confusables.txt is from .../Public/security/latest/.
userspace/lib/net/url/names_table.odin reads what comes out and says what is in it.
*/
names_make :: proc(folder: string) {
	u := Unicode{folder = folder}
	LAST :: 0x10FFFF
	Change :: struct {
		kind: Change_Kind,
		to:   []int,
	}
	changes := make([]Change, LAST + 2)
	for line in lines_read(&u, "IdnaMappingTable.txt") {
		first, last := range_read(line[0])
		c: Change
		switch line[1] {
		case "valid", "deviation": c.kind = .Valid
		case "ignored":            c.kind = .Ignored
		case "disallowed":         c.kind = .Disallowed
		case "mapped":
			c.kind = .Text
			to: [dynamic]int
			for code in strings.split(line[2], " ") {
				append(&to, code_read(code))
			}
			c.to = to[:]
		case: fail("%s in the mapping table", line[1])
		}
		for code in first ..= last {
			changes[code] = c
		}
	}

	traits := make([]Traits, LAST + 1)
	for line in lines_read(&u, "DerivedBidiClass.txt") {
		first, last := range_read(line[0])
		class := Bidi.Other
		switch line[1] {
		case "L":        class = .Left
		case "R", "AL":  class = .Right
		case "AN":       class = .Arabic_Number
		case "EN":       class = .Number
		case "NSM":      class = .Mark
		case "ES", "CS", "ET", "ON", "BN": class = .Neutral
		}
		for c in first ..= last {
			traits[c].bidi = class
		}
	}
	for line in lines_read(&u, "DerivedJoiningType.txt") {
		first, last := range_read(line[0])
		kind := Joining.None
		switch line[1] {
		case "L": kind = .Left
		case "D": kind = .Both
		case "R": kind = .Right
		case "T": kind = .Through
		}
		for c in first ..= last {
			traits[c].joining = kind
		}
	}
	general := make([]string, LAST + 1)
	for line in lines_read(&u, "UnicodeData.txt") {
		c := code_read(line[0])
		general[c] = line[2]
		traits[c].is_mark = line[2][0] == 'M'
		traits[c].is_virama = line[3] == "9"
	}
	is_latin := make([]bool, LAST + 1)
	for file in ([]string{"Scripts.txt", "ScriptExtensions.txt"}) {
		for line in lines_read(&u, file) {
			first, last := range_read(line[0])
			scripts: u32
			for name in strings.split(line[1], " ") {
				for ours, i in SCRIPTS {
					if ours[0] == name || ours[1] == name {
						scripts |= 1 << uint(i)
					}
				}
			}
			for c in first ..= last {
				traits[c].scripts = scripts
				is_latin[c] |= scripts & 1 != 0
			}
		}
	}
	// Letters with the accents of a language in use. All others of Latin could be taken for one of these.
	usual := make([]bool, LAST + 1)
	for r in ([][2]rune{{'a', 'z'}, {'0', '9'}, {'-', '-'}, {0xDF, 0xF6}, {0xF8, 0x17E}, {'ơ', 'ơ'}, {'ư', 'ư'}, {'ș', 'ș'}, {'ț', 'ț'}, {'ə', 'ə'}, {0x1E80, 0x1E85}, {'ẽ', 'ẽ'}, {0x1EA0, 0x1EF9}}) {
		for c in r[0] ..= r[1] {
			usual[c] = true
		}
	}
	for c in "ıĸŉŀ" {
		usual[c] = false
	}
	for &t, c in traits {
		if t.scripts & 1 != 0 && c >= 0x80 && !usual[c] || general[c] == "" && c < 0x3400 {
			t.scripts = 0
		}
		if c < 0x80 { // digits go with all
			t.scripts = 0 if !usual[c] else 1 if c >= 'a' else max(u32)
		}
	}
	for line in lines_read(&u, "confusables.txt") {
		c := code_read(strings.trim(line[0], "\ufeff "))
		looks := !is_latin[c]
		letters := 0
		for text in strings.split(line[1], " ") {
			to := code_read(text)
			if traits[to].is_mark || general[to] == "Lm" {
				continue
			}
			letters += 1
			looks &&= to >= 'a' && to <= 'z' || to >= '0' && to <= '9'
		}
		traits[c].looks_plain |= looks && letters > 0
	}
	// Our choice: more that are like letters without a second look, and strokes that are like signs of an address
	for c in "кпгтыюъьητωκυ" + "ーノソンニハへ一丶丿二八工口エロト卜〆々〇" {
		traits[c].looks_plain = true
	}

	runs, every, texts, combos: [dynamic]u8
	pool: [dynamic]u16
	known: [dynamic]Traits
	text_count := 0
	for c := 0; c <= LAST; {
		first := changes[c]
		end := c + 1
		kind, more := first.kind, 0
		if kind == .Text && len(first.to) == 1 {
			far := first.to[0] - c
			for end <= LAST && changes[end].kind == .Text && len(changes[end].to) == 1 && changes[end].to[0] - end == far {
				end += 1
			}
			if far == 1 && end == c + 1 { // capital and small letters by turns
				for end < LAST && changes[end].kind == .Valid && changes[end + 1].kind == .Text && len(changes[end + 1].to) == 1 && changes[end + 1].to[0] == end + 2 {
					end += 2
				}
				if end <= LAST && changes[end].kind == .Valid && end > c + 1 {
					end += 1
				}
				kind = .Every_Other
			} else if far >= -(1 << 15) && far < 1 << 15 && end - c > 1 {
				kind, more = .Shift, far & 0xFFFF
			} else {
				end = c + 1
			}
		}
		if kind == .Text {
			more = text_count
			for end = c; end <= LAST && changes[end].kind == .Text; end += 1 {
				if end > c && end + 2 <= LAST && one_shift(changes[end].to, changes[end + 1].to, changes[end + 2].to, end) {
					break
				}
				units: [dynamic]u16
				for code in changes[end].to {
					if code > 0xFFFF {
						append(&units, u16(0xD800 + (code - 0x10000) >> 10), u16(0xDC00 + code & 0x3FF))
					} else {
						append(&units, u16(code))
					}
				}
				at := 0
				for at + len(units) <= len(pool) && !slice.equal(pool[at:at + len(units)], units[:]) {
					at += 1
				}
				if at + len(units) > len(pool) {
					at = len(pool)
					append(&pool, ..units[:])
				}
				if at >= 1 << 14 || len(units) > 32 {
					fail("no room for what %X becomes", end)
				}
				number_put(&texts, at | (len(units) - 1) << 14, 3)
				text_count += 1
			}
		} else if first.kind != .Text {
			for end <= LAST && changes[end].kind == first.kind {
				end += 1
			}
		}
		if text_count >= 1 << 16 {
			fail("too many texts")
		}
		number_put(&runs, c | int(kind) << 21 | more << 24, 5)
		c = end
	}

	last := -1
	for t, c in traits {
		if changes[c].kind != .Valid { // nobody will ask for these
			continue
		}
		number, found := slice.linear_search(known[:], t)
		if !found {
			number = len(known)
			append(&known, t)
			number_put(&combos, int(t.bidi) | int(t.joining) << 3 | int(t.is_mark) << 6 | int(t.is_virama) << 7, 1)
			number_put(&combos, int(t.looks_plain), 1)
			number_put(&combos, int(t.scripts), 4)
		}
		if number != last {
			number_put(&every, c | number << 21, 4)
			last = number
		}
	}
	if len(known) >= 1 << 11 {
		fail("too many kinds of characters")
	}

	units: [dynamic]u8
	for unit in pool {
		number_put(&units, int(unit), 2)
	}
	whole: [dynamic]u8
	sections := [][]u8{runs[:], texts[:], units[:], every[:], combos[:]}
	at := (len(sections) + 1) * 4
	for section in sections {
		number_put(&whole, at, 4)
		at += len(section)
	}
	number_put(&whole, at, 4)
	for section in sections {
		append(&whole, ..section)
	}
	write_file(NAMES, whole[:])
	fmt.printfln("Wrote %s: runs %d, texts %d, units %d, traits %d, kinds %d, in all %d bytes", NAMES, len(runs), len(texts), len(units), len(every), len(combos), len(whole))
}

// Whether three in a row become others that are as far away, so that a run is shorter
@(private="file")
one_shift :: proc(a, b, c: []int, at: int) -> bool {
	return len(a) == 1 && len(b) == 1 && len(c) == 1 && a[0] - at == b[0] - at - 1 && b[0] + 1 == c[0]
}

@(private="file")
Change_Kind :: enum u8 { // as in names_table.odin
	Disallowed,
	Valid,
	Ignored,
	Shift,
	Every_Other,
	Text,
}

@(private="file")
Bidi :: enum u8 { // as there
	Other,
	Left,
	Right,
	Arabic_Number,
	Number,
	Neutral,
	Mark,
}

@(private="file")
Joining :: enum u8 { // as there
	None,
	Left,
	Right,
	Both,
	Through,
}

@(private="file")
Traits :: struct {
	bidi:                Bidi,
	joining:             Joining,
	is_mark, is_virama:  bool,
	looks_plain:         bool,
	scripts:             u32,
}

// Those in everyday use, https://www.unicode.org/reports/tr31/#Table_Recommended_Scripts. The order is that of names_table.odin.
@(private="file")
SCRIPTS := [?][2]string {
	{"Latin", "Latn"}, {"Han", "Hani"}, {"Hiragana", "Hira"}, {"Katakana", "Kana"}, {"Hangul", "Hang"}, {"Bopomofo", "Bopo"},
	{"Greek", "Grek"}, {"Cyrillic", "Cyrl"}, {"Arabic", "Arab"}, {"Armenian", "Armn"}, {"Bengali", "Beng"}, {"Devanagari", "Deva"},
	{"Ethiopic", "Ethi"}, {"Georgian", "Geor"}, {"Gujarati", "Gujr"}, {"Gurmukhi", "Guru"}, {"Hebrew", "Hebr"}, {"Kannada", "Knda"},
	{"Khmer", "Khmr"}, {"Lao", "Laoo"}, {"Malayalam", "Mlym"}, {"Myanmar", "Mymr"}, {"Oriya", "Orya"}, {"Sinhala", "Sinh"},
	{"Tamil", "Taml"}, {"Telugu", "Telu"}, {"Thaana", "Thaa"}, {"Thai", "Thai"}, {"Tibetan", "Tibt"},
}
#assert(len(SCRIPTS) <= 32)
