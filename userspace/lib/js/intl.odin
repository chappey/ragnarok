#+vet !unused-procedures
package js

import "lib:math"

/*
Intl: https://402.ecma-international.org/12.0/

It speaks American English and nothing else. `en` and `en-US` are there, and whoever asks for another language gets `en-US`
and is told so by resolvedOptions(). A page that needs to know asks supportedLocalesOf().

Each service is an object with its options as plain numbers, which are read once. What it makes of a value is one text and a
list of where its parts end, from which either a string is made or the objects of formatToParts().
*/

// Makes all of it at the first use. A Number or a Date can lead here before a script has touched the name.
@(private)
intl_make :: proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
	if vm.names[.Intl] != UNDEFINED {
		return vm.names[.Intl], true
	}
	o := plain_new(vm)
	(o != nil) or_return
	for which in INTL_FIRST ..= INTL_LAST {
		vm.protos[which] = plain_new(vm)
		(vm.protos[which] != nil) or_return
	}
	tag_add(vm, o, "Intl") or_return
	methods_add(vm, o, INTL_METHODS[:]) or_return
	description := string_static(vm, "IntlLegacyConstructedSymbol")
	(description != nil) or_return
	vm.names[.Intl_Fallback] = symbol_new(vm, string_value(description)) or_return
	number_format_setup(vm, o) or_return
	plural_rules_setup(vm, o) or_return
	collator_setup(vm, o) or_return
	date_time_format_setup(vm, o) or_return
	list_format_setup(vm, o) or_return
	relative_time_format_setup(vm, o) or_return
	locale_setup(vm, o) or_return
	display_names_setup(vm, o) or_return
	segmenter_setup(vm, o) or_return
	duration_format_setup(vm, o) or_return
	vm.names[.Intl] = object_value(o)
	return object_value(o), true
}

@(private) INTL_FIRST :: Proto.Number_Format
@(private) INTL_LAST  :: Proto.Duration_Format

@(private="file", rodata)
INTL_METHODS := [?]Method{{"getCanonicalLocales", intl_canonical_locales, 1}}

// The class of a service, with supportedLocalesOf and the name that Object.prototype.toString says
@(private)
service_add :: proc "contextless" (vm: ^VM, intl: ^Object, name, tag: string, make: Native_Proc, proto: Proto, methods: []Method) -> (f: ^Function, ok: bool) {
	@(static, rodata)
	STATICS := [?]Method{{"supportedLocalesOf", supported_locales_of, 1}}
	f = class_make(vm, name, make, 0, proto, methods, STATICS[:]) or_return
	tag_add(vm, vm.protos[proto], tag) or_return
	return f, value_add(vm, intl, name, object_value(f), HIDDEN)
}

// What the objects of all services begin with
@(private)
Intl_Service :: struct {
	using object: Object,
	locale:       Value, // the tag
	bound:        Value, // the function that `format` or `compare` gave, or UNDEFINED
}

/*
What the constructors of all services begin with that came after those: they need `new`. The prototype is kept, as reading the
options may take it from what it was found in.
*/
@(private)
service_begin :: proc "contextless" (vm: ^VM, proto: Proto, name: string, locales: Value) -> (o: ^Object, list: ^Array, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return nil, nil, throw_type(vm, "Constructor Intl.%s requires 'new'", name)
	}
	o = proto_for(vm, new_target, proto) or_return
	keep(vm, object_value(o))
	list = locales_read(vm, locales) or_return
	return o, list, true
}

@(private)
service_new :: proc "contextless" (vm: ^VM, $T: typeid, kind: Kind, proto: ^Object) -> (s: ^T, ok: bool) {
	s = object_new(vm, T, kind, proto)
	(s != nil) or_return
	s.locale, s.bound = UNDEFINED, UNDEFINED
	return s, true
}

@(private)
service_this :: proc "contextless" (vm: ^VM, $T: typeid, this: Value, kind: Kind, name: string) -> (s: ^T, ok: bool) {
	if is_object(this) && as_object(this).kind == kind {
		return (^T)(as_object(this)), true
	}
	return nil, throw_type(vm, "This is not an Intl.%s", name)
}

