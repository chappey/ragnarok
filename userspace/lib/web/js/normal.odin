#+vet !unused-procedures
package js

import "lib:text/unicode"

/*
The forms of a text in which characters that are the same to a reader are the same characters: an accent is a part of its
letter, or stands behind it.
https://262.ecma-international.org/16.0/#sec-string.prototype.normalize
https://www.unicode.org/reports/tr15/
lib:text/unicode has the steps. Here they are paid for with `burn`, as a page decides how long a text is. Characters that become several
in another case are here too.
*/

// -- Case --

// A character in another case, which can be up to three.
// https://www.unicode.org/reports/tr44/#SpecialCasing.txt
@(private)
put_case :: proc "contextless" (b: ^Builder, c: rune, upper: bool) {
	other := unicode.upper_of(c) if upper else unicode.lower_of(c)
	if c >= 0x80 && other == c {
		chars, count := unicode.case_longer(c, upper)
		if count > 0 {
			for longer in chars[:count] {
				put_rune(b, longer)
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
	if c != 0x345 && (unicode.lower_of(c) != c || unicode.upper_of(c) != c) { // the only one of these that words can have in them
		return true, false, true
	}
	if c < 0x80 {
		return false, c == '\'' || c == '.' || c == ':' || c == '^' || c == '`', true
	}
	burn(vm, 500) or_return // Both sets are gone through from their beginning.
	ignorable, _ := unicode.property_find("Case_Ignorable", "", false)
	if unicode.has_property(c, ignorable) {
		return false, true, true
	}
	cased, _ := unicode.property_find("Cased", "", false)
	return unicode.has_property(c, cased), false, true
}

// -- The forms --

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
	least := u16(unicode.FIRST_MARK if composes && !compatible else unicode.FIRST_SPLIT)
	first := 0
	for first < length && wide(s)[first] < least {
		first += 1
	}
	if first == length {
		return string_value(s), true
	}

	all: [^]u32
	count := 0
	for pass in 0 ..< 2 {
		most := count
		count = 0
		for at := 0; at < length; {
			burn(vm, 1) or_return
			c, units := rune_at(s, at)
			count += unicode.decompose(all[count:most] if all != nil else nil, c, compatible)
			at += units
		}
		if pass == 0 {
			all = raw_new(vm, u32, count)
			(all != nil) or_return
		}
	}
	runes := all[:count]
	for r, i in runes {
		if r >> unicode.CLASS_SHIFT != 0 {
			burn(vm, unicode.mark_place(runes, i) >> 3) or_return // A page can have as many marks on one letter as it likes.
		}
	}
	if composes {
		runes = runes[:unicode.compose(runes)]
	}
	b := builder(vm, max(len(runes) * 2, 16))
	for r in runes {
		put_rune(&b, rune(r & unicode.CHAR_MASK))
	}
	raw_free(vm, all)
	return builder_done(&b)
}
