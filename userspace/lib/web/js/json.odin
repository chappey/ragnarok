#+vet !unused-procedures
package js

import "lib:encoding/hex"
import "lib:math"
import "lib:text/utf8"

// JSON
// https://262.ecma-international.org/11.0/#sec-json-object
// https://www.rfc-editor.org/rfc/rfc8259

@(private="file", rodata)
JSON_METHODS := [?]Method {
	{"isRawJSON", json_is_raw, 1}, // 17th edition
	{"parse", json_parse, 2},
	{"rawJSON", json_raw, 1},
	{"stringify", json_stringify, 3},
}

@(private="file")
JSON_NEST_MOST :: 200 // our choice: arrays and objects in each other. The stack of a program is small

@(private)
json_setup :: proc "contextless" (vm: ^VM) -> bool {
	_, ok := namespace_add(vm, "JSON", JSON_METHODS[:])
	return ok
}

// -- parse --

@(private="file")
Reader :: struct {
	vm:    ^VM,
	s:     ^String,
	at:    int,
	depth: int,
	// For a function that wants to know the text of each value, see `revive`
	notes: bool,
	note:  Value, // on the last value
}

@(private="file")
unexpected :: proc "contextless" (r: ^Reader) -> bool {
	if r.at >= int(r.s.length) {
		return throw_error(r.vm, .Syntax_Error, "Unexpected end of JSON input")
	}
	bytes, size := utf8.encode_rune(rune(unit_at(r.s, r.at)))
	return throw_error(r.vm, .Syntax_Error, "Unexpected token '%s' in JSON at position %i", string(bytes[:size]), r.at)
}

@(private="file")
peek :: #force_inline proc "contextless" (r: ^Reader) -> u16 {
	return unit_at(r.s, r.at) if r.at < int(r.s.length) else 0
}

@(private="file")
blanks_skip :: proc "contextless" (r: ^Reader) {
	start := r.at
	defer r.vm.fuel -= i64((r.at - start) >> 5)
	for r.at < int(r.s.length) {
		switch unit_at(r.s, r.at) {
		case ' ', '\t', '\n', '\r': r.at += 1
		case: return
		}
	}
}

@(private="file")
word_read :: proc "contextless" (r: ^Reader, word: string, v: Value) -> (value: Value, ok: bool) {
	for c in transmute([]u8)word {
		if peek(r) != u16(c) {
			return UNDEFINED, unexpected(r)
		}
		r.at += 1
	}
	return v, true
}

@(private="file")
value_read :: proc "contextless" (r: ^Reader) -> (value: Value, ok: bool) {
	blanks_skip(r)
	burn(r.vm, 1) or_return
	stack_check(r.vm) or_return
	start := r.at
	defer if ok && r.notes && !is_object(value) {
		r.note = int_value(i32(start))
	}
	switch c := peek(r); c {
	case '{', '[':
		r.depth += 1
		defer r.depth -= 1
		if r.depth > JSON_NEST_MOST {
			return UNDEFINED, throw_range(r.vm, "JSON is nested too deeply")
		}
		if c == '[' {
			return array_read(r)
		}
		return object_read(r)
	case '"':
		s := string_read(r) or_return
		return string_value(s), true
	case 't': return word_read(r, "true", TRUE)
	case 'f': return word_read(r, "false", FALSE)
	case 'n': return word_read(r, "null", NULL)
	case '-', '0' ..= '9': return number_read(r)
	}
	return UNDEFINED, unexpected(r)
}

