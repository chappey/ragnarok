#+vet !unused-procedures
package js

/*
What Unicode says of characters: their upper and lower case, the properties that regular expressions ask for, and what the
forms of a text need, which is in normal.odin. All is in unicode.bin, which `odin run meta -- unicode <folder>` makes
from files of the Unicode Character Database, version 17.0.0:
https://www.unicode.org/Public/17.0.0/ucd/. NOTICE.txt has their licence.

It begins with where each section begins, as numbers of 32 bits, and where the last one ends. The lowest byte is always first.
*/
@(private, rodata)
DATA := #load("unicode.bin")

@(private)
Section :: enum {
	Categories, // runs: see `categories_put`
	Items, // names and what they stand for: see `property_find`
	Fold, // pairs: see `case_map`
	Lower,
	Upper,
	// See normal.odin
	Upper_Longer,
	Lower_Longer,
	Classes,
	Singles,
	Pairs,
	Seconds,
	Order,
	Longer,
	Units,
}

@(private)
number_at :: #force_inline proc "contextless" (at, bytes: int) -> (number: int) {
	for i in 0 ..< bytes {
		number |= int(DATA[at + i]) << uint(i * 8)
	}
	return
}

@(private)
section_at :: proc "contextless" (section: Section) -> (from, to: int) {
	return number_at(int(section) * 4, 4), number_at(int(section) * 4 + 4, 4)
}

// -- Upper and lower case --

// Only those that become one other character are here. https://www.unicode.org/reports/tr44/#Casemapping
@(private)
lower_of :: proc "contextless" (c: rune) -> rune {
	if c < 0x80 {
		return c + 32 if c >= 'A' && c <= 'Z' else c
	}
	return case_map(.Lower, c)
}

@(private)
upper_of :: proc "contextless" (c: rune) -> rune {
	if c < 0x80 {
		return c - 32 if c >= 'a' && c <= 'z' else c
	}
	return case_map(.Upper, c)
}

// One of all those that differ in nothing but their case. https://www.unicode.org/reports/tr44/#CaseFolding.txt
@(private)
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
	bits := (^u64le)(raw_data(DATA[at:at + 8]))^ if ODIN_ARCH == .amd64 else u64le(number_at(at, 8))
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

/*
Goes through all characters that become others: by folding them, or into upper case. `at` is 0 at first.
*/
@(private)
Case_Walk :: struct {
	unicode: bool, // by folding
	at:      int,
	run:     Case_Run,
	next:    rune,
}

@(private)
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
@(private)
Property :: distinct int

@(private="file")
Item_Kind :: enum u8 {
	Category, // or several of them
	Binary,
	Script,
	Extensions, // what is different in the Script_Extensions of the script before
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
@(private)
property_find :: proc "contextless" (name, value: string, has_value: bool) -> (p: Property, ok: bool) {
	wanted: bit_set[Item_Kind]
	extended := false
	what := value
	switch {
	case !has_value: wanted, what = {.Category, .Binary}, name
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
@(private)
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
@(private)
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
