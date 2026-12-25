#+vet !unused-procedures
package js

import "lib:math"

// String and RegExp. The two know each other directly: there is no Symbol.match, Symbol.replace,
// Symbol.search or Symbol.split.
// https://262.ecma-international.org/11.0/#sec-string-objects
// https://262.ecma-international.org/11.0/#sec-regexp-regular-expression-objects

@(private="file", rodata)
STRING_METHODS := [?]Method {
	{"at", string_at, 1}, // 13th edition
	{"charAt", string_char_at, 1},
	{"charCodeAt", string_char_code_at, 1},
	{"codePointAt", string_code_point_at, 1},
	{"concat", string_concat, 1},
	{"isWellFormed", string_is_well_formed, 0}, // 15th edition
	{"toWellFormed", string_to_well_formed, 0}, // 15th
	{"endsWith", string_ends_with, 1},
	{"includes", string_includes, 1},
	{"indexOf", string_index_of, 1},
	{"lastIndexOf", string_last_index_of, 1},
	{"localeCompare", string_locale_compare, 1},
	{"match", string_match, 1},
	{"matchAll", string_match_all, 1},
	{"padEnd", string_pad_end, 1},
	{"padStart", string_pad_start, 1},
	{"repeat", string_repeat, 1},
	{"replace", string_replace, 2},
	{"replaceAll", string_replace_all, 2}, // 12th
	{"search", string_search, 1},
	{"slice", string_slice_native, 2},
	{"split", string_split, 2},
	{"startsWith", string_starts_with, 1},
	{"substr", string_substr, 2}, // https://262.ecma-international.org/11.0/#sec-string.prototype.substr
	{"substring", string_substring, 2},
	{"toLocaleLowerCase", string_lower, 0},
	{"toLocaleUpperCase", string_upper, 0},
	{"toLowerCase", string_lower, 0},
	{"toString", string_value_of, 0},
	{"toUpperCase", string_upper, 0},
	{"trim", string_trim, 0},
	{"trimEnd", string_trim_end, 0},
	{"trimStart", string_trim_start, 0},
	{"valueOf", string_value_of, 0},
}

@(private="file", rodata)
STRING_STATICS := [?]Method{{"fromCharCode", string_from_char_code, 1}, {"fromCodePoint", string_from_code_point, 1}, {"raw", string_raw, 1}}

// Those that put a string into a tag, and an argument into an attribute
// https://262.ecma-international.org/11.0/#sec-additional-properties-of-the-string.prototype-object
@(private="file", rodata)
TAG_METHODS := [?]Method {
	{"anchor", string_in_tag, 1}, {"big", string_in_tag, 0}, {"blink", string_in_tag, 0}, {"bold", string_in_tag, 0},
	{"fixed", string_in_tag, 0}, {"fontcolor", string_in_tag, 1}, {"fontsize", string_in_tag, 1}, {"italics", string_in_tag, 0},
	{"link", string_in_tag, 1}, {"small", string_in_tag, 0}, {"strike", string_in_tag, 0}, {"sub", string_in_tag, 0},
	{"sup", string_in_tag, 0},
}

@(private="file", rodata)
TAGS := [len(TAG_METHODS)][2]string {
	{"a", "name"}, {"big", ""}, {"blink", ""}, {"b", ""}, {"tt", ""}, {"font", "color"}, {"font", "size"}, {"i", ""}, {"a", "href"},
	{"small", ""}, {"strike", ""}, {"sub", ""}, {"sup", ""},
}

@(private="file", rodata)
REGEXP_METHODS := [?]Method{{"exec", regexp_exec, 1}, {"test", regexp_test, 1}, {"toString", regexp_to_string, 0}}

@(private)
string_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "String", string_make, 1, .String, STRING_METHODS[:], STRING_STATICS[:]) or_return
	for i in 0 ..< len(TAG_METHODS) {
		methods_add(vm, vm.protos[.String], TAG_METHODS[i:i + 1], i) or_return
	}
	method_share(vm, vm.protos[.String], "trimStart", vm.protos[.String], key_of(vm, "trimLeft") or_return) or_return
	method_share(vm, vm.protos[.String], "trimEnd", vm.protos[.String], key_of(vm, "trimRight") or_return) or_return
	itself := native_new(vm, vm.names[.Iterator], string_iterator, 0)
	(itself != nil) or_return
	(entry_add(vm, vm.protos[.String], vm.names[.Iterator], object_value(itself), HIDDEN) != nil) or_return

	class_add(vm, "RegExp", regexp_make, 2, .Regexp, REGEXP_METHODS[:]) or_return
	FLAGS := [Regexp_Flag]string {
		.Global = "global", .Ignore_Case = "ignoreCase", .Multiline = "multiline", .Dot_All = "dotAll", .Unicode = "unicode",
		.Sticky = "sticky",
	}
	proto := vm.protos[.Regexp]
	getter_add(vm, proto, "source", regexp_source) or_return
	getter_add(vm, proto, "flags", regexp_flags) or_return
	for name, flag in FLAGS {
		getter_add(vm, proto, name, regexp_flag, data = int(flag)) or_return

	}
	return true
}

