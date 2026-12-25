#+vet !unused-procedures
package js

import "base:intrinsics"
import "lib:fmt"
import "lib:math"

// Number and Math, and the functions of the global object that read text
// https://262.ecma-international.org/11.0/#sec-number-objects
// https://262.ecma-international.org/11.0/#sec-math-object
// https://262.ecma-international.org/11.0/#sec-function-properties-of-the-global-object

@(private="file", rodata)
NUMBER_METHODS := [?]Method {
	{"toExponential", number_to_exponential, 1},
	{"toFixed", number_to_fixed, 1},
	{"toLocaleString", number_to_locale_string, 0},
	{"toPrecision", number_to_precision, 1},
	{"toString", number_to_string, 1},
	{"valueOf", number_value_of, 0},
}

@(private="file", rodata)
NUMBER_STATICS := [?]Method {
	{"isFinite", number_is_finite, 1},
	{"isInteger", number_is_integer, 1},
	{"isNaN", number_is_nan, 1},
	{"isSafeInteger", number_is_safe_integer, 1},
}

@(private="file", rodata)
GLOBAL_METHODS := [?]Method {
	{"decodeURI", decode_uri, 1},
	{"decodeURIComponent", decode_uri_component, 1},
	{"encodeURI", encode_uri, 1},
	{"encodeURIComponent", encode_uri_component, 1},
	{"escape", escape, 1},
	{"eval", global_eval, 1},
	{"isFinite", global_is_finite, 1},
	{"isNaN", global_is_nan, 1},
	{"parseFloat", parse_float, 1},
	{"parseInt", parse_int, 2},
	{"unescape", unescape, 1},
}

@(private)
number_setup :: proc "contextless" (vm: ^VM) -> bool {
	methods_add(vm, vm.global, GLOBAL_METHODS[:]) or_return
	value_add(vm, vm.global, "NaN", number_value(math.NAN)) or_return
	value_add(vm, vm.global, "Infinity", float_value(math.INF)) or_return
	f := class_add(vm, "Number", number_make, 1, .Number, NUMBER_METHODS[:], NUMBER_STATICS[:]) or_return
	for name in ([2]string{"parseFloat", "parseInt"}) {
		method_share(vm, f, name, vm.global, key_of(vm, name) or_return) or_return

	}
	CONSTANTS := [?]struct {
		name:  string,
		value: f64,
	} {
		{"EPSILON", 0h3CB0000000000000}, {"MAX_SAFE_INTEGER", 1 << 53 - 1}, {"MIN_SAFE_INTEGER", -(1 << 53 - 1)},
		{"MAX_VALUE", 0h7FEFFFFFFFFFFFFF}, {"MIN_VALUE", 0h0000000000000001}, {"NaN", math.NAN},
		{"NEGATIVE_INFINITY", -math.INF}, {"POSITIVE_INFINITY", math.INF},
	}
	for c in CONSTANTS {
		value_add(vm, f, c.name, number_value(c.value)) or_return
	}
	return math_setup(vm)
}

// https://262.ecma-international.org/11.0/#sec-number-constructor-number-value
@(private="file")
number_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	number: f64
	if len(args) > 0 {
		v := to_numeric(vm, args[0]) or_return
		number = big_number(as_big(v)) if is_big(v) else as_number(v)
	}
	if new_target == UNDEFINED {
		return number_value(number), true
	}
	return wrapper_new(vm, number_value(number), .Number)
}

@(private="file")
this_number :: proc "contextless" (vm: ^VM, this: Value) -> (number: f64, ok: bool) {
	v := unwrap(this)
	if !is_number(v) {
		return 0, throw_type(vm, "Number.prototype method requires that 'this' be a Number")
	}
	return as_number(v), true
}

@(private="file")
number_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	number := this_number(vm, this) or_return
	return number_value(number), true
}

