#+vet !unused-procedures
package js

import "lib:math"
import "lib:unicode"

// String and RegExp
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
	{"normalize", string_normalize, 0},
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
REGEXP_METHODS := [?]Method {
	{"exec", regexp_exec, 1}, {"test", regexp_test, 1}, {"toString", regexp_to_string, 0}, {"compile", regexp_compile, 2},
}

@(private="file", rodata)
PATTERN_METHODS := [?]Method {
	{"", regexp_match_native, 1}, {"", regexp_match_all, 1}, {"", regexp_replace, 2}, {"", regexp_search, 1}, {"", regexp_split, 2},
}

// `flags`, and then one for each Regexp_Flag
@(private="file", rodata)
REGEXP_ROWS := [?]Accessor_Row {
	{"flags", regexp_flags, nil, 0}, {"hasIndices", regexp_flag, nil, 0}, {"global", regexp_flag, nil, 1},
	{"ignoreCase", regexp_flag, nil, 2}, {"multiline", regexp_flag, nil, 3}, {"dotAll", regexp_flag, nil, 4},
	{"unicode", regexp_flag, nil, 5}, {"unicodeSets", regexp_flag, nil, 6}, {"sticky", regexp_flag, nil, 7},
	{"source", regexp_source, nil, 0},
}

// What was matched last. Each number is a group, or one of Last_Part.
@(private="file", rodata)
REGEXP_STATIC_ROWS := [?]Accessor_Row {
	{"$1", regexp_last, nil, 1}, {"$2", regexp_last, nil, 2}, {"$3", regexp_last, nil, 3}, {"$4", regexp_last, nil, 4},
	{"$5", regexp_last, nil, 5}, {"$6", regexp_last, nil, 6}, {"$7", regexp_last, nil, 7}, {"$8", regexp_last, nil, 8},
	{"$9", regexp_last, nil, 9}, {"input", regexp_last, regexp_last_set, i32(Last_Part.Input)},
	{"$_", regexp_last, regexp_last_set, i32(Last_Part.Input)}, {"lastMatch", regexp_last, nil, 0}, {"$&", regexp_last, nil, 0},
	{"lastParen", regexp_last, nil, i32(Last_Part.Group)}, {"$+", regexp_last, nil, i32(Last_Part.Group)},
	{"leftContext", regexp_last, nil, i32(Last_Part.Left)}, {"$`", regexp_last, nil, i32(Last_Part.Left)},
	{"rightContext", regexp_last, nil, i32(Last_Part.Right)}, {"$'", regexp_last, nil, i32(Last_Part.Right)},
}

@(private="file")
Last_Part :: enum i32 {
	Group = 10,
	Left,
	Right,
	Input,
}

