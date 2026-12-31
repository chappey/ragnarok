#+vet !unused-procedures
/*
JSON without allocations. `parse` validates a whole text, and values are then read in place. A Writer hands out new
text piece by piece. RFC 8259, Services 24
*/
// [spec:rfc-8259] [doc:services/24#24]
package json

import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:strconv"
import "lib:text/utf8"

// our choice: how deep arrays and objects nest, which bounds recursion. [spec:rfc-8259#9] allows a limit
DEPTH_MOST :: 32

Kind :: enum u8 {
	None, // no value
	Null,
	False,
	True,
	Number,
	Text,
	Array,
	Object,
}

// A value within a validated text, with its quotes or brackets
Value :: struct {
	kind: Kind,
	text: []u8,
}

// Validates a text, which must be exactly one value. [spec:rfc-8259#2]
parse :: proc "contextless" (text: []u8) -> (v: Value, ok: bool) {
	start := space_skip(text, 0)
	end := value_end(text, start, 0) or_return
	if space_skip(text, end) != len(text) {
		return
	}
	return value_make(text[start:end]), true
}

// Iterates over an array or an object: `it := json.iterator(v)`, then `for name, value in json.next(&it)`.
Iterator :: struct {
	text: []u8,
	at:   int,
}

iterator :: proc "contextless" (v: Value) -> Iterator {
	return {text = v.text} if v.kind >= .Array else {}
}

// In an array, `name` has the kind .None. Duplicate names are not refused here; the caller has to.
next :: proc "contextless" (e: ^Iterator) -> (name, v: Value, ok: bool) {
	if e.at >= len(e.text) {
		return
	}
	start := space_skip(e.text, e.at + 1) // after the bracket or comma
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

// Decodes a string into `into`. Not ok if the value is no string or `into` is too small.
text_read :: proc "contextless" (v: Value, into: []u8) -> (text: string, ok: bool) {
	if v.kind != .Text {
		return
	}
	count := 0
	for at := 1; at < len(v.text) - 1; {
		c: rune
		c, at = character_read(v.text, at) or_return
		bytes, n := utf8.encode_rune(c)
		if count + n > len(into) {
			return
		}
		count += copy(into[count:], bytes[:n])
	}
	return string(into[:count]), true
}

// Compares decoded characters, so escapes don't matter. [spec:rfc-8259#8.3]
text_is :: proc "contextless" (v: Value, text: string) -> bool {
	if v.kind != .Text {
		return false
	}
	rest := transmute([]u8)text
	for at := 1; at < len(v.text) - 1; {
		c: rune
		c, at = character_read(v.text, at) or_return
		wanted, n := utf8.decode_rune(rest)
		if n == 0 || c != wanted {
			return false
		}
		rest = rest[n:]
	}
	return len(rest) == 0
}

// Decodes a string of base64, with padding, into `into`.
base64_read :: proc "contextless" (v: Value, into: []u8) -> (bytes: []u8, ok: bool) {
	if v.kind != .Text {
		return
	}
	return base64.decode(into, string(v.text[1:len(v.text) - 1]))
}

// Reads an unsigned integer below 2^53, without fraction or exponent: the range that all implementations agree on.
// [spec:rfc-8259#6]
number_read :: proc "contextless" (v: Value) -> (number: u64, ok: bool) {
	if v.kind != .Number {
		return
	}
	number, ok = strconv.parse_u64(string(v.text))
	return number, ok && number < 1 << 53
}

// -- Validation. Each returns the end of what it has read --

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

// [spec:rfc-8259#4] and [spec:rfc-8259#5]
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

// [spec:rfc-8259#6]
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

// [spec:rfc-8259#7]
@(private)
text_end :: proc "contextless" (text: []u8, start: int) -> (end: int, ok: bool) {
	if start >= len(text) || text[start] != '"' {
		return
	}
	at := start + 1
	for at < len(text) {
		c := text[at]
		if c == '"' {
			return at + 1, true
		}
		if c >= ' ' && c < 0x80 && c != '\\' { // fast path, as a string can have a megabyte
			at += 1
			continue
		}
		_, at = character_read(text, at) or_return
	}
	return
}

// Decodes one character of a string, plain or escaped.
@(private)
character_read :: proc "contextless" (text: []u8, at: int) -> (c: rune, end: int, ok: bool) {
	if text[at] < ' ' {
		return
	}
	if text[at] != '\\' {
		n: int
		c, n = utf8.decode_rune(text[at:])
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
		// A surrogate pair. A lone surrogate is refused. [spec:rfc-8259#8.2]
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
		digit := hex.digit_value(c)
		if digit > 15 {
			return 0, false
		}
		unit = unit << 4 | rune(digit)
	}
	return unit, true
}