@(private="file")
number_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	number := this_number(vm, this) or_return
	radix := to_index(vm, arg(args, 0), 0, 100, 10) or_return
	if radix < 2 || radix > 36 {
		return UNDEFINED, throw_range(vm, "toString() radix must be between 2 and 36")
	}
	if radix == 10 || number != number || math.is_inf(number) {
		return number_string(vm, number_value(number))
	}
	burn(vm, 10 + number_text_cost(number) * 8) or_return // up to a thousand digits
	b := builder(vm)
	number_radix(&b, number, radix)
	return builder_done(&b)
}

@(private="file")
rounded :: proc "contextless" (vm: ^VM, this: Value, digits: Value, least, most: int, how: Rounding) -> (result: Value, ok: bool) {
	number := this_number(vm, this) or_return
	burn(vm, 40 + number_text_cost(number)) or_return
	count := to_index(vm, digits, -1, 1000) or_return
	buffer: [NUMBER_TEXT]u8
	text: string
	if how != .Fixed && (number != number || math.is_inf(number)) {
		text = number_text(buffer[:], number)
	} else {
		if count < least || count > most {
			return UNDEFINED, throw_range(vm, "Number of digits must be between %i and %i", least, most)
		}
		text = number_rounded(buffer[:], number, count, how)
	}
	s := string_new(vm, text)
	return string_value(s), s != nil
}

@(private="file")
number_to_fixed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return rounded(vm, this, arg(args, 0), 0, 100, .Fixed)
}

@(private="file")
number_to_precision :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if arg(args, 0) == UNDEFINED {
		return number_to_string(vm, this, nil)
	}
	return rounded(vm, this, args[0], 1, 100, .Precision)
}

@(private="file")
number_to_exponential :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	digits := arg(args, 0)
	if digits == UNDEFINED { // as many as it needs
		number := this_number(vm, this) or_return
		burn(vm, 400 + 17 * number_text_cost(number)) or_return
		buffer: [NUMBER_TEXT]u8
		for count in 0 ..= 16 {
			text := number_rounded(buffer[:], number, count, .Exponential)
			if back, _ := decimal_parse(text); back == number || count == 16 {
				digits = int_value(i32(count))
				break
			}
		}
	}
	return rounded(vm, this, digits, 0, 100, .Exponential)
}

// The specification leaves it to us: as in English, with at most three digits behind the point
// https://262.ecma-international.org/11.0/#sec-number.prototype.tolocalestring
@(private="file")
number_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	number := this_number(vm, this) or_return
	buffer: [NUMBER_TEXT]u8
	if math.is_inf(number) || number != number || abs(number) >= 1e21 {
		return number_string(vm, number_value(number))
	}
	text := number_rounded(buffer[:], abs(number), 3, .Fixed)
	point := len(text) - 4
	end := len(text)
	for end > point && (text[end - 1] == '0' || text[end - 1] == '.') {
		end -= 1
	}
	b := builder(vm)
	if number < 0 && text != "0.000" {
		put_unit(&b, '-')
	}
	for i in 0 ..< max(end, point) {
		if i > 0 && i < point && (point - i) % 3 == 0 {
			put_unit(&b, ',')
		}
		put_unit(&b, u16(text[i]))
	}
	return builder_done(&b)
}

@(private="file")
number_is_finite :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_number(v) && abs(as_number(v)) < math.INF), true
}

@(private="file")
number_is_nan :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_number(v) && as_number(v) != as_number(v)), true
}

@(private="file")
number_is_integer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_number(v) && abs(as_number(v)) < math.INF && math.trunc(as_number(v)) == as_number(v)), true
}

@(private="file")
number_is_safe_integer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_number(v) && abs(as_number(v)) < 1 << 53 && math.trunc(as_number(v)) == as_number(v)), true
}

@(private="file")
global_is_finite :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	number := to_number(vm, arg(args, 0)) or_return
	return bool_value(abs(number) < math.INF), true
}

@(private="file")
global_is_nan :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	number := to_number(vm, arg(args, 0)) or_return
	return bool_value(number != number), true
}

// -- From text --

