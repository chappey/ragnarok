package hexedit

import "lib:fmt"

// What the bytes at the cursor are when they are read as numbers or as a character. Pure: no window, no state.

Reading :: enum u8 {
	U8,
	I8,
	U16_Le,
	U16_Be,
	U32_Le,
	U32_Be,
	I32_Le,
	I32_Be,
	U64_Le,
	F32_Le,
	Utf8,
}

READING_BYTES :: 8 // the most that one of them needs

Text :: struct {
	bytes: [32]u8,
	count: int,
}

text_of :: proc "contextless" (t: ^Text) -> string {
	return string(t.bytes[:t.count])
}

text_add :: proc "contextless" (t: ^Text, part: string) {
	t.count += copy(t.bytes[t.count:], part)
}

// Digits in capitals, as many as the buffer has room for.
hex_format :: proc "contextless" (buffer: []u8, value: u64) -> string {
	value := value
	#reverse for &c in buffer {
		digit := u8(value & 15)
		c = digit + ('0' if digit < 10 else 'A' - 10)
		value >>= 4
	}
	return string(buffer)
}

// Reads the first of `bytes`. False if there are too few, or if they are no character.
reading_text :: proc "contextless" (reading: Reading, bytes: []u8) -> (text: Text, ok: bool) {
	switch reading {
	case .U8, .I8:
		value := number_read(bytes, 1, false) or_return
		signed_add(&text, value, 8 if reading == .I8 else 0)
	case .U16_Le, .U16_Be:
		value := number_read(bytes, 2, reading == .U16_Be) or_return
		signed_add(&text, value, 0)
	case .U32_Le, .U32_Be, .I32_Le, .I32_Be:
		value := number_read(bytes, 4, reading == .U32_Be || reading == .I32_Be) or_return
		signed_add(&text, value, 32 if reading == .I32_Le || reading == .I32_Be else 0)
	case .U64_Le:
		value := number_read(bytes, 8, false) or_return
		signed_add(&text, value, 0)
	case .F32_Le:
		value := number_read(bytes, 4, false) or_return
		text = f32_text(u32(value))
	case .Utf8:
		c, count := fmt.utf8_read(bytes)
		if count == 0 {
			return
		}
		text_add(&text, "U+")
		digits: [6]u8
		text_add(&text, hex_format(digits[:4 if c < 0x10000 else 5 if c < 0x100000 else 6], u64(c)))
		if c >= ' ' && !(c >= 0x7F && c < 0xA0) { // the others have no picture
			text_add(&text, " ")
			text_add(&text, string(bytes[:count]))
		}
	}
	return text, true
}

@(private="file")
number_read :: proc "contextless" (bytes: []u8, count: int, big: bool) -> (value: u64, ok: bool) {
	if len(bytes) < count {
		return
	}
	for i in 0 ..< count {
		value = value << 8 | u64(bytes[i if big else count - 1 - i])
	}
	return value, true
}

// With a sign if it has that many `bits`, in two's complement; 0: without.
@(private="file")
signed_add :: proc "contextless" (text: ^Text, value: u64, bits: uint) {
	value := value
	if bits > 0 && value >> (bits - 1) != 0 {
		text_add(text, "-")
		value = 1 << bits - value
	}
	buffer: [20]u8
	text_add(text, fmt.format_u64(&buffer, value))
}

// -- Floats --

/*
The shortest digits that lead back to the same f32 and to no other, worked out exactly: the value and the two
borders halfway to its neighbors are written out in decimal, and digits are added until the number is between
these. An f32 is 1 bit of sign, 8 of exponent, and 23 of fraction.
*/
DIGITS_MOST :: 128 // 25 bits times 5 to the 151 have 114
SHORT_MOST  :: 9 // digits that are always enough for an f32

// 0.d0 d1 d2.. times 10 to the `point`. The first digit is not 0, nor is what follows the last.
@(private="file")
Decimal :: struct {
	digits: [DIGITS_MOST]u8,
	count:  int,
	point:  int,
}

