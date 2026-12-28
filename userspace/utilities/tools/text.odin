package tools

import "lib:strconv"

// Where the parts of a line of text begin and end

// Of the characters that are no more than space between words, those that can be within a line
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\v' || c == '\f'
}

// Each of these looks from `at` on, and returns the end of the text if there is no other.

blanks_end :: proc "contextless" (text: []u8, at: int) -> int {
	end := at
	for end < len(text) && is_blank(text[end]) {
		end += 1
	}
	return end
}

word_end :: proc "contextless" (text: []u8, at: int) -> int {
	end := at
	for end < len(text) && !is_blank(text[end]) {
		end += 1
	}
	return end
}

digits_end :: proc "contextless" (text: string, at: int) -> int {
	_, digits := strconv.read_u64(text[at:])
	return at + digits
}

byte_find :: proc "contextless" (text: string, at: int, byte: u8) -> int {
	end := at
	for end < len(text) && text[end] != byte {
		end += 1
	}
	return end
}

// Behind the character of UTF-8 that begins at `at`, which may be the end of the text itself.
character_end :: proc "contextless" (text: []u8, at: int) -> int {
	end := at + 1
	for end < len(text) && text[end] & 0xC0 == 0x80 {
		end += 1
	}
	return end
}

number_read :: proc "contextless" (text: string) -> (value: int, ok: bool) {
	number, whole := strconv.parse_u64(text)
	return int(min(number, 1 << 50)), whole
}