// What of a string is ASCII, without the space in front of it. A number has nothing else.
@(private="file")
number_part :: proc "contextless" (vm: ^VM, v: Value, buffer: []u8) -> (text: string, ok: bool) {
	s := to_string(vm, v) or_return
	from, to := trimmed(vm, s)
	if .Wide not_in s.flags {
		return string(narrow(s)[from:to]), true
	}
	count := 0
	for at in from ..< to {
		if count == len(buffer) || unit_at(s, at) >= 0x80 {
			break
		}
		buffer[count] = u8(unit_at(s, at))
		count += 1
	}
	return string(buffer[:count]), true
}

// https://262.ecma-international.org/11.0/#sec-parsefloat-string
@(private="file")
parse_float :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if is_int(arg(args, 0)) {
		return args[0], true
	}
	buffer: [400]u8
	text := number_part(vm, arg(args, 0), buffer[:]) or_return
	burn(vm, number_parse_cost(text)) or_return
	number, size := decimal_parse(text)
	return number_value(number if size > 0 else math.NAN), burn(vm, len(text) >> 4)
}

// https://262.ecma-international.org/11.0/#sec-parseint-string-radix
@(private="file")
parse_int :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if is_int(arg(args, 0)) && arg(args, 1) == UNDEFINED {
		return args[0], true
	}
	buffer: [400]u8
	text := number_part(vm, arg(args, 0), buffer[:]) or_return
	number := to_int32(vm, arg(args, 1)) or_return
	radix := int(number)
	burn(vm, len(text) >> 4) or_return
	negative := false
	if text != "" && (text[0] == '-' || text[0] == '+') {
		negative = text[0] == '-'
		text = text[1:]
	}
	if (radix == 0 || radix == 16) && len(text) > 1 && text[0] == '0' && text[1] | 32 == 'x' {
		text = text[2:]
		radix = 16
	}
	radix = 10 if radix == 0 else radix
	if radix < 2 || radix > 36 {
		return number_value(math.NAN), true
	}
	f, size := radix_parse(text, radix)
	if size == 0 {
		return number_value(math.NAN), true
	}
	if radix == 10 && f >= 1 << 53 { // digit by digit it is not exact any more
		f, _ = decimal_parse(text[:size])
	}
	return number_value(-f if negative else f), true
}

// https://262.ecma-international.org/11.0/#sec-encode
@(private="file")
encode :: proc "contextless" (vm: ^VM, v: Value, plain: string) -> (result: Value, ok: bool) {
	DIGITS := "0123456789ABCDEF"
	s := to_string(vm, v) or_return
	burn(vm, int(s.length) >> 3) or_return
	b := builder(vm, int(s.length) + 16)
	next: for at := 0; at < int(s.length); {
		c, units := rune_at(s, at)
		at += units
		if c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' {
			put_unit(&b, u16(c))
			continue
		}
		for p in transmute([]u8)plain {
			if c == rune(p) {
				put_unit(&b, u16(c))
				continue next
			}
		}
		if c >= 0xD800 && c < 0xE000 {
			return UNDEFINED, throw_error(vm, .Uri_Error, "URI malformed")
		}
		bytes, size := fmt.utf8_put(c)
		for byte in bytes[:size] {
			put_unit(&b, '%')
			put_unit(&b, u16(DIGITS[byte >> 4]))
			put_unit(&b, u16(DIGITS[byte & 15]))
		}
	}
	return builder_done(&b)
}

@(private="file")
encode_uri :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return encode(vm, arg(args, 0), ";/?:@&=+$,-_.!~*'()#")
}

@(private="file")
encode_uri_component :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return encode(vm, arg(args, 0), "-_.!~*'()")
}

