#+vet !unused-procedures
package url

import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:strings"

// data: URLs, which contain the resource itself: https://www.rfc-editor.org/rfc/rfc2397.html#section-3
// and https://fetch.spec.whatwg.org/#data-url-processor

Data :: struct {
	type:      string, // the media type as written, such as text/plain;charset=utf-8, or ""
	is_base64: bool,
	rest:      string, // still encoded; `data_next` takes from it
}

is_data :: proc "contextless" (text: string) -> bool {
	return strings.starts_fold(text, "data:")
}

data_open :: proc "contextless" (text: string) -> (d: Data, ok: bool) {
	if !is_data(text) {
		return
	}
	rest := text[len("data:"):]
	comma := find(rest, ",")
	if comma < 0 {
		return
	}
	d.type, d.rest = rest[:comma], rest[comma + 1:]
	if hash := find(d.rest, "#"); hash >= 0 {
		d.rest = d.rest[:hash]
	}
	WORD :: "base64"
	if at := len(d.type) - len(WORD); at > 0 && strings.equal_fold(d.type[at:], WORD) {
		for at > 0 && d.type[at - 1] == ' ' {
			at -= 1
		}
		if at > 0 && d.type[at - 1] == ';' {
			d.type, d.is_base64 = d.type[:at - 1], true
		}
	}
	return d, true
}

// Decodes the next bytes. `into` holds at least 3, and everything fits if it is as long as `rest`. `count` is 0 only at the end.
// False if the Base64 is invalid.
data_next :: proc "contextless" (d: ^Data, into: []u8) -> (count: int, ok: bool) {
	if d.is_base64 {
		return base64_next(d, into)
	}
	for d.rest != "" && count < len(into) {
		c, size := hex.percent_next(d.rest)
		into[count] = c
		count += 1
		d.rest = d.rest[size:]
	}
	return count, true
}

// https://www.rfc-editor.org/rfc/rfc4648.html#section-4
// White space between the letters is left out, as https://infra.spec.whatwg.org/#forgiving-base64-decode has it.
@(private = "file")
base64_next :: proc "contextless" (d: ^Data, into: []u8) -> (count: int, ok: bool) {
	group: u32
	bits, at := 0, 0
	for at < len(d.rest) && (bits > 0 || count + 3 <= len(into)) { // it stops only where a group of four letters ends
		c, size := hex.percent_next(d.rest[at:])
		at += size
		switch c {
		case ' ', '\t', '\n', '\r', '\f', '=': continue
		}
		value := base64.digit_value(c)
		if value == base64.NO_DIGIT {
			return count, false
		}
		group = group << 6 | u32(value)
		bits += 6
		if bits >= 8 {
			bits -= 8
			into[count] = u8(group >> uint(bits))
			count += 1
		}
	}
	d.rest = d.rest[at:]
	return count, true
}