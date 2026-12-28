#+vet !unused-procedures
package js

import "lib:fmt"
import "lib:math"

// From one type to another, and comparing
// https://262.ecma-international.org/11.0/#sec-type-conversion
// https://262.ecma-international.org/11.0/#sec-testing-and-comparison-operations

to_boolean :: proc "contextless" (v: Value) -> bool {
	switch {
	case is_int(v):    return as_int(v) != 0
	case is_number(v):
		f := as_number(v)
		return f == f && f != 0
	case is_string(v): return as_string(v).length > 0
	case is_big(v):    return as_big(v).digit_count > 0
	}
	return v > FALSE // what is left are objects, symbols, and true
}

@(private)
Hint :: enum u8 {
	Default,
	Number,
	String,
}

// https://262.ecma-international.org/11.0/#sec-toprimitive
@(private)
to_primitive :: proc "contextless" (vm: ^VM, v: Value, hint: Hint) -> (result: Value, ok: bool) {
	if !is_object(v) {
		return v, true
	}
	exotic := get_name(vm, v, .To_Primitive) or_return
	if !is_nullish(exotic) {
		names := [Hint]Name{.Default = .Default, .Number = .Number, .String = .String}
		result = call(vm, exotic, v, vm.names[names[hint]]) or_return
		if is_object(result) {
			return UNDEFINED, throw_type(vm, "Cannot convert object to primitive value")
		}
		return result, true
	}
	return ordinary_to_primitive(vm, v, hint)
}

// https://262.ecma-international.org/11.0/#sec-ordinarytoprimitive
@(private)
ordinary_to_primitive :: proc "contextless" (vm: ^VM, v: Value, hint: Hint) -> (result: Value, ok: bool) {
	order := [2]Name{.To_String, .Value_Of} if hint == .String else [2]Name{.Value_Of, .To_String}
	for name in order {
		method := get_name(vm, v, name) or_return
		if is_callable(method) {
			result = call(vm, method, v) or_return
			if !is_object(result) {
				return result, true
			}
		}
	}
	return UNDEFINED, throw_type(vm, "Cannot convert object to primitive value")
}

// https://262.ecma-international.org/11.0/#sec-tonumber
to_number :: proc "contextless" (vm: ^VM, v: Value) -> (number: f64, ok: bool) {
	switch {
	case is_number(v): return as_number(v), true
	case is_string(v): return string_number(vm, as_string(v)), true
	case is_object(v):
		primitive := to_primitive(vm, v, .Number) or_return
		return to_number(vm, primitive)
	case is_symbol(v): return 0, throw_type(vm, "Cannot convert a Symbol value to a number")
	case is_big(v):    return 0, throw_type(vm, "Cannot convert a BigInt value to a number")
	}
	switch v {
	case UNDEFINED: return math.NAN, true
	case TRUE:      return 1, true
	}
	return 0, true
}

// In units
// https://262.ecma-international.org/11.0/#sec-white-space
// https://262.ecma-international.org/11.0/#sec-line-terminators
@(private)
is_space :: proc "contextless" (c: u16) -> bool {
	switch c {
	case 9 ..= 13, ' ', 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
	}
	return false
}

// Where a string without the space around it begins and ends
@(private)
trimmed :: proc "contextless" (vm: ^VM, s: ^String) -> (from, to: int) {
	to = int(s.length)
	for from < to && is_space(unit_at(s, from)) {
		from += 1
	}
	for to > from && is_space(unit_at(s, to - 1)) {
		to -= 1
	}
	vm.fuel -= i64((int(s.length) - (to - from)) >> 4)
	return
}

// https://262.ecma-international.org/11.0/#sec-tonumber-applied-to-the-string-type
@(private)
string_number :: proc "contextless" (vm: ^VM, s: ^String) -> f64 {
	from, to := trimmed(vm, s)
	if from == to {
		return 0
	}
	vm.fuel -= i64((to - from) >> 5)
	buffer: [400]u8 // for the few numbers in a wide string, such as one with an odd space around it
	text: string
	if .Wide in s.flags {
		if to - from > len(buffer) {
			return math.NAN
		}
		for i in from ..< to {
			buffer[i - from] = u8(min(unit_at(s, i), 0x7F))
		}
		text = string(buffer[:to - from])
	} else {
		text = string(narrow(s)[from:to])
	}
	number: f64
	size: int
	if radix := radix_prefix(text); radix != 0 {
		number, size = radix_parse(text[2:], radix)
		size += 2 if size > 0 else 0
	} else {
		vm.fuel -= i64(number_parse_cost(text))
		number, size = decimal_parse(text)
	}
	return number if size == len(text) else math.NAN
}