// https://262.ecma-international.org/11.0/#sec-string-constructor-string-value
@(private="file")
string_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	v := vm.names[.Empty]
	if len(args) > 0 {
		if new_target == UNDEFINED && is_symbol(args[0]) {
			return symbol_text(vm, args[0])
		}
		s := to_string(vm, args[0]) or_return
		v = string_value(s)
	}
	if new_target == UNDEFINED {
		return v, true
	}
	return wrapper_new(vm, v, .String)
}

@(private="file")
string_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := unwrap(this)
	return v, is_string(v) || throw_type(vm, "String.prototype.valueOf requires that 'this' be a String")
}

@(private="file")
string_iterator :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	return iterator_new(vm, string_value(s), .Values)
}

@(private="file")
this_string :: proc "contextless" (vm: ^VM, this: Value) -> (s: ^String, ok: bool) {
	if is_string(this) {
		return as_string(this), true
	}
	if is_nullish(this) {
		return nil, throw_type(vm, "String.prototype method called on null or undefined")
	}
	return to_string(vm, this)
}

@(private="file")
string_from_char_code :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := builder(vm, max(len(args), 16))
	for a in args {
		code := to_int32(vm, a) or_return
		put_unit(&b, u16(u32(code) & 0xFFFF))
	}
	return builder_done(&b)
}

@(private="file")
string_from_code_point :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := builder(vm, max(len(args), 16))
	for a in args {
		f := to_number(vm, a) or_return
		if !(f >= 0 && f <= 0x10FFFF) || f64(int(f)) != f {
			return UNDEFINED, throw_range(vm, "Invalid code point")
		}
		put_rune(&b, rune(f))
	}
	return builder_done(&b)
}

// https://262.ecma-international.org/11.0/#sec-string.raw
@(private="file")
string_raw :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	template := to_object(vm, arg(args, 0)) or_return
	raw := get_name(vm, object_value(template), .Raw) or_return
	raw = object_value(to_object(vm, raw) or_return)
	length := length_of(vm, raw) or_return
	b := builder(vm)
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := get_index(vm, raw, i) or_return
		put_string(&b, to_string(vm, v) or_return)
		if i + 1 < length && i + 1 < len(args) {
			put_string(&b, to_string(vm, args[i + 1]) or_return)
		}
		(!b.failed) or_return
	}
	return builder_done(&b)
}

// https://262.ecma-international.org/11.0/#sec-createhtml
@(private="file")
string_in_tag :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	tag := TAGS[as_int(vm.callee.data[0])]
	s := this_string(vm, this) or_return
	b := builder(vm)
	put_unit(&b, '<')
	put_text(&b, tag[0])
	if tag[1] != "" {
		value := to_string(vm, arg(args, 0)) or_return
		put_unit(&b, ' ')
		put_text(&b, tag[1])
		put_text(&b, `="`)
		burn(vm, int(value.length) >> 4) or_return
		for i in 0 ..< int(value.length) {
			if unit := unit_at(value, i); unit == '"' {
				put_text(&b, "&quot;")
			} else {
				put_unit(&b, unit)
			}
		}
		put_unit(&b, '"')
	}
	put_unit(&b, '>')
	put_string(&b, s)
	put_text(&b, "</")
	put_text(&b, tag[0])
	put_unit(&b, '>')
	return builder_done(&b)
}

// Whether that is half a pair without the other half
@(private="file")
is_lone :: proc "contextless" (s: ^String, at: int) -> bool {
	c, units := rune_at(s, at)
	return units == 1 && c >= 0xD800 && c < 0xE000
}

@(private="file")
lone_find :: proc "contextless" (vm: ^VM, s: ^String) -> (at: int, ok: bool) {
	burn(vm, int(s.length) >> 4) or_return
	if .Wide not_in s.flags {
		return int(s.length), true
	}
	for at < int(s.length) && !is_lone(s, at) {
		_, units := rune_at(s, at)
		at += units
	}
	return at, true
}

// https://262.ecma-international.org/15.0/#sec-string.prototype.iswellformed
@(private="file")
string_is_well_formed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	at := lone_find(vm, s) or_return
	return bool_value(at == int(s.length)), true
}

