package gen

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

UNICODE :: "userspace/lib/text/unicode/unicode.bin"
FORMS   :: "userspace/lib/text/unicode/forms.bin"

/*
Makes what lib:text/unicode knows of the characters of Unicode from files of the Unicode Character Database. They lie side by side in
one folder, though the site has some of them in folders of their own: https://www.unicode.org/Public/17.0.0/ucd/, extracted/
and emoji/ in it, and https://www.unicode.org/Public/17.0.0/emoji/ for the two with sequences. unicode.odin and forms.odin in
userspace/lib/text/unicode read what comes out and say what is in it.

A set of characters is a list of the places where it begins or ends, in order. The one of a property is given by what is
different from another set, which is the general categories that are most like it or an earlier property, whichever takes
the fewest bytes.
*/
unicode_make :: proc(folder: string) {
	u := Unicode{folder = folder}
	categories_read(&u)
	for line in lines_read(&u, "PropertyAliases.txt") {
		append(&u.names, line)
	}
	for line in lines_read(&u, "PropertyValueAliases.txt") {
		append(&u.names, line)
	}

	out: [Section][dynamic]u8
	category_runs(&u, &out[.Categories])
	items := &out[.Items]
	for line in u.names {
		if line[0] == "gc" && len(line) > 2 {
			members: u32
			for name, i in CATEGORIES {
				if line[1] == name || (len(line[1]) == 1 && name[0] == line[1][0]) || (line[1] == "LC" && i <= 2) {
					members |= 1 << uint(i)
				}
			}
			item_put(items, .Category, line[1:], {mask = members})
		}
	}
	for name in PROPERTIES {
		set := property_read(&u, name)
		append(&u.sets, set)
		names := []string{name}
		for line in u.names {
			if line[1] == name && line[0] != name && len(line[0]) < 8 && line[0] != "gc" && line[0] != "sc" {
				names = {line[0], name}
				break
			}
		}
		if name == "White_Space" { // The only one of which ECMA-262 has another short name than the first.
			names = {"space", name}
		}
		item_put(items, .Binary, names, best_base(&u, set, len(u.sets) - 1))
	}
	scripts_put(&u, items)
	emoji_put(&u, items)
	append(items, 0xFF)

	fold, lower, upper: map[int]int
	for line in lines_read(&u, "CaseFolding.txt") {
		if line[1] == "C" || line[1] == "S" {
			fold[code_read(line[0])] = code_read(line[2])
		}
	}
	for line in lines_read(&u, "UnicodeData.txt") {
		c := code_read(line[0])
		if line[12] != "" {
			upper[c] = code_read(line[12])
		}
		if line[13] != "" {
			lower[c] = code_read(line[13])
		}
	}
	for line in lines_read(&u, "SpecialCasing.txt") {
		if len(line) > 5 { // only in some places
			continue
		}
		c := code_read(line[0])
		if strings.contains(line[1], " ") {
			delete_key(&lower, c)
		}
		if strings.contains(line[3], " ") {
			delete_key(&upper, c)
		}
	}
	pairs_put(fold, &out[.Fold])
	pairs_put(lower, &out[.Lower])
	pairs_put(upper, &out[.Upper])
	forms: [Form][dynamic]u8
	text_sections_put(&u, &out, &forms)
	fmt.printfln("From %s:", u.version)
	sections_write(UNICODE, out)
	sections_write(FORMS, forms)
}

@(private="file")
sections_write :: proc(path: string, out: [$E][dynamic]u8) {
	whole: [dynamic]u8
	at := (len(E) + 1) * 4
	for section in out {
		number_put(&whole, at, 4)
		at += len(section)
	}
	number_put(&whole, at, 4)
	fmt.printf("Wrote %s:", path)
	for section, name in out {
		append(&whole, ..section[:])
		fmt.printf(" %v %d,", name, len(section))
	}
	append(&whole, 0, 0, 0, 0) // eight bytes are read where there are only four
	write_file(path, whole[:])
	fmt.printfln(" in all %d bytes", len(whole))
}

@(private)
Section :: enum { // as in unicode.odin of lib:text/unicode
	Categories,
	Items,
	Fold,
	Lower,
	Upper,
	// See unicode_text.odin
	Upper_Longer,
	Lower_Longer,
	Longer_Units,
}

@(private)
Form :: enum { // as in forms.odin there
	Classes,
	Singles,
	Pairs,
	Seconds,
	Order,
	Longer,
	Units,
}

