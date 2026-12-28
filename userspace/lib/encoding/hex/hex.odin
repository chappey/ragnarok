#+vet !unused-procedures
// Hexadecimal digits, for bytes and for numbers, in memory of the caller
package hex

NO_DIGIT :: 0xFF

// The value of a digit in either case, or NO_DIGIT
digit_value :: proc "contextless" (digit: u8) -> u8 {
	switch digit {
	case '0' ..= '9': return digit - '0'
	case 'a' ..= 'f': return digit - 'a' + 10
	case 'A' ..= 'F': return digit - 'A' + 10
	}
	return NO_DIGIT
}

// The digit for the lowest four bits
digit :: proc "contextless" (value: u8, upper := false) -> u8 {
	low := value & 15
	return low + ('0' if low < 10 else 'A' - 10 if upper else 'a' - 10)
}

// Two digits for each byte. Not ok if `into` has no room for them.
encode :: proc "contextless" (into, bytes: []u8, upper := false) -> (text: string, ok: bool) #optional_ok {
	if len(into) < 2 * len(bytes) {
		return
	}
	for b, i in bytes {
		into[2 * i], into[2 * i + 1] = digit(b >> 4, upper), digit(b, upper)
	}
	return string(into[:2 * len(bytes)]), true
}

// Not ok if `into` has no room, or if the text is anything but pairs of digits.
decode :: proc "contextless" (into: []u8, text: string) -> (bytes: []u8, ok: bool) {
	if len(text) % 2 != 0 || len(text) / 2 > len(into) {
		return
	}
	for i in 0 ..< len(text) / 2 {
		high, low := digit_value(text[2 * i]), digit_value(text[2 * i + 1])
		if high == NO_DIGIT || low == NO_DIGIT {
			return
		}
		into[i] = high << 4 | low
	}
	return into[:len(text) / 2], true
}

// Fills `into` with the last digits of a number, with zeros in front.
format :: proc "contextless" (into: []u8, value: u64, upper := false) -> string {
	rest := value
	#reverse for &c in into {
		c = digit(u8(rest & 15), upper)
		rest >>= 4
	}
	return string(into)
}

// How many digits a number needs, at least 1
digits_count :: proc "contextless" (value: u64) -> (count: int) {
	count = 1
	for rest := value >> 4; rest != 0; rest >>= 4 {
		count += 1
	}
	return
}

// -- Percent-encoding, as in addresses: https://url.spec.whatwg.org/#percent-encoded-bytes --

// The byte at the front of `text`, which is not empty, and how many characters it takes: 3 for a % with two digits, else 1.
percent_next :: proc "contextless" (text: string) -> (byte: u8, size: int) {
	if text[0] == '%' && len(text) >= 3 {
		high, low := digit_value(text[1]), digit_value(text[2])
		if high != NO_DIGIT && low != NO_DIGIT {
			return high << 4 | low, 3
		}
	}
	return text[0], 1
}

// Decodes as much of `text` as fits. A % without two digits stays as it is.
percent_decode :: proc "contextless" (into: []u8, text: string) -> string {
	at, count := 0, 0
	for at < len(text) && count < len(into) {
		byte, size := percent_next(text[at:])
		into[count] = byte
		count += 1
		at += size
	}
	return string(into[:count])
}

percent_encode :: proc "contextless" (byte: u8) -> [3]u8 {
	return {'%', digit(byte >> 4, true), digit(byte, true)}
}
