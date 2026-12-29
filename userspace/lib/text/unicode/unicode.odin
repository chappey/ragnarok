#+vet !unused-procedures
/*
What Unicode says of characters. Here are their upper and lower case, and the properties that regular expressions ask for: all
that is in unicode.bin. forms.odin has what the forms of a text need, with forms.bin, so whoever only wants one of the two
carries only that. `odin run meta/gen -- unicode <folder>` makes unicode.bin from files of the Unicode Character Database, version
17.0.0: https://www.unicode.org/Public/17.0.0/ucd/. LICENSE has their licence.

Each begins with where each section begins, as numbers of 32 bits, and where the last one ends. The lowest byte is always first.
*/
package lib_unicode // core has a package with the name of the folder

@(private="file", rodata)
DATA := #load("unicode.bin")

@(private="file")
Section :: enum {
	Categories, // runs: see `categories_put`
	Items, // names and what they stand for: see `property_find`
	Fold, // pairs: see `case_map`
	Lower,
	Upper,
	Upper_Longer, // see `longer_find`
	Lower_Longer,
	Longer_Units,
}

@(private="file")
number_at :: #force_inline proc "contextless" (at, bytes: int) -> (number: int) {
	return number_in(DATA, at, bytes)
}

@(private="file")
section_at :: #force_inline proc "contextless" (section: Section) -> (from, to: int) {
	return section_in(DATA, int(section))
}

// -- Upper and lower case --

// Only those that become one other character are here. https://www.unicode.org/reports/tr44/#Casemapping
lower_of :: proc "contextless" (c: rune) -> rune {
	if c < 0x80 {
		return c + 32 if c >= 'A' && c <= 'Z' else c
	}
	return case_map(.Lower, c)
}

upper_of :: proc "contextless" (c: rune) -> rune {
	if c < 0x80 {
		return c - 32 if c >= 'a' && c <= 'z' else c
	}
	return case_map(.Upper, c)
}

// One of all those that differ in nothing but their case. https://www.unicode.org/reports/tr44/#CaseFolding.txt
fold_of :: proc "contextless" (c: rune) -> rune {
	if c < 0x80 {
		return c + 32 if c >= 'A' && c <= 'Z' else c
	}
	return case_map(.Fold, c)
}

// Characters that become others that are all as far away
@(private="file")
Case_Run :: struct {
	first, last: rune,
	stride:      rune, // 2: every other one
	delta:       rune,
}

@(private="file")
RUN_SIZE :: 6 // bytes: 21 bits of the first, one for the stride, 8 for how far the last is, and 18 for `delta` with a sign

@(private="file")
case_run :: #force_inline proc "contextless" (at: int) -> (r: Case_Run) {
	bits := record_in(DATA, at)
	r.first = rune(bits & 0x1FFFFF)
	r.stride = rune(bits >> 21 & 1) + 1
	r.last = r.first + rune(bits >> 22 & 0xFF)
	r.delta = rune(i32(u32(bits >> 30) << 14) >> 14)
	return
}

@(private="file")
case_map :: proc "contextless" (section: Section, c: rune) -> rune {
	from, to := section_at(section)
	low, high := 0, (to - from) / RUN_SIZE
	for low < high {
		middle := (low + high) / 2
		if case_run(from + middle * RUN_SIZE).first <= c {
			low = middle + 1
		} else {
			high = middle
		}
	}
	if low == 0 {
		return c
	}
	r := case_run(from + (low - 1) * RUN_SIZE)
	return c + r.delta if c <= r.last && (c - r.first) % r.stride == 0 else c
}

CASE_MOST :: 3

// A character that becomes several in another case: these, or none.
// https://www.unicode.org/reports/tr44/#SpecialCasing.txt
case_longer :: proc "contextless" (c: rune, upper: bool) -> (chars: [CASE_MOST]rune, count: int) {
	units, _ := section_at(.Longer_Units)
	at, left := longer_find(DATA, int(Section.Upper_Longer if upper else Section.Lower_Longer), units, c)
	for left > 0 && count < CASE_MOST {
		chars[count] = longer_next(DATA, &at, &left)
		count += 1
	}
	return
}

/*
Goes through all characters that become others: by folding them, or into upper case. `at` is 0 at first.
*/
Case_Walk :: struct {
	unicode: bool, // by folding
	at:      int,
	run:     Case_Run,
	next:    rune,
}

case_next :: proc "contextless" (w: ^Case_Walk) -> (c, other: rune, ok: bool) {
	from, to := section_at(.Fold if w.unicode else .Upper)
	if w.next > w.run.last || w.at == 0 {
		if from + w.at >= to {
			return
		}
		w.run = case_run(from + w.at)
		w.at += RUN_SIZE
		w.next = w.run.first
	}
	c = w.next
	w.next += w.run.stride
	return c, c + w.run.delta, true
}

// -- Properties --

// Where an item is in the section, or 0
Property :: distinct int

