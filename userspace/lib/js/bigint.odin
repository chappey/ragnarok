#+vet !unused-procedures
package js

import "base:intrinsics"
import "lib:math"

/*
BigInt: whole numbers of any size. https://262.ecma-international.org/11.0/#sec-ecmascript-language-types-bigint-type

One is a block of the heap: a Header, and behind it `digit_count` digits in base 2^32, the lowest first. That base is the largest
whose products fit in a u64 with a carry. The highest digit is never 0, so 0 has none, and each number has one form. The sign
is the flag Negative. No digit changes once there is a Value of it, so nothing has to be copied.

Work that grows with the size takes fuel for each row of digits before it is done, so the host is asked in between. A block
that is only used here is noted in `VM.temps` like any other, and freed at once where it is not needed any more.
*/
Big_Int :: struct {
	using header: Header,
}

/*
Our choice: 2^20 bits, or 315,653 decimal digits. More is a RangeError. The largest one takes 128 KiB. Two whose product still
fits are multiplied in half a second, and writing the largest one in decimal takes two: four times the size would take 16
times as long. Numbers for cryptography have some thousands of bits.
*/
BIG_DIGITS_MOST :: 1 << 15

@(private="file")
BIG_DECIMALS_MOST :: 315_653 // of the largest one

@(private="file")
DIGIT_BITS :: 32

is_big :: #force_inline proc "contextless" (v: Value) -> bool {
	return tag_of(v) == u64(Tag.Big_Int)
}

as_big :: #force_inline proc "contextless" (v: Value) -> ^Big_Int {
	return (^Big_Int)(as_pointer(v))
}

@(private="file")
digits_of :: #force_inline proc "contextless" (b: ^Big_Int) -> []u32 {
	return ([^]u32)(uintptr(b) + size_of(Big_Int))[:b.digit_count]
}

@(private="file")
is_negative :: #force_inline proc "contextless" (b: ^Big_Int) -> bool {
	return .Negative in b.flags
}

// -- Making one --

@(private="file")
throw_too_big :: proc "contextless" (vm: ^VM) -> bool {
	return throw_range(vm, "Maximum BigInt size exceeded")
}

// All its digits are 0 and for the caller to fill in. `big_done` makes a Value of it. There can be one digit too many until
// then, as only the result says whether it is needed.
@(private="file")
big_new :: proc "contextless" (vm: ^VM, count: int) -> (b: ^Big_Int, ok: bool) {
	if count > BIG_DIGITS_MOST + 1 {
		return nil, throw_too_big(vm)
	}
	b = (^Big_Int)(block_new(vm, .Big_Int, size_of(Big_Int) + count * size_of(u32)))
	(b != nil) or_return
	b.digit_count = u32(count)
	return b, true
}

@(private="file")
big_done :: proc "contextless" (vm: ^VM, b: ^Big_Int, negative: bool) -> (v: Value, ok: bool) {
	count := len(trimmed_digits(digits_of(b)))
	if count > BIG_DIGITS_MOST {
		return UNDEFINED, throw_too_big(vm)
	}
	block_trim(vm, b, size_of(Big_Int) + count * size_of(u32))
	b.digit_count = u32(count)
	if negative && count > 0 {
		b.flags += {.Negative}
	}
	return pointer_value(.Big_Int, b), true
}

// For one that nothing refers to
@(private="file")
big_free :: proc "contextless" (vm: ^VM, b: ^Big_Int) {
	raw_free(vm, rawptr(uintptr(b) + size_of(Big_Int)))
}

@(private="file")
big_from_u64 :: proc "contextless" (vm: ^VM, size: u64, negative := false) -> (v: Value, ok: bool) {
	b := big_new(vm, 2) or_return
	digits := digits_of(b)
	digits[0], digits[1] = u32(size), u32(size >> 32)
	return big_done(vm, b, negative)
}

// A time of Temporal has more bits than 64.
@(private)
big_from_i128 :: proc "contextless" (vm: ^VM, number: i128) -> (v: Value, ok: bool) {
	b := big_new(vm, 4) or_return
	size := u128(abs(number))
	for &digit in digits_of(b) {
		digit = u32(size)
		size >>= 32
	}
	return big_done(vm, b, number < 0)
}

// False if it has 97 bits or more.
@(private)
big_i128 :: proc "contextless" (b: ^Big_Int) -> (number: i128, ok: bool) {
	if b.digit_count > 3 {
		return
	}
	#reverse for digit in digits_of(b) {
		number = number << 32 | i128(digit)
	}
	return -number if .Negative in b.flags else number, true
}

// -- Digits --

// Without the zeroes in front
@(private="file")
trimmed_digits :: proc "contextless" (digits: []u32) -> []u32 {
	count := len(digits)
	for count > 0 && digits[count - 1] == 0 {
		count -= 1
	}
	return digits[:count]
}

