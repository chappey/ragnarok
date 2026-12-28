#+vet !unused-procedures
package json

import "lib:fmt"

// Writes a text, always on one line. The caller opens and closes arrays and objects in the right order, and
// this sees to commas and to what has to be escaped. RFC 8259, 10

Writer :: struct {
	put:        proc "contextless" (bytes: []u8), // takes the next bytes, which are valid until it returns
	comma:      bool, // a value came before, on the same level
	rest:       [3]u8, // of base64
	rest_count: int,
}

object_begin :: proc "contextless" (w: ^Writer) {
	begin(w, "{")
}

object_end :: proc "contextless" (w: ^Writer) {
	end(w, "}")
}

array_begin :: proc "contextless" (w: ^Writer) {
	begin(w, "[")
}

array_end :: proc "contextless" (w: ^Writer) {
	end(w, "]")
}

// In an object, before each value.
name :: proc "contextless" (w: ^Writer, text: string) {
	text_put(w, text)
	put(w, ":")
	w.comma = false
}

// Bytes that are not UTF-8 become U+FFFD, one for each.
text_put :: proc "contextless" (w: ^Writer, text: string) {
	bytes := transmute([]u8)text
	begin(w, `"`)
	start := 0 // of what can go out as it is
	for at := 0; at < len(bytes); {
		c, count := fmt.utf8_read(bytes[at:])
		if count > 0 && c >= ' ' && c != '"' && c != '\\' {
			at += count
			continue
		}
		w.put(bytes[start:at])
		switch {
		case count == 0: put(w, "\uFFFD")
		case c >= ' ':   w.put({'\\', u8(c)})
		case c == '\n':  put(w, `\n`)
		case c == '\r':  put(w, `\r`)
		case c == '\t':  put(w, `\t`)
		case:
			digits := "0123456789abcdef"
			w.put({'\\', 'u', '0', '0', digits[c >> 4], digits[c & 15]})
		}
		at += 1
		start = at
	}
	w.put(bytes[start:])
	end(w, `"`)
}

number_put :: proc "contextless" (w: ^Writer, value: u64) {
	digits: [20]u8
	raw_put(w, transmute([]u8)fmt.format_u64(&digits, value))
}

bool_put :: proc "contextless" (w: ^Writer, value: bool) {
	raw_put(w, transmute([]u8)string("true" if value else "false"))
}

// A value that is JSON already.
raw_put :: proc "contextless" (w: ^Writer, value: []u8) {
	begin(w, "")
	w.put(value)
	w.comma = true
}

// Any bytes as a string, in as many pieces as one likes: base64 with padding. RFC 4648, 4
base64_begin :: proc "contextless" (w: ^Writer) {
	begin(w, `"`)
	w.rest_count = 0
}

base64_add :: proc "contextless" (w: ^Writer, bytes: []u8) {
	out: [512]u8
	count := 0
	for b in bytes {
		w.rest[w.rest_count] = b
		w.rest_count += 1
		if w.rest_count < 3 {
			continue
		}
		four := base64_four(w.rest)
		count += copy(out[count:], four[:])
		w.rest_count = 0
		if count == len(out) {
			w.put(out[:])
			count = 0
		}
	}
	w.put(out[:count])
}

base64_end :: proc "contextless" (w: ^Writer) {
	if n := w.rest_count; n > 0 {
		for &b in w.rest[n:] {
			b = 0
		}
		four := base64_four(w.rest)
		for &c in four[n + 1:] {
			c = '='
		}
		w.put(four[:])
	}
	end(w, `"`)
}

// One group of https://www.rfc-editor.org/rfc/rfc4648.html#section-4, without what stands for bytes that are missing
base64_four :: proc "contextless" (three: [3]u8) -> (four: [4]u8) {
	letters := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	bits := u32(three[0]) << 16 | u32(three[1]) << 8 | u32(three[2])
	for &c, i in four {
		c = letters[bits >> uint(18 - 6 * i) & 63]
	}
	return
}

@(private)
put :: proc "contextless" (w: ^Writer, text: string) {
	w.put(transmute([]u8)text)
}

@(private)
begin :: proc "contextless" (w: ^Writer, sign: string) {
	put(w, "," if w.comma else "")
	put(w, sign)
	w.comma = false
}

@(private)
end :: proc "contextless" (w: ^Writer, sign: string) {
	put(w, sign)
	w.comma = true
}
