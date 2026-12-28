#+vet !unused-procedures
package js

import "base:intrinsics"
import "lib:document/formulas"
import "lib:fmt"
import "lib:math"

// Numbers from text and to text

DIGITS_ALL  :: 800 // the most that an f64 or the middle of two can have, 768, in groups of 9
NUMBER_TEXT :: 128 // bytes for any number that number_text or number_fixed writes. The longest is 21 digits and 100 behind the point

// 0.digits * 10^point, exactly
@(private)
Decimal :: struct {
	digits: [DIGITS_ALL]u8, // from 0 to 9
	count:  int,
	point:  int,
}

// Of a finite number above 0. All of them end somewhere: a power of two below 1 is one of five with a point in it.
@(private="file")
decimal_exact :: proc "contextless" (d: ^Decimal, number: f64) {
	mantissa, exponent := number_parts(number)
	decimal_from_parts(d, mantissa, exponent)
}

// mantissa * 2^exponent = number, which is finite and not below 0
@(private="file")
number_parts :: proc "contextless" (number: f64) -> (mantissa: u64, exponent: int) {
	bits := transmute(u64)number
	mantissa, exponent = bits & (1 << 52 - 1), int(bits >> 52 & 0x7FF)
	if exponent == 0 {
		exponent = 1
	} else {
		mantissa |= 1 << 52
	}
	return mantissa, exponent - 1075
}

// Of a mantissa of up to 54 bits, not 0
@(private="file")
decimal_from_parts :: proc "contextless" (d: ^Decimal, from: u64, by: int) {
	mantissa, exponent := from, by
	zeroes := intrinsics.count_trailing_zeros(mantissa)
	mantissa >>= zeroes
	exponent += int(zeroes)

	limbs: [84]u32 // 2^1024 has 32 of them, 5^1075 * 2^54 has 80
	limbs[0], limbs[1] = u32(mantissa), u32(mantissa >> 32)
	count := 2
	multiply :: proc "contextless" (limbs: ^[84]u32, count: ^int, by: u32) {
		carry := u64(0)
		for &limb in limbs[:count^] {
			carry += u64(limb) * u64(by)
			limb = u32(carry)
			carry >>= 32
		}
		if carry != 0 {
			limbs[count^] = u32(carry)
			count^ += 1
		}
	}
	for left := exponent; left > 0; left -= 28 {
		multiply(&limbs, &count, 1 << uint(min(left, 28)))
	}
	for left := -exponent; left > 0; left -= 13 {
		by := u32(1)
		for _ in 0 ..< min(left, 13) {
			by *= 5
		}
		multiply(&limbs, &count, by)
	}

	at := len(d.digits)
	for count > 0 {
		rest := u64(0)
		for i := count - 1; i >= 0; i -= 1 {
			rest = rest << 32 | u64(limbs[i])
			limbs[i] = u32(rest / 1e9)
			rest %= 1e9
		}
		for count > 0 && limbs[count - 1] == 0 {
			count -= 1
		}
		for _ in 0 ..< 9 {
			at -= 1
			d.digits[at] = u8(rest % 10)
			rest /= 10
		}
	}
	for d.digits[at] == 0 {
		at += 1
	}
	d.count = copy(d.digits[:], d.digits[at:])
	d.point = d.count - max(-exponent, 0)
}

@(private="file")
Direction :: enum u8 {
	Near, // a half up
	Near_Even, // a half to the even digit
	Up,
}

// Rounds to so many digits. All behind them are 0 then, and one more than was there may be needed in front.
@(private="file")
decimal_round :: proc "contextless" (d: ^Decimal, digits: int, direction := Direction.Near) {
	if digits >= d.count {
		return
	}
	up := digits >= 0 && d.digits[digits] >= 5
	switch direction {
	case .Near:
	case .Near_Even:
		if up && digits > 0 && digits == d.count - 1 && d.digits[digits] == 5 && d.digits[digits - 1] & 1 == 0 {
			up = false
		}
	case .Up:        up = true
	}
	d.count = max(digits, 0)
	if !up {
		return
	}
	for i := d.count - 1; i >= 0; i -= 1 {
		if d.digits[i] < 9 {
			d.digits[i] += 1
			return
		}
		d.digits[i] = 0
	}
	copy(d.digits[1:], d.digits[:d.count])
	d.digits[0] = 1
	d.count += 1
	d.point += 1
}

