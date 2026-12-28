#+vet !unused-procedures
package lib_formulas

import "base:intrinsics"
import "lib:fmt"
import "lib:math"

// Numbers from text and to text

DIGITS_MOST   :: 15 // so many of any decimal number survive in an f64, so 0.1 + 0.2 is 0.3
DIGITS_LIMIT  :: u64(1e15) // 10^DIGITS_MOST
PLAIN_LEAST   :: -6 // our choice: below 10^-6 and from 10^15 on there is an exponent
FORMAT_BYTES  :: 96 // for any result: 64 bits, 15 gaps and a prefix

Base :: enum u8 {
	Dec,
	Hex,
	Oct,
	Bin,
}

// bits * 2^exponent, where the highest bit is set. Each step below loses less than 2^-124 of it, and it takes at most
// 400 of them, so what is left is far more than the 53 bits of an f64.
@(private="file")
Wide :: struct {
	bits:     u128,
	exponent: int,
}

@(private="file")
wide_make :: proc "contextless" (bits: u128, exponent: int) -> Wide {
	zeroes := int(intrinsics.count_leading_zeros(bits))
	return {bits << uint(zeroes), exponent - zeroes}
}

@(private="file")
ten_multiply :: proc "contextless" (w: Wide) -> Wide {
	eighth := w.bits >> 3 // so that there is room for 5 of them
	return wide_make(eighth + eighth << 2, w.exponent + 4)
}

// Long division by 5, with digits of 32 bits
@(private="file")
ten_divide :: proc "contextless" (w: Wide) -> Wide {
	quotient: u128
	rest: u64
	for shift := 96; shift >= 0; shift -= 32 {
		part := rest << 32 | u64(w.bits >> uint(shift)) & 0xFFFF_FFFF
		quotient |= u128(part / 5) << uint(shift)
		rest = part % 5
	}
	return wide_make(quotient, w.exponent - 1)
}

// digits * 10^exponent, or infinity
number_from_decimal :: proc "contextless" (digits: u64, exponent: int) -> f64 {
	if digits == 0 {
		return 0
	}
	left := clamp(exponent, -400, 400) // beyond that it is 0 or infinity for any digits
	w := wide_make(u128(digits), 0)
	for ; left > 0; left -= 1 {
		w = ten_multiply(w)
	}
	for ; left < 0; left += 1 {
		w = ten_divide(w)
	}
	top := u64(w.bits >> 64) | (1 if u64(w.bits) != 0 else 0) // the last bit only tells on which side of the middle it is
	power := w.exponent + 64
	drop := uint(max(-1074 - power, 0)) // of the 64 bits, more than usual if it is one of the smallest numbers
	if drop <= 11 {
		return math.ldexp(f64(top), power)
	}
	if drop > 64 {
		return 0
	}
	// Rounded here, and only once: a half goes to the even number.
	kept, behind := top >> drop, top << (64 - drop)
	if behind > 1 << 63 || behind == 1 << 63 && kept & 1 == 1 {
		kept += 1
	}
	return math.ldexp(f64(kept), -1074)
}

// Whether it is a number at all, and not what a sum of two huge ones comes to
@(private)
is_finite :: proc "contextless" (number: f64) -> bool {
	return abs(number) <= max(f64)
}

// The first digits of a number above 0, rounded: number = digits / 10^(DIGITS_MOST - 1) * 10^exponent. One that is not
// finite has the largest of all.
@(private)
number_to_decimal :: proc "contextless" (number: f64) -> (digits: u64, exponent: int) {
	if !is_finite(number) {
		return DIGITS_LIMIT - 1, 308
	}
	fraction, power := math.frexp(number)
	w := wide_make(u128(u64(fraction * (1 << 53))), power - 53)
	exponent = DIGITS_MOST - 1
	for w.exponent + 128 > 50 || whole_of(w) >= DIGITS_LIMIT { // 10^15 has 50 bits
		w = ten_divide(w)
		exponent += 1
	}
	for whole_of(w) < DIGITS_LIMIT / 10 {
		w = ten_multiply(w)
		exponent -= 1
	}
	digits = whole_of(w)
	behind := u64(w.bits << uint(w.exponent + 128) >> 64)
	if behind >= 1 << 63 - 1 << 8 { // half, or as close to it as only the steps can have made it
		digits += 1
	}
	if digits == DIGITS_LIMIT {
		digits, exponent = digits / 10, exponent + 1
	}
	return
}