// Where those that `is_plain` asks for are in the table of RegExp.prototype
@(private="file")
EXEC_AT  :: 1 // behind the constructor
@(private="file")
FLAGS_AT :: EXEC_AT + len(REGEXP_METHODS)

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

	class := class_add(vm, "RegExp", regexp_make, 2, .Regexp, REGEXP_METHODS[:], REGEXP_STATICS[:]) or_return
	vm.names[.Regexp_Class] = object_value(class)
	species_add(vm, class) or_return
	proto := vm.protos[.Regexp]
	for &row in REGEXP_ROWS {
		key := key_of(vm, row.name) or_return
		(entry_add(vm, proto, key, Value(uintptr(&row)), {.Configurable, .Accessor, .Lazy, .Row}) != nil) or_return
	}
	for &row in REGEXP_STATIC_ROWS {
		key := key_of(vm, row.name) or_return
		(entry_add(vm, class, key, Value(uintptr(&row)), {.Configurable, .Accessor, .Lazy, .Row}) != nil) or_return
	}
	for &m, i in PATTERN_METHODS {
		(entry_add(vm, proto, vm.names[Name(int(Name.Match) + i)], Value(uintptr(&m)), HIDDEN + {.Accessor, .Lazy}) != nil) or_return
	}
	_, untouched := is_plain(vm, object_value(regexp_new(vm, as_string(vm.names[.Empty]), as_string(vm.names[.Empty]), proto) or_return))
	return untouched // or the places above are wrong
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
		if c >= 0x80 || (unicode.upper_of(c) if upper else unicode.lower_of(c)) != c {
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
			narrow(made)[i] = u8(unicode.upper_of(c) if upper else unicode.lower_of(c))
		}
		return string_value(made), true
	}
	b := builder(vm, length * 2)
	for at := 0; at < length; {
		c, units := rune_at(s, at)
		if !upper && c == 0x3A3 && (is_final_sigma(vm, s, at) or_return) {
			put_unit(&b, 0x3C2) // SpecialCasing.txt, Final_Sigma
		} else {
			put_case(&b, c, upper)
		}
		at += units
	}
	return builder_done(&b)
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
	a = as_string(text_normalize(vm, a, true, false) or_return) // What is the same to a reader is equal.
	b = as_string(text_normalize(vm, b, true, false) or_return)
	burn(vm, int(min(a.length, b.length)) >> 4) or_return
	for i in 0 ..< int(min(a.length, b.length)) {
		x, y := unicode.lower_of(rune(unit_at(a, i))), unicode.lower_of(rune(unit_at(b, i)))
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

// https://262.ecma-international.org/16.0/#sec-isregexp
@(private="file")
is_pattern :: proc "contextless" (vm: ^VM, v: Value) -> (is: bool, ok: bool) {
	if !is_object(v) {
		return false, true
	}
	matcher := get_name(vm, v, .Match) or_return
	return to_boolean(matcher) if matcher != UNDEFINED else is_regexp(v), true
}

// These methods do not take a regular expression, as in step 4.
// https://262.ecma-international.org/11.0/#sec-string.prototype.includes
@(private="file")
part_string :: proc "contextless" (vm: ^VM, v: Value) -> (s: ^String, ok: bool) {
	if is_pattern(vm, v) or_return {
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

/*
Whether nothing of a script can be found by the steps that RegExp.prototype has for its strings: no `exec` of its own, no
other flags, none of the getters replaced. Then the work is done at one go, without all the calls that a script could tell
from this. What is asked for here has not run anything of a script.
*/
@(private="file")
is_plain :: proc "contextless" (vm: ^VM, v: Value) -> (r: ^Regexp, plain: bool) {
	proto := vm.protos[.Regexp]
	if !is_regexp(v) || as_object(v).proto != proto || as_object(v).table.count != 1 || proto.table.count <= FLAGS_AT + len(Regexp_Flag) {
		return
	}
	exec := &proto.table.entries[EXEC_AT]
	if exec.key != vm.names[.Exec] || (.Lazy not_in exec.flags && !is_native(exec.value, regexp_exec)) {
		return
	}
	for &entry, i in proto.table.entries[FLAGS_AT:][:len(Regexp_Flag) + 1] {
		if .Row in entry.flags {
			if uintptr(entry.value) == uintptr(&REGEXP_ROWS[i]) {
				continue // Nobody has asked for it yet.
			}
			return
		}
		if entry.key == HOLE || entry.flags & {.Accessor, .Lazy} != {.Accessor} { // deleted, or others moved here
			return
		}
		getter := (^Accessor)(as_pointer(entry.value)).get
		if !is_native(getter, regexp_flags if i == 0 else regexp_flag) {
			return
		}
		// Its own name says which one it is.
		f := (^Function)(as_object(getter))
		if f.name != entry.key || (i > 0 && f.data[0] != int_value(i32(i - 1))) {
			return
		}
	}
	return (^Regexp)(as_object(v)), true
}

@(private="file")
is_native :: proc "contextless" (v: Value, native: Native_Proc) -> bool {
	return is_object(v) && as_object(v).kind == .Function && (^Function)(as_object(v)).native == native
}

// https://262.ecma-international.org/16.0/#sec-regexp-pattern-flags
@(private="file")
regexp_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target, callee := vm.new_target, object_value(vm.callee)
	from, flags := arg(args, 0), arg(args, 1)
	is_one := is_pattern(vm, from) or_return
	if new_target == UNDEFINED {
		if is_one && flags == UNDEFINED {
			class := get_name(vm, from, .Constructor) or_return
			if class == callee {
				return from, true
			}
		}
		new_target = callee
	}
	if is_regexp(from) {
		r := (^Regexp)(as_object(from))
		if flags == UNDEFINED {
			flags = flags_value(vm, r.how) or_return
		}
		from = keep(vm, r.source)
	} else if is_one {
		object := from
		from = get_name(vm, object, .Source) or_return
		if flags == UNDEFINED {
			flags = get_name(vm, object, .Flags) or_return
		}
	}
	proto := proto_for(vm, new_target, .Regexp) or_return
	r := regexp_create(vm, from, flags, proto) or_return
	return object_value(r), true
}

// https://262.ecma-international.org/16.0/#sec-regexpinitialize
@(private="file")
regexp_create :: proc "contextless" (vm: ^VM, source, flags: Value, proto: ^Object) -> (r: ^Regexp, ok: bool) {
	texts := [2]Value{source, flags}
	for &v in texts {
		if v == UNDEFINED {
			v = vm.names[.Empty]
			continue
		}
		s := to_string(vm, v) or_return
		v = string_value(s)
	}
	return regexp_new(vm, as_string(texts[0]), as_string(texts[1]), proto)
}

// Turns an expression into another one. What works with the old one goes on with its program.
// https://262.ecma-international.org/16.0/#sec-regexp.prototype.compile
@(private="file")
regexp_compile :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_regexp(vm, this) or_return
	from, flags := arg(args, 0), arg(args, 1)
	if is_regexp(from) {
		if flags != UNDEFINED {
			return UNDEFINED, throw_type(vm, "Flags are not allowed with a RegExp")
		}
		other := (^Regexp)(as_object(from))
		flags = flags_value(vm, other.how) or_return
		from = keep(vm, other.source)
	}
	made := regexp_create(vm, from, flags, r.proto) or_return
	r.source, r.how, r.program, r.length = made.source, made.how, made.program, made.length
	r.groups, r.registers, r.names = made.groups, made.registers, made.names
	return this, last_index_set(vm, this, 0)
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

/*
No edition has these, but all browsers do, and libraries read RegExp.$1 after a test. A subclass has none of its own. Unlike
as proposed, a match of one of its patterns counts as well, as in browsers.
https://github.com/tc39/proposal-regexp-legacy-features#additional-properties-of-the-regexp-constructor
*/
@(private="file")
regexp_last :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if this != vm.names[.Regexp_Class] {
		return UNDEFINED, throw_type(vm, "This property is only there for RegExp itself")
	}
	part := as_int(vm.callee.data[0])
	last := &vm.last_match
	if part == i32(Last_Part.Input) && last.input != nil {
		return string_value(last.input), true
	}
	if last.text == nil || part < i32(Last_Part.Group) && u32(part) >= last.groups || part == i32(Last_Part.Group) && last.groups < 2 {
		return vm.names[.Empty], true
	}
	from, to := last.ends[0][0], last.ends[0][1]
	switch part {
	case 0 ..= i32(Last_Part.Group): from, to = last.ends[part][0], last.ends[part][1]
	case i32(Last_Part.Left):        from, to = 0, from
	case i32(Last_Part.Right):       from, to = to, i32(last.text.length)
	}
	if from < 0 || to < 0 { // a group that took no part
		return vm.names[.Empty], true
	}
	s := string_slice(vm, last.text, int(from), int(to))
	return string_value(s), s != nil
}

@(private="file")
regexp_last_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if this != vm.names[.Regexp_Class] {
		return UNDEFINED, throw_type(vm, "This property is only there for RegExp itself")
	}
	vm.last_match.input = to_string(vm, arg(args, 0)) or_return
	return UNDEFINED, true
}