// Up to the highest bit that is set, of digits without zeroes in front
@(private="file")
bit_count :: proc "contextless" (digits: []u32) -> int {
	if len(digits) == 0 {
		return 0
	}
	return len(digits) * DIGIT_BITS - int(intrinsics.count_leading_zeros(digits[len(digits) - 1]))
}

// -1, 0 or 1, for digits without zeroes in front
@(private="file")
digits_order :: proc "contextless" (a, b: []u32) -> int {
	if len(a) != len(b) {
		return -1 if len(a) < len(b) else 1
	}
	for i := len(a) - 1; i >= 0; i -= 1 {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	return 0
}

// `a` is not shorter, and `into` has one digit more than it.
@(private="file")
digits_add :: proc "contextless" (into, a, b: []u32) {
	carry := u64(0)
	for digit, i in a {
		carry += u64(digit) + (u64(b[i]) if i < len(b) else 0)
		into[i] = u32(carry)
		carry >>= DIGIT_BITS
	}
	into[len(a)] = u32(carry)
}

// `a` is not smaller, and `into` as long as it.
@(private="file")
digits_subtract :: proc "contextless" (into, a, b: []u32) {
	borrow := u64(0)
	for digit, i in a {
		rest := u64(digit) - (u64(b[i]) if i < len(b) else 0) - borrow
		into[i] = u32(rest)
		borrow = rest >> 63
	}
}

// `into` is all 0, and has room for the digits of both.
@(private="file")
digits_multiply :: proc "contextless" (vm: ^VM, into, first, second: []u32) -> bool {
	a, b := first, second
	if len(a) > len(b) {
		a, b = b, a
	}
	for x, i in a {
		burn(vm, 1 + len(b) >> 4) or_return
		row := into[i:][:len(b)]
		carry := u64(0)
		for y, j in b {
			carry += u64(x) * u64(y) + u64(row[j])
			row[j] = u32(carry)
			carry >>= DIGIT_BITS
		}
		into[i + len(b)] = u32(carry)
	}
	return true
}

// In place
@(private="file")
digits_divide_one :: proc "contextless" (digits: []u32, by: u32) -> (rest: u32) {
	left := u64(0)
	#reverse for &digit in digits {
		left = left << DIGIT_BITS | u64(digit)
		digit = u32(left / u64(by))
		left %= u64(by)
	}
	return u32(left)
}

/*
Long division: Knuth's algorithm D. Both numbers are shifted so that the highest bit of `by` is set, which makes a guess from
two digits at most two too high. `by` has two digits at least, and `left` one more than the number that is divided, which may
be 0. The rest stays in it.
*/
@(private="file")
digits_divide :: proc "contextless" (vm: ^VM, into, left, by: []u32) -> bool {
	count := len(by)
	high, low := u64(by[count - 1]), u64(by[count - 2])
	for at := len(left) - count - 1; at >= 0; at -= 1 {
		burn(vm, 1 + count >> 4) or_return
		upper := u64(left[at + count]) << DIGIT_BITS | u64(left[at + count - 1])
		guess, rest := upper / high, upper % high
		for guess >> DIGIT_BITS != 0 || guess * low > rest << DIGIT_BITS | u64(left[at + count - 2]) {
			guess -= 1
			rest += high
			if rest >> DIGIT_BITS != 0 {
				break
			}
		}
		row := left[at:][:count]
		borrow := u64(0)
		for digit, i in by {
			product := guess * u64(digit) + borrow
			difference := u64(row[i]) - (product & 0xFFFF_FFFF)
			row[i] = u32(difference)
			borrow = product >> DIGIT_BITS + difference >> 63
		}
		top := u64(left[at + count]) - borrow
		if top >> 63 != 0 { // rare: it was one too high after all
			guess -= 1
			carry := u64(0)
			for digit, i in by {
				carry += u64(row[i]) + u64(digit)
				row[i] = u32(carry)
				carry >>= DIGIT_BITS
			}
			top += carry
		}
		left[at + count] = u32(top)
		into[at] = u32(guess)
	}
	return true
}

// By less than a digit. `into` can have one digit more than `from`, or be the same.
@(private="file")
digits_shift_left :: proc "contextless" (into, from: []u32, by: uint) {
	carry := u64(0)
	for digit, i in from {
		carry |= u64(digit) << by
		into[i] = u32(carry)
		carry >>= DIGIT_BITS
	}
	if len(into) > len(from) {
		into[len(from)] = u32(carry)
	}
}

@(private="file")
digits_shift_right :: proc "contextless" (into, from: []u32, by: uint) {
	for i in 0 ..< len(into) {
		upper := u64(from[i + 1]) if i + 1 < len(from) else 0
		into[i] = u32((upper << DIGIT_BITS | u64(from[i])) >> by)
	}
}

// Changes the sign of a number in two's complement, with as many bits as the digits have.
@(private="file")
digits_negate :: proc "contextless" (digits: []u32) {
	carry := u64(1)
	for &digit in digits {
		carry += u64(~digit)
		digit = u32(carry)
		carry >>= DIGIT_BITS
	}
}