@(private="file")
Item_Kind :: enum u8 { // as there
	Category,
	Binary,
	Script,
	Extensions, // of the script before
	Strings,
}

@(private="file")
CATEGORIES := [?]string {
	"Lu", "Ll", "Lt", "Lm", "Lo", "Mn", "Mc", "Me", "Nd", "Nl", "No", "Pc", "Pd", "Ps", "Pe", "Pi", "Pf", "Po", "Sm", "Sc", "Sk",
	"So", "Zs", "Zl", "Zp", "Cc", "Cf", "Cs", "Co", "Cn",
}

// https://262.ecma-international.org/16.0/#table-binary-unicode-properties
// One that is much like others comes behind them.
@(private="file")
PROPERTIES := [?]string {
	"Alphabetic", "Uppercase", "Lowercase", "Cased", "Case_Ignorable", "Changes_When_Titlecased", "Changes_When_Uppercased",
	"Changes_When_Lowercased", "Changes_When_Casemapped", "Changes_When_Casefolded", "Changes_When_NFKC_Casefolded",
	"ID_Start", "XID_Start", "ID_Continue", "XID_Continue", "Ideographic", "Unified_Ideograph", "Grapheme_Extend", "Grapheme_Base",
	"Diacritic", "Extender", "Math", "Dash", "Bidi_Mirrored", "Bidi_Control", "Default_Ignorable_Code_Point", "Deprecated",
	"Variation_Selector", "White_Space", "Pattern_White_Space", "Pattern_Syntax", "Quotation_Mark", "Terminal_Punctuation",
	"Sentence_Terminal", "Soft_Dotted", "Logical_Order_Exception", "Radical", "IDS_Binary_Operator", "IDS_Trinary_Operator",
	"Join_Control", "Noncharacter_Code_Point", "Hex_Digit", "ASCII_Hex_Digit", "Extended_Pictographic", "Emoji",
	"Emoji_Presentation", "Emoji_Modifier_Base", "Emoji_Modifier", "Emoji_Component", "Regional_Indicator", "ASCII", "Any",
	"Assigned",
}

@(private="file")
Set :: []int // each is where characters begin to be in it, or not to be

@(private)
Unicode :: struct {
	folder:     string,
	version:    string,
	names:      [dynamic][]string,
	categories: [len(CATEGORIES)]Set,
	sets:       [dynamic]Set, // of PROPERTIES
}

@(private="file")
Base :: struct {
	mask:     u32, // of categories
	property: int, // or the number of a property and one, 0 for none
	rest:     Set, // what is in only one of them and the set
}

// The fields of each line, without what is behind a #
@(private)
lines_read :: proc(u: ^Unicode, name: string) -> (lines: [][]string) {
	path := fmt.tprintf("%s/%s", u.folder, name)
	all: [dynamic][]string
	text := string(read_file(path))
	for line in strings.split_lines_iterator(&text) {
		if u.version == "" && strings.contains(line, "PropList-") {
			u.version = strings.trim(line, "# ")
		}
		end := strings.index_byte(line, '#')
		rest := strings.trim_space(line if end < 0 else line[:end])
		if rest == "" {
			continue
		}
		fields := strings.split(rest, ";")
		for &f in fields {
			f = strings.trim_space(f)
		}
		append(&all, fields)
	}
	if len(all) == 0 {
		fail("nothing in %s", path)
	}
	return all[:]
}

@(private)
code_read :: proc(text: string) -> int {
	n, ok := strconv.parse_int(text, 16)
	if !ok {
		fail("%s is not a character", text)
	}
	return n
}

@(private)
range_read :: proc(text: string) -> (first, last: int) {
	dots := strings.index(text, "..")
	if dots < 0 {
		first = code_read(text)
		return first, first
	}
	return code_read(text[:dots]), code_read(text[dots + 2:])
}

@(private="file")
range_add :: proc(set: ^[dynamic]int, first, last: int) {
	append(set, first, last + 1)
}

// What is in only one of all that were added. Ranges that do not overlap become one set.
@(private="file")
set_done :: proc(ends: []int) -> Set {
	slice.sort(ends)
	out: [dynamic]int
	for end in ends {
		if len(out) > 0 && out[len(out) - 1] == end {
			pop(&out)
		} else {
			append(&out, end)
		}
	}
	return out[:]
}

@(private="file")
difference :: proc(a, b: Set) -> Set {
	return set_done(slice.concatenate([][]int{a, b}))
}

