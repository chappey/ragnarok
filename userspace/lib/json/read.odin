#+vet !unused-procedures
/*
JSON: texts from outside are checked as a whole and then read where they lie, and new ones go out piece by
piece. Nothing is copied or kept, so nothing needs memory. Follows RFC 8259. Services 24
*/
package json

import "lib:fmt"

DEPTH_MOST :: 32 // our choice: arrays and objects within each other. RFC 8259, 9

Kind :: enum u8 {
	None, // there is no such value
	Null,
	False,
	True,
	Number,
	Text,
	Array,
	Object,
}

// A value of a checked text, from its first character to its last.
Value :: struct {
	kind: Kind,
	text: []u8,
}

// Checks all of a text, which is one value. RFC 8259, 2
parse :: proc "contextless" (text: []u8) -> (v: Value, ok: bool) {
	start := space_skip(text, 0)
	end := value_end(text, start, 0) or_return
	if space_skip(text, end) != len(text) {
		return
	}
	return value_make(text[start:end]), true
}

// Goes through an array or an object.
Each :: struct {
	text: []u8,
	at:   int,
}

each :: proc "contextless" (v: Value) -> Each {
	return {text = v.text} if v.kind >= .Array else {}
}

// The next value, and its name in an object. Names can repeat: that is for the caller to refuse.
next :: proc "contextless" (e: ^Each) -> (name, v: Value, ok: bool) {
	if e.at >= len(e.text) {
		return
	}
	start := space_skip(e.text, e.at + 1) // behind the bracket or comma
	if start >= len(e.text) || e.text[start] == ']' || e.text[start] == '}' {
		return
	}
	if e.text[0] == '{' {
		end := text_end(e.text, start) or_return
		name = value_make(e.text[start:end])
		start = space_skip(e.text, space_skip(e.text, end) + 1)
	}
	end := value_end(e.text, start, 0) or_return
	e.at = space_skip(e.text, end)
	return name, value_make(e.text[start:end]), true
}

// The characters of a string, written to `into`. Not ok if it is none, or if there is no room.
text_read :: proc "contextless" (v: Value, into: []u8) -> (text: string, ok: bool) {
	if v.kind != .Text {
		return
	}
	count := 0
	for at := 1; at < len(v.text) - 1; {
		c: rune
		c, at = character_read(v.text, at) or_return
		bytes, n := fmt.utf8_put(c)
		if count + n > len(into) {
			return
		}
		count += copy(into[count:], bytes[:n])
	}
	return string(into[:count]), true
}

// Compares character by character, however each is written. RFC 8259, 8.3
text_is :: proc "contextless" (v: Value, text: string) -> bool {
	if v.kind != .Text {
		return false
	}
	rest := transmute([]u8)text
	for at := 1; at < len(v.text) - 1; {
		c: rune
		c, at = character_read(v.text, at) or_return
		wanted, n := fmt.utf8_read(rest)
		if n == 0 || c != wanted {
			return false
		}
		rest = rest[n:]
	}
	return len(rest) == 0
}

// The bytes that a string has in base64, written to `into`: with padding, and without anything else between.
// https://www.rfc-editor.org/rfc/rfc4648.html#section-4
base64_read :: proc "contextless" (v: Value, into: []u8) -> (bytes: []u8, ok: bool) {
	if v.kind != .Text || (len(v.text) - 2) % 4 != 0 {
		return
	}
	letters := v.text[1:len(v.text) - 1]
	for _ in 0 ..< 2 {
		if len(letters) > 0 && letters[len(letters) - 1] == '=' {
			letters = letters[:len(letters) - 1]
		}
	}
	count := len(letters) * 3 / 4
	if count > len(into) {
		return
	}
	group: u32
	at := 0
	for c, i in letters {
		value: u8
		switch c {
		case 'A' ..= 'Z': value = c - 'A'
		case 'a' ..= 'z': value = c - 'a' + 26
		case '0' ..= '9': value = c - '0' + 52
		case '+':         value = 62
		case '/':         value = 63
		case:             return
		}
		group = group << 6 | u32(value)
		if i % 4 > 0 {
			into[at] = u8(group >> uint(6 - i % 4 * 2))
			at += 1
		}
	}
	return into[:at], true
}

// Only whole numbers without a sign, a fraction or an exponent, which every implementation reads alike.
// RFC 8259, 6
number_read :: proc "contextless" (v: Value) -> (number: u64, ok: bool) {
	if v.kind != .Number {
		return
	}
	number, ok = fmt.parse_u64(string(v.text))
	return number, ok && number < 1 << 53
}

// -- The grammar. Each returns where what it has read ends --

@(private)
value_make :: proc "contextless" (text: []u8) -> Value {
	kind := Kind.Number
	switch text[0] {
	case 'n': kind = .Null
	case 'f': kind = .False
	case 't': kind = .True
	case '"': kind = .Text
	case '[': kind = .Array
	case '{': kind = .Object
	}
	return {kind, text}
}