// -- Numbers --

@(private)
FLOAT_DIGITS :: 32 // of the largest f64

// The whole part of a finite number, without its sign
@(private="file")
number_digits :: proc "contextless" (number: f64, buffer: ^[FLOAT_DIGITS + 1]u32) -> []u32 {
	bits := transmute(u64)number
	exponent := int(bits >> 52 & 0x7FF) - 1075
	mantissa := bits & (1 << 52 - 1) | 1 << 52
	if exponent <= 0 {
		mantissa = mantissa >> uint(-exponent) if exponent > -53 else 0
		exponent = 0
	}
	at, by := exponent / DIGIT_BITS, uint(exponent % DIGIT_BITS)
	low := mantissa << by
	buffer[at], buffer[at + 1] = u32(low), u32(low >> DIGIT_BITS)
	if by > 0 {
		buffer[at + 2] = u32(mantissa >> (64 - by))
	}
	return trimmed_digits(buffer[:])
}

// https://262.ecma-international.org/11.0/#sec-numbertobigint
@(private="file")
big_from_number :: proc "contextless" (vm: ^VM, number: f64) -> (v: Value, ok: bool) {
	if !(abs(number) < math.INF) || math.trunc(number) != number {
		buffer: [NUMBER_TEXT]u8
		return UNDEFINED, throw_range(vm, "The number %s cannot be converted to a BigInt because it is not an integer", number_text(buffer[:], number))
	}
	buffer: [FLOAT_DIGITS + 1]u32
	digits := number_digits(number, &buffer)
	b := big_new(vm, len(digits)) or_return
	copy(digits_of(b), digits)
	return big_done(vm, b, number < 0)
}

// The nearest number, and the even one in the middle between two
// https://262.ecma-international.org/11.0/#sec-number-constructor-number-value
@(private)
big_number :: proc "contextless" (b: ^Big_Int) -> f64 {
	digits := digits_of(b)
	count := bit_count(digits)
	if count > 1024 {
		return -math.INF if is_negative(b) else math.INF
	}
	buffer: [3]u32 // the upper 64 bits, and what else those three digits have
	for i in 0 ..< min(len(digits), 3) {
		buffer[2 - i] = digits[len(digits) - 1 - i]
	}
	if len(digits) == 0 {
		return 0
	}
	by := uint(intrinsics.count_leading_zeros(buffer[2]))
	upper := (u64(buffer[2]) << DIGIT_BITS | u64(buffer[1])) << by | u64(buffer[0]) << by >> DIGIT_BITS
	has_more := buffer[0] << by != 0
	for i := len(digits) - 4; i >= 0 && !has_more; i -= 1 {
		has_more = digits[i] != 0
	}
	// Bits that an f64 has no room for only matter in that there are some.
	size := f64(upper | u64(has_more)) * transmute(f64)(u64(1023 + count - 64) << 52)
	return -size if is_negative(b) else size
}

// Of all 64 bits, for an array or a DataView. The highest is the sign if it `is_signed`.
@(private)
big_from_bits :: proc "contextless" (vm: ^VM, bits: u64, is_signed: bool) -> (v: Value, ok: bool) {
	negative := is_signed && bits >> 63 == 1
	return big_from_u64(vm, -bits if negative else bits, negative)
}

// Modulo 2^64
// https://262.ecma-international.org/11.0/#sec-tobigint64
@(private)
big_low :: proc "contextless" (b: ^Big_Int) -> u64 {
	digits := digits_of(b)
	low := u64(digits[0]) if len(digits) > 0 else 0
	low |= u64(digits[1]) << DIGIT_BITS if len(digits) > 1 else 0
	return -low if is_negative(b) else low
}

// -- Converting --

// https://262.ecma-international.org/11.0/#sec-tonumeric
@(private)
to_numeric :: proc "contextless" (vm: ^VM, v: Value) -> (numeric: Value, ok: bool) {
	if is_number(v) || is_big(v) {
		return v, true
	}
	primitive := to_primitive(vm, v, .Number) or_return
	if is_big(primitive) {
		return primitive, true
	}
	number := to_number(vm, primitive) or_return
	return number_value(number), true
}

// https://262.ecma-international.org/11.0/#sec-tobigint
@(private)
to_big :: proc "contextless" (vm: ^VM, v: Value) -> (big: Value, ok: bool) {
	primitive := to_primitive(vm, v, .Number) or_return
	switch {
	case is_big(primitive):  return primitive, true
	case is_bool(primitive): return big_from_u64(vm, u64(primitive == TRUE))
	case is_string(primitive):
		big = string_big(vm, as_string(primitive)) or_return
		if big == HOLE {
			buffer: [64]u8
			return UNDEFINED, throw_error(vm, .Syntax_Error, "Cannot convert %s to a BigInt", string_text(as_string(primitive), buffer[:]))
		}
		return big, true
	}
	buffer: [64]u8
	return UNDEFINED, throw_type(vm, "Cannot convert %s to a BigInt", value_text(primitive, buffer[:]))
}