@(private="file")
categories_read :: proc(u: ^Unicode) {
	sets: [len(CATEGORIES)][dynamic]int
	all: [dynamic]int
	range_add(&all, 0, 0x10FFFF)
	first := -1
	for line in lines_read(u, "UnicodeData.txt") {
		c := code_read(line[0])
		if strings.has_suffix(line[1], "First>") {
			first = c
			continue
		}
		which, found := slice.linear_search(CATEGORIES[:], line[2])
		if !found {
			fail("unknown category %s", line[2])
		}
		range_add(&sets[which], first if first >= 0 else c, c)
		range_add(&all, first if first >= 0 else c, c)
		first = -1
	}
	sets[len(CATEGORIES) - 1] = all
	for &set, i in sets {
		u.categories[i] = set_done(set[:])
	}
}

// Of each character the category, as runs. The byte of one has the category in its lower five bits, or 30 or 31 where Lu and
// Ll take turns, beginning with that; above them how many there are but one, or 6 or 7: that is in the next byte or two, less 6
@(private="file")
category_runs :: proc(u: ^Unicode, out: ^[dynamic]u8) {
	Run :: struct {
		at, what: int,
	}
	runs: [dynamic]Run
	for set, i in u.categories {
		for at, k in set {
			if k % 2 == 0 {
				append(&runs, Run{at, i})
			}
		}
	}
	slice.sort_by(runs[:], proc(a, b: Run) -> bool { return a.at < b.at })
	append(&runs, Run{0x110000, 0})
	for i := 0; i + 1 < len(runs); {
		what, count := runs[i].what, runs[i + 1].at - runs[i].at
		many := i
		for many + 1 < len(runs) && runs[many].what <= 1 && runs[many + 1].at - runs[many].at == 1 && (many == i || runs[many].what != runs[many - 1].what) {
			many += 1
		}
		if many - i > 1 {
			what, count = 30 + what, many - i
			i = many
		} else {
			i += 1
		}
		for count > 0 { // Two bytes are not enough for the planes that nobody uses.
			n := min(count, 0x10000 + 6)
			count -= n
			switch {
			case n <= 6: append(out, u8(what | (n - 1) << 5))
			case n <= 0x100 + 6: append(out, u8(what | 6 << 5), u8(n - 7))
			case:
				append(out, u8(what | 7 << 5))
				number_put(out, n - 7, 2)
			}
		}
	}
}

@(private)
number_put :: proc(out: ^[dynamic]u8, number, bytes: int) {
	for i in 0 ..< uint(bytes) {
		append(out, u8(number >> (i * 8)))
	}
}

@(private="file")
varint_put :: proc(out: ^[dynamic]u8, number: int) {
	n := number
	for ; n >= 0x80; n >>= 7 {
		append(out, u8(n) | 0x80)
	}
	append(out, u8(n))
}

@(private="file")
set_size :: proc(set: Set) -> (bytes: int) {
	last := 0
	for end in set {
		bytes += 1 if end - last < 1 << 7 else 2 if end - last < 1 << 14 else 3
		last = end
	}
	return
}

@(private="file")
property_read :: proc(u: ^Unicode, name: string) -> Set {
	set: [dynamic]int
	switch name {
	case "Any":   range_add(&set, 0, 0x10FFFF)
	case "ASCII": range_add(&set, 0, 0x7F)
	case "Assigned":
		range_add(&set, 0, 0x10FFFF)
		return difference(set[:], u.categories[len(CATEGORIES) - 1])
	case:
		FILES := [?]string{"PropList.txt", "DerivedCoreProperties.txt", "DerivedNormalizationProps.txt", "DerivedBinaryProperties.txt", "emoji-data.txt"}
		for file in FILES {
			for line in lines_read(u, file) {
				if line[1] == name {
					first, last := range_read(line[0])
					range_add(&set, first, last)
				}
			}
			if len(set) > 0 {
				break
			}
		}
	}
	if len(set) == 0 {
		fail("no characters are %s", name)
	}
	return set_done(set[:])
}

@(private="file")
best_base :: proc(u: ^Unicode, set: Set, properties: int) -> (best: Base) {
	best.rest = set
	size := set_size(set) + 1
	for other, i in u.sets[:properties] {
		rest := difference(set, other)
		if n := set_size(rest) + 2; n < size {
			best, size = {property = i + 1, rest = rest}, n
		}
	}
	by_mask := Base{rest = set}
	least := set_size(set) + 5
	for changed := true; changed; {
		changed = false
		for category, i in u.categories {
			rest := difference(by_mask.rest, category)
			if n := set_size(rest) + 5; n < least {
				by_mask.rest, by_mask.mask, least, changed = rest, by_mask.mask ~ 1 << uint(i), n, true
			}
		}
	}
	return by_mask if least < size else best
}