/*
Before there were classes, one was made by calling the constructor on an object that inherits from its prototype. Such an object
gets the real one as a hidden property. These two are for what still does so.
https://402.ecma-international.org/12.0/#legacy-constructor
https://402.ecma-international.org/12.0/#sec-chainnumberformat
https://402.ecma-international.org/12.0/#sec-unwrapnumberformat
*/
@(private)
service_chain :: proc "contextless" (vm: ^VM, made: ^Object, new_target, this: Value, class: Name) -> (result: Value, ok: bool) {
	if new_target != UNDEFINED || !is_object(this) || !(has_instance(vm, vm.names[class], this) or_return) {
		return object_value(made), true
	}
	keep(vm, object_value(made))
	return this, define(vm, as_object(this), vm.names[.Intl_Fallback], object_value(made), {})
}

@(private)
service_unwrap :: proc "contextless" (vm: ^VM, this: Value, kind: Kind, class: Name) -> (v: Value, ok: bool) {
	if is_object(this) && as_object(this).kind != kind && (has_instance(vm, vm.names[class], this) or_return) {
		return get(vm, this, vm.names[.Intl_Fallback])
	}
	return this, true
}

// -- Language tags --

@(private) TAG_MOST :: 256 // our choice. Real ones have less than 50 characters

// A tag as it was given, in small letters, and as it is written
@(private)
Language_Tag :: struct {
	text:     [TAG_MOST]u8,
	parts:    [TAG_MOST + 1][2]u16, // from, to
	count:    int,
	at:       int, // the part that is read next
	out:      [TAG_MOST + 8]u8, // Only islamic-civil is longer than its old name.
	out_size: int,
}

@(private="file")
part_at :: proc "contextless" (t: ^Language_Tag, index: int) -> string {
	if index >= t.count {
		return ""
	}
	p := t.parts[index]
	return string(t.text[p[0]:p[1]])
}

@(private)
Letters :: enum {
	Letters,
	Digits,
	Both,
}

@(private)
is_part :: proc "contextless" (part: string, least, most: int, of: Letters) -> bool {
	if len(part) < least || len(part) > most {
		return false
	}
	for c in transmute([]u8)part {
		if is_digit := c <= '9'; is_digit && of == .Letters || !is_digit && of == .Digits {
			return false
		}
	}
	return true
}

@(private)
is_language :: proc "contextless" (part: string) -> bool {
	return is_part(part, 2, 3, .Letters) || is_part(part, 5, 8, .Letters)
}

@(private)
is_region :: proc "contextless" (part: string) -> bool {
	return is_part(part, 2, 2, .Letters) || is_part(part, 3, 3, .Digits)
}

@(private)
is_variant :: proc "contextless" (part: string) -> bool {
	return is_part(part, 5, 8, .Both) || is_part(part, 4, 4, .Both) && part[0] <= '9'
}

@(private="file")
is_key :: proc "contextless" (part: string) -> bool { // of the extension u
	return len(part) == 2 && part[1] > '9'
}

@(private="file")
is_field :: proc "contextless" (part: string) -> bool { // of the extension t
	return len(part) == 2 && part[0] > '9' && part[1] <= '9'
}

@(private="file")
Letter_Case :: enum {
	Lower,
	Upper,
	Title,
}

@(private="file")
part_write :: proc "contextless" (t: ^Language_Tag, index: int, how := Letter_Case.Lower) {
	if t.out_size > 0 {
		t.out[t.out_size] = '-'
		t.out_size += 1
	}
	for c, i in transmute([]u8)part_at(t, index) {
		upper := c >= 'a' && (how == .Upper || how == .Title && i == 0)
		t.out[t.out_size] = c - 32 if upper else c
		t.out_size += 1
	}
}

// Tag_Pieces of a tag that are written in the order of their first parts
@(private="file")
Tag_Pieces :: struct {
	first: [TAG_MOST / 2 + 1]u8, // the number of a part, as each but the first language has two characters at least
	count: int,
}

@(private="file")
piece_add :: proc "contextless" (t: ^Language_Tag, p: ^Tag_Pieces, index: int) -> (is_new: bool) {
	at := p.count
	for at > 0 && part_at(t, int(p.first[at - 1])) > part_at(t, index) {
		at -= 1
	}
	if at > 0 && part_at(t, int(p.first[at - 1])) == part_at(t, index) {
		return false
	}
	copy(p.first[at + 1:p.count + 1], p.first[at:p.count])
	p.first[at] = u8(index)
	p.count += 1
	return true
}