// https://262.ecma-international.org/16.0/#sec-get-regexp.prototype.flags
@(private="file")
regexp_flags :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if r, plain := is_plain(vm, this); plain {
		return flags_value(vm, r.how)
	}
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "RegExp.prototype.flags getter called on a value that is not an object")
	}
	how: Regexp_Flags
	for flag in Regexp_Flag {
		key := key_of(vm, REGEXP_ROWS[1 + int(flag)].name) or_return
		v := get(vm, this, key) or_return
		if to_boolean(v) {
			how += {flag}
		}
	}
	return flags_value(vm, how)
}

@(private="file")
flags_value :: proc "contextless" (vm: ^VM, how: Regexp_Flags) -> (v: Value, ok: bool) {
	if how == {} {
		return vm.names[.Empty], true
	}
	b := builder(vm, 16)
	for letter, flag in REGEXP_LETTERS {
		if flag in how {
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
		case 0x2028, 0x2029:
			put_text(&b, "\\u2028" if c == 0x2028 else "\\u2029")
			continue
		}
		put_unit(&b, c)
	}
	return builder_done(&b)
}

// https://262.ecma-international.org/16.0/#sec-regexp.prototype.tostring
@(private="file")
regexp_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "RegExp.prototype.toString called on a value that is not an object")
	}
	v := get_name(vm, this, .Source) or_return
	source := to_string(vm, v) or_return
	v = get_name(vm, this, .Flags) or_return
	flags := to_string(vm, v) or_return
	b := builder(vm)
	put_unit(&b, '/')
	put_string(&b, source)
	put_unit(&b, '/')
	put_string(&b, flags)
	return builder_done(&b)
}