@(private="file")
Item_Kind :: enum u8 {
	Category, // or several of them
	Binary,
	Script,
	Extensions, // what is different in the Script_Extensions of the script before
	Strings, // Its set is not one: see `property_strings`
}

@(private="file")
Item :: struct {
	kind:       Item_Kind,
	mask:       u32, // of categories
	is_based:   bool,
	base:       int, // the number of a binary property
	names:      string, // with a comma between them
	at, end:    int, // where a set of characters begins or ends, each as how far it is from the one before
	next:       int,
}

@(private="file")
varint_read :: #force_inline proc "contextless" (at: ^int) -> (number: int) {
	for shift := uint(0); ; shift += 7 {
		b := int(DATA[at^])
		at^ += 1
		number |= b & 0x7F << shift
		if b < 0x80 {
			return
		}
	}
}

// The first byte has the kind, and 0x10 if there is a mask of 32 bits and 0x20 if there is a base of 8 in front of the set.
// The names and what follows have their length in front of them.
@(private="file")
item_read :: proc "contextless" (from: int) -> (item: Item, ok: bool) {
	at := from
	first := DATA[at]
	if first == 0xFF {
		return
	}
	item.kind = Item_Kind(first & 15)
	length := int(DATA[at + 1])
	item.names = string(DATA[at + 2:][:length])
	at += 2 + length
	size := varint_read(&at)
	item.next = at + size
	if first & 0x10 != 0 {
		item.mask = u32(number_at(at, 4))
		at += 4
	}
	if first & 0x20 != 0 {
		item.is_based, item.base = true, int(DATA[at])
		at += 1
	}
	item.at, item.end = at, item.next
	return item, true
}

/*
The property of that name, or the one that has that value. Names have to be as Unicode writes them, or their short form.
https://262.ecma-international.org/16.0/#sec-runtime-semantics-unicodematchproperty-p
https://262.ecma-international.org/16.0/#sec-runtime-semantics-unicodematchpropertyvalue-p-v
*/
property_find :: proc "contextless" (name, value: string, has_value: bool, of_strings := false) -> (p: Property, ok: bool) {
	wanted: bit_set[Item_Kind]
	extended := false
	what := value
	switch {
	case !has_value: wanted, what = {.Strings} if of_strings else {.Category, .Binary}, name
	case name == "General_Category" || name == "gc": wanted = {.Category}
	case name == "Script" || name == "sc": wanted = {.Script}
	case name == "Script_Extensions" || name == "scx": wanted, extended = {.Script}, true
	}
	at, _ := section_at(.Items)
	for {
		item := item_read(at) or_break
		if item.kind in wanted && name_among(item.names, what) {
			if extended {
				if more, has := item_read(item.next); has && more.kind == .Extensions {
					return Property(item.next), true
				}
			}
			return Property(at), true
		}
		at = item.next
	}
	return
}

@(private="file")
name_among :: proc "contextless" (names, name: string) -> bool {
	if name == "" {
		return false
	}
	from := 0
	for i in 0 ..= len(names) {
		if i == len(names) || names[i] == ',' {
			if names[from:i] == name {
				return true
			}
			from = i + 1
		}
	}
	return false
}

/*
Gives each place where the set of a property begins or ends, but in no order, and some more than once: what is in the set is
behind an odd number of them.
*/
property_ends :: proc "contextless" (p: Property, data: rawptr, end_put: proc "contextless" (data: rawptr, end: u32)) {
	at := int(p)
	item, _ := item_read(at)
	for {
		if item.mask != 0 {
			categories_put(item.mask, data, end_put)
		}
		place := 0
		for i := item.at; i < item.end; {
			place += varint_read(&i)
			end_put(data, u32(place))
		}
		switch {
		case item.is_based:
			number := item.base
			at, _ = section_at(.Items)
			for item, _ = item_read(at); item.kind != .Binary || number > 0; item, _ = item_read(at) {
				number -= int(item.kind == .Binary)
				at = item.next
			}
		case item.kind == .Extensions:
			// Its script is the item before.
			last, _ := section_at(.Items)
			for next := last; next != at; {
				last = next
				before, _ := item_read(next)
				next = before.next
			}
			at = last
			item, _ = item_read(at)
		case: return
		}
	}
}

// A byte has the category of some characters in its lower five bits, or 30 or 31 where capital and small letters take turns,
// which begins with that; and above them how many there are but one, or 6 or 7: then the next byte or two have that, less 6.
@(private="file")
categories_put :: proc "contextless" (mask: u32, data: rawptr, end_put: proc "contextless" (data: rawptr, end: u32)) {
	at, to := section_at(.Categories)
	place := 0
	was := false
	for at < to {
		what, count := uint(DATA[at] & 31), int(DATA[at] >> 5) + 1
		at += 1
		if count > 6 {
			bytes := count - 6
			count = 7 + number_at(at, bytes)
			at += bytes
		}
		if what < 30 || mask & 3 == 0 || mask & 3 == 3 {
			has := mask >> (what if what < 30 else 0) & 1 != 0
			if has != was {
				end_put(data, u32(place))
				was = has
			}
			place += count
			continue
		}
		for i in 0 ..< uint(count) {
			has := mask >> ((what + i) & 1) & 1 != 0
			if has != was {
				end_put(data, u32(place))
				was = has
			}
			place += 1
		}
	}
	if was {
		end_put(data, u32(place))
	}
}

