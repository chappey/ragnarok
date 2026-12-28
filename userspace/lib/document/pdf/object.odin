#+vet !unused-procedures
package lib_pdf

import "lib:dsa"
import "lib:encoding/hex"
import "lib:strings"
import "lib:text/utf8"

/*
Objects, 7.3, are read in place: a Value is a piece of the file, or of an object stream in the cache, and what is
in it is found by going through its text. So nothing has to be built or freed, and nothing nests.

What is in an object stream stays good until much more of them was read. Whoever keeps a value while it reads
many others makes a copy with `hold`.
*/

Kind :: enum u8 {
	None, // it is not there
	Null,
	Bool,
	Integer,
	Real,
	String,
	Hex, // a string as well
	Bytes, // one that was encrypted. See string_open
	Name,
	Array,
	Dict,
	Stream,
	Reference,
	Word, // anything else, such as an operator
}

Value :: struct {
	kind:   Kind,
	object: u32, // the number it was found by, if it is an object of its own
	number: f64, // also the object that a Reference means, and 1 for true
	data:   []u8, // what is between the brackets, or behind the slash
	owner:  Object_Id, // that it stands in, if that can be encrypted
	body:   int, // of a Stream: where its bytes begin in the file
}

// 7.3.10. All zero: none
Object_Id :: struct {
	number:     u32,
	generation: u16,
}

is_number :: proc "contextless" (v: Value) -> bool {
	return v.kind == .Integer || v.kind == .Real
}

is_text :: proc "contextless" (v: Value) -> bool {
	return v.kind == .String || v.kind == .Hex || v.kind == .Bytes
}

has_entries :: proc "contextless" (v: Value) -> bool {
	return v.kind == .Dict || v.kind == .Stream
}

// A number that can be used as an int, or else `other`.
integer :: proc "contextless" (v: Value, other := 0) -> int {
	return int(v.number) if is_number(v) && abs(v.number) < 1 << 52 else other
}

// -- The text, 7.2 --

is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\n' || c == '\r' || c == '\t' || c == '\f' || c == 0
}

is_delimiter :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '(', ')', '<', '>', '[', ']', '{', '}', '/', '%': return true
	}
	return false
}

// Passes over blanks and comments.
blanks_skip :: proc "contextless" (bytes: []u8, from: int) -> int {
	at := from
	for at < len(bytes) {
		if bytes[at] == '%' {
			for at < len(bytes) && bytes[at] != '\n' && bytes[at] != '\r' {
				at += 1
			}
		} else if is_blank(bytes[at]) {
			at += 1
		} else {
			break
		}
	}
	return at
}

@(private)
word_end :: proc "contextless" (bytes: []u8, from: int) -> int {
	at := from
	for at < len(bytes) && !is_blank(bytes[at]) && !is_delimiter(bytes[at]) {
		at += 1
	}
	return at
}

// Where the bytes are first, or -1.
bytes_find :: proc "contextless" (bytes: []u8, from: int, what: string) -> int {
	for at := from; at + len(what) <= len(bytes); at += 1 {
		if bytes[at] == what[0] && string(bytes[at:at + len(what)]) == what {
			return at
		}
	}
	return -1
}

@(private)
begins_with :: proc "contextless" (bytes: []u8, at: int, what: string) -> bool {
	return at >= 0 && at + len(what) <= len(bytes) && string(bytes[at:at + len(what)]) == what
}

// Digits behind blanks, as in tables of offsets.
@(private)
digits_read :: proc "contextless" (bytes: []u8, at: ^int) -> (value: int, ok: bool) {
	i := blanks_skip(bytes, at^)
	first := i
	for i < len(bytes) && strings.is_digit(bytes[i]) {
		if value < 1 << 52 {
			value = value * 10 + int(bytes[i] - '0')
		}
		i += 1
	}
	at^ = i
	return value, i > first
}