// A language with what belongs to it. In an extension it is all in small letters.
// https://www.unicode.org/reports/tr35/#Unicode_language_identifier
@(private="file")
language_read :: proc "contextless" (t: ^Language_Tag, is_inner: bool) -> bool {
	is_language(part_at(t, t.at)) or_return
	part_write(t, t.at)
	t.at += 1
	if is_part(part_at(t, t.at), 4, 4, .Letters) {
		part_write(t, t.at, .Lower if is_inner else .Title)
		t.at += 1
	}
	if is_region(part_at(t, t.at)) {
		part_write(t, t.at, .Lower if is_inner else .Upper)
		t.at += 1
	}
	variants: Tag_Pieces
	for ; is_variant(part_at(t, t.at)); t.at += 1 {
		piece_add(t, &variants, t.at) or_return
	}
	for index in variants.first[:variants.count] {
		part_write(t, int(index))
	}
	return true
}

/*
A language tag as it should be written: which letters are capital, and in which order its parts are. False if it is none.
Old names for a language, a region or a variant stay as they are. There are 1,300 of these, and no language that they lead to
is here: cldr-core/supplemental/aliases.json.
https://402.ecma-international.org/12.0/#sec-isstructurallyvalidlanguagetag
https://402.ecma-international.org/12.0/#sec-canonicalizeunicodelocaleid
https://www.unicode.org/reports/tr35/#LocaleId_Canonicalization
*/
@(private)
tag_read :: proc "contextless" (t: ^Language_Tag, s: ^String) -> bool {
	length := int(s.length)
	if length == 0 || length > TAG_MOST {
		return false
	}
	from := 0
	for i in 0 ..= length {
		c := unit_at(s, i) if i < length else '-'
		if c == '-' {
			(i > from) or_return
			t.parts[t.count] = {u16(from), u16(i)}
			t.count += 1
			from = i + 1
			if i < length {
				t.text[i] = '-'
			}
			continue
		}
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return false
		}
		t.text[i] = u8(c)
	}
	language_read(t, false) or_return

	extensions: Tag_Pieces
	private := -1
	for t.at < t.count {
		if len(part_at(t, t.at)) != 1 {
			return false
		}
		if part_at(t, t.at) == "x" {
			private = t.at
			break
		}
		piece_add(t, &extensions, t.at) or_return
		for t.at += 1; len(part_at(t, t.at)) > 1; t.at += 1 {
			is_part(part_at(t, t.at), 2, 8, .Both) or_return
		}
	}
	for index in extensions.first[:extensions.count] {
		t.at = int(index)
		extension_read(t) or_return
	}
	if private >= 0 {
		(private + 1 < t.count) or_return
		for i in private ..< t.count {
			is_part(part_at(t, i), 1, 8, .Both) or_return
			part_write(t, i)
		}
	}
	return true
}

// Other names for the value of a key: "alias" and "preferred" in the files of common/bcp47 of CLDR
// https://www.unicode.org/reports/tr35/#Canonical_Unicode_Locale_Identifiers
@(private="file", rodata)
VALUES_OLD := [?]struct {
	key, value, now: string,
} {
	{"ca", "ethiopic-amete-alem", "ethioaa"}, {"ca", "islamicc", "islamic-civil"}, {"kb", "yes", "true"}, {"kc", "yes", "true"},
	{"kh", "yes", "true"}, {"kk", "yes", "true"}, {"kn", "yes", "true"}, {"ks", "primary", "level1"}, {"ks", "tertiary", "level3"},
	{"ms", "imperial", "uksystem"}, {"tz", "cnckg", "cnsha"}, {"tz", "eire", "iedub"}, {"tz", "est", "papty"},
	{"tz", "gmt0", "gmt"}, {"tz", "uct", "utc"}, {"tz", "zulu", "utc"},
}