// What is in `left` stays as it is.
// https://262.ecma-international.org/11.0/#sec-decode
@(private="file")
decode :: proc "contextless" (vm: ^VM, v: Value, left: string) -> (result: Value, ok: bool) {
	s := to_string(vm, v) or_return
	burn(vm, int(s.length) >> 3) or_return
	b := builder(vm, int(s.length) + 16)
	next: for at := 0; at < int(s.length); {
		unit := unit_at(s, at)
		if unit != '%' {
			put_unit(&b, unit)
			at += 1
			continue
		}
		start := at
		bytes: [4]u8
		count, size := 0, 1
		for count < size {
			byte, is_byte := percent_byte(s, at)
			if !is_byte || count > 0 && byte & 0xC0 != 0x80 {
				return UNDEFINED, throw_error(vm, .Uri_Error, "URI malformed")
			}
			if count == 0 && byte >= 0x80 {
				size = 2 if byte & 0xE0 == 0xC0 else 3 if byte & 0xF0 == 0xE0 else 4
			}
			bytes[count] = byte
			count += 1
			at += 3
		}
		c, length := fmt.utf8_read(bytes[:size])
		if length != size {
			return UNDEFINED, throw_error(vm, .Uri_Error, "URI malformed")
		}
		for p in transmute([]u8)left {
			if c == rune(p) {
				put_part(&b, s, start, at)
				continue next
			}
		}
		put_rune(&b, c)
	}
	return builder_done(&b)
}

@(private)
percent_byte :: proc "contextless" (s: ^String, at: int) -> (byte: u8, ok: bool) {
	if at + 3 > int(s.length) || unit_at(s, at) != '%' {
		return
	}
	high, low := unit_at(s, at + 1), unit_at(s, at + 2)
	if high >= 0x80 || low >= 0x80 || digit_of(u8(high)) > 15 || digit_of(u8(low)) > 15 {
		return
	}
	return u8(digit_of(u8(high)) << 4 | digit_of(u8(low))), true
}

@(private="file")
decode_uri :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return decode(vm, arg(args, 0), ";/?:@&=+$,#")
}

@(private="file")
decode_uri_component :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return decode(vm, arg(args, 0), "")
}

// Before there was encodeURI
// https://262.ecma-international.org/11.0/#sec-escape-string
@(private="file")
escape :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	DIGITS := "0123456789ABCDEF"
	s := to_string(vm, arg(args, 0)) or_return
	burn(vm, int(s.length) >> 3) or_return
	b := builder(vm, int(s.length) + 16)
	for at in 0 ..< int(s.length) {
		c := unit_at(s, at)
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '@', '*', '_', '+', '-', '.', '/':
			put_unit(&b, c)
			continue
		}
		put_unit(&b, '%')
		if c > 0xFF {
			put_unit(&b, 'u')
			put_unit(&b, u16(DIGITS[c >> 12]))
			put_unit(&b, u16(DIGITS[c >> 8 & 15]))
		}
		put_unit(&b, u16(DIGITS[c >> 4 & 15]))
		put_unit(&b, u16(DIGITS[c & 15]))
	}
	return builder_done(&b)
}

// https://262.ecma-international.org/11.0/#sec-unescape-string
@(private="file")
unescape :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	burn(vm, int(s.length) >> 3) or_return
	b := builder(vm, int(s.length))
	next: for at := 0; at < int(s.length); at += 1 {
		c := unit_at(s, at)
		if c == '%' {
			first, digits := at + 1, 2
			if first < int(s.length) && unit_at(s, first) == 'u' {
				first, digits = at + 2, 4
			}
			unit := u16(0)
			for i in first ..< first + digits {
				digit := unit_at(s, i) if i < int(s.length) else 0
				if digit >= 0x80 || digit_of(u8(digit)) > 15 {
					put_unit(&b, c)
					continue next
				}
				unit = unit << 4 | u16(digit_of(u8(digit)))
			}
			c = unit
			at = first + digits - 1
		}
		put_unit(&b, c)
	}
	return builder_done(&b)
}

// -- Math --

@(private="file", rodata)
MATH_METHODS := [?]Method {
	{"atan2", math_atan2, 2},
	{"hypot", math_hypot, 2},
	{"imul", math_imul, 2},
	{"max", math_max, 2},
	{"min", math_min, 2},
	{"pow", math_pow, 2},
	{"random", math_random, 0},
	{"sumPrecise", math_sum_precise, 1},
}