@(private="file")
digit_put :: proc "contextless" (d: ^Decimal, buffer: []u8, at: ^int, index: int) {
	buffer[at^] = '0' + (d.digits[index] if index >= 0 && index < d.count else 0)
	at^ += 1
}

@(private="file")
exponent_put :: proc "contextless" (buffer: []u8, at: ^int, exponent: int) {
	digits: [20]u8
	at^ += copy(buffer[at^:], "e-" if exponent < 0 else "e+")
	at^ += copy(buffer[at^:], fmt.format_u64(&digits, u64(abs(exponent))))
}

// The digits in front of the point and `behind` after it
@(private="file")
plain_put :: proc "contextless" (d: ^Decimal, buffer: []u8, at: ^int, behind: int) {
	if d.point <= 0 {
		buffer[at^] = '0'
		at^ += 1
	}
	for i in 0 ..< d.point {
		digit_put(d, buffer, at, i)
	}
	if behind > 0 {
		buffer[at^] = '.'
		at^ += 1
		for i in 0 ..< behind {
			digit_put(d, buffer, at, d.point + i)
		}
	}
}

@(private="file")
special_text :: proc "contextless" (buffer: []u8, number: f64, at: ^int) -> bool {
	switch {
	case number != number: at^ = copy(buffer, "NaN")
	case number == math.INF: at^ = copy(buffer, "Infinity")
	case number == -math.INF: at^ = copy(buffer, "-Infinity")
	case number == 0: at^ = copy(buffer, "0")
	case: return false
	}
	return true
}

// The shortest digits that only this number has, and of two that are as close the even ones, as the specification advises and
// others do. The buffer has NUMBER_TEXT bytes.
// https://262.ecma-international.org/11.0/#sec-numeric-types-number-tostring
number_text :: proc "contextless" (buffer: []u8, number: f64) -> string {
	at := 0
	if special_text(buffer, number, &at) {
		return string(buffer[:at])
	}
	if whole, ok := whole_i32(number); ok {
		return integer_text(buffer, i64(whole))
	}
	size := abs(number)
	exact, d: Decimal
	decimal_exact(&exact, size)
	// 15 digits survive in any number but the smallest ones, so if fewer are enough, zeroes follow them.
	// The number below a power of two is only half as far from it as the one above, so what is rounded down may be too far
	// where what is rounded up is not.
	is_power := transmute(u64)size & (1 << 52 - 1) == 0
	search: for digits in (15 if size > 1e-290 else 1) ..= 17 {
		for direction in ([?]Direction{.Near_Even, .Up}) {
			if direction == .Up && !is_power {
				break
			}
			d = exact
			decimal_round(&d, digits, direction)
			value := u64(0)
			for i in 0 ..< d.count {
				value = value * 10 + u64(d.digits[i])
			}
			if digits == 17 || formulas.number_from_decimal(value, d.point - d.count) == size {
				break search
			}
		}
	}
	for d.count > 1 && d.digits[d.count - 1] == 0 {
		d.count -= 1
	}
	if number < 0 {
		buffer[at] = '-'
		at += 1
	}
	if d.point > -6 && d.point <= 21 {
		plain_put(&d, buffer, &at, max(d.count - d.point, 0))
		return string(buffer[:at])
	}
	digit_put(&d, buffer, &at, 0)
	if d.count > 1 {
		buffer[at] = '.'
		at += 1
		for i in 1 ..< d.count {
			digit_put(&d, buffer, &at, i)
		}
	}
	exponent_put(buffer, &at, d.point - 1)
	return string(buffer[:at])
}