@(private="file")
array_read :: proc "contextless" (r: ^Reader) -> (value: Value, ok: bool) {
	vm := r.vm
	a := array_new(vm)
	(a != nil) or_return
	notes: ^Array
	if r.notes {
		notes = array_of(vm, object_value(a))
		(notes != nil) or_return
	}
	mark := vm.temps_count
	r.at += 1
	blanks_skip(r)
	if peek(r) == ']' {
		r.at += 1
		r.note = object_value(notes) if notes != nil else UNDEFINED
		return object_value(a), true
	}
	for {
		v := value_read(r) or_return
		array_push(vm, a, v) or_return
		if notes != nil {
			array_push(vm, notes, r.note) or_return
		}
		vm.temps_count = mark
		blanks_skip(r)
		switch peek(r) {
		case ',': r.at += 1
		case ']':
			r.at += 1
			r.note = object_value(notes) if notes != nil else UNDEFINED
			return object_value(a), true
		case: return UNDEFINED, unexpected(r)
		}
	}
}

@(private="file")
object_read :: proc "contextless" (r: ^Reader) -> (value: Value, ok: bool) {
	vm := r.vm
	o := plain_new(vm)
	(o != nil) or_return
	notes: ^Array
	by_key: ^Object
	if r.notes {
		by_key = object_new(vm, Object, .Object, nil)
		(by_key != nil) or_return
		notes = array_of(vm, object_value(o), object_value(by_key))
		(notes != nil) or_return
	}
	mark := vm.temps_count
	r.at += 1
	blanks_skip(r)
	if peek(r) == '}' {
		r.at += 1
		r.note = object_value(notes) if notes != nil else UNDEFINED
		return object_value(o), true
	}
	for {
		blanks_skip(r)
		if peek(r) != '"' {
			return UNDEFINED, unexpected(r)
		}
		name := string_read(r) or_return
		key := key_from_string(vm, name) or_return
		keep(vm, key)
		blanks_skip(r)
		if peek(r) != ':' {
			return UNDEFINED, unexpected(r)
		}
		r.at += 1
		v := value_read(r) or_return
		define(vm, o, key, v) or_return
		if notes != nil {
			define(vm, by_key, key, r.note) or_return
		}
		vm.temps_count = mark
		blanks_skip(r)
		switch peek(r) {
		case ',': r.at += 1
		case '}':
			r.at += 1
			r.note = object_value(notes) if notes != nil else UNDEFINED
			return object_value(o), true
		case: return UNDEFINED, unexpected(r)
		}
	}
}

@(private="file")
string_read :: proc "contextless" (r: ^Reader) -> (s: ^String, ok: bool) {
	vm := r.vm
	r.at += 1
	start := r.at
	for r.at < int(r.s.length) {
		c := unit_at(r.s, r.at)
		if c == '"' || c == '\\' || c < ' ' {
			break
		}
		r.at += 1
	}
	vm.fuel -= i64((r.at - start) >> 5)
	if peek(r) == '"' && r.at < int(r.s.length) {
		s = string_slice(vm, r.s, start, r.at)
		r.at += 1
		return s, s != nil
	}
	b := builder(vm)
	put_part(&b, r.s, start, r.at)
	for {
		if r.at >= int(r.s.length) {
			return nil, unexpected(r)
		}
		c := unit_at(r.s, r.at)
		if c < ' ' {
			return nil, unexpected(r)
		}
		r.at += 1
		if c == '"' {
			v := builder_done(&b) or_return
			return as_string(v), true
		}
		if r.at & 0xFFF == 0 {
			burn(vm, 1 << 9) or_return
		}
		if c != '\\' {
			put_unit(&b, c)
			continue
		}
		c = peek(r)
		switch c {
		case '"', '\\', '/':
		case 'b': c = 8
		case 'f': c = 12
		case 'n': c = '\n'
		case 'r': c = '\r'
		case 't': c = '\t'
		case 'u':
			unit := u16(0)
			for _ in 0 ..< 4 {
				r.at += 1
				digit := peek(r)
				if digit >= 0x80 || digit_of(u8(digit)) > 15 {
					return nil, unexpected(r)
				}
				unit = unit << 4 | u16(digit_of(u8(digit)))
			}
			c = unit
		case: return nil, unexpected(r)
		}
		put_unit(&b, c)
		r.at += 1
	}
}