// An item: its kind and, above, what it is based on; the names, with how long they are; how many bytes follow; the base; and
// the set, as how far each end is from the one before.
@(private="file")
item_put :: proc(out: ^[dynamic]u8, kind: Item_Kind, names: []string, base: Base) {
	append(out, u8(kind) | (0x10 if base.mask != 0 else 0) | (0x20 if base.property != 0 else 0))
	text := strings.join(names, ",")
	append(out, u8(len(text)))
	append(out, text)
	data: [dynamic]u8
	if base.mask != 0 {
		number_put(&data, int(base.mask), 4)
	}
	if base.property != 0 {
		append(&data, u8(base.property - 1))
	}
	last := 0
	for end in base.rest {
		varint_put(&data, end - last)
		last = end
	}
	varint_put(out, len(data))
	append(out, ..data[:])
}

@(private="file")
scripts_put :: proc(u: ^Unicode, out: ^[dynamic]u8) {
	lines := lines_read(u, "Scripts.txt")
	more := lines_read(u, "ScriptExtensions.txt")
	unknown: [dynamic]int
	range_add(&unknown, 0, 0x10FFFF)
	for line in lines {
		first, last := range_read(line[0])
		range_add(&unknown, first, last)
	}
	for names in u.names {
		if names[0] != "sc" || len(names) < 3 {
			continue
		}
		short, long := names[1], names[2]
		set, extended: [dynamic]int
		for line in lines {
			if line[1] == long {
				first, last := range_read(line[0])
				range_add(&set, first, last)
			}
		}
		if short == "Zzzz" {
			set = unknown
		}
		plain := set_done(set[:])
		all_names := names[1:]
		if short == "Zzzz" {
			item_put(out, .Script, all_names, best_base(u, plain, 0))
			continue
		}
		item_put(out, .Script, all_names, {rest = plain})
		// It is in place of the script, and has that only if it is named there.
		for line in more {
			has := false
			for name in strings.split(line[1], " ") {
				has ||= name == short
			}
			first, last := range_read(line[0])
			for c in first ..= last {
				if has != in_set(plain, c) {
					range_add(&extended, c, c)
				}
			}
		}
		if len(extended) > 0 {
			item_put(out, .Extensions, nil, {rest = set_done(extended[:])})
		}
	}
}

@(private="file")
in_set :: proc(set: Set, c: int) -> (is: bool) {
	for end in set {
		if end > c {
			break
		}
		is = !is
	}
	return
}

// Six bytes for each run of characters that become others, all as far away: 21 bits for the first, one for whether it is
// only every other one, 8 for how far the last is, and 18 for how far they go, with a sign
@(private="file")
pairs_put :: proc(pairs: map[int]int, out: ^[dynamic]u8) {
	keys, _ := slice.map_keys(pairs)
	slice.sort(keys)
	for i := 0; i < len(keys); {
		first := keys[i]
		delta := pairs[first] - first
		stride := 2 if i + 1 < len(keys) && keys[i + 1] == first + 2 && pairs[keys[i + 1]] - keys[i + 1] == delta else 1
		last := first
		for i += 1; i < len(keys) && keys[i] == last + stride && pairs[keys[i]] - keys[i] == delta && keys[i] - first < 256; i += 1 {
			last = keys[i]
		}
		number_put(out, first | (stride - 1) << 21 | (last - first) << 22 | (delta & 0x3FFFF) << 30, 6)
	}
}

// Properties of strings: https://www.unicode.org/reports/tr51/#Emoji_Sets
@(private="file")
EMOJI := [?]string {
	"Basic_Emoji", "Emoji_Keycap_Sequence", "RGI_Emoji_Modifier_Sequence", "RGI_Emoji_Flag_Sequence", "RGI_Emoji_Tag_Sequence",
	"RGI_Emoji_ZWJ_Sequence",
}

// Characters that take one byte, as in unicode.odin of lib:text/unicode. The first two are one of the five colours of skin, and one that
// is not that of the first.
@(private="file")
OFTEN := [?]int{0, 0, 0x200D, 0xFE0F, 0x20E3, 0x1F468, 0x1F469, 0x1F9D1, 0x2640, 0x2642, 0x2764, 0x1F91D, 0x1F48B, 0x1F466, 0x1F467, 0x27A1}