/*
Reads the value that begins at `from` or behind blanks there. None at the end of the bytes. `next` is where to go
on. `cut`: it goes up to the last byte, so there could be more of it.
*/
value_read :: proc "contextless" (bytes: []u8, from: int) -> (v: Value, next: int, cut: bool) {
	at := blanks_skip(bytes, from)
	if at >= len(bytes) {
		return {}, len(bytes), true
	}
	c := bytes[at]
	switch c {
	case '/':
		end := word_end(bytes, at + 1)
		return {kind = .Name, data = bytes[at + 1:end]}, end, end == len(bytes)
	case '(':
		end, found := string_end(bytes, at + 1)
		return {kind = .String, data = bytes[at + 1:end - (1 if found else 0)]}, end, !found
	case '<':
		if at + 1 < len(bytes) && bytes[at + 1] == '<' {
			end, found := container_end(bytes, at + 2)
			return {kind = .Dict, data = bytes[at + 2:max(end - (2 if found else 0), at + 2)]}, end, !found
		}
		end := at + 1
		for end < len(bytes) && bytes[end] != '>' {
			end += 1
		}
		return {kind = .Hex, data = bytes[at + 1:end]}, min(end + 1, len(bytes)), end == len(bytes)
	case '[':
		end, found := container_end(bytes, at + 1)
		return {kind = .Array, data = bytes[at + 1:end - (1 if found else 0)]}, end, !found
	case ')', ']', '{', '}', '>':
		end := at + (2 if begins_with(bytes, at, ">>") else 1)
		return {kind = .Word, data = bytes[at:end]}, end, end == len(bytes)
	case '0' ..= '9', '+', '-', '.':
		return number_read(bytes, at)
	}
	end := word_end(bytes, at)
	word := bytes[at:end]
	v = {kind = .Word, data = word}
	switch string(word) {
	case "true":  v = {kind = .Bool, number = 1}
	case "false": v = {kind = .Bool}
	case "null":  v = {kind = .Null}
	}
	return v, end, end == len(bytes)
}

// 7.3.3, or a reference, 7.3.10. Signs in odd places count as well, as other readers have it.
@(private)
number_read :: proc "contextless" (bytes: []u8, from: int) -> (v: Value, next: int, cut: bool) {
	at := from
	whole, scale := f64(0), f64(1)
	is_negative, is_real := false, false
	loop: for at < len(bytes) {
		switch c := bytes[at]; c {
		case '0' ..= '9':
			if is_real {
				if scale < 1e15 {
					scale *= 10
					whole = whole * 10 + f64(c - '0')
				}
			} else {
				whole = min(whole * 10 + f64(c - '0'), 1e30)
			}
		case '.':
			if is_real {
				break loop
			}
			is_real = true
		case '-': is_negative ||= at == from
		case '+':
		case:     break loop
		}
		at += 1
	}
	v = {kind = .Real if is_real else .Integer, number = whole / scale if is_real else whole}
	if is_negative {
		v.number = -v.number
	}
	if is_real || !strings.is_digit(bytes[from]) {
		return v, at, at == len(bytes)
	}
	// "12 0 R"
	i := at
	for i < len(bytes) && is_blank(bytes[i]) {
		i += 1
	}
	digits := i
	for i < len(bytes) && strings.is_digit(bytes[i]) && i - digits < 6 {
		i += 1
	}
	if i > digits && digits > at {
		blank := i
		for i < len(bytes) && is_blank(bytes[i]) {
			i += 1
		}
		if i < len(bytes) && i > blank && bytes[i] == 'R' && (i + 1 == len(bytes) || is_blank(bytes[i + 1]) || is_delimiter(bytes[i + 1])) {
			return {kind = .Reference, number = v.number}, i + 1, i + 1 == len(bytes)
		}
	}
	return v, at, i == len(bytes)
}

// Behind the bracket that ends a literal string, 7.3.4.2. `from` is behind the one that begins it.
@(private)
string_end :: proc "contextless" (bytes: []u8, from: int) -> (end: int, found: bool) {
	depth := 1
	for at := from; at < len(bytes); at += 1 {
		switch bytes[at] {
		case '\\': at += 1
		case '(':  depth += 1
		case ')':
			depth -= 1
			if depth == 0 {
				return at + 1, true
			}
		}
	}
	return len(bytes), false
}

// The same for an array or a dictionary, whatever is in it. One that is never closed ends with its object.
@(private)
container_end :: proc "contextless" (bytes: []u8, from: int) -> (end: int, found: bool) {
	depth := 1
	for at := from; at < len(bytes); {
		switch bytes[at] {
		case '(':
			at, _ = string_end(bytes, at + 1)
			continue
		case '%':
			at = blanks_skip(bytes, at)
			continue
		case '<':
			if at + 1 < len(bytes) && bytes[at + 1] == '<' {
				depth += 1
				at += 1
			}
		case '[': depth += 1
		case '>':
			if at + 1 < len(bytes) && bytes[at + 1] == '>' {
				depth -= 1
				at += 1
			}
		case ']': depth -= 1
		case 'e':
			if begins_with(bytes, at, "endobj") {
				return at, false
			}
		}
		at += 1
		if depth == 0 {
			return at, true
		}
	}
	return len(bytes), false
}

// -- What is in them --

// The next item of an array, as it stands there. Start with `at` 0.
item_next :: proc "contextless" (d: ^Document, array: Value, at: ^int) -> (v: Value, ok: bool) {
	if array.kind != .Array {
		return
	}
	before := at^
	v, at^, _ = value_read(array.data, before)
	v.owner = array.owner
	return v, charge(d, at^ - before + 1) && v.kind != .None
}