@(private)
radix_prefix :: proc "contextless" (text: string) -> int {
	if len(text) > 1 && text[0] == '0' {
		switch text[1] {
		case 'x', 'X': return 16
		case 'o', 'O': return 8
		case 'b', 'B': return 2
		}
	}
	return 0
}

// Modulo 2^32
// https://262.ecma-international.org/11.0/#sec-toint32
to_int32 :: proc "contextless" (vm: ^VM, v: Value) -> (number: i32, ok: bool) {
	if is_int(v) {
		return as_int(v), true
	}
	f := to_number(vm, v) or_return
	return wrap_i32(f), true
}

@(private)
wrap_i32 :: proc "contextless" (f: f64) -> i32 {
	if f >= -(1 << 62) && f <= 1 << 62 {
		return i32(u32(u64(i64(f)) & 0xFFFF_FFFF))
	}
	bits := transmute(u64)f
	exponent := int(bits >> 52 & 0x7FF) - 1075
	if exponent >= 32 { // the last 32 bits are 0, or it is no finite number
		return 0
	}
	low := u32((bits & (1 << 52 - 1) | 1 << 52) << uint(exponent) & 0xFFFF_FFFF)
	return i32(-low if f < 0 else low)
}

// A whole number between two others, as for a place in an array or string. NaN is 0
// https://262.ecma-international.org/11.0/#sec-tointeger
@(private)
to_index :: proc "contextless" (vm: ^VM, v: Value, low, high: int, missing := 0) -> (number: int, ok: bool) {
	if v == UNDEFINED {
		return clamp(missing, low, high), true
	}
	if is_int(v) {
		return clamp(int(as_int(v)), low, high), true
	}
	f := to_number(vm, v) or_return
	if f != f {
		return clamp(0, low, high), true
	}
	return int(clamp(f, f64(low), f64(high))), true
}

// A place that counts from the end if it is below 0, such as in slice
@(private)
to_place :: proc "contextless" (vm: ^VM, v: Value, length, missing: int) -> (at: int, ok: bool) {
	at = to_index(vm, v, -length, length, missing) or_return
	return at + length if at < 0 else at, true
}

// Fuel for its digits, which take up to 20 microseconds for the largest and the smallest numbers
@(private)
number_text_cost :: proc "contextless" (number: f64) -> int {
	exponent := int(transmute(u64)number >> 52 & 0x7FF) - 1023
	return 4 + abs(exponent) >> 1
}

// The same the other way round: up to 4 microseconds
@(private)
number_parse_cost :: proc "contextless" (text: string) -> int {
	if len(text) > 17 {
		return 40 + len(text) >> 5
	}
	for c in transmute([]u8)text {
		if c | 32 == 'e' {
			return 40
		}
	}
	return 1
}

@(private)
number_string :: proc "contextless" (vm: ^VM, v: Value) -> (s: Value, ok: bool) {
	if is_int(v) && as_int(v) >= 0 && as_int(v) < 10 {
		return string_value(vm.characters['0' + as_int(v)]), true
	}
	if !is_int(v) {
		burn(vm, number_text_cost(as_number(v))) or_return
	}
	buffer: [NUMBER_TEXT]u8
	made := string_new(vm, integer_text(buffer[:], i64(as_int(v))) if is_int(v) else number_text(buffer[:], as_number(v)))
	return string_value(made), made != nil
}

// https://262.ecma-international.org/11.0/#sec-tostring
to_string :: proc "contextless" (vm: ^VM, v: Value) -> (s: ^String, ok: bool) {
	switch {
	case is_string(v): return as_string(v), true
	case is_number(v):
		text := number_string(vm, v) or_return
		return as_string(text), true
	case is_object(v):
		primitive := to_primitive(vm, v, .String) or_return
		return to_string(vm, primitive)
	case is_symbol(v): return nil, throw_type(vm, "Cannot convert a Symbol value to a string")
	case is_big(v):    return big_text(vm, as_big(v))
	}
	return as_string(vm.names[special_name(v)]), true
}

@(private="file")
special_name :: proc "contextless" (v: Value) -> Name {
	switch v {
	case NULL:  return .Null
	case TRUE:  return .True
	case FALSE: return .False
	}
	return .Undefined
}

// https://262.ecma-international.org/11.0/#sec-topropertykey
to_key :: proc "contextless" (vm: ^VM, v: Value) -> (key: Value, ok: bool) {
	switch {
	case is_int(v) && as_int(v) >= 0: return v, true
	case is_string(v):
		if s := as_string(v); s.atom == s {
			if !narrow_digit(s) {
				return v, true
			}
		}
		return key_from_string(vm, as_string(v))
	case is_symbol(v): return v, true
	case is_object(v):
		primitive := to_primitive(vm, v, .String) or_return
		return to_key(vm, primitive)
	}
	s := to_string(vm, v) or_return
	return key_from_string(vm, s)
}