@(private="file")
last_index :: proc "contextless" (vm: ^VM, r: Value) -> (index: int, ok: bool) {
	v := get_name(vm, r, .Last_Index) or_return
	return to_index(vm, v, 0, 1 << 53 - 1)
}
@(private="file")
last_index_set :: proc "contextless" (vm: ^VM, r: Value, index: int) -> bool {
	return set_name(vm, r, .Last_Index, count_value(index))
}

// One match, from where `lastIndex` says if there is a flag for it
// https://262.ecma-international.org/11.0/#sec-regexpbuiltinexec
@(private="file")
regexp_run :: proc "contextless" (vm: ^VM, r: ^Regexp, s: ^String) -> (ends: [^]i32, found: bool, ok: bool) {
	start := last_index(vm, object_value(r)) or_return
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
	last_index_set(vm, object_value(r), end) or_return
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
	if .Has_Indices in r.how {
		indices := indices_array(vm, r, ends) or_return
		value_add(vm, a, "indices", object_value(indices), PLAIN) or_return
	}
	return object_value(a), true
}

// Where each group begins and ends
// https://262.ecma-international.org/16.0/#sec-makematchindicesindexpairarray
@(private="file")
indices_array :: proc "contextless" (vm: ^VM, r: ^Regexp, ends: [^]i32) -> (a: ^Array, ok: bool) {
	a = array_new(vm, int(r.groups))
	(a != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< int(r.groups) {
		pair := UNDEFINED
		if from, to := ends[i * 2], ends[i * 2 + 1]; from >= 0 && to >= 0 {
			both := array_of(vm, int_value(from), int_value(to))
			(both != nil) or_return
			pair = object_value(both)
		}
		array_push(vm, a, pair) or_return
		vm.temps_count = mark
	}
	groups := UNDEFINED
	if r.names != nil {
		o := groups_object(vm, r, a.items[:a.count]) or_return
		groups = object_value(o)
	}
	return a, entry_add(vm, a, vm.names[.Groups], groups, PLAIN) != nil
}

@(private="file")
groups_object :: proc "contextless" (vm: ^VM, r: ^Regexp, captures: []Value) -> (o: ^Object, ok: bool) {
	o = object_new(vm, Object, .Object, nil)
	(o != nil) or_return
	for name, i in r.names.items[:r.names.count] {
		if name == HOLE {
			continue
		}
		if entry := table_find(&o.table, name); entry == nil {
			(entry_add(vm, o, name, captures[i], PLAIN) != nil) or_return
		} else if captures[i] != UNDEFINED { // of several with this name the one that took part
			entry.value = captures[i]
		}
	}
	return o, true
}

@(private="file")
regexp_exec :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_regexp(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	return regexp_result(vm, r, s)
}

@(private="file")
regexp_result :: proc "contextless" (vm: ^VM, r: ^Regexp, s: ^String) -> (result: Value, ok: bool) {
	ends, found := regexp_run(vm, r, s) or_return
	if !found {
		return NULL, true
	}
	return match_array(vm, r, s, ends)
}

// What a script put there as `exec`, or UNDEFINED if it is the one from the start, and then `r` is that expression
@(private="file")
exec_of :: proc "contextless" (vm: ^VM, this: Value) -> (r: ^Regexp, exec: Value, ok: bool) {
	exec = get_name(vm, this, .Exec) or_return
	if is_callable(exec) && !is_native(exec, regexp_exec) {
		return nil, exec, true
	}
	r = this_regexp(vm, this) or_return
	return r, UNDEFINED, true
}

// One match as an object, or NULL
// https://262.ecma-international.org/16.0/#sec-regexpexec
@(private="file")
regexp_apply :: proc "contextless" (vm: ^VM, this: Value, s: ^String) -> (result: Value, ok: bool) {
	burn(vm, 1) or_return
	r, exec := exec_of(vm, this) or_return
	if exec == UNDEFINED {
		return regexp_result(vm, r, s)
	}
	return exec_call(vm, exec, this, s)
}

@(private="file")
exec_call :: proc "contextless" (vm: ^VM, exec, this: Value, s: ^String) -> (result: Value, ok: bool) {
	result = call(vm, exec, this, string_value(s)) or_return
	return result, is_object(result) || result == NULL || throw_type(vm, "The exec of a RegExp returned neither an object nor null")
}

// https://262.ecma-international.org/16.0/#sec-regexp.prototype.test
@(private="file")
regexp_test :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	r, exec := exec_of(vm, this) or_return
	if exec == UNDEFINED {
		_, found := regexp_run(vm, r, s) or_return
		return bool_value(found), true
	}
	result = exec_call(vm, exec, this, s) or_return
	return bool_value(result != NULL), true
}

