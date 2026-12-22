package net

import "lib:proto"

// Text for the client to show goes to the end of `data`; what does not fit is lost.

put :: proc "contextless" (text: string) {
	g_channel.data_count += u32(copy(g_channel.data[g_channel.data_count:], text))
}

put_number :: proc "contextless" (value: u64) {
	digits: [20]u8
	put(proto.format_u64(&digits, value))
}

put_hex :: proc "contextless" (value: u16, digits_least := 1) {
	digits: [4]u8
	at, left := len(digits), value
	for left != 0 || len(digits) - at < digits_least {
		at -= 1
		digit := u8(left & 15)
		digits[at] = digit + ('0' if digit < 10 else 'a' - 10)
		left >>= 4
	}
	put(string(digits[at:]))
}

put_mac :: proc "contextless" (mac: [6]u8) {
	for b, i in mac {
		put("" if i == 0 else ":")
		put_hex(u16(b), 2)
	}
}

// https://www.rfc-editor.org/rfc/rfc5952.html#section-4
put_address :: proc "contextless" (a: Address) {
	if is_v4(a) {
		for b, i in v4_of(a) {
			put("" if i == 0 else ".")
			put_number(u64(b))
		}
		return
	}
	// The longest run of zeroes, of at least two groups
	groups := transmute([8]u16be)a
	run_at, run := 8, 1
	for start in 0 ..< 8 {
		length := 0
		for start + length < 8 && groups[start + length] == 0 {
			length += 1
		}
		if length > run {
			run_at, run = start, length
		}
	}
	for i := 0; i < 8; i += 1 {
		if i == run_at {
			put("::")
			i += run - 1
			continue
		}
		put("" if i == 0 || i == run_at + run else ":")
		put_hex(u16(groups[i]))
	}
}

// https://www.rfc-editor.org/rfc/rfc4291.html#section-2.2, and four numbers with dots
address_parse :: proc "contextless" (text: string) -> (a: Address, ok: bool) {
	if v4, is := v4_parse(text); is {
		return mapped(v4), true
	}
	groups: [8]u16be
	count, gap := 0, -1
	rest := text
	if len(rest) >= 2 && rest[:2] == "::" {
		gap = 0
		rest = rest[2:]
	}
	for len(rest) > 0 {
		if count == 8 {
			return
		}
		value, digits := u32(0), 0
		for digits < len(rest) && rest[digits] != ':' {
			digit := hex_digit(rest[digits])
			if digit > 15 || digits == 4 {
				return
			}
			value = value << 4 | u32(digit)
			digits += 1
		}
		if digits == 0 {
			return
		}
		groups[count] = u16be(value)
		count += 1
		rest = rest[digits:]
		if len(rest) == 0 {
			break
		}
		rest = rest[1:]
		if len(rest) == 0 {
			return
		}
		if rest[0] == ':' {
			if gap >= 0 {
				return
			}
			gap = count
			rest = rest[1:]
		}
	}
	if gap < 0 {
		return transmute(Address)groups, count == 8
	}
	if count == 8 {
		return
	}
	for i in 0 ..< count - gap {
		groups[7 - i] = groups[count - 1 - i]
		groups[count - 1 - i] = 0
	}
	return transmute(Address)groups, true
}

v4_parse :: proc "contextless" (text: string) -> (a: [4]u8, ok: bool) {
	part, value, digits := 0, 0, 0
	for i in 0 ..= len(text) {
		if i == len(text) || text[i] == '.' {
			if digits == 0 || part == 4 {
				return
			}
			a[part] = u8(value)
			part += 1
			value, digits = 0, 0
			continue
		}
		if text[i] < '0' || text[i] > '9' {
			return
		}
		value = value * 10 + int(text[i] - '0')
		digits += 1
		if value > 255 {
			return
		}
	}
	return a, part == 4
}

// More than 15 if it is none
hex_digit :: proc "contextless" (c: u8) -> u8 {
	switch c {
	case '0' ..= '9': return c - '0'
	case 'a' ..= 'f': return c - 'a' + 10
	case 'A' ..= 'F': return c - 'A' + 10
	}
	return 255
}

lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

same :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower(a[i]) != lower(b[i]) {
			return false
		}
	}
	return true
}

find :: proc "contextless" (text: string, c: u8) -> int {
	for i in 0 ..< len(text) {
		if text[i] == c {
			return i
		}
	}
	return -1
}
