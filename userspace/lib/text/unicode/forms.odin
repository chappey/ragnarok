#+vet !unused-procedures
package lib_unicode // core has a package with the name of the folder

/*
The forms of a text in which characters that are the same to a reader are the same characters: an accent is a part of its
letter, or stands behind it. https://www.unicode.org/reports/tr15/

A text is a slice of the caller with a character in each u32, and its combining class above that, from CLASS_SHIFT on.
`normalize` does all of it. Whoever has to stop in between takes the steps: `decompose` for each character, `mark_place` for
each that has a class, and `compose`.

`odin run meta/gen -- forms <folder>` makes forms.bin from files of the Unicode Character Database, version 18.0.0:
https://www.unicode.org/Public/18.0.0/ucd/. LICENSE has their licence.
*/

// Below these nothing changes: what is put together, unless it only looks alike, and all others
FIRST_MARK  :: 0x300
FIRST_SPLIT :: 0xA0

CLASS_SHIFT :: 24
CHAR_MASK   :: 0x1FFFFF

PARTS_MOST :: 18 // of one character, as of U+FDFA; 4 if it is not taken for what it only looks like

@(private="file", rodata)
DATA := #load("forms.bin")

@(private="file")
Section :: enum { // meta/unicode_text.odin says what is in a record
	Classes,
	Singles,
	Pairs,
	Seconds,
	Order,
	Longer,
	Units,
}

@(private="file")
number_at :: #force_inline proc "contextless" (at, bytes: int) -> (number: int) {
	return number_in(DATA, at, bytes)
}

@(private="file")
section_at :: #force_inline proc "contextless" (section: Section) -> (from, to: int) {
	return section_in(DATA, int(section))
}

// Syllables of Hangul are made of two or three parts by counting, and are in no table.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G24646
@(private="file")
HANGUL :: 0xAC00
@(private="file")
LEADS :: 0x1100 // 19
@(private="file")
VOWELS :: 0x1161 // 21
@(private="file")
TRAILS :: 0x11A7 // 28, the first of which stands for none
@(private="file")
HANGUL_COUNT :: 19 * 21 * 28

/*
Puts what a character is made of, down to what has no more parts, into a slice, each with its class. Unless `compatible`, what
only looks alike stays. Returns how many these are, also if they do not fit; without a slice it only counts.
https://www.unicode.org/reports/tr15/#Decomposition_Algorithm
*/
decompose :: proc "contextless" (into: []u32, c: rune, compatible: bool) -> (count: int) {
	split(into, &count, c, compatible)
	return
}

// It ends after a few levels, as the tables do.
@(private="file")
split :: proc "contextless" (into: []u32, count: ^int, c: rune, compatible: bool) {
	if c < FIRST_SPLIT {
		part_put(into, count, c, 0)
		return
	}
	if at := c - HANGUL; at >= 0 && at < HANGUL_COUNT {
		part_put(into, count, LEADS + at / (21 * 28), 0)
		part_put(into, count, VOWELS + at / 28 % 21, 0)
		if at % 28 != 0 {
			part_put(into, count, TRAILS + at % 28, 0)
		}
		return
	}
	if first, second, _, found := pair_of(c); found {
		split(into, count, first, compatible)
		split(into, count, second, compatible)
		return
	}
	if record, found := record_find(DATA, int(Section.Singles), 6, c); found {
		far := c - rune(record & 0x1FFFFF)
		if far <= rune(record >> 21 & 31) && (compatible || record >> 26 & 1 == 0) {
			split(into, count, rune(record >> 27 & 0x1FFFFF) + far, compatible)
			return
		}
	}
	if compatible {
		units, _ := section_at(.Units)
		at, left := longer_find(DATA, int(Section.Longer), units, c)
		if left > 0 {
			for left > 0 {
				split(into, count, longer_next(DATA, &at, &left), compatible)
			}
			return
		}
	}
	part_put(into, count, c, class_of(c) if raw_data(into) != nil && c >= FIRST_MARK else 0)
}

@(private="file")
part_put :: proc "contextless" (into: []u32, count: ^int, c: rune, class: u32) {
	if count^ < len(into) {
		into[count^] = u32(c) | class << CLASS_SHIFT
	}
	count^ += 1
}