@(private="file")
pattern_check :: proc "contextless" (vm: ^VM, this: Value) -> bool {
	return is_object(this) || throw_type(vm, "RegExp.prototype method called on a value that is not an object")
}

@(private="file")
flags_of :: proc "contextless" (vm: ^VM, this: Value) -> (flags: ^String, ok: bool) {
	v := get_name(vm, this, .Flags) or_return
	return to_string(vm, v)
}

// https://262.ecma-international.org/16.0/#sec-regexphasflag
@(private="file")
has_flag :: proc "contextless" (flags: ^String, letter: u16) -> bool {
	for i in 0 ..< int(flags.length) {
		if unit_at(flags, i) == letter {
			return true
		}
	}
	return false
}

@(private="file")
has_unicode :: proc "contextless" (flags: ^String) -> bool {
	return has_flag(flags, 'u') || has_flag(flags, 'v')
}

// The text of a match, and `lastIndex` goes on if that is empty, as it would be found forever
@(private="file")
match_text :: proc "contextless" (vm: ^VM, this, match: Value, s: ^String, by_runes: bool) -> (text: ^String, ok: bool) {
	v := get_index(vm, match, 0) or_return
	text = to_string(vm, v) or_return
	if text.length == 0 {
		index := last_index(vm, this) or_return
		last_index_set(vm, this, index_advance(s, index, by_runes)) or_return
	}
	return text, true
}

// https://262.ecma-international.org/16.0/#sec-regexp.prototype-@@match
@(private="file")
regexp_match_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	r, plain := is_plain(vm, this)
	flags: ^String
	if plain {
		if .Global not_in r.how {
			return regexp_result(vm, r, s)
		}
	} else {
		flags = flags_of(vm, this) or_return
		if !has_flag(flags, 'g') {
			return regexp_apply(vm, this, s)
		}
	}
	last_index_set(vm, this, 0) or_return
	a := array_new(vm)
	(a != nil) or_return
	mark := vm.temps_count
	if !plain {
		by_runes := has_unicode(flags)
		for {
			vm.temps_count = mark
			match := regexp_apply(vm, this, s) or_return
			if match == NULL {
				return object_value(a) if a.count > 0 else NULL, true
			}
			text := match_text(vm, this, match, s, by_runes) or_return
			array_push(vm, a, string_value(text)) or_return
		}
	}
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

// What an iterator of matches has in `order`
@(private="file")
Matches_Flag :: enum u32 {
	Global,
	By_Runes,
	Running,
}

// https://262.ecma-international.org/16.0/#sec-regexp-prototype-matchall
@(private="file")
regexp_match_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	class := species_of(vm, this, vm.names[.Regexp_Class]) or_return
	flags := flags_of(vm, this) or_return
	matcher := construct(vm, class, {this, string_value(flags)}, class) or_return
	index := last_index(vm, this) or_return
	last_index_set(vm, matcher, index) or_return
	pair := array_of(vm, matcher, string_value(s))
	(pair != nil) or_return
	it := object_new(vm, Iterator, .Iterator, vm.protos[.Regexp_Iterator])
	(it != nil) or_return
	how: bit_set[Matches_Flag; u32]
	if has_flag(flags, 'g') {
		how += {.Global}
	}
	if has_unicode(flags) {
		how += {.By_Runes}
	}
	it.target, it.source, it.order = object_value(pair), .Regexp_Iterator, transmute(u32)how
	return object_value(it), true
}