// https://262.ecma-international.org/15.0/#sec-string.prototype.towellformed
@(private="file")
string_to_well_formed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	at := lone_find(vm, s) or_return
	if at == int(s.length) {
		return string_value(s), true
	}
	b := builder(vm, int(s.length) * 2)
	put_part(&b, s, 0, at)
	for at < int(s.length) {
		c, units := rune_at(s, at)
		put_rune(&b, 0xFFFD if is_lone(s, at) else c)
		at += units
	}
	return builder_done(&b)
}

// -- Parts --

@(private="file")
string_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	length := int(s.length)
	at := to_index(vm, arg(args, 0), -length - 1, length) or_return
	at += length if at < 0 else 0
	if at < 0 || at >= length {
		return UNDEFINED, true
	}
	unit := string_unit(vm, unit_at(s, at))
	return string_value(unit), unit != nil
}

@(private="file")
string_char_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	at := to_index(vm, arg(args, 0), -1, int(s.length)) or_return
	if at < 0 || at >= int(s.length) {
		return vm.names[.Empty], true
	}
	unit := string_unit(vm, unit_at(s, at))
	return string_value(unit), unit != nil
}

@(private="file")
string_char_code_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	at := to_index(vm, arg(args, 0), -1, int(s.length)) or_return
	if at < 0 || at >= int(s.length) {
		return number_value(0h7ff8000000000000), true
	}
	return int_value(i32(unit_at(s, at))), true
}

@(private="file")
string_code_point_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	at := to_index(vm, arg(args, 0), -1, int(s.length)) or_return
	if at < 0 || at >= int(s.length) {
		return UNDEFINED, true
	}
	c, _ := rune_at(s, at)
	return int_value(i32(c)), true
}

@(private="file")
string_slice_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	from := to_place(vm, arg(args, 0), int(s.length), 0) or_return
	to := to_place(vm, arg(args, 1), int(s.length), int(s.length)) or_return
	part := string_slice(vm, s, from, max(from, to))
	return string_value(part), part != nil
}

@(private="file")
string_substring :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	from := to_index(vm, arg(args, 0), 0, int(s.length)) or_return
	to := to_index(vm, arg(args, 1), 0, int(s.length), int(s.length)) or_return
	part := string_slice(vm, s, min(from, to), max(from, to))
	return string_value(part), part != nil
}

@(private="file")
string_substr :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	from := to_place(vm, arg(args, 0), int(s.length), 0) or_return
	count := to_index(vm, arg(args, 1), 0, int(s.length) - from, int(s.length)) or_return
	part := string_slice(vm, s, from, from + count)
	return string_value(part), part != nil
}

@(private="file")
string_concat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	for a in args {
		part := to_string(vm, a) or_return
		s = string_join(vm, s, part)
		(s != nil) or_return
	}
	return string_value(s), true
}

@(private="file")
string_repeat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	f := to_number(vm, arg(args, 0)) or_return
	if f <= -1 || f == math.INF {
		return UNDEFINED, throw_range(vm, "Invalid count value")
	}
	count := to_index(vm, number_value(f), 0, 1 << 53) or_return
	if s.length == 0 || count == 0 {
		return vm.names[.Empty], true
	}
	if count > STRING_MOST / int(s.length) {
		return UNDEFINED, throw_range(vm, "Invalid string length")
	}
	return fill_make(vm, s, count * int(s.length), nil, nil)
}

// `length` characters of a string that is repeated, with another in front or behind
@(private="file")
fill_make :: proc "contextless" (vm: ^VM, s: ^String, length: int, before, after: ^String) -> (result: Value, ok: bool) {
	burn(vm, length >> 5) or_return
	is_wide := .Wide in s.flags || before != nil && .Wide in before.flags || after != nil && .Wide in after.flags
	whole := length + (int(before.length) if before != nil else 0) + (int(after.length) if after != nil else 0)
	made := string_reserve(vm, whole, is_wide)
	(made != nil) or_return
	at := 0
	if before != nil {
		units_copy(made.data, is_wide, 0, before)
		at = int(before.length)
	}
	for left := length; left > 0; {
		part := s^
		part.length = u32(min(left, int(s.length)))
		units_copy(made.data, is_wide, at, &part)
		at += int(part.length)
		left -= int(part.length)
	}
	if after != nil {
		units_copy(made.data, is_wide, at, after)
	}
	return string_value(made), true
}

@(private="file")
pad :: proc "contextless" (vm: ^VM, this: Value, args: []Value, in_front: bool) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	length := to_index(vm, arg(args, 0), 0, 1 << 53) or_return
	filler := vm.characters[' ']
	if arg(args, 1) != UNDEFINED {
		filler = to_string(vm, args[1]) or_return
	}
	if length <= int(s.length) || filler.length == 0 {
		return string_value(s), true
	}
	if length > STRING_MOST {
		return UNDEFINED, throw_range(vm, "Invalid string length")
	}
	return fill_make(vm, filler, length - int(s.length), nil if in_front else s, s if in_front else nil)
}