// HOLE if it is not one
// https://262.ecma-international.org/11.0/#sec-stringtobigint
@(private="file")
string_big :: proc "contextless" (vm: ^VM, s: ^String) -> (v: Value, ok: bool) {
	keep(vm, string_value(s))
	from, to := trimmed(vm, s)
	burn(vm, (to - from) >> 4) or_return
	text: string
	bytes: [^]u8
	if .Wide in s.flags {
		bytes = raw_new(vm, u8, to - from)
		(bytes != nil) or_return
		for i in from ..< to {
			bytes[i - from] = u8(min(unit_at(s, i), 0x7F))
		}
		text = string(bytes[:to - from])
	} else {
		text = string(narrow(s)[from:to])
	}
	defer raw_free(vm, bytes)
	radix, negative := radix_prefix(text), false
	if radix != 0 {
		text = text[2:]
	} else {
		if text == "" {
			return big_from_u64(vm, 0)
		}
		radix = 10
		negative = text[0] == '-'
		if negative || text[0] == '+' {
			text = text[1:]
		}
	}
	if !digits_check(text, radix, false) {
		return HOLE, true
	}
	return big_parse(vm, text, radix, negative)
}

// Whether there are only digits, at least one, and separators between two of them if those are allowed
@(private="file")
digits_check :: proc "contextless" (text: string, radix: int, separated: bool) -> bool {
	was_digit := false
	for c in transmute([]u8)text {
		is_digit := digit_of(c) < radix
		if !is_digit && !(separated && was_digit && c == '_') {
			return false
		}
		was_digit = is_digit
	}
	return was_digit
}

// From digits that `digits_check` has seen. Separators do not count.
@(private="file")
big_parse :: proc "contextless" (vm: ^VM, text: string, radix: int, negative: bool) -> (v: Value, ok: bool) {
	from, count := 0, 0
	for from < len(text) && (text[from] == '0' || text[from] == '_') {
		from += 1
	}
	for c in transmute([]u8)text[from:] {
		count += int(c != '_')
	}
	if radix == 10 {
		if count > BIG_DECIMALS_MOST {
			return UNDEFINED, throw_too_big(vm)
		}
		// Each takes less than 10 / 3 bits.
		b := big_new(vm, min((count * 10 / 3) / DIGIT_BITS + 1, BIG_DIGITS_MOST + 1)) or_return
		digits, used := digits_of(b), 0
		for at := from; at < len(text); {
			part, scale := u32(0), u32(1)
			for ; at < len(text) && scale < 1e9; at += 1 {
				if text[at] != '_' {
					part = part * 10 + u32(text[at] - '0')
					scale *= 10
				}
			}
			burn(vm, 1 + used >> 4) or_return
			carry := u64(part)
			for &digit in digits[:used] {
				carry += u64(digit) * u64(scale)
				digit = u32(carry)
				carry >>= DIGIT_BITS
			}
			if carry != 0 {
				if used == len(digits) {
					return UNDEFINED, throw_too_big(vm)
				}
				digits[used] = u32(carry)
				used += 1
			}
		}
		return big_done(vm, b, negative)
	}
	bits := int(intrinsics.count_trailing_zeros(radix))
	burn(vm, count >> 2) or_return
	b := big_new(vm, (count * bits + DIGIT_BITS - 1) / DIGIT_BITS) or_return
	digits, at := digits_of(b), 0
	#reverse for c in transmute([]u8)text[from:] {
		if c == '_' {
			continue
		}
		part := u64(digit_of(c)) << uint(at % DIGIT_BITS)
		digits[at / DIGIT_BITS] |= u32(part)
		if part >> DIGIT_BITS != 0 { // of base 8, where a digit can lie across two
			digits[at / DIGIT_BITS + 1] |= u32(part >> DIGIT_BITS)
		}
		at += bits
	}
	return big_done(vm, b, negative)
}

/*
Reads a number that ends with n. Not `is_there` if the one at this place does not, and then nothing has changed. The
separators are of a later edition: https://262.ecma-international.org/16.0/#sec-literals-numeric-literals
*/
@(private)
big_literal :: proc "contextless" (l: ^Lexer) -> (is_there: bool) {
	end := l.at
	scan: for ; end < len(l.source); end += 1 {
		switch l.source[end] {
		case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z', '_':
		case: break scan
		}
	}
	if end == l.at || l.source[end - 1] != 'n' {
		return false
	}
	text := l.source[l.at:end - 1]
	radix := radix_prefix(text)
	if radix != 0 {
		text = text[2:]
	} else {
		radix = 10
	}
	if !digits_check(text, radix, true) || radix == 10 && len(text) > 1 && text[0] == '0' {
		lexer_fail(l, "Invalid or unexpected token")
		return true
	}
	burn(l.vm, len(text) >> 4) // Making it ends if there is none left.
	v, ok := big_parse(l.vm, text, radix, false)
	if !ok {
		lexer_fail(l, "") // It has thrown its own error.
		return true
	}
	l.at = end
	l.value = v
	return true
}

// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-tostring
@(private)
big_text :: proc "contextless" (vm: ^VM, b: ^Big_Int, radix := 10) -> (s: ^String, ok: bool) {
	DIGITS := "0123456789abcdefghijklmnopqrstuvwxyz"
	keep_block(vm, b)
	count := bit_count(digits_of(b))
	if count == 0 {
		return vm.characters['0'], true
	}
	bits := DIGIT_BITS - 1 - int(intrinsics.count_leading_zeros(u32(radix))) // that each digit has at least
	most := 1 + (count + bits - 1) / bits // with the sign
	s = string_reserve(vm, most, false)
	(s != nil) or_return
	into, at := narrow(s)[:most], most
	if 1 << uint(bits) == radix {
		burn(vm, most >> 3) or_return
		digits := digits_of(b)
		for from := 0; from < count; from += bits {
			i := from / DIGIT_BITS
			pair := u64(digits[i]) | (u64(digits[i + 1]) << DIGIT_BITS if i + 1 < len(digits) else 0)
			at -= 1
			into[at] = DIGITS[pair >> uint(from % DIGIT_BITS) & u64(radix - 1)]
		}
	} else {
		scale, places := radix, 1 // as many places at once as fit in a digit
		for scale * radix < 1 << DIGIT_BITS {
			scale *= radix
			places += 1
		}
		copied := raw_new(vm, u32, int(b.digit_count))
		(copied != nil) or_return
		digits := copied[:b.digit_count]
		copy(digits, digits_of(b))
		for len(digits) > 0 {
			burn(vm, 1 + len(digits) >> 3) or_return
			rest := int(digits_divide_one(digits, u32(scale)))
			digits = trimmed_digits(digits)
			for i := 0; i < places && (rest > 0 || len(digits) > 0); i += 1 {
				at -= 1
				into[at] = DIGITS[rest % radix]
				rest /= radix
			}
		}
		raw_free(vm, copied)
	}
	if is_negative(b) {
		at -= 1
		into[at] = '-'
	}
	s.data = &into[at]
	s.length = u32(most - at)
	return s, true
}

// -- Comparing --

@(private)
big_equal :: proc "contextless" (vm: ^VM, a, b: ^Big_Int) -> bool {
	if a.digit_count != b.digit_count || is_negative(a) != is_negative(b) {
		return false
	}
	vm.fuel -= i64(a.digit_count >> 6)
	return digits_order(digits_of(a), digits_of(b)) == 0
}

// The same for all that are equal. Whoever puts one into a table pays for it.
@(private)
big_hash :: proc "contextless" (b: ^Big_Int) -> u32 {
	hash := u64(is_negative(b))
	for digit in digits_of(b) {
		hash = (hash ~ u64(digit)) * 0x9E37_79B9_7F4A_7C15
		hash ~= hash >> 32
	}
	return hash_mix(hash)
}

/*
-1, 0 or 1 for two primitive values, one of which is a BigInt at least. Numbers are compared by what they are, not by what the
other would be rounded to. Not `is_order` if one is NaN, or a string that is no BigInt.
https://262.ecma-international.org/11.0/#sec-abstract-relational-comparison
https://262.ecma-international.org/11.0/#sec-abstract-equality-comparison
*/
@(private)
big_order :: proc "contextless" (vm: ^VM, first, second: Value) -> (order: int, is_order: bool, ok: bool) {
	values := [2]Value{first, second}
	for &v in values {
		if is_string(v) {
			v = string_big(vm, as_string(v)) or_return
			if v == HOLE {
				return 0, false, true
			}
		} else {
			v = to_numeric(vm, v) or_return
		}
	}
	a, b := values[0], values[1]
	if is_big(a) && is_big(b) {
		x, y := as_big(a), as_big(b)
		burn(vm, int(min(x.digit_count, y.digit_count)) >> 6) or_return
		if is_negative(x) != is_negative(y) {
			return -1 if is_negative(x) else 1, true, true
		}
		order = digits_order(digits_of(x), digits_of(y))
		return -order if is_negative(x) else order, true, true
	}
	if is_big(b) {
		order, is_order = number_order(as_big(b), as_number(a))
		return -order, is_order, true
	}
	order, is_order = number_order(as_big(a), as_number(b))
	return order, is_order, true
}