@(private="file")
extension_read :: proc "contextless" (t: ^Language_Tag) -> bool {
	name := part_at(t, t.at)
	part_write(t, t.at)
	t.at += 1
	(len(part_at(t, t.at)) > 1) or_return
	pieces: Tag_Pieces
	switch name {
	case "u": // https://www.unicode.org/reports/tr35/#u_Extension
		for ; len(part_at(t, t.at)) > 2; t.at += 1 {
			_ = piece_add(t, &pieces, t.at) // an attribute
		}
		for index in pieces.first[:pieces.count] {
			part_write(t, int(index))
		}
		pieces.count = 0
		for is_key(part_at(t, t.at)) {
			_ = piece_add(t, &pieces, t.at) // Only the first of its name counts.
			for t.at += 1; len(part_at(t, t.at)) > 2; t.at += 1 {
			}
		}
		for index in pieces.first[:pieces.count] {
			key := int(index)
			part_write(t, key)
			last := key
			for len(part_at(t, last + 1)) > 2 {
				last += 1
			}
			if last == key {
				continue
			}
			value := string(t.text[t.parts[key + 1][0]:t.parts[last][1]])
			for old in VALUES_OLD {
				if old.key == part_at(t, key) && old.value == value {
					value = old.now
					break
				}
			}
			if value != "true" {
				t.out[t.out_size] = '-'
				t.out_size += 1 + copy(t.out[t.out_size + 1:], value)
			}
		}
	case "t": // https://www.unicode.org/reports/tr35/#t_Extension
		if is_language(part_at(t, t.at)) {
			language_read(t, true) or_return
		}
		for is_field(part_at(t, t.at)) {
			piece_add(t, &pieces, t.at) or_return
			t.at += 1
			(len(part_at(t, t.at)) > 2) or_return
			for ; len(part_at(t, t.at)) > 2; t.at += 1 {
			}
		}
		for index in pieces.first[:pieces.count] {
			part_write(t, int(index))
			for i := int(index) + 1; len(part_at(t, i)) > 2; i += 1 {
				part_write(t, i)
			}
		}
	case:
		for ; len(part_at(t, t.at)) > 1; t.at += 1 {
			part_write(t, t.at)
		}
	}
	return len(part_at(t, t.at)) <= 1
}

// The tags that a script asks for, each once.
// https://402.ecma-international.org/12.0/#sec-canonicalizelocalelist
@(private)
locales_read :: proc "contextless" (vm: ^VM, locales: Value) -> (list: ^Array, ok: bool) {
	list = array_new(vm)
	(list != nil) or_return
	if locales == UNDEFINED {
		return list, true
	}
	if is_string(locales) {
		locale_add(vm, list, as_string(locales)) or_return
		return list, true
	}
	if is_object(locales) && as_object(locales).kind == .Locale {
		return list, array_push(vm, list, (^Intl_Service)(as_object(locales)).locale)
	}
	o := to_object(vm, locales) or_return
	length := length_of(vm, object_value(o)) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		key := index_key(vm, i) or_return
		if !has_key(vm, o, key) {
			(vm.error == .None) or_return
			continue
		}
		v := get(vm, object_value(o), key) or_return
		if !is_string(v) && !is_object(v) {
			return list, throw_type(vm, "Incorrect locale information provided")
		}
		if is_object(v) && as_object(v).kind == .Locale {
			v = (^Intl_Service)(as_object(v)).locale
		}
		locale_add(vm, list, to_string(vm, v) or_return) or_return
	}
	return list, true
}

@(private="file")
locale_add :: proc "contextless" (vm: ^VM, list: ^Array, s: ^String) -> bool {
	burn(vm, 16) or_return
	t: Language_Tag
	if !tag_read(&t, s) {
		return throw_range(vm, "Incorrect locale information provided")
	}
	tag := string_new(vm, string(t.out[:t.out_size]))
	(tag != nil) or_return
	burn(vm, int(list.count) >> 2) or_return
	for other in list.items[:list.count] {
		if string_equal(vm, as_string(other), tag) {
			return true
		}
	}
	return array_push(vm, list, string_value(tag))
}

// https://402.ecma-international.org/12.0/#sec-intl.getcanonicallocales
@(private="file")
intl_canonical_locales :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list := locales_read(vm, arg(args, 0)) or_return
	return object_value(list), true
}

// -- Which one it is --

@(private)
Found_Locale :: enum u8 {
	None,
	En,
	En_Us,
}

/*
What we have for a tag, which was read already. By default only what is American English fits, also with a script or a
variant: `en-GB` has other dates, so it gets what every other language gets. With "lookup" the specification says to leave out
one part after the other, so there it gets `en`.
https://402.ecma-international.org/12.0/#sec-lookupmatchinglocalebybestfit
https://402.ecma-international.org/12.0/#sec-lookupmatchinglocalebyprefix
*/
@(private="file")
locale_match :: proc "contextless" (tag: string, is_lookup: bool) -> Found_Locale {
	rest := tag
	if record_next(&rest, '-') != "en" {
		return .None
	}
	if is_lookup {
		return .En_Us if record_next(&rest, '-') == "US" else .En
	}
	found := Found_Locale.En
	for rest != "" {
		part := record_next(&rest, '-')
		switch {
		case len(part) == 1: return found
		case is_part(part, 4, 4, .Letters):
			if part != "Latn" {
				return .None
			}
		case len(part) <= 3:
			if part != "US" {
				return .None
			}
			found = .En_Us
		}
	}
	return found
}

