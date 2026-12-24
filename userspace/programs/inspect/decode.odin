package inspect

import "lib:fmt"

// What the bytes at the cursor are when they are read as numbers or as a character. Pure: no window, no state.

Reading :: enum u8 {
	U8,
	I8,
	Bits,
	Utf8,
	U16_Le,
	U16_Be,
	I16_Le,
	I16_Be,
	U32_Le,
	U32_Be,
	I32_Le,
	I32_Be,
	F32_Le,
	F32_Be,
	U64_Le,
	U64_Be,
	I64_Le,
	I64_Be,
	F64_Le,
	F64_Be,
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
	number :: proc "contextless" (bytes: []u8, count: int, big, signed: bool) -> (text: Text, ok: bool) {
		value := number_read(bytes, count, big) or_return
		signed_add(&text, value, uint(8 * count) if signed else 0)
		return text, true
	}
	switch reading {
	case .U8:     return number(bytes, 1, false, false)
	case .I8:     return number(bytes, 1, false, true)
	case .U16_Le: return number(bytes, 2, false, false)
	case .U16_Be: return number(bytes, 2, true, false)
	case .I16_Le: return number(bytes, 2, false, true)
	case .I16_Be: return number(bytes, 2, true, true)
	case .U32_Le: return number(bytes, 4, false, false)
	case .U32_Be: return number(bytes, 4, true, false)
	case .I32_Le: return number(bytes, 4, false, true)
	case .I32_Be: return number(bytes, 4, true, true)
	case .U64_Le: return number(bytes, 8, false, false)
	case .U64_Be: return number(bytes, 8, true, false)
	case .I64_Le: return number(bytes, 8, false, true)
	case .I64_Be: return number(bytes, 8, true, true)
	case .F32_Le, .F32_Be:
		value := number_read(bytes, 4, reading == .F32_Be) or_return
		text = f32_text(u32(value))
	case .F64_Le, .F64_Be:
		value := number_read(bytes, 8, reading == .F64_Be) or_return
		text = f64_text(value)
	case .Bits:
		value := number_read(bytes, 1, false) or_return
		for i in 0 ..< uint(8) {
			text_add(&text, "1" if value >> (7 - i) & 1 != 0 else "0")
			text_add(&text, " " if i == 3 else "")
		}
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
signed_add :: proc "contextless" (text: ^Text, value: u64, bits: uint) {
	value := value
	if bits > 0 && value >> (bits - 1) & 1 != 0 {
		text_add(text, "-")
		value = -value & (max(u64) >> (64 - bits))
	}
	buffer: [20]u8
	text_add(text, fmt.format_u64(&buffer, value))
}

// -- Floats --

/*
The shortest digits that lead back to the same number and to no other, worked out exactly: the value and the two
borders halfway to its neighbors are written out in decimal, and digits are added until the number is between
these. IEEE 754: an f32 is 1 bit of sign, 8 of exponent, and 23 of fraction, and an f64 is 1, 11, and 52.
*/
DIGITS_MOST :: 800 // 5 to the 1076 has 753, and 2^55 up to 17 more
SHORT_MOST  :: 17 // digits that are always enough for an f64

// 0.d0 d1 d2.. times 10 to the `point`. The first digit is not 0, nor is what follows the last.
@(private="file")
Decimal :: struct {
	digits: [DIGITS_MOST]u8,
	count:  int,
	point:  int,
}

f32_text :: proc "contextless" (bits: u32) -> Text {
	return float_text(u64(bits), 8, 23)
}

f64_text :: proc "contextless" (bits: u64) -> Text {
	return float_text(bits, 11, 52)
}

@(private="file")
float_text :: proc "contextless" (bits: u64, exponent_bits, fraction_bits: uint) -> (text: Text) {
	exponent_most := 1 << exponent_bits - 1
	exponent := int(bits >> fraction_bits) & exponent_most
	fraction := bits & (1 << fraction_bits - 1)
	if exponent == exponent_most && fraction != 0 {
		text_add(&text, "nan")
		return
	}
	if bits >> (exponent_bits + fraction_bits) & 1 != 0 {
		text_add(&text, "-")
	}
	if exponent == exponent_most {
		text_add(&text, "inf")
		return
	}
	if exponent == 0 && fraction == 0 {
		text_add(&text, "0")
		return
	}
	// The value is `whole` times 2 to the `power`; the one below is only half as far away at a power of 2.
	whole := fraction if exponent == 0 else fraction | 1 << fraction_bits
	power := max(exponent, 1) - exponent_most / 2 - int(fraction_bits)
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
	decimal_write(&text, &short, 9 if fraction_bits == 23 else SHORT_MOST)
	return
}

// whole * 2^power. A power below 0 is one of 5 with the point moved, as 1/2 is 5/10.
@(private="file")
decimal_make :: proc "contextless" (whole: u64, power: int) -> (d: Decimal) {
	BASE :: 1_000_000_000 // of a limb: nine digits
	limbs: [DIGITS_MOST / 9 + 1]u32 // the last digits first
	count := 0
	for rest := whole; rest > 0; rest /= BASE {
		limbs[count] = u32(rest % BASE)
		count += 1
	}
	factor, most := u64(2), 29 // as many of them at a time as are below 2^32
	if power < 0 {
		factor, most = 5, 13
	}
	for left := abs(power); left > 0; {
		times := min(left, most)
		left -= times
		by := u64(1)
		for _ in 0 ..< times {
			by *= factor
		}
		carry := u64(0)
		for &limb in limbs[:count] {
			product := u64(limb) * by + carry
			limb, carry = u32(product % BASE), product / BASE
		}
		for ; carry > 0; carry /= BASE {
			limbs[count] = u32(carry % BASE)
			count += 1
		}
	}
	#reverse for limb in limbs[:count] {
		rest := limb
		for unit := u32(BASE / 10); unit > 0; unit /= 10 {
			digit := u8(rest / unit)
			rest %= unit
			if d.count > 0 || digit > 0 {
				d.digits[d.count] = digit
				d.count += 1
			}
		}
	}
	d.point = d.count + min(power, 0)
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
	d.count, d.point = min(count, from.count), from.point // not all of it, as few digits are ever wanted
	copy(d.digits[:d.count], from.digits[:])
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
decimal_write :: proc "contextless" (text: ^Text, d: ^Decimal, most: int) {
	digits: [SHORT_MOST]u8
	for i in 0 ..< d.count {
		digits[i] = d.digits[i] + '0'
	}
	all, zeroes := string(digits[:d.count]), "0000000000000000"
	switch {
	case d.point > most || d.point < -3:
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