// What is in front of the point, for a number below 2^64
@(private="file")
whole_of :: proc "contextless" (w: Wide) -> u64 {
	shift := -w.exponent
	return u64(w.bits >> uint(shift)) if shift < 128 else 0
}

@(private="file")
Output :: struct {
	bytes: ^[FORMAT_BYTES]u8,
	count: int,
}

@(private="file")
add :: proc "contextless" (o: ^Output, text: string) {
	o.count += copy(o.bytes[o.count:], text)
}

// The shortest text that has the first 15 digits, such as 0.3, -12.5 or 1.5e-7. evaluate reads all of them.
// What is not finite is an error.
number_format :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, number: f64) -> string {
	if number == 0 { // -0 too
		return "0"
	}
	if !is_finite(number) {
		return error_code(.Too_Large)
	}
	o := Output{bytes = buffer}
	add(&o, "-" if number < 0 else "")
	value, exponent := number_to_decimal(abs(number))
	for value % 10 == 0 {
		value /= 10
	}
	digits_buffer: [20]u8
	digits := fmt.format_u64(&digits_buffer, value)
	plain := exponent >= PLAIN_LEAST && exponent < DIGITS_MOST
	whole := exponent + 1 if plain else 1 // digits in front of the point
	if whole <= 0 {
		add(&o, "0.")
		for _ in whole ..< 0 {
			add(&o, "0")
		}
		add(&o, digits)
	} else {
		add(&o, digits[:min(whole, len(digits))])
		for _ in len(digits) ..< whole {
			add(&o, "0")
		}
		if len(digits) > whole {
			add(&o, ".")
			add(&o, digits[whole:])
		}
	}
	if !plain {
		add(&o, "e-" if exponent < 0 else "e")
		add(&o, fmt.format_u64(&digits_buffer, u64(abs(exponent))))
	}
	return string(buffer[:o.count])
}

// With a prefix, as evaluate reads it. Or `grouped` for the eye: without one, a gap after each 4 digits, and all
// digits that the width has in Bin.
bits_format :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, bits: u64, width: uint, signed: bool, base: Base, grouped := false) -> string {
	o := Output{bytes = buffer}
	digits_buffer: [64]u8
	shift: uint
	switch base {
	case .Dec:
		negative := is_negative(bits, width, signed)
		add(&o, "-" if negative else "")
		decimal: [20]u8
		add(&o, fmt.format_u64(&decimal, -bits & mask(width) if negative else bits))
		return string(buffer[:o.count])
	case .Hex: shift = 4
	case .Oct: shift = 3
	case .Bin: shift = 1
	}
	rest, first := bits, len(digits_buffer)
	least := int(width) if grouped && base == .Bin else 1
	for rest != 0 || len(digits_buffer) - first < least {
		digit := u8(rest & (1 << shift - 1))
		first -= 1
		digits_buffer[first] = digit + ('0' if digit < 10 else 'a' - 10)
		rest >>= shift
	}
	if !grouped {
		add(&o, "0x" if base == .Hex else "0o" if base == .Oct else "0b")
	}
	for i in first ..< len(digits_buffer) {
		if grouped && i > first && (len(digits_buffer) - i) % 4 == 0 {
			add(&o, " ")
		}
		add(&o, string(digits_buffer[i:i + 1]))
	}
	return string(buffer[:o.count])
}