@(private="file")
string_pad_start :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return pad(vm, this, args, true)
}

@(private="file")
string_pad_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return pad(vm, this, args, false)
}

@(private="file")
trim :: proc "contextless" (vm: ^VM, this: Value, start, end: bool) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	from, to := trimmed(vm, s)
	part := string_slice(vm, s, from if start else 0, to if end else int(s.length))
	return string_value(part), part != nil
}

@(private="file")
string_trim :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return trim(vm, this, true, true)
}

@(private="file")
string_trim_start :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return trim(vm, this, true, false)
}

@(private="file")
string_trim_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return trim(vm, this, false, true)
}

// Of the characters that become several, only the German one is done.
// https://262.ecma-international.org/11.0/#sec-string.prototype.tolowercase
// https://262.ecma-international.org/11.0/#sec-string.prototype.touppercase
@(private="file")
case_change :: proc "contextless" (vm: ^VM, this: Value, upper: bool) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	length := int(s.length)
	burn(vm, length >> 3) or_return
	first := 0 // that changes
	for first < length {
		c := rune(unit_at(s, first))
		if c >= 0x80 || (upper_of(c) if upper else lower_of(c)) != c {
			break
		}
		first += 1
	}
	if first == length {
		return string_value(s), true
	}
	if .Wide not_in s.flags {
		made := string_reserve(vm, length, false)
		(made != nil) or_return
		for i in 0 ..< length {
			c := rune(narrow(s)[i])
			narrow(made)[i] = u8(upper_of(c) if upper else lower_of(c))
		}
		return string_value(made), true
	}
	b := builder(vm, length * 2)
	for at := 0; at < length; {
		c, units := rune_at(s, at)
		if upper && c == 0xDF {
			put_text(&b, "SS")
		} else if !upper && c == 0x130 {
			put_unit(&b, 'i') // SpecialCasing.txt: the dot becomes a character of its own
			put_unit(&b, 0x307)
		} else if !upper && c == 0x3A3 && at > 0 && is_letter(s, at - 1) && !(at + 1 < length && is_letter(s, at + 1)) {
			put_unit(&b, 0x3C2) // the sigma at the end of a word: SpecialCasing.txt, Final_Sigma
		} else {
			put_rune(&b, upper_of(c) if upper else lower_of(c))
		}
		at += units
	}
	return builder_done(&b)
}

@(private="file")
is_letter :: proc "contextless" (s: ^String, at: int) -> bool {
	c := rune(unit_at(s, at))
	return upper_of(c) != c || lower_of(c) != c
}

@(private="file")
string_lower :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return case_change(vm, this, false)
}

@(private="file")
string_upper :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return case_change(vm, this, true)
}

// The specification leaves the order to us: letters first without regard to case, then small ones before large ones.
// https://262.ecma-international.org/11.0/#sec-string.prototype.localecompare
@(private="file")
string_locale_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	a := this_string(vm, this) or_return
	b := to_string(vm, arg(args, 0)) or_return
	burn(vm, int(min(a.length, b.length)) >> 4) or_return
	for i in 0 ..< int(min(a.length, b.length)) {
		x, y := lower_of(rune(unit_at(a, i))), lower_of(rune(unit_at(b, i)))
		if x != y {
			return int_value(-1 if x < y else 1), true
		}
	}
	if a.length != b.length {
		return int_value(-1 if a.length < b.length else 1), true
	}
	return int_value(i32(-string_compare(vm, a, b))), true
}

// -- Looking for something --

// These methods do not take a regular expression, as in step 4.
// https://262.ecma-international.org/11.0/#sec-string.prototype.includes
@(private="file")
part_string :: proc "contextless" (vm: ^VM, v: Value) -> (s: ^String, ok: bool) {
	if is_regexp(v) {
		return nil, throw_type(vm, "First argument must not be a regular expression")
	}
	return to_string(vm, v)
}

@(private="file")
string_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	part := to_string(vm, arg(args, 0)) or_return
	from := to_index(vm, arg(args, 1), 0, int(s.length)) or_return
	at := string_find(vm, s, part, from) or_return
	return count_value(at), true
}

@(private="file")
string_last_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	part := to_string(vm, arg(args, 0)) or_return
	f := to_number(vm, arg(args, 1)) or_return
	last := int(s.length) - int(part.length)
	if f == f { // without one it is the end
		last = min(last, int(clamp(f, 0, f64(s.length))))
	}
	for at := last; at >= 0; at -= 1 {
		if units_equal(vm, s, at, part) {
			return count_value(at), true
		}
		burn(vm, 1) or_return
	}
	return int_value(-1), true
}

