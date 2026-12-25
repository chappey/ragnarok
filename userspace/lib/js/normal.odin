#+vet !unused-procedures
package js

/*
The forms of a text in which characters that are the same to a reader are the same characters: an accent is a part of its
letter, or stands behind it.
https://262.ecma-international.org/16.0/#sec-string.prototype.normalize
https://www.unicode.org/reports/tr15/

And characters that become several in another case. Both are in unicode.bin, whose records here begin with 21 bits for the
character that they are for: meta/unicode_text.odin says what is above these.
*/

// Below these nothing changes: what is put together, unless it only looks alike, and all others
@(private="file")
FIRST_MARK :: 0x300
@(private="file")
FIRST_SPLIT :: 0xA0

// The record that has a character, or the last one before that, for those that are for several
@(private="file")
record_find :: proc "contextless" (section: Section, size: int, c: rune) -> (record: u64, found: bool) {
	from, to := section_at(section)
	low, high := 0, (to - from) / size
	for low < high {
		middle := (low + high) / 2
		if record_at(from + middle * size) & 0x1FFFFF <= u64(c) {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return record_at(from + (low - 1) * size) if low > 0 else 0, low > 0
}

@(private="file")
record_at :: #force_inline proc "contextless" (at: int) -> u64 {
	return u64((^u64le)(raw_data(DATA[at:at + 8]))^ if ODIN_ARCH == .amd64 else u64le(number_at(at, 8)))
}

// Where the units begin that a character becomes, and how many there are, or 0
@(private="file")
longer_find :: proc "contextless" (section: Section, c: rune) -> (at, count: int) {
	record, found := record_find(section, 5, c)
	if !found || rune(record & 0x1FFFFF) != c {
		return
	}
	at, _ = section_at(.Units)
	return at + int(record >> 21 & 0x3FFF) * 2, int(record >> 35 & 31) + 1
}

// The next character of these units
@(private="file")
longer_next :: proc "contextless" (at, count: ^int) -> rune {
	units := [2]rune{rune(number_at(at^, 2)), 0}
	size := 1
	if units[0] >= 0xD800 && units[0] < 0xDC00 {
		units[1] = rune(number_at(at^ + 2, 2))
		units[0] = 0x10000 + (units[0] - 0xD800) << 10 + (units[1] - 0xDC00)
		size = 2
	}
	at^ += size * 2
	count^ -= size
	return units[0]
}

// -- Case --

// A character in another case, which can be up to three.
// https://www.unicode.org/reports/tr44/#SpecialCasing.txt
@(private)
put_case :: proc "contextless" (b: ^Builder, c: rune, upper: bool) {
	other := upper_of(c) if upper else lower_of(c)
	if c >= 0x80 && other == c {
		at, count := longer_find(.Upper_Longer if upper else .Lower_Longer, c)
		if count > 0 {
			for count > 0 {
				put_rune(b, longer_next(&at, &count))
			}
			return
		}
	}
	put_rune(b, other)
}

// Whether a sigma ends a word: there is a letter somewhere before it and none behind it, not counting what words have in them.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G54277
@(private)
is_final_sigma :: proc "contextless" (vm: ^VM, s: ^String, index: int) -> (is, ok: bool) {
	has_before := false
	for at := index; at > 0; {
		at -= 1
		if at > 0 {
			if _, units := rune_at(s, at - 1); units == 2 {
				at -= 1
			}
		}
		c, _ := rune_at(s, at)
		letter, passes := case_kind(vm, c) or_return
		has_before = letter
		if letter || !passes {
			break
		}
	}
	if !has_before {
		return false, true
	}
	for at := index + 1; at < int(s.length); {
		c, units := rune_at(s, at)
		at += units
		letter, passes := case_kind(vm, c) or_return
		if letter || !passes {
			return !letter, true
		}
	}
	return true, true
}

// Whether a character has a case, and whether words can have it in them without that counting, which goes first
@(private="file")
case_kind :: proc "contextless" (vm: ^VM, c: rune) -> (letter, passes: bool, ok: bool) {
	burn(vm, 1) or_return
	if c != 0x345 && (lower_of(c) != c || upper_of(c) != c) { // the only one of these that words can have in them
		return true, false, true
	}
	if c < 0x80 {
		return false, c == '\'' || c == '.' || c == ':' || c == '^' || c == '`', true
	}
	burn(vm, 500) or_return // Both sets are gone through from their beginning.
	ignorable, _ := property_find("Case_Ignorable", "", false)
	if has_property(c, ignorable) {
		return false, true, true
	}
	cased, _ := property_find("Cased", "", false)
	return has_property(c, cased), false, true
}

// -- The forms --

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

@(private="file")
CLASS_SHIFT :: 24

// Characters with their class above them, or only how many there are
@(private="file")
Parts_Of_Text :: struct {
	runes: [^]u32,
	count: int,
}

@(private)
string_normalize :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if is_nullish(this) {
		return UNDEFINED, throw_type(vm, "String.prototype.normalize called on null or undefined")
	}
	s := to_string(vm, this) or_return
	composes, compatible := true, false
	if form := arg(args, 0); form != UNDEFINED {
		name := to_string(vm, form) or_return
		buffer: [16]u8
		switch string_text(name, buffer[:]) if name.length <= 4 else "" {
		case "NFC":
		case "NFD":  composes = false
		case "NFKC": compatible = true
		case "NFKD": composes, compatible = false, true
		case: return UNDEFINED, throw_range(vm, "The normalization form should be one of NFC, NFD, NFKC, NFKD")
		}
	}
	return text_normalize(vm, s, composes, compatible)
}