@(private="file")
narrow_digit :: #force_inline proc "contextless" (s: ^String) -> bool {
	return .Wide not_in s.flags && s.length > 0 && narrow(s)[0] <= '9'
}

// https://262.ecma-international.org/11.0/#sec-toobject
to_object :: proc "contextless" (vm: ^VM, v: Value) -> (o: ^Object, ok: bool) {
	if is_object(v) {
		return as_object(v), true
	}
	proto := proto_of(vm, v)
	if proto == nil {
		return nil, throw_type(vm, "Cannot convert undefined or null to object")
	}
	w := object_new(vm, Wrapper, .Wrapper, proto)
	if w != nil {
		w.primitive = v
	}
	return w, w != nil
}

// https://262.ecma-international.org/11.0/#sec-typeof-operator
@(private)
type_name :: proc "contextless" (v: Value) -> Name {
	switch {
	case is_string(v):   return .String
	case is_number(v):   return .Number
	case is_symbol(v):   return .Symbol
	case is_big(v):      return .Big_Int
	case is_callable(v): return .Function
	case is_bool(v):     return .Boolean
	case v == UNDEFINED: return .Undefined
	}
	return .Object
}

// https://262.ecma-international.org/11.0/#sec-strict-equality-comparison
strict_equal :: proc "contextless" (vm: ^VM, a, b: Value) -> bool {
	if is_number(a) && is_number(b) {
		if is_int(a) && is_int(b) {
			return a == b
		}
		return as_number(a) == as_number(b)
	}
	if a == b {
		return true
	}
	if is_big(a) && is_big(b) {
		return big_equal(vm, as_big(a), as_big(b))
	}
	return is_string(a) && is_string(b) && string_equal(vm, as_string(a), as_string(b))
}

// https://262.ecma-international.org/11.0/#sec-abstract-equality-comparison
loose_equal :: proc "contextless" (vm: ^VM, first, second: Value) -> (equal: bool, ok: bool) {
	a, b := first, second
	for {
		switch {
		case is_nullish(a) || is_nullish(b):
			return is_nullish(a) && is_nullish(b), true
		case is_number(a) && is_number(b), tag_of(a) == tag_of(b) && tag_of(a) != u64(Tag.Special):
			return strict_equal(vm, a, b), true
		case is_bool(a) && is_bool(b):
			return a == b, true
		case is_bool(a): a = int_value(i32(a == TRUE))
		case is_bool(b): b = int_value(i32(b == TRUE))
		case is_object(a): a = to_primitive(vm, a, .Default) or_return
		case is_object(b): b = to_primitive(vm, b, .Default) or_return
		case is_symbol(a) || is_symbol(b):
			return false, true
		case is_big(a) || is_big(b):
			order, is_order := big_order(vm, a, b) or_return
			return is_order && order == 0, true
		case: // a number and a string
			x := to_number(vm, a) or_return
			y := to_number(vm, b) or_return
			return x == y, true
		}
	}
}

// As includes, Map and Set compare: like ===, but NaN is itself
// https://262.ecma-international.org/11.0/#sec-samevaluezero
@(private)
same_value_zero :: proc "contextless" (vm: ^VM, a, b: Value) -> bool {
	if strict_equal(vm, a, b) {
		return true
	}
	return is_number(a) && is_number(b) && as_number(a) != as_number(a) && as_number(b) != as_number(b)
}

// Is it NaN where the other is, and -0 where the other is
// https://262.ecma-international.org/11.0/#sec-samevalue
@(private)
same_value :: proc "contextless" (vm: ^VM, a, b: Value) -> bool {
	if is_number(a) && is_number(b) {
		return number_value(as_number(a)) == number_value(as_number(b))
	}
	return strict_equal(vm, a, b)
}

// https://262.ecma-international.org/11.0/#sec-instanceofoperator
instance_of :: proc "contextless" (vm: ^VM, v, class: Value) -> (is: bool, ok: bool) {
	if !is_object(class) {
		return false, throw_type(vm, "Right-hand side of 'instanceof' is not an object")
	}
	exotic := get_name(vm, class, .Has_Instance) or_return
	if !is_nullish(exotic) && !(is_callable(exotic) && (^Function)(as_object(exotic)).native == function_has_instance) {
		result := call(vm, exotic, class, v) or_return
		return to_boolean(result), true
	}
	if !is_callable(class) {
		return false, throw_type(vm, "Right-hand side of 'instanceof' is not callable")
	}
	return has_instance(vm, class, v)
}