// Whether a single character has it. This goes through the whole set, and is for what is asked seldom.
has_property :: proc "contextless" (c: rune, p: Property) -> bool {
	Asked :: struct {
		c:  u32,
		is: bool,
	}
	asked := Asked{c = u32(c)}
	property_ends(p, &asked, proc "contextless" (data: rawptr, end: u32) {
		asked := (^Asked)(data)
		asked.is ~= end <= asked.c
	})
	return asked.is
}

// -- Properties of strings --

// Characters that take one byte in a string. The first two are one of the five colours of skin, and one that is not that of
// the first.
@(private="file", rodata)
OFTEN := [16]rune{0, 0, 0x200D, 0xFE0F, 0x20E3, 0x1F468, 0x1F469, 0x1F9D1, 0x2640, 0x2642, 0x2764, 0x1F91D, 0x1F48B, 0x1F466, 0x1F467, 0x27A1}

CHARS_MOST :: 32 // of one string: more than any has

/*
Gives each string that has a property of strings: https://www.unicode.org/reports/tr51/#Emoji_Sets. The item has records. The
first byte says what it is: 0, one of its characters, with a set; from 1 on, one string of so many; from 0x40 on, each
character of a set with the one behind it whose number in OFTEN is that less 0x40. A set has how many bytes it takes in front
of it. An item without any is all those before it.
*/
property_strings :: proc "contextless" (p: Property, data: rawptr, string_put: proc "contextless" (data: rawptr, chars: []rune) -> bool) -> bool {
	item, _ := item_read(int(p))
	if item.at < item.end {
		return records_put(item, data, string_put)
	}
	from, _ := section_at(.Items)
	for at := from; at < int(p); {
		other, _ := item_read(at)
		if other.kind == .Strings {
			records_put(other, data, string_put) or_return
		}
		at = other.next
	}
	return true
}

@(private="file")
records_put :: proc "contextless" (item: Item, data: rawptr, string_put: proc "contextless" (data: rawptr, chars: []rune) -> bool) -> bool {
	chars: [CHARS_MOST]rune
	for at := item.at; at < item.end; {
		what := int(DATA[at])
		at += 1
		if what > 0 && what < 0x40 {
			for i in 0 ..< what {
				chars[i] = element_read(&at)
			}
			colours_put(chars[:what], data, string_put) or_return
			continue
		}
		size := varint_read(&at)
		end := at + size
		place := 0
		for at < end {
			place += varint_read(&at)
			first := place
			place += varint_read(&at)
			for c in first ..< place {
				chars[0] = rune(c)
				count := 1
				if what > 0 {
					chars[1] = OFTEN[what & 15]
					count = 2
				}
				colours_put(chars[:count], data, string_put) or_return
			}
		}
	}
	return true
}

// A byte below 16 is one of OFTEN, and from 0x80 on a letter of a flag. Two bytes are 16 and the upper bits, and the lower
// ones, where the characters from U+1F000 on have what is behind U+4000, and the tags what is behind U+5000.
@(private="file")
element_read :: proc "contextless" (at: ^int) -> rune {
	b := rune(DATA[at^])
	at^ += 1
	if b < 16 {
		return OFTEN[b] if b > 1 else -1 - b
	}
	if b >= 0x80 {
		return 0x1F1E6 + b - 0x80
	}
	c := (b - 16) << 8 | rune(DATA[at^])
	at^ += 1
	return c if c < 0x4000 else c - 0x4000 + 0x1F000 if c < 0x5000 else c - 0x5000 + 0xE0000
}

@(private="file")
colours_put :: proc "contextless" (pattern: []rune, data: rawptr, string_put: proc "contextless" (data: rawptr, chars: []rune) -> bool) -> bool {
	COLOURS :: 5
	places: [2]int
	count := 0
	is_other := false
	for c, i in pattern {
		if c <= 0 && count < 2 {
			places[count] = i
			count += 1
			is_other = c == -2
		}
	}
	if count == 0 {
		return string_put(data, pattern)
	}
	chars: [CHARS_MOST]rune
	copy(chars[:], pattern)
	for first in 0 ..< rune(COLOURS) {
		chars[places[0]] = 0x1F3FB + first
		if count == 1 {
			string_put(data, chars[:len(pattern)]) or_return
			continue
		}
		for second in 0 ..< rune(COLOURS) {
			if is_other && first == second {
				continue
			}
			chars[places[1]] = 0x1F3FB + second
			string_put(data, chars[:len(pattern)]) or_return
		}
	}
	return true
}
