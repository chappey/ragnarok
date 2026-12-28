#+vet !unused-procedures
package lib_formulas

import "lib:fmt"
import "lib:math"

// Numbers from text and to text

DIGITS_MOST   :: math.DECIMAL_DIGITS // so 0.1 + 0.2 is 0.3
PLAIN_LEAST   :: -6 // our choice: below 10^-6 and from 10^15 on there is an exponent
FORMAT_BYTES  :: 96 // for any result: 64 bits, 15 gaps and a prefix

Base :: enum u8 {
	Dec,
	Hex,
	Oct,
	Bin,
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
	if !math.is_finite(number) {
		return error_code(.Too_Large)
	}
	o := Output{bytes = buffer}
	add(&o, "-" if number < 0 else "")
	value, exponent := math.to_decimal(abs(number))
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