@(private="file")
number_read :: proc "contextless" (r: ^Reader) -> (value: Value, ok: bool) {
	start := r.at
	digits :: proc "contextless" (r: ^Reader) -> bool {
		if !(peek(r) >= '0' && peek(r) <= '9') {
			return unexpected(r)
		}
		for peek(r) >= '0' && peek(r) <= '9' {
			r.at += 1
		}
		return true
	}
	if peek(r) == '-' {
		r.at += 1
	}
	if peek(r) == '0' {
		r.at += 1
	} else {
		digits(r) or_return
	}
	if peek(r) == '.' {
		r.at += 1
		digits(r) or_return
	}
	if peek(r) | 32 == 'e' {
		r.at += 1
		if peek(r) == '+' || peek(r) == '-' {
			r.at += 1
		}
		digits(r) or_return
	}
	r.vm.fuel -= i64(5 + (r.at - start) >> 5 + (40 if r.at - start > 17 else 0))
	number: f64
	if .Wide in r.s.flags {
		buffer: [400]u8 // enough for any that anybody writes
		count := min(r.at - start, len(buffer))
		for i in 0 ..< count {
			buffer[i] = u8(wide(r.s)[start + i])
		}
		number, _ = decimal_parse(string(buffer[:count]))
	} else {
		number, _ = decimal_parse(string(narrow(r.s)[start:r.at]))
	}
	return number_value(number), true
}

// The value that a text stands for, and the other way around, as JSON has them. For the host.
json_read :: proc "contextless" (vm: ^VM, text: Value) -> (value: Value, ok: bool) {
	return json_parse(vm, UNDEFINED, {text})
}

json_write :: proc "contextless" (vm: ^VM, value: Value) -> (text: Value, ok: bool) {
	return json_stringify(vm, UNDEFINED, {value})
}

@(private="file")
json_parse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	reviver := arg(args, 1)
	keep(vm, string_value(s)) // It may be read again between calls of the function.
	r := Reader{vm = vm, s = s}
	if is_callable(reviver) {
		r.notes = takes_source(vm, as_object(reviver)) or_return
	}
	result = value_read(&r) or_return
	blanks_skip(&r)
	if r.at < int(s.length) {
		return UNDEFINED, unexpected(&r)
	}
	if is_callable(reviver) {
		holder := plain_new(vm)
		(holder != nil) or_return
		(entry_add(vm, holder, vm.names[.Empty], result, PLAIN) != nil) or_return
		return revive(&r, holder, vm.names[.Empty], reviver, r.note, 0)
	}
	return result, true
}

// Whether a function could notice that it gets no third argument. Most only have two parameters, and what goes into the third
// takes longer than all the rest.
@(private="file")
takes_source :: proc "contextless" (vm: ^VM, o: ^Object) -> (takes, ok: bool) {
	if o.kind != .Function || (^Function)(o).code == nil {
		return true, true
	}
	code := (^Function)(o).code
	if .Lazy in code.traits {
		code_compile(vm, code) or_return // It is called soon, and what its parameters are like is not known before.
	}
	return code.params > 2 || code.traits & {.Simple_Parameters, .Has_Arguments, .Has_Eval, .Has_Rest} != {.Simple_Parameters}, true
}

