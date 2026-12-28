package net

import "lib:encoding/hex"
import "lib:fmt"
import "lib:strconv"

// Text for the client to show goes to the end of `data`; what does not fit is lost.

put :: proc "contextless" (text: string) {
	g_job.data_count += copy(g_job.client.channel.data[g_job.data_count:], text)
}

put_number :: proc "contextless" (value: u64) {
	digits: [20]u8
	put(strconv.format_u64(&digits, value))
}

put_mac :: proc "contextless" (mac: [6]u8) {
	text: [17]u8
	put(fmt.bprintf(text[:], "%x:%x:%x:%x:%x:%x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]))
}

put_address :: proc "contextless" (a: Address) {
	text: [ADDRESS_TEXT_BYTES]u8
	put(address_text(a, &text))
}

ADDRESS_TEXT_BYTES :: 8 * 4 + 7 // eight groups of IPv6 with colons between them

// https://www.rfc-editor.org/rfc/rfc5952.html#section-4
address_text :: proc "contextless" (a: Address, into: ^[ADDRESS_TEXT_BYTES]u8) -> string {
	if is_v4(a) {
		return fmt.bprintf(into[:], "%i.%i.%i.%i", a[12], a[13], a[14], a[15])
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
	count := 0
	for i := 0; i < 8; i += 1 {
		if i == run_at {
			count += copy(into[count:], "::")
			i += run - 1
			continue
		}
		count += copy(into[count:], "" if i == 0 || i == run_at + run else ":")
		group := u64(groups[i])
		count += len(hex.format(into[count:][:hex.digits_count(group)], group))
	}
	return string(into[:count])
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
			digit := hex.digit_value(rest[digits])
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

find :: proc "contextless" (text: string, c: u8) -> int {
	for i in 0 ..< len(text) {
		if text[i] == c {
			return i
		}
	}
	return -1
}