// Those with one argument are all the same procedure.
@(private="file")
Math_Op :: enum u8 {
	Abs, Acos, Acosh, Asin, Asinh, Atan, Atanh, Cbrt, Ceil, Clz32, Cos, Cosh, Exp, Expm1, F16round, Floor, Fround, Log, Log10, Log1p, Log2,
	Round, Sign, Sin, Sinh, Sqrt, Tan, Tanh, Trunc,
}

@(private="file", rodata)
MATH_ONE := [Math_Op]Method {
	.Abs = {"abs", math_one, 1}, .Acos = {"acos", math_one, 1}, .Acosh = {"acosh", math_one, 1}, .Asin = {"asin", math_one, 1},
	.Asinh = {"asinh", math_one, 1}, .Atan = {"atan", math_one, 1}, .Atanh = {"atanh", math_one, 1}, .Cbrt = {"cbrt", math_one, 1},
	.Ceil = {"ceil", math_one, 1}, .Clz32 = {"clz32", math_one, 1}, .Cos = {"cos", math_one, 1}, .Cosh = {"cosh", math_one, 1},
	.Exp = {"exp", math_one, 1}, .Expm1 = {"expm1", math_one, 1}, .F16round = {"f16round", math_one, 1}, .Floor = {"floor", math_one, 1}, .Fround = {"fround", math_one, 1},
	.Log = {"log", math_one, 1}, .Log10 = {"log10", math_one, 1}, .Log1p = {"log1p", math_one, 1}, .Log2 = {"log2", math_one, 1},
	.Round = {"round", math_one, 1}, .Sign = {"sign", math_one, 1}, .Sin = {"sin", math_one, 1}, .Sinh = {"sinh", math_one, 1},
	.Sqrt = {"sqrt", math_one, 1}, .Tan = {"tan", math_one, 1}, .Tanh = {"tanh", math_one, 1}, .Trunc = {"trunc", math_one, 1},
}

@(private="file")
math_setup :: proc "contextless" (vm: ^VM) -> bool {
	o := namespace_add(vm, "Math", MATH_METHODS[:]) or_return
	for op in Math_Op {
		methods_add(vm, o, ([^]Method)(&MATH_ONE[op])[:1], int(op)) or_return
	}
	CONSTANTS := [?]struct {
		name:  string,
		value: f64,
	} {
		{"E", math.E}, {"LN10", 2.302585092994046}, {"LN2", 0.6931471805599453}, {"LOG10E", 0.4342944819032518},
		{"LOG2E", 1.4426950408889634}, {"PI", math.PI}, {"SQRT1_2", 0.7071067811865476}, {"SQRT2", 1.4142135623730951},
	}
	for c in CONSTANTS {
		value_add(vm, o, c.name, float_value(c.value)) or_return
	}
	return true
}