// https://262.ecma-international.org/16.0/#sec-createregexpstringiterator
@(private)
regexp_iterator_step :: proc "contextless" (vm: ^VM, it: ^Iterator) -> (value: Value, done: bool, ok: bool) {
	how := transmute(bit_set[Matches_Flag; u32])it.order
	if .Running in how {
		return UNDEFINED, false, throw_type(vm, "The iterator is already running")
	}
	if it.target == UNDEFINED {
		return UNDEFINED, true, true
	}
	pair := (^Array)(as_object(it.target)) // no script has it
	keep(vm, it.target)
	it.target, it.order = UNDEFINED, transmute(u32)(how + {.Running}) // so it is done if anything fails
	defer it.order = transmute(u32)how
	matcher, s := pair.items[0], as_string(pair.items[1])
	match := regexp_apply(vm, matcher, s) or_return
	if match == NULL {
		return UNDEFINED, true, true
	}
	if .Global in how {
		match_text(vm, matcher, match, s, .By_Runes in how) or_return
		it.target = object_value(pair)
	}
	return match, false, true
}

// https://262.ecma-international.org/16.0/#sec-regexp.prototype-@@search
@(private="file")
regexp_search :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	before := get_name(vm, this, .Last_Index) or_return
	if !same_value(vm, before, int_value(0)) {
		last_index_set(vm, this, 0) or_return
	}
	r, plain := is_plain(vm, this)
	if plain {
		ends, found := regexp_run(vm, r, s) or_return
		result = int_value(ends[0] if found else -1)
	} else {
		result = regexp_apply(vm, this, s) or_return
	}
	now := get_name(vm, this, .Last_Index) or_return
	if !same_value(vm, now, before) {
		set_name(vm, this, .Last_Index, before) or_return
	}
	if plain {
		return result, true
	}
	if result == NULL {
		return int_value(-1), true
	}
	return get_name(vm, result, .Index)
}
// Where the search after a match goes on: behind it, or a character further if it was empty
// https://262.ecma-international.org/11.0/#sec-advancestringindex
@(private="file")
next_start :: proc "contextless" (r: ^Regexp, s: ^String, from, to: int) -> int {
	return to if from != to else index_advance(s, to, is_unicode(r.how))
}

@(private="file")
index_advance :: proc "contextless" (s: ^String, index: int, by_runes: bool) -> int {
	if by_runes && index < int(s.length) {
		_, units := rune_at(s, index)
		return index + units
	}
	return index + 1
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

/*
All matches are looked for before the first is replaced, so what the function does cannot be seen by the search. Where
nothing of a script is in the way, they are replaced as they are found, with a copy of the expression, which nobody else has.
https://262.ecma-international.org/16.0/#sec-regexp.prototype-@@replace
*/
@(private="file")
regexp_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	with := arg(args, 1)
	if !is_callable(with) {
		text := to_string(vm, with) or_return
		with = string_value(text)
	}
	r, plain := is_plain(vm, this)
	if !plain {
		return regexp_replace_slowly(vm, this, s, with)
	}
	is_global := .Global in r.how
	if is_global {
		last_index_set(vm, this, 0) or_return
		if !is_string(with) {
			r = regexp_copy(vm, r)
			(r != nil) or_return
		}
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

// The same with each step as it is written, since a script may see and change them all
@(private="file")
regexp_replace_slowly :: proc "contextless" (vm: ^VM, this: Value, s: ^String, with: Value) -> (result: Value, ok: bool) {
	flags := flags_of(vm, this) or_return
	is_global, by_runes := has_flag(flags, 'g'), has_unicode(flags)
	if is_global {
		last_index_set(vm, this, 0) or_return
	}
	matches := array_new(vm)
	(matches != nil) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		match := regexp_apply(vm, this, s) or_return
		if match == NULL {
			break
		}
		array_push(vm, matches, match) or_return
		if !is_global {
			break
		}
		match_text(vm, this, match, s, by_runes) or_return
	}
	b := builder(vm, max(int(s.length), 16))
	mark = vm.temps_count
	from := 0
	for i in 0 ..< int(matches.count) {
		vm.temps_count = mark
		match := matches.items[i]
		count := length_of(vm, match) or_return
		v := get_index(vm, match, 0) or_return
		text := to_string(vm, v) or_return
		index := get_name(vm, match, .Index) or_return
		at := to_index(vm, index, 0, int(s.length)) or_return
		captures := array_of(vm, string_value(text))
		(captures != nil) or_return
		inner := vm.temps_count
		for n in 1 ..< count {
			vm.temps_count = inner
			burn(vm, 1) or_return
			v = get_index(vm, match, n) or_return
			if v != UNDEFINED {
				part := to_string(vm, v) or_return
				v = string_value(part)
			}
			array_push(vm, captures, v) or_return
		}
		vm.temps_count = inner
		groups := get_name(vm, match, .Groups) or_return
		if is_string(with) && groups != UNDEFINED {
			o := to_object(vm, groups) or_return
			groups = object_value(o)
		}
		if at >= from {
			put_part(&b, s, from, at)
			replacement_put(vm, &b, with, s, at, captures, groups) or_return
			from = at + int(text.length)
			continue
		}
		unused := builder(vm) // one that lies before the end of the last one is asked for all the same
		replacement_put(vm, &unused, with, s, at, captures, groups) or_return
	}
	put_part(&b, s, from, int(s.length))
	return builder_done(&b)
}

// The method of an object that was given for a pattern, or UNDEFINED. Steps 2 of the five below
// https://262.ecma-international.org/16.0/#sec-getmethod
@(private="file")
pattern_method :: proc "contextless" (vm: ^VM, this, pattern: Value, name: Name) -> (method: Value, ok: bool) {
	if is_nullish(this) {
		return UNDEFINED, throw_type(vm, "String.prototype method called on null or undefined")
	}
	if !is_object(pattern) {
		return UNDEFINED, true
	}
	method = get_name(vm, pattern, name) or_return
	if is_nullish(method) {
		return UNDEFINED, true
	}
	return method, is_callable(method) || throw_type(vm, "What a pattern has for this is not a function")
}

// Steps 3 to 5 of `match`, `matchAll` and `search`: what was given becomes a regular expression.
@(private="file")
pattern_call :: proc "contextless" (vm: ^VM, this, pattern: Value, name: Name) -> (result: Value, ok: bool) {
	s := this_string(vm, this) or_return
	flags := UNDEFINED
	if name == .Match_All {
		text := string_static(vm, "g")
		(text != nil) or_return
		flags = string_value(text)
	}
	r := regexp_create(vm, pattern, flags, vm.protos[.Regexp]) or_return
	method := get_name(vm, object_value(r), name) or_return
	return call(vm, method, object_value(r), string_value(s))
}

// https://262.ecma-international.org/16.0/#sec-string.prototype.match
@(private="file")
string_match :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern := arg(args, 0)
	method := pattern_method(vm, this, pattern, .Match) or_return
	if method != UNDEFINED {
		return call(vm, method, pattern, this)
	}
	return pattern_call(vm, this, pattern, .Match)
}