@(private)
Rounding :: enum u8 {
	Fixed, // digits behind the point: https://262.ecma-international.org/11.0/#sec-number.prototype.tofixed
	Precision, // digits in all: https://262.ecma-international.org/11.0/#sec-number.prototype.toprecision
	// https://262.ecma-international.org/11.0/#sec-number.prototype.toexponential
	Exponential, // digits behind the point, and always with an exponent
}

// Rounded from all digits that the number has
@(private)
number_rounded :: proc "contextless" (buffer: []u8, number: f64, digits: int, how: Rounding) -> string {
	if abs(number) >= 1e21 && how == .Fixed {
		return number_text(buffer, number)
	}
	at := 0
	if number != 0 && special_text(buffer, number, &at) {
		return string(buffer[:at])
	}
	d := Decimal{point = 1}
	if number != 0 {
		decimal_exact(&d, abs(number))
		switch how {
		case .Fixed:       decimal_round(&d, d.point + digits)
		case .Precision:   decimal_round(&d, digits)
		case .Exponential: decimal_round(&d, digits + 1)
		}
	}
	if number < 0 {
		buffer[at] = '-'
		at += 1
	}
	if how == .Fixed {
		if d.count == 0 { // all of it was rounded away
			d.point = 0
		}
		plain_put(&d, buffer, &at, digits)
		return string(buffer[:at])
	}
	if how == .Precision && d.point > -6 && d.point <= digits {
		plain_put(&d, buffer, &at, digits - d.point)
		return string(buffer[:at])
	}
	digit_put(&d, buffer, &at, 0)
	if behind := digits - 1 if how == .Precision else digits; behind > 0 {
		buffer[at] = '.'
		at += 1
		for i in 1 ..= behind {
			digit_put(&d, buffer, &at, i)
		}
	}
	exponent_put(buffer, &at, d.point - 1)
	return string(buffer[:at])
}

// To another base than 10, with as many digits as tell the number from the next one. A fraction has at most 1100 digits.
@(private)
number_radix :: proc "contextless" (b: ^Builder, number: f64, radix: int) {
	DIGITS := "0123456789abcdefghijklmnopqrstuvwxyz"
	size := abs(number)
	whole, fraction := math.modf(size)
	digits: [2200]u8 // in the middle is the point
	first, last := len(digits) / 2, len(digits) / 2
	base := f64(radix)
	delta := max(0.5 * (transmute(f64)(transmute(u64)size + 1) - size), 0h0000000000000001)
	if fraction >= delta {
		for {
			fraction *= base
			delta *= base
			digit := int(fraction)
			digits[last] = u8(digit)
			last += 1
			fraction -= f64(digit)
			if (fraction > 0.5 || fraction == 0.5 && digit & 1 == 1) && fraction + delta > 1 {
				for { // round up, maybe into the whole part
					last -= 1
					if last < first {
						whole += 1
						last = first
						break
					}
					if int(digits[last]) + 1 < radix {
						digits[last] += 1
						last += 1
						break
					}
				}
				break
			}
			if fraction < delta || last == len(digits) {
				break
			}
		}
	}
	start := first
	for {
		rest := math.mod(whole, base)
		start -= 1
		digits[start] = u8(rest)
		whole = (whole - rest) / base
		if whole < 1 || start == 0 {
			break
		}
	}
	if number < 0 {
		put_unit(b, '-')
	}
	for i in start ..< last {
		if i == first {
			put_unit(b, '.')
		}
		put_unit(b, u16(DIGITS[digits[i]]))
	}
}

@(private)
integer_text :: proc "contextless" (buffer: []u8, number: i64) -> string {
	digits: [20]u8
	at := 0
	if number < 0 {
		buffer[0] = '-'
		at = 1
	}
	at += copy(buffer[at:], fmt.format_u64(&digits, u64(abs(number))))
	return string(buffer[:at])
}