@(private)
text_normalize :: proc "contextless" (vm: ^VM, s: ^String, composes, compatible: bool) -> (result: Value, ok: bool) {
	length := int(s.length)
	if .Wide not_in s.flags {
		return string_value(s), true
	}
	burn(vm, length >> 4) or_return
	least := u16(FIRST_MARK if composes && !compatible else FIRST_SPLIT)
	first := 0
	for first < length && wide(s)[first] < least {
		first += 1
	}
	if first == length {
		return string_value(s), true
	}

	parts: Parts_Of_Text
	for pass in 0 ..< 2 {
		for at := 0; at < length; {
			burn(vm, 1) or_return
			c, units := rune_at(s, at)
			split(&parts, c, compatible)
			at += units
		}
		if pass == 0 {
			parts.runes = raw_new(vm, u32, parts.count)
			(parts.runes != nil) or_return
			parts.count = 0
		}
	}
	runes := parts.runes[:parts.count]
	marks_sort(vm, runes) or_return
	if composes {
		runes = runes[:compose(runes)]
	}
	b := builder(vm, max(len(runes) * 2, 16))
	for r in runes {
		put_rune(&b, rune(r & 0x1FFFFF))
	}
	raw_free(vm, parts.runes)
	return builder_done(&b)
}

// Adds what a character is made of, down to what has no more parts. Unless `compatible`, what only looks alike stays.
// https://www.unicode.org/reports/tr15/#Decomposition_Algorithm (it ends after a few levels, as the tables do)
@(private="file")
split :: proc "contextless" (p: ^Parts_Of_Text, c: rune, compatible: bool) {
	if c < FIRST_SPLIT {
		part_put(p, c, 0)
		return
	}
	if at := c - HANGUL; at >= 0 && at < HANGUL_COUNT {
		part_put(p, LEADS + at / (21 * 28), 0)
		part_put(p, VOWELS + at / 28 % 21, 0)
		if at % 28 != 0 {
			part_put(p, TRAILS + at % 28, 0)
		}
		return
	}
	if first, second, _, found := pair_of(c); found {
		split(p, first, compatible)
		split(p, second, compatible)
		return
	}
	if record, found := record_find(.Singles, 6, c); found {
		far := c - rune(record & 0x1FFFFF)
		if far <= rune(record >> 21 & 31) && (compatible || record >> 26 & 1 == 0) {
			split(p, rune(record >> 27 & 0x1FFFFF) + far, compatible)
			return
		}
	}
	if compatible {
		at, count := longer_find(.Longer, c)
		if count > 0 {
			for count > 0 {
				split(p, longer_next(&at, &count), compatible)
			}
			return
		}
	}
	part_put(p, c, class_of(c) if p.runes != nil && c >= FIRST_MARK else 0)
}

@(private="file")
part_put :: proc "contextless" (p: ^Parts_Of_Text, c: rune, class: u32) {
	if p.runes != nil {
		p.runes[p.count] = u32(c) | class << CLASS_SHIFT
	}
	p.count += 1
}

// https://www.unicode.org/reports/tr44/#Canonical_Combining_Class_Values
@(private="file")
class_of :: proc "contextless" (c: rune) -> u32 {
	record, found := record_find(.Classes, 4, c)
	if !found || c - rune(record & 0x1FFFFF) > rune(record >> 21 & 7) {
		return 0
	}
	return u32(record >> 24 & 0xFF)
}

@(private="file")
pair_of :: proc "contextless" (c: rune) -> (first, second: rune, number: int, found: bool) {
	record := record_find(.Pairs, 6, c) or_return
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

// Puts marks that do not touch each other in the order of their classes. Those of the same class stay as they are.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G49591
@(private="file")
marks_sort :: proc "contextless" (vm: ^VM, runes: []u32) -> bool {
	for r, i in runes {
		class := r >> CLASS_SHIFT
		if class == 0 {
			continue
		}
		at := i
		for at > 0 && runes[at - 1] >> CLASS_SHIFT > class {
			runes[at] = runes[at - 1]
			at -= 1
		}
		runes[at] = r
		burn(vm, (i - at) >> 3) or_return // A page can have as many marks on one letter as it likes.
	}
	return true
}

// Puts each mark into the letter that it belongs to, if there is a character for both, and returns how many are left.
// https://www.unicode.org/versions/Unicode17.0.0/core-spec/chapter-3/#G50628
@(private="file")
compose :: proc "contextless" (runes: []u32) -> (count: int) {
	starter := -1
	last := u32(0) // the class of what is between it and the next
	for r in runes {
		class := r >> CLASS_SHIFT
		if starter >= 0 && (last == 0 || last < class) {
			if both, found := joined(rune(runes[starter]), rune(r & 0x1FFFFF)); found {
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
		record := record_at(pairs + number_at(from + middle * 2, 2) * 6)
		c, its_number := pair_parts(record)
		switch {
		case its_number == number && c == first: return rune(record & 0x1FFFFF), true
		case its_number < number || its_number == number && c < first: low = middle + 1
		case: high = middle
		}
	}
	return
}