@(private="file")
number_order :: proc "contextless" (b: ^Big_Int, number: f64) -> (order: int, is_order: bool) {
	if number != number {
		return
	}
	if abs(number) == math.INF {
		return -1 if number > 0 else 1, true
	}
	sign := -1 if is_negative(b) else int(b.digit_count > 0)
	if other := int(number > 0) - int(number < 0); sign != other || sign == 0 {
		return -1 if sign < other else int(sign > other), true
	}
	buffer: [FLOAT_DIGITS + 1]u32
	order = digits_order(digits_of(b), number_digits(number, &buffer))
	if order == 0 && math.trunc(number) != number {
		order = -1
	}
	return order * sign, true
}

// -- Operators --

/*
Any operator that gives a number, for two values of which one is a BigInt at least. Both have been through `to_numeric`, and
something keeps them.
https://262.ecma-international.org/11.0/#sec-numeric-types
*/
@(private)
big_operate :: proc "contextless" (vm: ^VM, op: Op, first, second: Value) -> (result: Value, ok: bool) {
	if !is_big(first) || !is_big(second) {
		return UNDEFINED, throw_type(vm, "Cannot mix BigInt and other types, use explicit conversions")
	}
	a, b := as_big(first), as_big(second)
	#partial switch op {
	case .Add:         return big_add(vm, a, b, is_negative(b))
	case .Subtract:    return big_add(vm, a, b, !is_negative(b))
	case .Multiply:    return big_multiply(vm, a, b)
	case .Divide:      return big_divide(vm, a, b, false)
	case .Remainder:   return big_divide(vm, a, b, true)
	case .Power:       return big_power(vm, a, b)
	case .Shift_Left:  return big_shift(vm, a, b, false)
	case .Shift_Right: return big_shift(vm, a, b, true)
	case .Bit_And, .Bit_Or, .Bit_Xor: return big_bits(vm, op, a, b)
	}
	return UNDEFINED, throw_type(vm, "BigInts have no unsigned right shift, use >> instead")
}

// For ++, --, - and ~
@(private)
big_unary :: proc "contextless" (vm: ^VM, op: Op, v: Value) -> (result: Value, ok: bool) {
	a := as_big(v)
	#partial switch op {
	case .Negate:
		// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-unaryMinus
		burn(vm, int(a.digit_count) >> 6) or_return
		b := big_new(vm, int(a.digit_count)) or_return
		copy(digits_of(b), digits_of(a))
		return big_done(vm, b, !is_negative(a))
	case .Increment, .Increment_Local, .Decrement, .Decrement_Local, .Bit_Not:
		one := big_from_u64(vm, 1) or_return
		is_up := op == .Increment || op == .Increment_Local
		if op == .Bit_Not { // -a - 1: https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-bitwiseNOT
			sum := big_add(vm, a, as_big(one), false) or_return
			return big_unary(vm, .Negate, sum)
		}
		return big_add(vm, a, as_big(one), !is_up)
	}
	return v, true
}

// `b` counts as negative or not, whatever its sign.
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-add
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-subtract
@(private="file")
big_add :: proc "contextless" (vm: ^VM, first, second: ^Big_Int, second_negative: bool) -> (result: Value, ok: bool) {
	a, b := digits_of(first), digits_of(second)
	negative, other := is_negative(first), second_negative
	order := digits_order(a, b)
	if order < 0 {
		a, b, negative, other = b, a, other, negative
	}
	burn(vm, len(a) >> 5) or_return
	if negative == other {
		sum := big_new(vm, len(a) + 1) or_return
		digits_add(digits_of(sum), a, b)
		return big_done(vm, sum, negative)
	}
	if order == 0 {
		return big_from_u64(vm, 0)
	}
	difference := big_new(vm, len(a)) or_return
	digits_subtract(digits_of(difference), a, b)
	return big_done(vm, difference, negative)
}

// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-multiply
@(private="file")
big_multiply :: proc "contextless" (vm: ^VM, a, b: ^Big_Int) -> (result: Value, ok: bool) {
	if a.digit_count == 0 || b.digit_count == 0 {
		return big_from_u64(vm, 0)
	}
	product := big_new(vm, int(a.digit_count) + int(b.digit_count)) or_return
	digits_multiply(vm, digits_of(product), digits_of(a), digits_of(b)) or_return
	return big_done(vm, product, is_negative(a) != is_negative(b))
}

