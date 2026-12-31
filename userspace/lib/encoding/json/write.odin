#+vet !unused-procedures
package json

import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:strconv"
import "lib:text/utf8"

// Writes JSON on a single line. The caller must begin and end arrays and objects in the right order; commas and
// escapes are added here. [spec:rfc-8259#10]

Writer :: struct {
	put:        proc "contextless" (bytes: []u8), // receives the next bytes, valid only until it returns
	comma:      bool, // the next value needs a comma before it
	rest:       [3]u8, // bytes that base64_add has not written yet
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

// Writes the name of the next value of an object.
name :: proc "contextless" (w: ^Writer, text: string) {
	text_put(w, text)
	put(w, ":")
	w.comma = false
}

// Writes a string. Each byte that is not valid UTF-8 becomes U+FFFD.
text_put :: proc "contextless" (w: ^Writer, text: string) {
	bytes := transmute([]u8)text
	begin(w, `"`)
	start := 0 // of the bytes that need no escape
	for at := 0; at < len(bytes); {
		c, count := utf8.decode_rune(bytes[at:])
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
			w.put({'\\', 'u', '0', '0', hex.digit(u8(c) >> 4), hex.digit(u8(c))})
		}
		at += 1
		start = at
	}
	w.put(bytes[start:])
	end(w, `"`)
}

number_put :: proc "contextless" (w: ^Writer, value: u64) {
	digits: [20]u8
	raw_put(w, transmute([]u8)strconv.format_u64(&digits, value))
}

bool_put :: proc "contextless" (w: ^Writer, value: bool) {
	raw_put(w, transmute([]u8)string("true" if value else "false"))
}

// Writes a value that is JSON already.
raw_put :: proc "contextless" (w: ^Writer, value: []u8) {
	begin(w, "")
	w.put(value)
	w.comma = true
}

// Writes bytes as a string of base64 with padding: base64_begin, any number of base64_add, base64_end.
// [spec:rfc-4648#4]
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
		four := base64.encode_group(w.rest[:])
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
		four := base64.encode_group(w.rest[:n])
		w.put(four[:])
	}
	end(w, `"`)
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