// The next item of an array, or the object that it refers to.
item_get :: proc "contextless" (d: ^Document, array: Value, at: ^int) -> (v: Value, ok: bool) {
	v = item_next(d, array, at) or_return
	return resolve(d, v), true
}

// Fills in numbers, and says how many there were from the start on.
numbers_get :: proc "contextless" (d: ^Document, array: Value, into: []f64) -> (count: int) {
	at := 0
	for count < len(into) {
		v, ok := item_get(d, array, &at)
		if !ok || !is_number(v) {
			break
		}
		into[count] = v.number
		count += 1
	}
	return
}

// The next entry of a dictionary, as it stands there.
entry_next :: proc "contextless" (d: ^Document, dict: Value, at: ^int) -> (key, v: Value, ok: bool) {
	if !has_entries(dict) {
		return
	}
	before := at^
	for {
		key, at^, _ = value_read(dict.data, at^)
		if key.kind == .None {
			break
		}
		if key.kind == .Name { // what stands where a name has to be is passed over
			v, at^, _ = value_read(dict.data, at^)
			v.owner = dict.owner
			break
		}
	}
	return key, v, charge(d, at^ - before + 1) && v.kind != .None
}

// The value of a key as it stands there, or None.
find :: proc "contextless" (d: ^Document, dict: Value, key: string) -> Value {
	at := 0
	for k, v in entry_next(d, dict, &at) {
		if name_is(k, key) {
			return v
		}
	}
	return {}
}

// The value of a key, or the object that it refers to. Null is the same as none, 7.3.7.
get :: proc "contextless" (d: ^Document, dict: Value, key: string) -> Value {
	return resolve(d, find(d, dict, key))
}

@(private)
get_either :: proc "contextless" (d: ^Document, dict: Value, key, short: string) -> Value {
	v := get(d, dict, key)
	return v if v.kind != .None else get(d, dict, short)
}

REFERENCES_MOST :: 16 // our choice, one behind the other

// The object that a reference means, and anything else as it is. 7.3.10
resolve :: proc "contextless" (d: ^Document, value: Value) -> Value {
	v := value
	for _ in 0 ..< REFERENCES_MOST {
		if v.kind == .Null {
			break
		}
		if v.kind != .Reference {
			return v
		}
		if v.number >= f64(len(d.entries)) {
			break
		}
		v = object_load(d, u32(v.number))
	}
	return {}
}

// A copy of a value that stays until the arena goes back. It cannot be used if there is no room for it.
@(private)
hold :: proc "contextless" (d: ^Document, value: Value) -> Value {
	v := value
	if len(v.data) > 0 && !is_in_file(d, v) {
		v.data = dsa.arena_reserve(&d.arena, len(v.data), 1)
		if v.data == nil {
			return {}
		}
		copy(v.data, value.data)
	}
	return v
}

@(private)
is_in_file :: proc "contextless" (d: ^Document, v: Value) -> bool {
	at := uintptr(raw_data(v.data))
	first := uintptr(raw_data(d.bytes))
	return at >= first && at < first + uintptr(len(d.bytes))
}

// -- Names and strings --

// The next byte of a name, without its escapes. 7.3.5
@(private)
name_byte :: proc "contextless" (data: []u8, at: ^int) -> (c: u8, ok: bool) {
	i := at^
	if i >= len(data) {
		return
	}
	at^ += 1
	if data[i] == '#' && i + 2 < len(data) {
		high, low := hex.digit_value(data[i + 1]), hex.digit_value(data[i + 2])
		if high < 16 && low < 16 {
			at^ += 2
			return high << 4 | low, true
		}
	}
	return data[i], true
}

name_is :: proc "contextless" (v: Value, name: string) -> bool {
	if v.kind != .Name {
		return false
	}
	at, count := 0, 0
	for c in name_byte(v.data, &at) {
		if count >= len(name) || name[count] != c {
			return false
		}
		count += 1
	}
	return count == len(name)
}

// A name without its escapes, cut to the buffer.
name_text :: proc "contextless" (v: Value, buffer: []u8) -> string {
	if v.kind != .Name {
		return ""
	}
	at, count := 0, 0
	for c in name_byte(v.data, &at) {
		if count == len(buffer) {
			break
		}
		buffer[count] = c
		count += 1
	}
	return string(buffer[:count])
}