// Towards 0, and the rest has the sign of `a`.
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-divide
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-remainder
@(private="file")
big_divide :: proc "contextless" (vm: ^VM, a, b: ^Big_Int, wants_rest: bool) -> (result: Value, ok: bool) {
	if b.digit_count == 0 {
		return UNDEFINED, throw_range(vm, "Division by zero")
	}
	negative := is_negative(a) if wants_rest else is_negative(a) != is_negative(b)
	count := int(b.digit_count)
	if digits_order(digits_of(a), digits_of(b)) < 0 {
		return pointer_value(.Big_Int, a) if wants_rest else big_from_u64(vm, 0) or_return, true
	}
	if count == 1 {
		burn(vm, int(a.digit_count) >> 3) or_return
		quotient := big_new(vm, int(a.digit_count)) or_return
		copy(digits_of(quotient), digits_of(a))
		rest := digits_divide_one(digits_of(quotient), digits_of(b)[0])
		if wants_rest {
			digits_of(quotient)[0], quotient.digit_count = rest, 1
		}
		return big_done(vm, quotient, negative)
	}
	by := uint(intrinsics.count_leading_zeros(digits_of(b)[count - 1]))
	burn(vm, int(a.digit_count) >> 4) or_return
	left := big_new(vm, int(a.digit_count) + 1) or_return // which becomes the rest
	divisor := big_new(vm, count) or_return
	quotient := big_new(vm, int(a.digit_count) - count + 1) or_return
	digits_shift_left(digits_of(left), digits_of(a), by)
	digits_shift_left(digits_of(divisor), digits_of(b), by)
	digits_divide(vm, digits_of(quotient), digits_of(left), digits_of(divisor)) or_return
	big_free(vm, divisor)
	if !wants_rest {
		big_free(vm, left)
		return big_done(vm, quotient, negative)
	}
	big_free(vm, quotient)
	digits_shift_right(digits_of(left), digits_of(left), by)
	return big_done(vm, left, negative)
}

// By squaring, from the highest bit of the exponent down, so that nothing on the way is larger than the result
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-exponentiate
@(private="file")
big_power :: proc "contextless" (vm: ^VM, base, exponent: ^Big_Int) -> (result: Value, ok: bool) {
	if is_negative(exponent) {
		return UNDEFINED, throw_range(vm, "Exponent must be non-negative")
	}
	if exponent.digit_count == 0 {
		return big_from_u64(vm, 1)
	}
	count := bit_count(digits_of(base))
	is_odd := digits_of(exponent)[0] & 1 == 1
	if count <= 1 { // 0, 1 or -1
		return big_from_u64(vm, u64(count), is_negative(base) && is_odd)
	}
	times := int(digits_of(exponent)[0])
	if exponent.digit_count > 1 || (count - 1) * times >= BIG_DIGITS_MOST * DIGIT_BITS {
		return UNDEFINED, throw_too_big(vm)
	}
	result = pointer_value(.Big_Int, base)
	for bit := int(bits_for(u32(times))) - 2; bit >= 0; bit -= 1 {
		for by in ([2]Value{result, pointer_value(.Big_Int, base)}) {
			if by != result && times >> uint(bit) & 1 == 0 {
				continue
			}
			before := as_big(result)
			result = big_multiply(vm, before, as_big(by)) or_return
			if before != base {
				big_free(vm, before)
			}
		}
	}
	return result, true
}

// To the right it goes down, also below 0.
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-leftShift
// https://262.ecma-international.org/11.0/#sec-numeric-types-bigint-signedRightShift
@(private="file")
big_shift :: proc "contextless" (vm: ^VM, a, b: ^Big_Int, is_right: bool) -> (result: Value, ok: bool) {
	if a.digit_count == 0 || b.digit_count == 0 {
		return pointer_value(.Big_Int, a), true
	}
	FAR_ENOUGH :: (BIG_DIGITS_MOST + 1) * DIGIT_BITS // for anything to be gone, or too big
	by := FAR_ENOUGH if b.digit_count > 1 else min(int(digits_of(b)[0]), FAR_ENOUGH)
	whole, part := by / DIGIT_BITS, uint(by % DIGIT_BITS)
	from := digits_of(a)
	burn(vm, (len(from) + whole) >> 5) or_return
	if is_right == is_negative(b) {
		shifted := big_new(vm, len(from) + whole + 1) or_return
		digits_shift_left(digits_of(shifted)[whole:], from, part)
		return big_done(vm, shifted, is_negative(a))
	}
	if whole >= len(from) {
		return big_from_u64(vm, u64(is_negative(a)), is_negative(a))
	}
	shifted := big_new(vm, len(from) - whole + 1) or_return
	into := digits_of(shifted)
	digits_shift_right(into[:len(from) - whole], from[whole:], part)
	if is_negative(a) {
		has_lost := from[whole] & (1 << part - 1) != 0
		for digit in from[:whole] {
			has_lost |= digit != 0
		}
		if has_lost {
			digits_add(into, into[:len(from) - whole], {1})
		}
	}
	return big_done(vm, shifted, is_negative(a))
}

// The digit at a place of a number in two's complement, which goes on without end. `carry` begins as 1.
@(private="file")
complement_digit :: #force_inline proc "contextless" (b: ^Big_Int, at: int, carry: ^u64) -> u32 {
	digit := digits_of(b)[at] if at < int(b.digit_count) else 0
	if !is_negative(b) {
		return digit
	}
	carry^ += u64(~digit)
	digit = u32(carry^)
	carry^ >>= DIGIT_BITS
	return digit
}