// Step 2.b, for `matchAll` and `replaceAll`
@(private="file")
global_check :: proc "contextless" (vm: ^VM, pattern: Value) -> bool {
	is_one := is_pattern(vm, pattern) or_return
	if !is_one {
		return true
	}
	v := get_name(vm, pattern, .Flags) or_return
	if is_nullish(v) {
		return throw_type(vm, "The flags of a RegExp are null or undefined")
	}
	flags := to_string(vm, v) or_return
	return has_flag(flags, 'g') || throw_type(vm, "matchAll and replaceAll must be called with a global RegExp")
}

// https://262.ecma-international.org/16.0/#sec-string.prototype.matchall
@(private="file")
string_match_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern := arg(args, 0)
	if !is_nullish(this) {
		global_check(vm, pattern) or_return
	}
	method := pattern_method(vm, this, pattern, .Match_All) or_return
	if method != UNDEFINED {
		return call(vm, method, pattern, this)
	}
	return pattern_call(vm, this, pattern, .Match_All)
}

// https://262.ecma-international.org/16.0/#sec-string.prototype.search
@(private="file")
string_search :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern := arg(args, 0)
	method := pattern_method(vm, this, pattern, .Search) or_return
	if method != UNDEFINED {
		return call(vm, method, pattern, this)
	}
	return pattern_call(vm, this, pattern, .Search)
}

// https://262.ecma-international.org/16.0/#sec-string.prototype.replace
// https://262.ecma-international.org/16.0/#sec-string.prototype.replaceall
@(private="file")
replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value, all: bool) -> (result: Value, ok: bool) {
	what, with := arg(args, 0), arg(args, 1)
	if all && !is_nullish(this) {
		global_check(vm, what) or_return
	}
	method := pattern_method(vm, this, what, .Replace) or_return
	if method != UNDEFINED {
		return call(vm, method, what, this, with)
	}
	s := this_string(vm, this) or_return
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
@(private="file")
string_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return replace(vm, this, args, false)
}

@(private="file")
string_replace_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return replace(vm, this, args, true)
}