/*
What follows the names of such an item are records. The first byte says what it is: 0, one of its characters, with a set;
from 1 on, one string of so many; from 0x40 on, each character of a set with the one behind it whose number in OFTEN is that
less 0x40. A set has how many bytes it takes in front of it. RGI_Emoji, which is all the others together, has no records.
*/
@(private="file")
emoji_put :: proc(u: ^Unicode, out: ^[dynamic]u8) {
	lines: [dynamic][]string
	append(&lines, ..lines_read(u, "emoji-sequences.txt"))
	append(&lines, ..lines_read(u, "emoji-zwj-sequences.txt"))
	for name in EMOJI {
		data: [dynamic]u8
		single: [dynamic]int
		followed: [len(OFTEN)][dynamic]int
		groups: map[string][dynamic]string // by what they are without their colours: those that there are
		order: [dynamic]string
		for line in lines {
			if line[1] != name {
				continue
			}
			codes := strings.fields(line[0])
			if len(codes) == 1 {
				first, last := range_read(codes[0])
				range_add(&single, first, last)
				continue
			}
			pattern, colours: strings.Builder
			for code in codes {
				if c := code_read(code); c >= 0x1F3FB && c <= 0x1F3FF {
					strings.write_string(&pattern, "T ")
					strings.write_int(&colours, c - 0x1F3FB)
				} else {
					fmt.sbprintf(&pattern, "%X ", c)
				}
			}
			key := strings.to_string(pattern)
			if key not_in groups {
				groups[key] = {}
				append(&order, key)
			}
			append(&groups[key], strings.to_string(colours))
		}
		for key in order {
			parts := strings.fields(key)
			found := groups[key]
			colours := strings.count(key, "T")
			unequal := true
			for f in found {
				unequal &&= len(f) == 2 && f[0] != f[1]
			}
			all := [3]int{1, 5, 25}
			switch {
			case colours > 2 || len(found) != (20 if unequal else all[colours]):
				fail("%s has %d colours", key, len(found))
			case len(parts) == 2 && (parts[1] == "T" || parts[1] == "FE0F"):
				c := code_read(parts[0])
				range_add(&followed[0 if parts[1] == "T" else 3], c, c)
				continue
			}
			append(&data, u8(len(parts)))
			seen := false
			for part in parts {
				if part == "T" {
					append(&data, 1 if seen && unequal else 0)
					seen = true
				} else {
					element_put(&data, code_read(part))
				}
			}
		}
		if len(single) > 0 {
			record_put(&data, 0, set_done(single[:]))
		}
		for &set, i in followed {
			if len(set) > 0 {
				record_put(&data, u8(0x40 + i), set_done(set[:]))
			}
		}
		strings_put(out, name, data[:])
	}
	strings_put(out, "RGI_Emoji", nil)
}

@(private="file")
strings_put :: proc(out: ^[dynamic]u8, name: string, data: []u8) {
	append(out, u8(Item_Kind.Strings), u8(len(name)))
	append(out, name)
	varint_put(out, len(data))
	append(out, ..data)
}

@(private="file")
record_put :: proc(out: ^[dynamic]u8, kind: u8, set: Set) {
	append(out, kind)
	varint_put(out, set_size(set))
	last := 0
	for end in set {
		varint_put(out, end - last)
		last = end
	}
}

// A byte below 16 for one of OFTEN, from 0x80 on for a letter of a flag, and otherwise two: 16 and the upper bits, and the
// lower ones, where the characters from U+1F000 on have what is behind U+4000, and the tags what is behind U+5000.
@(private="file")
element_put :: proc(out: ^[dynamic]u8, c: int) {
	for often, i in OFTEN[2:] {
		if often == c {
			append(out, u8(i + 2))
			return
		}
	}
	n := c
	switch c {
	case 0 ..< 0x4000:
	case 0x1F1E6 ..= 0x1F1FF:
		append(out, u8(0x80 + c - 0x1F1E6))
		return
	case 0x1F000 ..< 0x20000: n = c - 0x1F000 + 0x4000
	case 0xE0000 ..< 0xE0080: n = c - 0xE0000 + 0x5000
	case: fail("%X in a string", c)
	}
	append(out, u8(16 + n >> 8), u8(n))
}