// https://262.ecma-international.org/11.0/#sec-bigintbitwiseop
@(private="file")
big_bits :: proc "contextless" (vm: ^VM, op: Op, a, b: ^Big_Int) -> (result: Value, ok: bool) {
	combine :: #force_inline proc "contextless" (op: Op, x, y: u32) -> u32 {
		return x & y if op == .Bit_And else x | y if op == .Bit_Or else x ~ y
	}
	count := int(max(a.digit_count, b.digit_count)) + 1 // so that the highest bit is the sign
	burn(vm, count >> 4) or_return
	made := big_new(vm, count) or_return
	carry_a, carry_b := u64(1), u64(1)
	for &digit, i in digits_of(made) {
		digit = combine(op, complement_digit(a, i, &carry_a), complement_digit(b, i, &carry_b))
	}
	negative := combine(op, u32(is_negative(a)), u32(is_negative(b))) == 1
	if negative {
		digits_negate(digits_of(made))
	}
	return big_done(vm, made, negative)
}

// -- The class --
// https://262.ecma-international.org/11.0/#sec-bigint-objects

@(private="file", rodata)
BIG_METHODS := [?]Method {
	{"toLocaleString", big_to_locale_string, 0},
	{"toString", big_to_string, 0},
	{"valueOf", big_value_of, 0},
}

@(private="file", rodata)
BIG_STATICS := [?]Method{{"asIntN", big_as_int_n, 2}, {"asUintN", big_as_uint_n, 2}}

@(private)
big_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "BigInt", big_make, 1, .Big_Int, BIG_METHODS[:], BIG_STATICS[:]) or_return
	return tag_add(vm, vm.protos[.Big_Int], "BigInt")
}

// https://262.ecma-international.org/11.0/#sec-bigint-constructor-number-value
@(private="file")
big_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target != UNDEFINED {
		return UNDEFINED, throw_type(vm, "BigInt is not a constructor")
	}
	primitive := to_primitive(vm, arg(args, 0), .Number) or_return
	if is_number(primitive) {
		return big_from_number(vm, as_number(primitive))
	}
	return to_big(vm, primitive)
}

@(private="file")
big_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := unwrap(this)
	return v, is_big(v) || throw_type(vm, "BigInt.prototype method requires that 'this' be a BigInt")
}

// https://262.ecma-international.org/11.0/#sec-bigint.prototype.tostring
@(private="file")
big_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := big_value_of(vm, this, nil) or_return
	radix := to_index(vm, arg(args, 0), 0, 100, 10) or_return
	if radix < 2 || radix > 36 {
		return UNDEFINED, throw_range(vm, "toString() radix must be between 2 and 36")
	}
	s := big_text(vm, as_big(v), radix) or_return
	return string_value(s), true
}

// As in English, like that of a Number
// https://262.ecma-international.org/11.0/#sec-bigint.prototype.tolocalestring
@(private="file")
big_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := big_value_of(vm, this, nil) or_return
	s := big_text(vm, as_big(v)) or_return
	length := int(s.length)
	burn(vm, length >> 3) or_return
	b := builder(vm, length + length / 3)
	first := int(is_negative(as_big(v)))
	for i in 0 ..< length {
		if i > first && (length - i) % 3 == 0 {
			put_unit(&b, ',')
		}
		put_unit(&b, unit_at(s, i))
	}
	return builder_done(&b)
}

/*
The lowest bits of a number in two's complement, the highest of them as the sign if it `is_signed`. A number that has less than
these is the result itself, so only a negative one without a sign can become larger.
https://262.ecma-international.org/11.0/#sec-bigint.asintn
https://262.ecma-international.org/11.0/#sec-bigint.asuintn
*/
@(private="file")
big_wrap :: proc "contextless" (vm: ^VM, args: []Value, is_signed: bool) -> (result: Value, ok: bool) {
	bits := to_size(vm, arg(args, 0), "number of bits") or_return
	v := to_big(vm, arg(args, 1)) or_return
	a := as_big(v)
	used := bit_count(digits_of(a))
	if used < bits && (is_signed || !is_negative(a)) || a.digit_count == 0 {
		return v, true
	}
	if bits > BIG_DIGITS_MOST * DIGIT_BITS {
		return UNDEFINED, throw_too_big(vm)
	}
	count := (bits + DIGIT_BITS - 1) / DIGIT_BITS
	burn(vm, count >> 4) or_return
	b := big_new(vm, count) or_return
	if count == 0 {
		return big_done(vm, b, false)
	}
	digits := digits_of(b)
	carry := u64(1)
	for &digit, i in digits {
		digit = complement_digit(a, i, &carry)
	}
	mask := max(u32) >> uint(count * DIGIT_BITS - bits)
	negative := is_signed && digits[count - 1] >> uint((bits - 1) % DIGIT_BITS) & 1 == 1
	if negative {
		digits_negate(digits)
	}
	digits[count - 1] &= mask
	return big_done(vm, b, negative)
}

@(private="file")
big_as_int_n :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return big_wrap(vm, args, true)
}

@(private="file")
big_as_uint_n :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return big_wrap(vm, args, false)
}