@(private="file")
string_includes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	part := part_string(vm, arg(args, 0)) or_return
	from := to_index(vm, arg(args, 1), 0, int(s.length)) or_return
	at := string_find(vm, s, part, from) or_return
	return bool_value(at >= 0), true
}

@(private="file")
string_starts_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	part := part_string(vm, arg(args, 0)) or_return
	from := to_index(vm, arg(args, 1), 0, int(s.length)) or_return
	return bool_value(from + int(part.length) <= int(s.length) && units_equal(vm, s, from, part)), true
}

@(private="file")
string_ends_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	part := part_string(vm, arg(args, 0)) or_return
	from := to_index(vm, arg(args, 1), 0, int(s.length), int(s.length)) or_return
	from -= int(part.length)
	return bool_value(from >= 0 && units_equal(vm, s, from, part)), true
}

// -- RegExp --

@(private="file")
is_regexp :: proc "contextless" (v: Value) -> bool {
	return is_object(v) && as_object(v).kind == .Regexp
}

// https://262.ecma-international.org/11.0/#sec-regexp-pattern-flags
@(private="file")
regexp_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	from, flags := arg(args, 0), arg(args, 1)
	if new_target == UNDEFINED && is_regexp(from) && flags == UNDEFINED {
		return from, true
	}
	proto := proto_for(vm, new_target, .Regexp) or_return
	source := as_string(vm.names[.Empty])
	if is_regexp(from) {
		source = as_string((^Regexp)(as_object(from)).source)
		if flags == UNDEFINED {
			flags = regexp_flags(vm, from, nil) or_return
		}
	} else if from != UNDEFINED {
		source = to_string(vm, from) or_return
	}
	how := as_string(vm.names[.Empty])
	if flags != UNDEFINED {
		how = to_string(vm, flags) or_return
	}
	r := regexp_new(vm, source, how, proto) or_return
	return object_value(r), true
}

@(private="file")
this_regexp :: proc "contextless" (vm: ^VM, this: Value) -> (r: ^Regexp, ok: bool) {
	if !is_regexp(this) {
		return nil, throw_type(vm, "Receiver is not a RegExp")
	}
	return (^Regexp)(as_object(this)), true
}

@(private="file")
regexp_flag :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if this == object_value(vm.protos[.Regexp]) {
		return UNDEFINED, true
	}
	r := this_regexp(vm, this) or_return
	return bool_value(Regexp_Flag(as_int(vm.callee.data[0])) in r.how), true
}

@(private="file")
regexp_flags :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if this == object_value(vm.protos[.Regexp]) {
		return vm.names[.Empty], true
	}
	r := this_regexp(vm, this) or_return
	b := builder(vm, 16)
	for letter, flag in REGEXP_LETTERS {
		if flag in r.how {
			put_unit(&b, u16(letter))
		}
	}
	return builder_done(&b)
}

// As it can stand between two slashes
// https://262.ecma-international.org/11.0/#sec-escaperegexppattern
@(private="file")
regexp_source :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := builder(vm)
	if this == object_value(vm.protos[.Regexp]) {
		put_text(&b, "(?:)")
		return builder_done(&b)
	}
	r := this_regexp(vm, this) or_return
	s := as_string(r.source)
	if s.length == 0 {
		put_text(&b, "(?:)")
	}
	in_class := false
	for i := 0; i < int(s.length); i += 1 {
		c := unit_at(s, i)
		switch c {
		case '\\':
			put_unit(&b, c)
			i += 1
			if i < int(s.length) {
				put_unit(&b, unit_at(s, i))
			}
			continue
		case '[': in_class = true
		case ']': in_class = false
		case '/':
			if !in_class {
				put_unit(&b, '\\')
			}
		case '\n':
			put_text(&b, "\\n")
			continue
		case '\r':
			put_text(&b, "\\r")
			continue
		}
		put_unit(&b, c)
	}
	return builder_done(&b)
}

@(private="file")
regexp_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	source := regexp_source(vm, this, nil) or_return
	flags := vm.names[.Empty]
	if this != object_value(vm.protos[.Regexp]) {
		flags = regexp_flags(vm, this, nil) or_return
	}
	b := builder(vm)
	put_unit(&b, '/')
	put_string(&b, as_string(source))
	put_unit(&b, '/')
	put_string(&b, as_string(flags))
	return builder_done(&b)
}

@(private="file")
last_index_set :: proc "contextless" (vm: ^VM, r: ^Regexp, index: int) -> bool {
	return set_name(vm, object_value(r), .Last_Index, count_value(index))
}