/*
Its recursion ends, as what it goes through has a limit too, unless the function makes it deeper.

The function also gets the text that a value was read from, if it is no object and nobody has changed it since. For that
there is a note on each value, or UNDEFINED: where its text begins, or for an object that itself and then the notes on what
is in it, those of an array one after the other, and the others in one object by their keys. Whether a value is still the same
comes out of reading its text again, so it costs nothing to keep it.
https://262.ecma-international.org/17.0/#sec-internalizejsonproperty
*/
@(private="file")
revive :: proc "contextless" (r: ^Reader, holder: ^Object, key, reviver, note: Value, depth: int) -> (result: Value, ok: bool) {
	vm := r.vm
	burn(vm, 1) or_return
	stack_check(vm) or_return
	if depth > JSON_NEST_MOST {
		return UNDEFINED, throw_range(vm, "JSON is nested too deeply")
	}
	v := get(vm, object_value(holder), key) or_return
	about: ^Object
	if r.notes {
		about = plain_new(vm)
		(about != nil) or_return
	}
	if is_int(note) && !is_object(v) {
		r.at = int(as_int(note))
		before := value_read(r) or_return
		if same_value(vm, before, v) {
			s := string_slice(vm, r.s, int(as_int(note)), r.at)
			(s != nil) or_return
			value_add(vm, about, "source", string_value(s), PLAIN) or_return
		}
	}
	if is_object(v) {
		o := as_object(v)
		notes: ^Array // or nil if it is another object now
		if is_object(note) && (^Array)(as_object(note)).items[0] == v {
			notes = (^Array)(as_object(note))
		}
		keys: ^Array // or nil if it is an array
		count: int
		if is_list(vm, v) or_return {
			count = length_of(vm, v) or_return
		} else {
			keys = own_keys(vm, o, .Strings, true) or_return
			count = int(keys.count)
		}
		mark := vm.temps_count
		for i in 0 ..< count {
			vm.temps_count = mark
			each := keys.items[i] if keys != nil else index_key(vm, i) or_return
			inner := UNDEFINED
			if notes != nil && o.kind == .Array {
				if i + 1 < int(notes.count) {
					inner = notes.items[i + 1]
				}
			} else if notes != nil {
				if entry := table_find(&as_object(notes.items[1]).table, each); entry != nil {
					inner = entry.value
				}
			}
			made := revive(r, o, each, reviver, inner, depth + 1) or_return
			if made == UNDEFINED {
				delete_key(vm, o, each, false) or_return
			} else {
				_ = define_own(vm, o, each, made, PLAIN, false) or_return // that it cannot be changed is no error here
			}
		}
	}
	name := number_string(vm, key) or_return if is_int(key) else key
	if about == nil {
		return call(vm, reviver, object_value(holder), name, v)
	}
	return call(vm, reviver, object_value(holder), name, v, object_value(about))
}

// -- Text that stringify takes as it is --

// https://262.ecma-international.org/17.0/#sec-json.rawjson
@(private="file")
json_raw :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	keep(vm, string_value(s))
	first, last := u16(0), u16(0)
	if s.length > 0 {
		first, last = unit_at(s, 0), unit_at(s, int(s.length) - 1)
	}
	if first == '{' || first == '[' || first <= ' ' || last <= ' ' {
		return UNDEFINED, throw_error(vm, .Syntax_Error, "Only the JSON of a string, number, boolean or null, without blanks around it, can be raw")
	}
	r := Reader{vm = vm, s = s}
	value_read(&r) or_return
	if r.at < int(s.length) {
		return UNDEFINED, unexpected(&r)
	}
	o := object_new(vm, Object, .Object, nil)
	(o != nil) or_return
	value_add(vm, o, "rawJSON", string_value(s), {.Enumerable}) or_return
	o.flags += {.Closed, .Read_Only}
	return object_value(o), true
}

@(private="file")
raw_is :: proc "contextless" (v: Value) -> bool {
	return is_object(v) && as_object(v).kind == .Object && .Read_Only in as_object(v).flags
}

// https://262.ecma-international.org/17.0/#sec-json.israwjson
@(private="file")
json_is_raw :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return bool_value(raw_is(arg(args, 0))), true
}

// -- stringify --

@(private="file")
Writer :: struct {
	vm:       ^VM,
	b:        Builder,
	function: Value, // that replaces values, or UNDEFINED
	only:     ^Array, // the keys that are wanted, or nil
	indent:   ^String,
	depth:    int,
	open:     [JSON_NEST_MOST]^Object, // those that this is in
}