@(private)
option_matcher :: proc "contextless" (vm: ^VM, options: Value) -> (is_lookup: bool, ok: bool) {
	@(static, rodata)
	MATCHERS := [?]string{"lookup", "best fit"}
	which := option_text(vm, options, "localeMatcher", MATCHERS[:], 1) or_return
	return which == 0, true
}

// The first of those tags that fits, and what it says behind `-u`, which is a part of a string that the list keeps.
// https://402.ecma-international.org/12.0/#sec-resolvelocale
@(private)
locale_find :: proc "contextless" (list: ^Array, is_lookup: bool) -> (found: Found_Locale, extension: string) {
	for v in list.items[:list.count] {
		s := as_string(v)
		tag := string(narrow(s)[:s.length])
		found = locale_match(tag, is_lookup)
		if found == .None {
			continue
		}
		from, to := extension_find(tag)
		return found, tag[from:to]
	}
	return .En_Us, ""
}

// Where a tag has what follows its `-u`, or nothing at its end. All of it is private behind `-x`.
@(private)
extension_find :: proc "contextless" (tag: string) -> (from, to: int) {
	for i := 0; i + 3 < len(tag) && tag[i:i + 3] != "-x-"; i += 1 {
		if tag[i:i + 3] != "-u-" {
			continue
		}
		from, to = i + 2, len(tag)
		for j := from; j + 2 < len(tag); j += 1 {
			if tag[j] == '-' && tag[j + 2] == '-' {
				return from, j
			}
		}
		return
	}
	return len(tag), len(tag)
}

// The value of a key in such an extension: "" if there is only the key
@(private)
extension_value :: proc "contextless" (extension, key: string) -> (value: string, found: bool) {
	for i := 0; i + 3 <= len(extension); i += 1 {
		if extension[i] != '-' || extension[i + 1:i + 3] != key || i + 3 < len(extension) && extension[i + 3] != '-' {
			continue
		}
		from := min(i + 4, len(extension))
		to := from
		for rest := extension[from:]; rest != ""; {
			size := len(record_next(&rest, '-'))
			if size < 3 {
				break
			}
			to += size + int(to > from)
		}
		return extension[from:to], true
	}
	return
}

// The name of the locale that was found, with the keys of its extension that were followed, such as "-nu-arab"
@(private)
locale_name :: proc "contextless" (vm: ^VM, found: Found_Locale, followed := "") -> (v: Value, ok: bool) {
	name := "en" if found == .En else "en-US"
	if followed == "" {
		s := string_static(vm, name)
		return string_value(s), s != nil
	}
	b := builder(vm)
	put_text(&b, name)
	put_text(&b, "-u")
	put_text(&b, followed)
	return builder_done(&b)
}

// https://402.ecma-international.org/12.0/#sec-filterlocales
@(private="file")
supported_locales_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list := locales_read(vm, arg(args, 0)) or_return
	options := options_coerce(vm, arg(args, 1)) or_return
	is_lookup := option_matcher(vm, options) or_return
	burn(vm, int(list.count)) or_return
	count := u32(0)
	for v in list.items[:list.count] {
		if s := as_string(v); locale_match(string(narrow(s)[:s.length]), is_lookup) != .None {
			list.items[count] = v
			count += 1
		}
	}
	list.count, list.length = count, count
	return object_value(list), true
}

// -- Options --
// Those of Temporal are read in the same way: see temporal.odin.

// https://402.ecma-international.org/12.0/#sec-coerceoptionstoobject
@(private)
options_coerce :: proc "contextless" (vm: ^VM, options: Value) -> (v: Value, ok: bool) {
	if options == UNDEFINED {
		return UNDEFINED, true
	}
	return object_value(to_object(vm, options) or_return), true
}

// If it is the second of two texts, and not the first, which is the usual one
@(private)
option_is :: proc "contextless" (vm: ^VM, options: Value, name: string, texts: [2]string) -> (is: bool, ok: bool) {
	texts := texts
	which := option_text(vm, options, name, texts[:], 0) or_return
	return which == 1, true
}