// One match, from where `lastIndex` says if there is a flag for it
// https://262.ecma-international.org/11.0/#sec-regexpbuiltinexec
@(private="file")
regexp_run :: proc "contextless" (vm: ^VM, r: ^Regexp, s: ^String) -> (ends: [^]i32, found: bool, ok: bool) {
	last := get_name(vm, object_value(r), .Last_Index) or_return
	start := to_index(vm, last, 0, 1 << 53 - 1) or_return
	uses_last := r.how & {.Global, .Sticky} != {}
	if !uses_last {
		start = 0
	}
	if start <= int(s.length) {
		ends, found = regexp_match(vm, r, s, start, .Sticky in r.how) or_return
	}
	if !uses_last {
		return ends, found, true
	}
	end := int(ends[1]) if found else 0
	last_index_set(vm, r, end) or_return
	return ends, found, true
}

@(private="file")
capture_value :: proc "contextless" (vm: ^VM, s: ^String, ends: [^]i32, group: int) -> (v: Value, ok: bool) {
	from, to := int(ends[group * 2]), int(ends[group * 2 + 1])
	if from < 0 || to < 0 {
		return UNDEFINED, true
	}
	part := string_slice(vm, s, from, to)
	return string_value(part), part != nil
}

// From step 16 on:
// https://262.ecma-international.org/11.0/#sec-regexpbuiltinexec
@(private="file")
match_array :: proc "contextless" (vm: ^VM, r: ^Regexp, s: ^String, ends: [^]i32) -> (result: Value, ok: bool) {
	a := array_new(vm, int(r.groups))
	(a != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< int(r.groups) {
		v := capture_value(vm, s, ends, i) or_return
		array_push(vm, a, v) or_return
		vm.temps_count = mark
	}
	groups := UNDEFINED
	if r.names != nil {
		o := groups_object(vm, r, a.items[:a.count]) or_return
		groups = object_value(o)
	}
	(entry_add(vm, a, vm.names[.Index], count_value(int(ends[0])), PLAIN) != nil) or_return
	(entry_add(vm, a, vm.names[.Input], string_value(s), PLAIN) != nil) or_return
	(entry_add(vm, a, vm.names[.Groups], groups, PLAIN) != nil) or_return
	return object_value(a), true
}

@(private="file")
groups_object :: proc "contextless" (vm: ^VM, r: ^Regexp, captures: []Value) -> (o: ^Object, ok: bool) {
	o = object_new(vm, Object, .Object, nil)
	(o != nil) or_return
	for name, i in r.names.items[:r.names.count] {
		if name != HOLE {
			(entry_add(vm, o, name, captures[i], PLAIN) != nil) or_return
		}
	}
	return o, true
}

@(private="file")
regexp_exec :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_regexp(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	ends, found := regexp_run(vm, r, s) or_return
	if !found {
		return NULL, true
	}
	return match_array(vm, r, s, ends)
}

@(private="file")
regexp_test :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_regexp(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	_, found := regexp_run(vm, r, s) or_return
	return bool_value(found), true
}

// What `match`, `matchAll` and `search` were given, as a regular expression
@(private="file")
regexp_from :: proc "contextless" (vm: ^VM, v: Value, flags: string) -> (r: ^Regexp, ok: bool) {
	if is_regexp(v) {
		return (^Regexp)(as_object(v)), true
	}
	source := as_string(vm.names[.Empty])
	if v != UNDEFINED {
		source = to_string(vm, v) or_return
	}
	how := string_new(vm, flags)
	(how != nil) or_return
	return regexp_new(vm, source, how, vm.protos[.Regexp])
}

// Where the search after a match goes on: behind it, or a character further if it was empty
// https://262.ecma-international.org/11.0/#sec-advancestringindex
@(private="file")
next_start :: proc "contextless" (r: ^Regexp, s: ^String, from, to: int) -> int {
	if from != to {
		return to
	}
	if .Unicode in r.how && to < int(s.length) {
		_, units := rune_at(s, to)
		return to + units
	}
	return to + 1
}

@(private="file")
string_match :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	r := regexp_from(vm, arg(args, 0), "") or_return
	if .Global not_in r.how {
		return regexp_exec(vm, object_value(r), {string_value(s)})
	}
	last_index_set(vm, r, 0) or_return
	a := array_new(vm)
	(a != nil) or_return
	mark := vm.temps_count
	for start := 0; start <= int(s.length); {
		vm.temps_count = mark
		ends, found := regexp_match(vm, r, s, start, .Sticky in r.how) or_return
		if !found {
			break
		}
		start = next_start(r, s, int(ends[0]), int(ends[1]))
		v := capture_value(vm, s, ends, 0) or_return
		array_push(vm, a, v) or_return
	}
	return object_value(a) if a.count > 0 else NULL, true
}