// The decimal number that a text begins with, StrDecimalLiteral. `size` is 0 if there is none.
// https://262.ecma-international.org/11.0/#sec-tonumber-applied-to-the-string-type
@(private)
decimal_parse :: proc "contextless" (text: string) -> (number: f64, size: int) {
	at := 0
	negative := false
	if at < len(text) && (text[at] == '+' || text[at] == '-') {
		negative = text[at] == '-'
		at += 1
	}
	INFINITY :: "Infinity"
	if len(text) - at >= len(INFINITY) && text[at:at + len(INFINITY)] == INFINITY {
		return -math.INF if negative else math.INF, at + len(INFINITY)
	}
	digits := u64(0)
	exponent, count := 0, 0
	behind, is_cut := false, false
	start := at
	for ; at < len(text); at += 1 {
		c := text[at]
		if c == '.' && !behind {
			behind = true
			continue
		}
		if c < '0' || c > '9' {
			break
		}
		count += 1
		if digits < 1e18 { // 19 digits fit, and those behind them only matter for a value close to the middle of two numbers
			digits = digits * 10 + u64(c - '0')
			exponent -= int(behind)
		} else {
			exponent += int(!behind)
			is_cut ||= c != '0'
		}
	}
	if count == 0 {
		return
	}
	size = at
	if at < len(text) && (text[at] == 'e' || text[at] == 'E') {
		at += 1
		down := false
		if at < len(text) && (text[at] == '+' || text[at] == '-') {
			down = text[at] == '-'
			at += 1
		}
		if value, length := fmt.read_u64(text[at:]); length > 0 {
			by := int(min(value, 1 << 30))
			exponent += -by if down else by
			size = at + length
		}
	}
	if digits < 1 << 53 && exponent >= 0 && exponent <= 22 { // both are exact
		number = f64(digits) * TENS[exponent]
	} else if digits < 1 << 53 && exponent < 0 && exponent >= -22 {
		number = f64(digits) / TENS[-exponent]
	} else {
		number = formulas.number_from_decimal(digits, exponent)
		if is_cut && formulas.number_from_decimal(digits + 1, exponent) != number && is_past_middle(text[start:], 19 + exponent, number) {
			number = transmute(f64)(transmute(u64)number + 1) // the next one, or infinity
		}
	}
	return -number if negative else number, size
}

// Whether the digits of a text, 0.digits * 10^point without the zeroes in front, are nearer to the next number than to this one
@(private="file")
is_past_middle :: proc "contextless" (text: string, point: int, number: f64) -> bool {
	mantissa, exponent := number_parts(number)
	middle: Decimal
	decimal_from_parts(&middle, mantissa << 1 | 1, exponent - 1)
	if point != middle.point {
		return point > middle.point
	}
	for middle.digits[middle.count - 1] == 0 {
		middle.count -= 1
	}
	count := 0
	for c in transmute([]u8)text {
		if c == '.' || count == 0 && c == '0' {
			continue
		}
		if c < '0' || c > '9' {
			break
		}
		digit := middle.digits[count] if count < middle.count else 0
		if c - '0' != digit {
			return c - '0' > digit
		}
		count += 1
	}
	return count >= middle.count && mantissa & 1 == 1 // in the middle, to the even one
}

@(private="file", rodata)
TENS := [23]f64{1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22}

// Digits of a base up to 36, as far as they go
@(private)
radix_parse :: proc "contextless" (text: string, radix: int) -> (number: f64, size: int) {
	for size < len(text) {
		digit := digit_of(text[size])
		if digit >= radix {
			break
		}
		number = number * f64(radix) + f64(digit)
		size += 1
	}
	return
}

@(private)
digit_of :: proc "contextless" (c: u8) -> int {
	switch c {
	case '0' ..= '9': return int(c - '0')
	case 'a' ..= 'z': return int(c - 'a') + 10
	case 'A' ..= 'Z': return int(c - 'A') + 10
	}
	return 99
}