@(private)
space_skip :: proc "contextless" (text: []u8, at: int) -> int {
	for i in at ..< len(text) {
		switch text[i] {
		case ' ', '\t', '\n', '\r':
		case: return i
		}
	}
	return len(text)
}

@(private)
value_end :: proc "contextless" (text: []u8, at, depth: int) -> (end: int, ok: bool) {
	if at >= len(text) {
		return
	}
	switch text[at] {
	case '"':           return text_end(text, at)
	case '[', '{':      return items_end(text, at, depth)
	case '-', '0'..='9': return number_end(text, at)
	case 'n':           return word_end(text, at, "null")
	case 't':           return word_end(text, at, "true")
	case 'f':           return word_end(text, at, "false")
	}
	return
}

@(private)
word_end :: proc "contextless" (text: []u8, at: int, word: string) -> (end: int, ok: bool) {
	end = at + len(word)
	return end, end <= len(text) && string(text[at:end]) == word
}

// RFC 8259, 4 and 5
@(private)
items_end :: proc "contextless" (text: []u8, start, depth: int) -> (end: int, ok: bool) {
	if depth == DEPTH_MOST {
		return
	}
	named := text[start] == '{'
	closing := u8('}' if named else ']')
	at := space_skip(text, start + 1)
	if at < len(text) && text[at] == closing {
		return at + 1, true
	}
	for {
		if named {
			at = space_skip(text, text_end(text, at) or_return)
			if at >= len(text) || text[at] != ':' {
				return
			}
			at = space_skip(text, at + 1)
		}
		at = space_skip(text, value_end(text, at, depth + 1) or_return)
		if at >= len(text) || (text[at] != closing && text[at] != ',') {
			return
		}
		if text[at] == closing {
			return at + 1, true
		}
		at = space_skip(text, at + 1)
	}
}

// RFC 8259, 6
@(private)
number_end :: proc "contextless" (text: []u8, start: int) -> (end: int, ok: bool) {
	digits :: proc "contextless" (text: []u8, start: int) -> (end: int, ok: bool) {
		end = start
		for end < len(text) && text[end] >= '0' && text[end] <= '9' {
			end += 1
		}
		return end, end > start
	}
	at := start + 1 if text[start] == '-' else start
	first := at
	at = digits(text, at) or_return
	if text[first] == '0' && at > first + 1 {
		return
	}
	if at < len(text) && text[at] == '.' {
		at = digits(text, at + 1) or_return
	}
	if at < len(text) && (text[at] == 'e' || text[at] == 'E') {
		at += 1
		if at < len(text) && (text[at] == '+' || text[at] == '-') {
			at += 1
		}
		at = digits(text, at) or_return
	}
	return at, true
}

// RFC 8259, 7
@(private)
text_end :: proc "contextless" (text: []u8, start: int) -> (end: int, ok: bool) {
	if start >= len(text) || text[start] != '"' {
		return
	}
	at := start + 1
	for at < len(text) {
		if text[at] == '"' {
			return at + 1, true
		}
		_, at = character_read(text, at) or_return
	}
	return
}

// One character of a string, which can be written as itself or behind a backslash.
@(private)
character_read :: proc "contextless" (text: []u8, at: int) -> (c: rune, end: int, ok: bool) {
	if text[at] < ' ' {
		return
	}
	if text[at] != '\\' {
		n: int
		c, n = fmt.utf8_read(text[at:])
		return c, at + n, n > 0
	}
	if at + 1 >= len(text) {
		return
	}
	end = at + 2
	switch text[at + 1] {
	case '"', '\\', '/': return rune(text[at + 1]), end, true
	case 'b':            return '\b', end, true
	case 'f':            return '\f', end, true
	case 'n':            return '\n', end, true
	case 'r':            return '\r', end, true
	case 't':            return '\t', end, true
	case 'u':
		c = unit_read(text, end) or_return
		end += 4
		if c < 0xD800 || c > 0xDFFF {
			return c, end, true
		}
		// Two halves of one character. Half of one is no character, and is refused. RFC 8259, 8.2
		if c >= 0xDC00 || end + 2 > len(text) || text[end] != '\\' || text[end + 1] != 'u' {
			return 0, 0, false
		}
		low := unit_read(text, end + 2) or_return
		return 0x10000 + (c - 0xD800) << 10 + (low - 0xDC00), end + 6, low >= 0xDC00 && low <= 0xDFFF
	}
	return
}

// Four hexadecimal digits
@(private)
unit_read :: proc "contextless" (text: []u8, at: int) -> (unit: rune, ok: bool) {
	if at + 4 > len(text) {
		return
	}
	for c in text[at:][:4] {
		digit := fmt.hex_digit(c)
		if digit > 15 {
			return 0, false
		}
		unit = unit << 4 | rune(digit)
	}
	return unit, true
}