// https://262.ecma-international.org/11.0/#sec-ordinaryhasinstance
@(private)
has_instance :: proc "contextless" (vm: ^VM, class, v: Value) -> (is: bool, ok: bool) {
	if !is_callable(class) {
		return false, true
	}
	if f := (^Function)(as_object(class)); f.native == bound_call {
		return instance_of(vm, v, f.data[0])
	}
	if !is_object(v) {
		return false, true
	}
	proto := get_name(vm, class, .Prototype) or_return
	if !is_object(proto) {
		return false, throw_type(vm, "Function has non-object prototype in instanceof check")
	}
	mark := vm.temps_count
	o := as_object(v)
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		o = proto_own(vm, o) or_return
		if o == nil || o == as_object(proto) {
			return o != nil, true
		}
	}
}

// -- Errors --

// Throws a value. It is always false, so a native ends with `return UNDEFINED, throw(vm, v)`.
throw :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if vm.error == .None {
		vm.exception = v
		vm.error = .Thrown
		vm.error_place = {}
	}
	return false
}

@(private)
error_new :: proc "contextless" (vm: ^VM, proto: Proto, message: string) -> ^Object {
	vm.fuel -= 5
	e := error_object_new(vm, vm.protos[proto])
	if e == nil {
		return nil
	}
	s := string_new(vm, message)
	if s == nil || entry_add(vm, e, vm.names[.Message], string_value(s), HIDDEN) == nil {
		return nil
	}
	return e
}

@(private)
throw_error :: proc "contextless" (vm: ^VM, proto: Proto, format: string, args: ..any) -> bool {
	if vm.error == .None {
		buffer: [240]u8
		if e := error_new(vm, proto, fmt.bprintf(buffer[:], format, ..args)); e != nil {
			throw(vm, object_value(e))
		}
	}
	return false
}

// With %s and %i, as lib:fmt has them
throw_type :: proc "contextless" (vm: ^VM, format: string, args: ..any) -> bool {
	return throw_error(vm, .Type_Error, format, ..args)
}

throw_range :: proc "contextless" (vm: ^VM, format: string, args: ..any) -> bool {
	return throw_error(vm, .Range_Error, format, ..args)
}

// For what is a DOMException in a browser. Without one it is an Error with the name that scripts look at.
@(private)
throw_named :: proc "contextless" (vm: ^VM, name, format: string, args: ..any) -> bool {
	if vm.host_error != nil && vm.error == .None {
		buffer: [240]u8
		if e, made := vm.host_error(vm, vm.host_user_ptr, name, fmt.bprintf(buffer[:], format, ..args)); made {
			return throw(vm, e)
		}
	}
	throw_error(vm, .Error, format, ..args)
	if vm.error == .Thrown {
		s := string_static(vm, name)
		(s != nil) or_return
		(entry_add(vm, as_object(vm.exception), vm.names[.Name], string_value(s), HIDDEN) != nil) or_return
	}
	return false
}

// Ends all of the script. No script can catch it.
@(private)
abort :: proc "contextless" (vm: ^VM, error: Error) -> bool {
	if vm.error <= .Thrown {
		vm.error = error
		vm.exception = UNDEFINED
		vm.error_place = {} // or it would be that of an error before, which was caught
	}
	return false
}

// Scripts can nest without end what recursion follows here. This keeps them within the part of the program's stack that
// is theirs.
@(private)
stack_check :: #force_inline proc "contextless" (vm: ^VM) -> bool {
	here: u8 = ---
	return uintptr(&here) > vm.stack_end || throw_too_deep(vm)
}

// Scripts do this on purpose and catch it, so it is an error like others, as in browsers. Making it takes more of the
// stack, and so does a native that calls nothing: up to 6 KiB were seen, and VM.stack_bytes leaves 16 KiB for that.
@(private)
throw_too_deep :: #force_no_inline proc "contextless" (vm: ^VM) -> bool {
	return throw_range(vm, "Maximum call stack size exceeded")
}

// For work that takes longer the more there is: about as much as so many instructions
burn :: proc "contextless" (vm: ^VM, count: int) -> bool {
	vm.fuel -= i64(count)
	return vm.fuel > 0 || fuel_more(vm)
}

// The host may let the script go on.
@(private)
fuel_more :: #force_no_inline proc "contextless" (vm: ^VM) -> bool {
	if vm.error > .Thrown {
		return false // It has ended already.
	}
	if vm.phase != .None {
		return true // What marks things for the host may count, but nobody is asked before the collection is through.
	}
	if vm.on_fuel != nil {
		if more := vm.on_fuel(vm.fuel_user_ptr); more > 0 {
			vm.fuel = more
			return true
		}
	}
	return abort(vm, .Timeout)
}