// How a mark stands to its letter, or 0. https://www.unicode.org/reports/tr44/#Canonical_Combining_Class_Values
class_of :: proc "contextless" (c: rune) -> u32 {
	record, found := record_find(DATA, int(Section.Classes), 4, c)
	if !found || c - rune(record & 0x1FFFFF) > rune(record >> 21 & 7) {
		return 0
	}
	return u32(record >> 24 & 0xFF)
}

@(private="file")
pair_of :: proc "contextless" (c: rune) -> (first, second: rune, number: int, found: bool) {
	record := record_find(DATA, int(Section.Pairs), 6, c) or_return
	if rune(record & 0x1FFFFF) != c {
		return
	}
	first, number = pair_parts(record)
	seconds, _ := section_at(.Seconds)
	return first, rune(number_at(seconds + number * 3, 3)), number, true
}

@(private="file")
pair_parts :: #force_inline proc "contextless" (record: u64) -> (first: rune, number: int) {
	far := i32(u32(record >> 21) << 14) >> 14
	return rune(record & 0x1FFFFF) + rune(far), int(record >> 39 & 0x7F)
}

// Brings a mark to its place among those before it, which are in order, and returns how far it went. Marks that do not touch each
// other stand in the order of their classes, and those of the same class stay as they are. The time grows with the way.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G49591
mark_place :: proc "contextless" (runes: []u32, index: int) -> (way: int) {
	r := runes[index]
	at := index
	for at > 0 && runes[at - 1] >> CLASS_SHIFT > r >> CLASS_SHIFT {
		runes[at] = runes[at - 1]
		at -= 1
	}
	runes[at] = r
	return index - at
}

// Puts each mark into the letter that it belongs to, if there is a character for both, and returns how many are left.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G50628
compose :: proc "contextless" (runes: []u32) -> (count: int) {
	starter := -1
	last := u32(0) // the class of what is between it and the next
	for r in runes {
		class := r >> CLASS_SHIFT
		if starter >= 0 && (last == 0 || last < class) {
			if both, found := joined(rune(runes[starter]), rune(r & CHAR_MASK)); found {
				runes[starter] = u32(both)
				continue
			}
		}
		if class == 0 {
			starter = count
		}
		last = class
		runes[count] = r
		count += 1
	}
	return
}

@(private="file")
joined :: proc "contextless" (first, second: rune) -> (both: rune, found: bool) {
	if second < FIRST_MARK {
		return
	}
	if lead, vowel := first - LEADS, second - VOWELS; lead >= 0 && lead < 19 && vowel >= 0 && vowel < 21 {
		return HANGUL + (lead * 21 + vowel) * 28, true
	}
	if at, trail := first - HANGUL, second - TRAILS; at >= 0 && at < HANGUL_COUNT && at % 28 == 0 && trail > 0 && trail < 28 {
		return first + trail, true
	}
	from, to := section_at(.Seconds)
	number, high := 0, (to - from) / 3 // of the first that is not below it
	for number < high {
		middle := (number + high) / 2
		if rune(number_at(from + middle * 3, 3)) < second {
			number = middle + 1
		} else {
			high = middle
		}
	}
	if from + number * 3 >= to || rune(number_at(from + number * 3, 3)) != second {
		return
	}
	pairs, _ := section_at(.Pairs)
	from, to = section_at(.Order)
	low := 0
	for high = (to - from) / 2; low < high; {
		middle := (low + high) / 2
		record := record_in(DATA, pairs + number_at(from + middle * 2, 2) * 6)
		c, its_number := pair_parts(record)
		switch {
		case its_number == number && c == first: return rune(record & 0x1FFFFF), true
		case its_number < number || its_number == number && c < first: low = middle + 1
		case: high = middle
		}
	}
	return
}

// All of it at once, for short texts. The characters that come out have no class above them. False if there is no room for all
// parts, of which there can be more than are left in the end.
normalize :: proc "contextless" (into: []u32, text: []u32, composes, compatible: bool) -> (count: int, ok: bool) {
	for c in text {
		more := decompose(into[count:], rune(c & CHAR_MASK), compatible)
		if more > len(into) - count {
			return
		}
		count += more
	}
	for r, i in into[:count] {
		if r >> CLASS_SHIFT != 0 {
			mark_place(into[:count], i)
		}
	}
	if composes {
		count = compose(into[:count])
	}
	for &r in into[:count] {
		r &= CHAR_MASK
	}
	return count, true
}