// https://262.ecma-international.org/11.0/#sec-quotejsonstring
@(private="file")
text_put :: proc "contextless" (b: ^Builder, s: ^String) {
	put_unit(b, '"')
	from := 0
	for at in 0 ..< int(s.length) {
		c := unit_at(s, at)
		if c >= ' ' && c != '"' && c != '\\' && (c < 0xD800 || c > 0xDFFF) {
			continue
		}
		letter := u16(0)
		switch c {
		case '"', '\\': letter = c
		case 8:    letter = 'b'
		case 9:    letter = 't'
		case 10:   letter = 'n'
		case 12:   letter = 'f'
		case 13:   letter = 'r'
		case 0xD800 ..= 0xDFFF:
			// Only one that is alone is written as a number.
			if c < 0xDC00 {
				if _, units := rune_at(s, at); units == 2 {
					continue
				}
			} else if at > 0 {
				if _, units := rune_at(s, at - 1); units == 2 {
					continue
				}
			}
		}
		put_part(b, s, from, at)
		from = at + 1
		put_unit(b, '\\')
		if letter != 0 {
			put_unit(b, letter)
			continue
		}
		put_unit(b, 'u')
		for shift := uint(12);; shift -= 4 {
			put_unit(b, u16(hex.digit(u8(c >> shift))))
			if shift == 0 {
				break
			}
		}
	}
	put_part(b, s, from, int(s.length))
	put_unit(b, '"')
	b.vm.fuel -= i64(s.length >> 3)
}

@(private="file")
line_put :: proc "contextless" (w: ^Writer) {
	if w.indent != nil && w.indent.length > 0 {
		put_unit(&w.b, '\n')
		for _ in 0 ..< w.depth {
			put_string(&w.b, w.indent)
		}
	}
}

// False in `there` if the value has no text, such as a function.
// https://262.ecma-international.org/11.0/#sec-serializejsonproperty
@(private="file")
value_put :: proc "contextless" (w: ^Writer, holder: ^Object, key, given: Value, before: Value = UNDEFINED, first := true) -> (there: bool, ok: bool) {
	vm := w.vm
	burn(vm, 1) or_return
	stack_check(vm) or_return
	v := given
	name := UNDEFINED
	if is_object(v) || is_big(v) {
		method := get_name(vm, v, .To_Json) or_return
		if is_callable(method) {
			name = number_string(vm, key) or_return if is_int(key) else key
			v = call(vm, method, v, name) or_return
		}
	}
	if w.function != UNDEFINED {
		if name == UNDEFINED {
			name = number_string(vm, key) or_return if is_int(key) else key
		}
		// Only the outermost one has no object that it is in yet.
		around := holder
		if around == nil {
			around = plain_new(vm)
			(around != nil) or_return
			(entry_add(vm, around, vm.names[.Empty], v, PLAIN) != nil) or_return
		}
		v = call(vm, w.function, object_value(around), name, v) or_return
	}
	if is_object(v) && as_object(v).kind == .Wrapper {
		switch p := unwrap(v); {
		case is_number(p):
			f := to_number(vm, v) or_return
			v = number_value(f)
		case is_string(p):
			s := to_string(vm, v) or_return
			v = string_value(s)
		case: v = p
		}
	}
	if v == UNDEFINED || is_symbol(v) || is_callable(v) {
		if before != UNDEFINED {
			return false, true
		}
		if holder == nil {
			return false, true
		}
		v = NULL // an item of an array
	}
	if before != UNDEFINED { // the name of a property, which has a value after all
		if !first {
			put_unit(&w.b, ',')
		}
		line_put(w)
		text_put(&w.b, as_string(before))
		put_unit(&w.b, ':')
		if w.indent != nil && w.indent.length > 0 {
			put_unit(&w.b, ' ')
		}
	}
	switch {
	case v == NULL:  put_text(&w.b, "null")
	case v == TRUE:  put_text(&w.b, "true")
	case v == FALSE: put_text(&w.b, "false")
	case is_string(v): text_put(&w.b, as_string(v))
	case is_number(v):
		buffer: [NUMBER_TEXT]u8
		if number := as_number(v); abs(number) < math.INF {
			burn(vm, number_text_cost(number)) or_return
			put_text(&w.b, number_text(buffer[:], number))
		} else {
			put_text(&w.b, "null")
		}
	case is_big(v): return false, throw_type(vm, "Do not know how to serialize a BigInt")
	case raw_is(v): put_string(&w.b, as_string(as_object(v).table.entries[0].value))
	case:
		return true, object_put(w, as_object(v))
	}
	return true, !w.b.failed
}