// https://262.ecma-international.org/16.0/#sec-string.prototype.split
@(private="file")
string_split :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	by := arg(args, 0)
	method := pattern_method(vm, this, by, .Split) or_return
	if method != UNDEFINED {
		return call(vm, method, by, this, arg(args, 1))
	}
	s := this_string(vm, this) or_return
	limit := split_limit(vm, arg(args, 1)) or_return
	separator := to_string(vm, by) or_return
	a := array_new(vm)
	(a != nil) or_return
	if limit == 0 {
		return object_value(a), true
	}
	if by == UNDEFINED {
		return object_value(a), array_push(vm, a, string_value(s))
	}
	length := int(s.length)
	mark := vm.temps_count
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
	from := 0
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

@(private="file")
split_limit :: proc "contextless" (vm: ^VM, v: Value) -> (limit: u32, ok: bool) {
	if v == UNDEFINED {
		return max(u32), true
	}
	number := to_int32(vm, v) or_return
	return u32(number), true
}

// Whether `r.constructor[Symbol.species]` is what it was from the start
@(private="file")
is_plain_class :: proc "contextless" (vm: ^VM) -> bool {
	entry := table_find(&vm.protos[.Regexp].table, vm.names[.Constructor])
	if entry == nil || !is_native(entry.value, regexp_make) {
		return false
	}
	entry = table_find(&as_object(entry.value).table, vm.names[.Species])
	return entry != nil && .Accessor in entry.flags && is_native((^Accessor)(as_pointer(entry.value)).get, iterator_itself)
}

// https://262.ecma-international.org/16.0/#sec-regexp.prototype-@@split
@(private="file")
regexp_split :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	pattern_check(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	limit := arg(args, 1)
	if r, plain := is_plain(vm, this); plain && (limit == UNDEFINED || is_number(limit)) && is_plain_class(vm) {
		return regexp_split_plain(vm, r, s, split_limit(vm, limit) or_return)
	}
	class := species_of(vm, this, vm.names[.Regexp_Class]) or_return
	flags := flags_of(vm, this) or_return
	by_runes := has_unicode(flags)
	if !has_flag(flags, 'y') {
		b := builder(vm, 16)
		put_string(&b, flags)
		put_unit(&b, 'y')
		flags = as_string(builder_done(&b) or_return)
	}
	splitter := construct(vm, class, {this, string_value(flags)}, class) or_return
	a := array_new(vm)
	(a != nil) or_return
	most := split_limit(vm, limit) or_return
	if most == 0 {
		return object_value(a), true
	}
	length := int(s.length)
	if length == 0 {
		match := regexp_apply(vm, splitter, s) or_return
		return object_value(a), match != NULL || array_push(vm, a, string_value(s))
	}
	mark := vm.temps_count
	from := 0
	for at := 0; at < length; {
		vm.temps_count = mark
		last_index_set(vm, splitter, at) or_return
		match := regexp_apply(vm, splitter, s) or_return
		if match == NULL {
			at = index_advance(s, at, by_runes)
			continue
		}
		end := last_index(vm, splitter) or_return
		end = min(end, length)
		if end == from {
			at = index_advance(s, at, by_runes)
			continue
		}
		part := string_slice(vm, s, from, at)
		(part != nil) or_return
		array_push(vm, a, string_value(part)) or_return
		if a.count == most {
			return object_value(a), true
		}
		from = end
		count := length_of(vm, match) or_return
		inner := vm.temps_count
		for i in 1 ..< count {
			vm.temps_count = inner
			burn(vm, 1) or_return
			v := get_index(vm, match, i) or_return
			array_push(vm, a, v) or_return
			if a.count == most {
				return object_value(a), true
			}
		}
		at = from
	}
	rest := string_slice(vm, s, from, length)
	(rest != nil) or_return
	return object_value(a), array_push(vm, a, string_value(rest))
}

// With one search over the string, where the steps try each place
@(private="file")
regexp_split_plain :: proc "contextless" (vm: ^VM, r: ^Regexp, s: ^String, limit: u32) -> (result: Value, ok: bool) {
	a := array_new(vm)
	(a != nil) or_return
	if limit == 0 {
		return object_value(a), true
	}
	length := int(s.length)
	if length == 0 {
		_, found := regexp_match(vm, r, s, 0, true) or_return
		return object_value(a), found || array_push(vm, a, string_value(s))
	}
	mark := vm.temps_count
	from := 0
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
