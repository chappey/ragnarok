#+vet !unused-procedures
// Decimal numbers to text and back, without allocation
package lib_strconv // not strconv: meta/ also uses core:strconv, and package names must be unique

format_u64 :: proc "contextless" (buffer: ^[20]u8, value: u64) -> string {
	value, at := value, len(buffer)
	for {
		at -= 1
		buffer[at] = u8('0' + value % 10)
		value /= 10
		if value == 0 {
			return string(buffer[at:])
		}
	}
}

// Reads the decimal number at the start of a text, and returns how many digits it has. Overflow gives max(u64).
read_u64 :: proc "contextless" (text: string) -> (value: u64, digits: int) {
	for digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
		digit := u64(text[digits] - '0')
		value = value * 10 + digit if value <= (max(u64) - digit) / 10 else max(u64)
		digits += 1
	}
	return
}

// Parses a text that is only decimal digits. Overflow gives max(u64) and is ok, so callers check their own limit.
parse_u64 :: proc "contextless" (text: string) -> (value: u64, ok: bool) {
	digits: int
	value, digits = read_u64(text)
	return value, digits > 0 && digits == len(text)
}