@(private="file")
math_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	op := Math_Op(as_int(vm.callee.data[0]))
	if v := arg(args, 0); is_int(v) && as_int(v) != min(i32) { // most of the time it is one already
		#partial switch op {
		case .Floor, .Ceil, .Round, .Trunc: return v, true
		case .Abs: return int_value(abs(as_int(v))), true
		}
	}
	x := to_number(vm, arg(args, 0)) or_return
	size := abs(x)
	switch op {
	case .Abs:   x = size
	case .Acos:  x = math.acos(x)
	case .Acosh: // by how far it is above 1, or little of it would be left near 1
		over := x - 1
		x = math.NAN if !(over >= 0) else math.log1p(over + math.sqrt(over * (over + 2))) if x < 1e150 else math.log(x) + math.log(f64(2))
	case .Asin:  x = math.asin(x) if x != 0 else x
	case .Asinh:
		if x != 0 && size < math.INF {
			x = math.copy_sign(math.log1p(size + size * size / (math.sqrt(size * size + 1) + 1)) if size < 1e150 else math.log(size) + math.log(f64(2)), x)
		}
	case .Atan:  x = math.atan(x) if x != 0 else x
	case .Atanh: x = math.copy_sign(0.5 * math.log1p(2 * size / (1 - size)) if size != 1 else math.INF, x) if x != 0 && size <= 1 else x if x == 0 else math.NAN
	case .Cbrt:  x = math.cbrt(x) if x != 0 else x
	case .Ceil:  x = math.ceil(x)
	case .Clz32: return int_value(i32(intrinsics.count_leading_zeros(u32(wrap_i32(x))))), true
	case .Cos:   x = math.cos(x)
	case .Cosh:  x = math.cosh(x)
	case .Exp:   x = math.exp(x)
	case .Expm1: x = math.expm1(x) if x != 0 else x
	case .Floor: x = math.floor(x)
	case .F16round: x = half_round(x)
	case .Fround: x = f64(f32(x))
	case .Log:   x = math.log(x)
	case .Log10: x = math.log10(x)
	case .Log1p: x = math.log1p(x) if x != 0 else x
	case .Log2:  x = math.log2(x)
	case .Round: // a half goes up, also below 0: https://262.ecma-international.org/11.0/#sec-math.round
		if size < 1 << 52 {
			whole := math.floor(x)
			x = math.copy_sign(whole + 1 if x - whole >= 0.5 else whole, x)
		}
	case .Sign:  x = math.copy_sign(1, x) if size > 0 else x
	case .Sin:   x = math.sin(x) if x != 0 else x
	case .Sinh:  x = math.sinh(x) if x != 0 else x
	case .Sqrt:  x = math.sqrt(x)
	case .Tan:   x = math.tan(x) if x != 0 else x
	case .Tanh:  x = math.tanh(x) if x != 0 else x
	case .Trunc: x = math.copy_sign(math.trunc(size), x)
	}
	return number_value(x), true
}

@(private="file")
two_numbers :: proc "contextless" (vm: ^VM, args: []Value) -> (x, y: f64, ok: bool) {
	x = to_number(vm, arg(args, 0)) or_return
	y = to_number(vm, arg(args, 1)) or_return
	return x, y, true
}

@(private="file")
math_atan2 :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	y, x := two_numbers(vm, args) or_return
	return number_value(math.atan2(y, x)), true
}

@(private="file")
math_pow :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	x, y := two_numbers(vm, args) or_return
	return number_value(power(x, y)), true
}

@(private="file")
math_imul :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	x, y := two_numbers(vm, args) or_return
	return int_value(wrap_i32(x) * wrap_i32(y)), true
}

@(private="file")
math_hypot :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	largest, sum := f64(0), f64(0)
	is_nan := false
	for &a in args { // which are ours, so each keeps what it was converted to
		x := to_number(vm, a) or_return
		a = float_value(x)
		is_nan |= x != x
		largest = max(largest, abs(x)) if x == x else largest
	}
	if largest == math.INF || largest == 0 || is_nan {
		return number_value(math.NAN if is_nan && largest != math.INF else largest), true
	}
	for a in args {
		sum += (as_number(a) / largest) * (as_number(a) / largest)
	}
	return number_value(largest * math.sqrt(sum)), true
}

@(private="file")
math_max :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	most := -math.INF
	for a in args {
		x := to_number(vm, a) or_return
		if x != x || most != most {
			most = math.NAN
		} else if x > most || x == 0 && most == 0 && !math.sign_bit(x) {
			most = x
		}
	}
	return number_value(most), true
}

@(private="file")
math_min :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	least := math.INF
	for a in args {
		x := to_number(vm, a) or_return
		if x != x || least != least {
			least = math.NAN
		} else if x < least || x == 0 && least == 0 && math.sign_bit(x) {
			least = x
		}
	}
	return number_value(least), true
}

@(private="file")
math_random :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return number_value(f64(math.random_next(&vm.random) >> 11) * 0h3CA0000000000000), true // 2^-53
}