// The next byte that a string of either kind means, 7.3.4. Start with `at` 0.
string_byte :: proc "contextless" (v: Value, at: ^int) -> (c: u8, ok: bool) {
	data := v.data
	if v.kind == .Hex {
		digits := 0
		for digits < 2 && at^ < len(data) {
			if digit := hex.digit_value(data[at^]); digit < 16 {
				c = c << 4 | digit
				digits += 1
			}
			at^ += 1
		}
		return c << 4 if digits == 1 else c, digits > 0 // the last one can be missing, and is 0
	}
	if v.kind == .Bytes && at^ < len(data) {
		at^ += 1
		return data[at^ - 1], true
	}
	if v.kind != .String {
		return
	}
	for at^ < len(data) {
		c = data[at^]
		at^ += 1
		if c == '\r' { // every end of a line is \n
			if at^ < len(data) && data[at^] == '\n' {
				at^ += 1
			}
			return '\n', true
		}
		if c != '\\' {
			return c, true
		}
		if at^ >= len(data) {
			break
		}
		c = data[at^]
		at^ += 1
		switch c {
		case 'n': return '\n', true
		case 'r': return '\r', true
		case 't': return '\t', true
		case 'b': return '\b', true
		case 'f': return '\f', true
		case '\n': // the line goes on
		case '\r':
			if at^ < len(data) && data[at^] == '\n' {
				at^ += 1
			}
		case '0' ..= '7':
			value := int(c - '0')
			for _ in 0 ..< 2 {
				if at^ < len(data) && data[at^] >= '0' && data[at^] <= '7' {
					value = value * 8 + int(data[at^] - '0')
					at^ += 1
				}
			}
			return u8(value), true
		case: return c, true
		}
	}
	return 0, false
}

// A name can stand for a string.
@(private)
text_byte :: proc "contextless" (v: Value, at: ^int) -> (c: u8, ok: bool) {
	if v.kind == .Name {
		return name_byte(v.data, at)
	}
	return string_byte(v, at)
}

// The order of two strings, byte by byte, as name trees have it: less than 0 if `a` comes first.
@(private)
text_compare :: proc "contextless" (a, b: Value) -> int {
	i, k := 0, 0
	for {
		x, more_a := text_byte(a, &i)
		y, more_b := text_byte(b, &k)
		if !more_a || !more_b {
			return int(more_a) - int(more_b)
		}
		if x != y {
			return int(x) - int(y)
		}
	}
}

@(private)
is_control :: proc "contextless" (letter: rune) -> bool {
	return letter < ' ' || (letter >= 0x7F && letter < 0xA0)
}

// Text for people, 7.9.2.2 and D.3, as UTF-8 and cut to the buffer. It is one line: whatever controls a
// terminal becomes a blank.
text_decode :: proc "contextless" (v: Value, buffer: []u8) -> string {
	if !is_text(v) {
		return ""
	}
	at, count := 0, 0
	first, _ := string_byte(v, &at)
	second, _ := string_byte(v, &at)
	third, _ := string_byte(v, &at)
	coding: enum {Pdf, Utf_16, Utf_16_Low, Utf_8}
	switch {
	case first == 0xFE && second == 0xFF:                  coding, at = .Utf_16, 0
	case first == 0xFF && second == 0xFE:                  coding, at = .Utf_16_Low, 0 // it is no such thing, but it is there
	case first == 0xEF && second == 0xBB && third == 0xBF: coding = .Utf_8 // of PDF 2.0
	case:                                                  at = 0
	}
	if coding == .Utf_16 || coding == .Utf_16_Low {
		string_byte(v, &at)
		string_byte(v, &at)
	}
	high := rune(0)
	is_language := false
	for {
		c, ok := string_byte(v, &at)
		if !ok {
			break
		}
		letter: rune
		switch coding {
		case .Pdf: letter = DOC_LETTERS[c - 0x80] if c >= 0x80 && c <= 0xA0 else ACCENTS[c - 0x18] if c >= 0x18 && c <= 0x1F else rune(c)
		case .Utf_8:
			if count < len(buffer) {
				buffer[count] = c
				count += 1
			}
			continue
		case .Utf_16, .Utf_16_Low:
			low := string_byte(v, &at) or_break
			letter = rune(c) << 8 | rune(low) if coding == .Utf_16 else rune(low) << 8 | rune(c)
			switch letter {
			case 0x1B: // the language stands between two of these
				is_language = !is_language
				continue
			case 0xD800 ..= 0xDBFF:
				high = letter
				continue
			case 0xDC00 ..= 0xDFFF:
				if high == 0 {
					continue
				}
				letter = 0x10000 + (high - 0xD800) << 10 + (letter - 0xDC00)
			}
			high = 0
		}
		if is_language || letter == 0 {
			continue
		}
		if is_control(letter) {
			letter = ' '
		}
		encoded, bytes := utf8.encode_rune(letter)
		if count + bytes > len(buffer) {
			break
		}
		count += copy(buffer[count:], encoded[:bytes])
	}
	if coding == .Utf_8 { // it has to be true, and whole at its end
		good := 0
		for good < count {
			letter, bytes := utf8.decode_rune(buffer[good:count])
			if bytes == 0 {
				break
			}
			if is_control(letter) {
				for &c in buffer[good:][:bytes] {
					c = ' '
				}
			}
			good += bytes
		}
		count = good
	}
	return string(buffer[:count])
}