// All matches are looked for at once, and not when the iterator comes to them.
// https://262.ecma-international.org/11.0/#sec-string.prototype.matchall
@(private="file")
string_match_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	r := regexp_from(vm, arg(args, 0), "g") or_return
	if .Global not_in r.how {
		return UNDEFINED, throw_type(vm, "String.prototype.matchAll called with a non-global RegExp argument")
	}
	last := get_name(vm, object_value(r), .Last_Index) or_return
	start := to_index(vm, last, 0, 1 << 53 - 1) or_return
	a := array_new(vm)
	(a != nil) or_return
	mark := vm.temps_count
	for start <= int(s.length) {
		vm.temps_count = mark
		ends, found := regexp_match(vm, r, s, start, .Sticky in r.how) or_return
		if !found {
			break
		}
		start = next_start(r, s, int(ends[0]), int(ends[1]))
		v := match_array(vm, r, s, ends) or_return
		array_push(vm, a, v) or_return
	}
	return iterator_new(vm, object_value(a), .Values)
}

@(private="file")
string_search :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	r := regexp_from(vm, arg(args, 0), "") or_return
	ends, found := regexp_match(vm, r, s, 0, .Sticky in r.how) or_return
	return int_value(ends[0] if found else -1), true
}

// What $1, $& and the like stand for in the text that replaces a match
// https://262.ecma-international.org/11.0/#sec-getsubstitution
@(private="file")
substitution_put :: proc "contextless" (vm: ^VM, b: ^Builder, with, s: ^String, at: int, captures: []Value, groups: Value) -> bool {
	length := int(with.length)
	matched := as_string(captures[0])
	from := 0
	for i := 0; i < length; {
		if unit_at(with, i) != '$' || i + 1 >= length {
			i += 1
			continue
		}
		put_part(b, with, from, i)
		from = i
		size := 2
		switch c := unit_at(with, i + 1); c {
		case '$':  put_unit(b, '$')
		case '&':  put_string(b, matched)
		case '`':  put_part(b, s, 0, at)
		case '\'': put_part(b, s, at + int(matched.length), int(s.length))
		case '0' ..= '9':
			group := int(c - '0')
			if i + 2 < length {
				if d := unit_at(with, i + 2); d >= '0' && d <= '9' && group * 10 + int(d - '0') < len(captures) && group * 10 + int(d - '0') > 0 {
					group = group * 10 + int(d - '0')
					size = 3
				}
			}
			if group == 0 || group >= len(captures) {
				i += 1
				continue
			}
			if is_string(captures[group]) {
				put_string(b, as_string(captures[group]))
			}
		case '<':
			end := i + 2
			for end < length && unit_at(with, end) != '>' {
				end += 1
			}
			if groups == UNDEFINED || end == length {
				i += 1
				continue
			}
			name := string_slice(vm, with, i + 2, end)
			(name != nil) or_return
			key := key_from_string(vm, name) or_return
			v := get(vm, groups, key) or_return
			if v != UNDEFINED {
				text := to_string(vm, v) or_return
				put_string(b, text)
			}
			size = end + 1 - i
		case:
			i += 1
			continue
		}
		i += size
		from = i
	}
	put_part(b, with, from, length)
	return true
}

// One replacement: the function is called, or the text put there. `captures` begins with the match.
@(private="file")
replacement_put :: proc "contextless" (vm: ^VM, b: ^Builder, with: Value, s: ^String, at: int, captures: ^Array, groups: Value) -> bool {
	if is_string(with) {
		return substitution_put(vm, b, as_string(with), s, at, captures.items[:captures.count], groups)
	}
	array_push(vm, captures, count_value(at)) or_return
	array_push(vm, captures, string_value(s)) or_return
	if groups != UNDEFINED {
		array_push(vm, captures, groups) or_return
	}
	v := call(vm, with, UNDEFINED, ..captures.items[:captures.count]) or_return
	text := to_string(vm, v) or_return
	put_string(b, text)
	return true
}