@(private="file")
object_put :: proc "contextless" (w: ^Writer, o: ^Object) -> bool {
	vm := w.vm
	for open in w.open[:w.depth] {
		if open == o {
			return throw_type(vm, "Converting circular structure to JSON")
		}
	}
	if w.depth == JSON_NEST_MOST {
		return throw_range(vm, "Object is nested too deeply for JSON")
	}
	keep(vm, object_value(o))
	w.open[w.depth] = o
	w.depth += 1
	is_array := is_list(vm, object_value(o)) or_return
	put_unit(&w.b, '[' if is_array else '{')
	count := 0
	if is_array {
		length := length_of(vm, object_value(o)) or_return
		mark := vm.temps_count
		for i in 0 ..< length {
			vm.temps_count = mark
			if i > 0 {
				put_unit(&w.b, ',')
			}
			line_put(w)
			v := get_index(vm, object_value(o), i) or_return
			value_put(w, o, count_value(i), v) or_return
			count += 1
		}
		vm.temps_count = mark
	} else {
		keys := w.only
		if keys == nil {
			keys = own_keys(vm, o, .Strings, true) or_return
		}
		mark := vm.temps_count
		for i in 0 ..< keys.count {
			vm.temps_count = mark
			key := keys.items[i]
			v := get(vm, object_value(o), key) or_return
			name := number_string(vm, key) or_return if is_int(key) else key
			there := value_put(w, o, key, v, name, count == 0) or_return
			count += int(there)
		}
		vm.temps_count = mark
	}
	w.depth -= 1
	if count > 0 {
		line_put(w)
	}
	put_unit(&w.b, ']' if is_array else '}')
	return !w.b.failed
}

// https://262.ecma-international.org/11.0/#sec-json.stringify
@(private="file")
json_stringify :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := Writer{vm = vm}
	if replacer := arg(args, 1); is_callable(replacer) {
		w.function = replacer
	} else if is_list(vm, replacer) or_return {
		w.only = array_new(vm)
		(w.only != nil) or_return
		length := length_of(vm, replacer) or_return
		next: for i in 0 ..< length {
			v := get_index(vm, replacer, i) or_return
			if !is_string(unwrap(v)) && !is_number(unwrap(v)) {
				continue
			}
			key := to_key(vm, v) or_return
			for known in w.only.items[:w.only.count] {
				if known == key {
					continue next
				}
			}
			array_push(vm, w.only, key) or_return
			burn(vm, int(w.only.count) >> 2) or_return
		}
	}
	space := arg(args, 2)
	if inside := unwrap(space); is_number(inside) {
		space = number_value(to_number(vm, space) or_return)
	} else if is_string(inside) {
		space = string_value(to_string(vm, space) or_return)
	}
	if is_number(space) {
		count := to_index(vm, space, 0, 10) or_return
		if count > 0 {
			blanks := string_static(vm, "          ")
			(blanks != nil) or_return
			w.indent = string_slice(vm, blanks, 0, count)
		}
	} else if is_string(space) {
		w.indent = string_slice(vm, as_string(space), 0, min(10, int(as_string(space).length)))
	}
	(vm.error == .None) or_return
	w.b = builder(vm)
	there := value_put(&w, nil, vm.names[.Empty], arg(args, 0)) or_return
	if !there {
		return UNDEFINED, true
	}
	return builder_done(&w.b)
}