// Which of the texts an option is, from 1, or 0 if it is not there
@(private)
option_among :: proc "contextless" (vm: ^VM, options: Value, name: string, texts: []string) -> (which: int, ok: bool) {
	v := option_get(vm, options, name) or_return
	if v == UNDEFINED {
		return 0, true
	}
	s := to_string(vm, v) or_return
	which = text_index(string_value(s), texts) + 1
	return which, which > 0 || throw_range(vm, "Invalid value for the option %s", name)
}

// A number that has to be within limits, or `usual` if there is none.
// https://402.ecma-international.org/12.0/#sec-defaultnumberoption
@(private)
option_number :: proc "contextless" (vm: ^VM, v: Value, name: string, least, most, usual: int) -> (number: int, ok: bool) {
	if v == UNDEFINED {
		return usual, true
	}
	f := to_number(vm, v) or_return
	if !(f >= f64(least) && f <= f64(most)) {
		return 0, throw_range(vm, "The option %s is out of range", name)
	}
	return int(math.floor(f)), true
}

// A word that has to look like the value of a key in a tag, in small letters and cut if there is no room: "" if it is not
// there.
@(private)
option_type :: proc "contextless" (vm: ^VM, options: Value, name: string, buffer: []u8) -> (text: string, ok: bool) {
	v := option_get(vm, options, name) or_return
	if v == UNDEFINED {
		return "", true
	}
	return type_read(vm, to_string(vm, v) or_return, name, buffer)
}

@(private)
type_read :: proc "contextless" (vm: ^VM, s: ^String, name: string, buffer: []u8) -> (text: string, ok: bool) {
	length := int(s.length)
	burn(vm, length >> 3) or_return
	size := 0
	for i in 0 ..= length {
		c := unit_at(s, i) if i < length else '-'
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		switch c {
		case 'a' ..= 'z', '0' ..= '9': size += 1
		case:
			if c != '-' || size < 3 || size > 8 {
				return "", throw_range(vm, "Invalid value for the option %s", name)
			}
			size = 0
		}
		if i < min(length, len(buffer)) {
			buffer[i] = u8(c)
		}
	}
	return string(buffer[:min(length, len(buffer))]), true
}

// A property of what resolvedOptions gives
@(private)
option_put :: proc "contextless" (vm: ^VM, o: ^Object, name, text: string) -> bool {
	mark := vm.temps_count
	s := string_new(vm, text)
	(s != nil) or_return
	value_add(vm, o, name, string_value(s), PLAIN) or_return
	vm.temps_count = mark
	return true
}

// -- Tables --

// The record of a table of intl_data.odin that begins with a key, without that
@(private)
record_of :: proc "contextless" (table, key: string) -> (record: string, found: bool) {
	for rest := table; rest != ""; {
		record = record_next(&rest)
		if len(record) >= len(key) && record[:len(key)] == key {
			return record[len(key):], true
		}
	}
	return "", false
}

// What there is up to a character, which is left out
@(private)
record_next :: proc "contextless" (rest: ^string, end: u8 = ';') -> (record: string) {
	size := 0
	for size < len(rest) && rest[size] != end {
		size += 1
	}
	record = rest[:size]
	rest^ = rest[min(size + 1, len(rest)):]
	return
}

// -- Parts --

@(private)
Part_Kind :: enum u8 {
	Literal,
	Integer,
	Group,
	Decimal,
	Fraction,
	Minus_Sign,
	Plus_Sign,
	Approximately_Sign,
	Percent_Sign,
	Currency,
	Unit,
	Compact,
	Exponent_Separator,
	Exponent_Minus_Sign,
	Exponent_Integer,
	Nan,
	Infinity,
	Element, // of a list
	Weekday, // from here on of dates
	Era,
	Year,
	Month,
	Day,
	Day_Period,
	Hour,
	Minute,
	Second,
	Fractional_Second,
	Zone_Name,
}

