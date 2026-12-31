#+vet !unused-procedures
/*
Base64 between bytes and text, in memory of the caller. https://www.rfc-editor.org/rfc/rfc4648.html.
lib:net/ssh has its own, which takes the same time for every letter, as private keys are written in base64 too.
*/
// [spec:rfc-4648]
package base64

// Later: decoding with LETTERS_URL (Go encoding/base64.URLEncoding). When: a program reads such text outside of lib:web/js.
// Later: decoding piece by piece (Go encoding/base64.NewDecoder). When: a text does not fit into memory as a whole.

LETTERS     :: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" // [spec:rfc-4648#4]
LETTERS_URL :: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_" // [spec:rfc-4648#5]

NO_DIGIT :: 0xFF

encoded_size :: proc "contextless" (count: int, pads := true) -> int {
	return (count + 2) / 3 * 4 if pads else (count * 4 + 2) / 3
}

// Not ok if `into` has no room for encoded_size.
encode :: proc "contextless" (into, bytes: []u8, letters := LETTERS, pads := true) -> (text: string, ok: bool) #optional_ok {
	size := encoded_size(len(bytes), pads)
	if size > len(into) {
		return
	}
	at := 0
	for i := 0; i < len(bytes); i += 3 {
		four := encode_group(bytes[i:min(i + 3, len(bytes))], letters)
		at += copy(into[at:size], four[:])
	}
	return string(into[:size]), true
}

// The four letters for up to three bytes, with padding for those that are missing.
encode_group :: proc "contextless" (bytes: []u8, letters := LETTERS) -> (four: [4]u8) {
	bits: u32
	for i in 0 ..< 3 {
		bits = bits << 8 | (u32(bytes[i]) if i < len(bytes) else 0)
	}
	for &c, i in four {
		c = letters[bits >> uint(18 - 6 * i) & 63] if i <= len(bytes) else '='
	}
	return
}

// Not ok if `into` has no room, or if the text is anything but LETTERS with their padding.
decode :: proc "contextless" (into: []u8, text: string) -> (bytes: []u8, ok: bool) {
	if len(text) % 4 != 0 {
		return
	}
	letters := transmute([]u8)text
	for _ in 0 ..< 2 {
		if len(letters) > 0 && letters[len(letters) - 1] == '=' {
			letters = letters[:len(letters) - 1]
		}
	}
	if len(letters) * 3 / 4 > len(into) {
		return
	}
	at := 0
	for len(letters) >= 4 { // whole groups first, as a text can have megabytes
		a, b, c, d := g_values[letters[0]], g_values[letters[1]], g_values[letters[2]], g_values[letters[3]]
		if a | b | c | d == NO_DIGIT {
			return
		}
		bits := u32(a) << 18 | u32(b) << 12 | u32(c) << 6 | u32(d)
		three := into[at:][:3]
		three[0], three[1], three[2] = u8(bits >> 16), u8(bits >> 8), u8(bits)
		at += 3
		letters = letters[4:]
	}
	group: u32
	for c, i in letters {
		value := g_values[c]
		if value == NO_DIGIT {
			return
		}
		group = group << 6 | u32(value)
		if i > 0 {
			into[at] = u8(group >> uint(6 - i * 2))
			at += 1
		}
	}
	return into[:at], true
}

// The value of one of LETTERS, or NO_DIGIT
digit_value :: proc "contextless" (letter: u8) -> u8 {
	return g_values[letter]
}

@(private, rodata)
g_values := [256]u8 {
	0 ..= 42      = NO_DIGIT,
	'+'           = 62,
	44 ..= 46     = NO_DIGIT,
	'/'           = 63,
	'0'           = 52, '1' = 53, '2' = 54, '3' = 55, '4' = 56, '5' = 57, '6' = 58, '7' = 59, '8' = 60, '9' = 61,
	58 ..= 64     = NO_DIGIT,
	'A'           = 0, 'B' = 1, 'C' = 2, 'D' = 3, 'E' = 4, 'F' = 5, 'G' = 6, 'H' = 7, 'I' = 8, 'J' = 9, 'K' = 10, 'L' = 11, 'M' = 12,
	'N'           = 13, 'O' = 14, 'P' = 15, 'Q' = 16, 'R' = 17, 'S' = 18, 'T' = 19, 'U' = 20, 'V' = 21, 'W' = 22, 'X' = 23, 'Y' = 24, 'Z' = 25,
	91 ..= 96     = NO_DIGIT,
	'a'           = 26, 'b' = 27, 'c' = 28, 'd' = 29, 'e' = 30, 'f' = 31, 'g' = 32, 'h' = 33, 'i' = 34, 'j' = 35, 'k' = 36, 'l' = 37, 'm' = 38,
	'n'           = 39, 'o' = 40, 'p' = 41, 'q' = 42, 'r' = 43, 's' = 44, 't' = 45, 'u' = 46, 'v' = 47, 'w' = 48, 'x' = 49, 'y' = 50, 'z' = 51,
	123 ..= 255   = NO_DIGIT,
}