f32_text :: proc "contextless" (bits: u32) -> (text: Text) {
	exponent, fraction := int(bits >> 23 & 0xFF), u64(bits & 0x7F_FFFF)
	if exponent == 0xFF && fraction != 0 {
		text_add(&text, "nan")
		return
	}
	if bits >> 31 != 0 {
		text_add(&text, "-")
	}
	if exponent == 0xFF {
		text_add(&text, "inf")
		return
	}
	if exponent == 0 && fraction == 0 {
		text_add(&text, "0")
		return
	}
	// The value is `whole` times 2 to the `power`; the one below is only half as far away at a power of 2.
	whole := fraction if exponent == 0 else fraction | 1 << 23
	power := max(exponent, 1) - 150
	near := fraction == 0 && exponent > 1
	value := decimal_make(whole, power)
	low := decimal_make(4 * whole - (1 if near else 2), power - 2)
	high := decimal_make(4 * whole + 2, power - 2)
	even := whole & 1 == 0 // then the borders themselves are read as this value

	short := value
	for count in 1 ..= SHORT_MOST {
		up := false // to the nearer one, or if both are as near to the even one
		if count < value.count {
			next := value.digits[count]
			up = next > 5 || next == 5 && (count + 1 < value.count || value.digits[count - 1] & 1 != 0)
		}
		short = decimal_cut(&value, count, up)
		if decimal_between(&short, &low, &high, even) {
			break
		}
		short = decimal_cut(&value, count, !up)
		if decimal_between(&short, &low, &high, even) {
			break
		}
	}
	decimal_write(&text, &short)
	return
}

// whole * 2^power. A power below 0 is one of 5 with the point moved, as 1/2 is 5/10.
@(private="file")
decimal_make :: proc "contextless" (whole: u64, power: int) -> (d: Decimal) {
	buffer: [20]u8
	first := fmt.format_u64(&buffer, whole)
	reversed: [DIGITS_MOST]u8 // the last digit first
	count := len(first)
	for i in 0 ..< count {
		reversed[i] = first[count - 1 - i] - '0'
	}
	factor := u8(2 if power >= 0 else 5)
	for _ in 0 ..< abs(power) {
		carry := u8(0)
		for &digit in reversed[:count] {
			product := digit * factor + carry
			digit, carry = product % 10, product / 10
		}
		if carry > 0 {
			reversed[count] = carry
			count += 1
		}
	}
	d.count, d.point = count, count + min(power, 0)
	for i in 0 ..< count {
		d.digits[i] = reversed[count - 1 - i]
	}
	decimal_trim(&d)
	return
}

@(private="file")
decimal_trim :: proc "contextless" (d: ^Decimal) {
	for d.count > 0 && d.digits[d.count - 1] == 0 {
		d.count -= 1
	}
}

// Only the first `count` digits, or the next larger number with so many.
@(private="file")
decimal_cut :: proc "contextless" (from: ^Decimal, count: int, up: bool) -> (d: Decimal) {
	d = from^
	d.count = min(count, d.count)
	if up && count < from.count {
		for d.count > 0 && d.digits[d.count - 1] == 9 {
			d.count -= 1
		}
		if d.count == 0 { // 99 became 100
			d.digits[0], d.count, d.point = 1, 1, d.point + 1
		} else {
			d.digits[d.count - 1] += 1
		}
	}
	decimal_trim(&d)
	return
}

// Below 0 if a is the smaller one.
@(private="file")
decimal_compare :: proc "contextless" (a, b: ^Decimal) -> int {
	if a.point != b.point {
		return a.point - b.point
	}
	for i in 0 ..< min(a.count, b.count) {
		if a.digits[i] != b.digits[i] {
			return int(a.digits[i]) - int(b.digits[i])
		}
	}
	return a.count - b.count
}

@(private="file")
decimal_between :: proc "contextless" (d, low, high: ^Decimal, inclusive: bool) -> bool {
	least := 0 if inclusive else 1
	return decimal_compare(d, low) >= least && decimal_compare(high, d) >= least
}

// As 0.00125 or 1234.5, or as 1.5e-9 if it is very small or large.
@(private="file")
decimal_write :: proc "contextless" (text: ^Text, d: ^Decimal) {
	digits: [SHORT_MOST]u8
	for i in 0 ..< d.count {
		digits[i] = d.digits[i] + '0'
	}
	all, zeroes := string(digits[:d.count]), "00000000"
	switch {
	case d.point > SHORT_MOST || d.point < -3:
		text_add(text, all[:1])
		if len(all) > 1 {
			text_add(text, ".")
			text_add(text, all[1:])
		}
		exponent := d.point - 1
		text_add(text, "e-" if exponent < 0 else "e+")
		buffer: [20]u8
		text_add(text, fmt.format_u64(&buffer, u64(abs(exponent))))
	case d.point <= 0:
		text_add(text, "0.")
		text_add(text, zeroes[:-d.point])
		text_add(text, all)
	case d.point >= len(all):
		text_add(text, all)
		text_add(text, zeroes[:d.point - len(all)])
	case:
		text_add(text, all[:d.point])
		text_add(text, ".")
		text_add(text, all[d.point:])
	}
}