@(private="file", rodata)
PART_NAMES := [Part_Kind]string {
	.Literal = "literal", .Integer = "integer", .Group = "group", .Decimal = "decimal", .Fraction = "fraction", .Minus_Sign = "minusSign",
	.Plus_Sign = "plusSign", .Approximately_Sign = "approximatelySign", .Percent_Sign = "percentSign", .Currency = "currency",
	.Unit = "unit", .Compact = "compact", .Exponent_Separator = "exponentSeparator", .Exponent_Minus_Sign = "exponentMinusSign",
	.Exponent_Integer = "exponentInteger", .Nan = "nan", .Infinity = "infinity",
	.Element = "element", .Weekday = "weekday", .Era = "era", .Year = "year", .Month = "month", .Day = "day", .Day_Period = "dayPeriod", .Hour = "hour",
	.Minute = "minute", .Second = "second", .Fractional_Second = "fractionalSecond", .Zone_Name = "timeZoneName",
}

// Where a part of a range comes from
@(private)
Part_Source :: enum u8 {
	None, // It is no range.
	Start,
	End,
	Shared,
}

// A text that is made of parts. What each is and where it ends is only noted if there is a list.
@(private)
Part_Text :: struct {
	using b: Builder,
	list:    ^Array,
	source:  Part_Source,
	unit:    Part_Unit,
}

// What a part of a number says how many of there are
@(private)
Part_Unit :: enum u8 {
	None,
	Second,
	Minute,
	Hour,
	Day,
	Week,
	Month,
	Quarter,
	Year,
	Millisecond,
	Microsecond,
	Nanosecond,
}

@(private, rodata)
PART_UNITS := [Part_Unit]string {
	.None = "", .Second = "second", .Minute = "minute", .Hour = "hour", .Day = "day", .Week = "week", .Month = "month",
	.Quarter = "quarter", .Year = "year", .Millisecond = "millisecond", .Microsecond = "microsecond", .Nanosecond = "nanosecond",
}

@(private)
parts_begin :: proc "contextless" (vm: ^VM, wants_parts: bool) -> (t: Part_Text, ok: bool) {
	if wants_parts {
		t.list = array_new(vm)
		(t.list != nil) or_return
	}
	t.b = builder(vm)
	return t, true
}

// All that was put since the last part is one.
@(private)
part_end :: proc "contextless" (t: ^Part_Text, kind: Part_Kind) -> bool {
	(!t.failed) or_return
	if t.list == nil {
		return true
	}
	array_push(t.vm, t.list, int_value(i32(kind) | i32(t.source) << 8 | i32(t.unit) << 16)) or_return
	return array_push(t.vm, t.list, count_value(t.count))
}

@(private)
part_add :: proc "contextless" (t: ^Part_Text, kind: Part_Kind, text: string) -> bool {
	put_text(t, text)
	return part_end(t, kind)
}

// The string, or an array with an object for each part
@(private)
parts_done :: proc "contextless" (t: ^Part_Text) -> (result: Value, ok: bool) {
	vm := t.vm
	text := builder_done(t) or_return
	if t.list == nil {
		return text, true
	}
	keep(vm, text)
	keys: [4]Value
	for name, i in ([4]string{"type", "value", "source", "unit"}) {
		keys[i] = keep(vm, key_of(vm, name) or_return)
	}
	all := array_new(vm)
	(all != nil) or_return
	mark := vm.temps_count
	from := 0
	for i := 0; i + 1 < int(t.list.count); i += 2 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		what, to := as_int(t.list.items[i]), int(as_number(t.list.items[i + 1]))
		o := plain_new(vm)
		(o != nil) or_return
		array_push(vm, all, object_value(o)) or_return
		name := string_static(vm, PART_NAMES[Part_Kind(what & 0xFF)])
		(name != nil) or_return
		(entry_add(vm, o, keys[0], string_value(name), PLAIN) != nil) or_return
		value := string_slice(vm, as_string(text), from, to)
		(value != nil) or_return
		(entry_add(vm, o, keys[1], string_value(value), PLAIN) != nil) or_return
		@(static, rodata)
		SOURCES := [Part_Source]string{.None = "", .Start = "startRange", .End = "endRange", .Shared = "shared"}
		if source := Part_Source(what >> 8 & 0xFF); source != .None {
			s := string_static(vm, SOURCES[source])
			(s != nil) or_return
			(entry_add(vm, o, keys[2], string_value(s), PLAIN) != nil) or_return
		}
		if unit := Part_Unit(what >> 16); unit != .None {
			s := string_static(vm, PART_UNITS[unit])
			(s != nil) or_return
			(entry_add(vm, o, keys[3], string_value(s), PLAIN) != nil) or_return
		}
		from = to
	}
	return object_value(all), true
}
