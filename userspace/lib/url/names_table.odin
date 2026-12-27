#+vet !unused-procedures
package url

/*
What Unicode says of the characters in names of sites. All is in names.bin, which `odin run meta/gen -- names <folder>` makes from
files of version 17.0.0. NOTICE.txt has their licence. It begins with where each section begins, as numbers of 32 bits, and
where the last one ends. The lowest byte is always first.
*/
@(private="file", rodata)
DATA := #load("names.bin")

@(private="file")
Section :: enum {
	Runs, // 5 bytes: 21 bits of the first character, a Change, and 16 bits for that
	Texts, // 3 bytes: 14 bits for where it begins in Units, and how many it has but one
	Units, // UTF-16
	Traits, // 4 bytes: 21 bits of the first character, and the number of its kind
	Kinds, // 6 bytes: see traits_of
}

// What becomes of a character. https://www.unicode.org/reports/tr46/#IDNA_Mapping_Table
@(private)
Change :: enum u8 {
	Disallowed,
	Valid,
	Ignored,
	Shift, // it becomes one that is as many away as its 16 bits say, with a sign
	Every_Other, // the first becomes the second, which is valid, and so on
	Text, // the first becomes the text with that number, the second the next
}

// https://www.rfc-editor.org/rfc/rfc5893.html#section-2
@(private)
Bidi :: enum u8 {
	Other, // which no name may have next to letters from right to left
	Left,
	Right, // R and AL
	Arabic_Number,
	Number,
	Neutral, // ES, CS, ET, ON and BN
	Mark,
}

// https://www.unicode.org/reports/tr44/#Joining_Type
@(private)
Joining :: enum u8 {
	None,
	Left,
	Right,
	Both,
	Through,
}

@(private)
Traits :: struct {
	bidi:        Bidi,
	joining:     Joining,
	is_mark:     bool, // no name begins with it
	is_virama:   bool,
	looks_plain: bool, // like a letter or digit of ASCII, or like a sign that an address has between its parts
	scripts:     Scripts, // that it is used in. None if no name should be shown with it
}

@(private)
Script :: enum u8 { // https://www.unicode.org/reports/tr31/#Table_Recommended_Scripts
	Latin, Han, Hiragana, Katakana, Hangul, Bopomofo, Greek, Cyrillic, Arabic, Armenian, Bengali, Devanagari, Ethiopic, Georgian,
	Gujarati, Gurmukhi, Hebrew, Kannada, Khmer, Lao, Malayalam, Myanmar, Oriya, Sinhala, Tamil, Telugu, Thaana, Thai, Tibetan,
}

@(private)
Scripts :: bit_set[Script; u32]

@(private="file")
number_at :: proc "contextless" (at, bytes: int) -> (number: int) {
	for i in 0 ..< bytes {
		number |= int(DATA[at + i]) << uint(i * 8)
	}
	return
}

@(private="file")
section_at :: proc "contextless" (section: Section) -> int {
	return number_at(int(section) * 4, 4)
}

// The last one in a section that begins at a character or before it
@(private="file")
run_find :: proc "contextless" (section: Section, size: int, c: rune) -> int {
	from, to := section_at(section), number_at(int(section) * 4 + 4, 4)
	low, high := 0, (to - from) / size
	for low + 1 < high {
		middle := (low + high) / 2
		if rune(number_at(from + middle * size, 4) & 0x1FFFFF) <= c {
			low = middle
		} else {
			high = middle
		}
	}
	return number_at(from + low * size, size)
}

// Puts what a character becomes into `into` and returns how many that are. One that is not valid stays. -1 if it does not fit.
@(private)
map_put :: proc "contextless" (into: []u32, c: rune) -> int {
	run := run_find(.Runs, 5, c)
	far, more := c - rune(run & 0x1FFFFF), run >> 24
	to := c
	switch Change(run >> 21 & 7) {
	case .Disallowed, .Valid:
	case .Ignored:     return 0
	case .Shift:       to += rune(i16(u16(more)))
	case .Every_Other: to += 1 - far & 1
	case .Text:
		text := number_at(section_at(.Texts) + (more + int(far)) * 3, 3)
		units := section_at(.Units) + (text & 0x3FFF) * 2
		count := 0
		for i := 0; i <= text >> 14; i += 1 {
			if count == len(into) {
				return -1
			}
			unit := number_at(units + i * 2, 2)
			if unit >= 0xD800 && unit < 0xDC00 {
				i += 1
				unit = 0x10000 + (unit - 0xD800) << 10 + number_at(units + i * 2, 2) - 0xDC00
			}
			into[count] = u32(unit)
			count += 1
		}
		return count
	}
	if len(into) == 0 {
		return -1
	}
	into[0] = u32(to)
	return 1
}

@(private)
is_valid :: proc "contextless" (c: rune) -> bool {
	run := run_find(.Runs, 5, c)
	change := Change(run >> 21 & 7)
	return change == .Valid || change == .Every_Other && (c - rune(run & 0x1FFFFF)) & 1 == 1
}

// Only of a valid one
@(private)
traits_of :: proc "contextless" (c: rune) -> (t: Traits) {
	at := section_at(.Kinds) + run_find(.Traits, 4, c) >> 21 * 6
	bits := DATA[at]
	t.bidi, t.joining = Bidi(bits & 7), Joining(bits >> 3 & 7)
	t.is_mark, t.is_virama = bits & 0x40 != 0, bits & 0x80 != 0
	t.looks_plain = DATA[at + 1] != 0
	t.scripts = transmute(Scripts)u32(number_at(at + 2, 4))
	return
}