// https://262.ecma-international.org/11.0/#sec-string.prototype.replace
// https://262.ecma-international.org/11.0/#sec-regexp.prototype-@@replace
@(private="file")
replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value, all: bool) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	what, with := arg(args, 0), arg(args, 1)
	if !is_regexp(what) {
		part := to_string(vm, what) or_return
		if !is_callable(with) {
			text := to_string(vm, with) or_return
			with = string_value(text)
		}
		b := builder(vm, max(int(s.length), 16))
		from := 0
		mark := vm.temps_count
		for at := string_find(vm, s, part, 0) or_return; at >= 0; {
			vm.temps_count = mark
			burn(vm, 1) or_return
			put_part(&b, s, from, at)
			captures := array_of(vm, string_value(part))
			(captures != nil) or_return
			replacement_put(vm, &b, with, s, at, captures, UNDEFINED) or_return
			from = at + int(part.length)
			if !all {
				break
			}
			next := max(from, at + 1)
			at = string_find(vm, s, part, next) or_return if next <= int(s.length) else -1
		}
		put_part(&b, s, from, int(s.length))
		return builder_done(&b)
	}
	r := (^Regexp)(as_object(what))
	if all && .Global not_in r.how {
		return UNDEFINED, throw_type(vm, "replaceAll must be called with a global RegExp")
	}
	if !is_callable(with) {
		text := to_string(vm, with) or_return
		with = string_value(text)
	}
	is_global := .Global in r.how
	if is_global {
		last_index_set(vm, r, 0) or_return
	}
	b := builder(vm, max(int(s.length), 16))
	from := 0
	mark := vm.temps_count
	for start := 0; start <= int(s.length); {
		vm.temps_count = mark
		ends: [^]i32
		found: bool
		if is_global {
			ends, found = regexp_match(vm, r, s, start, .Sticky in r.how) or_return
		} else {
			ends, found = regexp_run(vm, r, s) or_return
		}
		if !found {
			break
		}
		at, end := int(ends[0]), int(ends[1])
		start = next_start(r, s, at, end)
		captures := array_new(vm, int(r.groups) + 3)
		(captures != nil) or_return
		for i in 0 ..< int(r.groups) {
			v := capture_value(vm, s, ends, i) or_return
			array_push(vm, captures, v) or_return
		}
		groups := UNDEFINED
		if r.names != nil {
			o := groups_object(vm, r, captures.items[:captures.count]) or_return
			groups = object_value(o)
		}
		put_part(&b, s, from, at)
		replacement_put(vm, &b, with, s, at, captures, groups) or_return
		from = end
		if !is_global {
			break
		}
	}
	put_part(&b, s, from, int(s.length))
	return builder_done(&b)
}

@(private="file")
string_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return replace(vm, this, args, false)
}

@(private="file")
string_replace_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return replace(vm, this, args, true)
}

// https://262.ecma-international.org/11.0/#sec-string.prototype.split
// https://262.ecma-international.org/11.0/#sec-regexp.prototype-@@split
@(private="file")
string_split :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	by := arg(args, 0)
	a := array_new(vm)
	(a != nil) or_return
	limit := u32(max(u32))
	if arg(args, 1) != UNDEFINED {
		number := to_int32(vm, args[1]) or_return
		limit = u32(number)
	}
	separator: ^String
	if by != UNDEFINED && !is_regexp(by) {
		separator = to_string(vm, by) or_return
	}
	if limit == 0 {
		return object_value(a), true
	}
	if by == UNDEFINED {
		return object_value(a), array_push(vm, a, string_value(s))
	}
	length := int(s.length)
	mark := vm.temps_count
	from := 0
	if separator != nil {
		if separator.length == 0 {
			for i in 0 ..< length {
				vm.temps_count = mark
				unit := string_unit(vm, unit_at(s, i))
				(unit != nil) or_return
				array_push(vm, a, string_value(unit)) or_return
				if a.count == limit {
					break
				}
			}
			return object_value(a), burn(vm, length >> 2)
		}
		for {
			vm.temps_count = mark
			burn(vm, 1) or_return
			at := string_find(vm, s, separator, from) or_return if from <= length else -1
			part := string_slice(vm, s, from, at if at >= 0 else length)
			(part != nil) or_return
			array_push(vm, a, string_value(part)) or_return
			if at < 0 || a.count == limit {
				return object_value(a), true
			}
			from = at + int(separator.length)
		}
	}
	r := (^Regexp)(as_object(by))
	if length == 0 {
		_, found := regexp_match(vm, r, s, 0, true) or_return
		return object_value(a), found || array_push(vm, a, string_value(s))
	}
	for start := 0; start < length; {
		vm.temps_count = mark
		ends, found := regexp_match(vm, r, s, start, false) or_return
		if !found || int(ends[0]) >= length {
			break
		}
		at, end := int(ends[0]), int(ends[1])
		if end == from { // an empty match where the last part ended separates nothing
			start = next_start(r, s, start, start)
			continue
		}
		part := string_slice(vm, s, from, at)
		(part != nil) or_return
		array_push(vm, a, string_value(part)) or_return
		if a.count == limit {
			return object_value(a), true
		}
		for i in 1 ..< int(r.groups) {
			v := capture_value(vm, s, ends, i) or_return
			array_push(vm, a, v) or_return
			if a.count == limit {
				return object_value(a), true
			}
		}
		from = end
		start = end if end > at else next_start(r, s, end, end)
	}
	rest := string_slice(vm, s, from, length)
	(rest != nil) or_return
	return object_value(a), array_push(vm, a, string_value(rest))
}
