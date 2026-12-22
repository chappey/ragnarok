package tools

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
	end := at
	for end < len(text) && text[end] >= '0' && text[end] <= '9' {
		end += 1
	}
	return end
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
	for i in 0 ..< len(text) {
		if text[i] < '0' || text[i] > '9' {
			return 0, false
		}
		value = min(value * 10 + int(text[i] - '0'), 1 << 50)
	}
	return value, text != ""
}
