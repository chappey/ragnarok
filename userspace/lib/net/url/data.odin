#+vet !unused-procedures
package url

import "lib:fmt"

/*
Addresses that hold what they are for themselves: https://www.rfc-editor.org/rfc/rfc2397.html#section-3
and https://fetch.spec.whatwg.org/#data-url-processor
*/

Data :: struct {
	type:      string, // as it stands there, such as text/plain;charset=utf-8, or ""
	is_base64: bool,
	rest:      string, // what `data_next` has not read yet
}

is_data :: proc "contextless" (text: string) -> bool {
	return fmt.starts_fold(text, "data:")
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
	if at := len(d.type) - len(WORD); at > 0 && fmt.equal_fold(d.type[at:], WORD) {
		for at > 0 && d.type[at - 1] == ' ' {
			at -= 1
		}
		if at > 0 && d.type[at - 1] == ';' {
			d.type, d.is_base64 = d.type[:at - 1], true
		}
	}
	return d, true
}

// The next bytes of it, at least one unless it is over. `into` has room for 3 or more; all fits if that is as long as `rest`.
// False if this is no Base64.
data_next :: proc "contextless" (d: ^Data, into: []u8) -> (count: int, ok: bool) {
	if d.is_base64 {
		return base64_next(d, into)
	}
	// https://url.spec.whatwg.org/#percent-decode
	at := 0
	for at < len(d.rest) && count < len(into) {
		into[count] = d.rest[at]
		if d.rest[at] == '%' && at + 2 < len(d.rest) {
			high, low := fmt.hex_digit(d.rest[at + 1]), fmt.hex_digit(d.rest[at + 2])
			if high < 16 && low < 16 {
				into[count] = high << 4 | low
				at += 2
			}
		}
		at += 1
		count += 1
	}
	d.rest = d.rest[at:]
	return count, true
}

// https://www.rfc-editor.org/rfc/rfc4648.html#section-4
// White space between the letters is left out, as https://infra.spec.whatwg.org/#forgiving-base64-decode has it.
@(private = "file")
base64_next :: proc "contextless" (d: ^Data, into: []u8) -> (count: int, ok: bool) {
	group: u32
	bits, at := 0, 0
	for at < len(d.rest) && (bits > 0 || count + 3 <= len(into)) { // it stops only where a group of four letters ends
		value: u8
		c := d.rest[at]
		at += 1
		if c == '%' && at + 1 < len(d.rest) {
			high, low := fmt.hex_digit(d.rest[at]), fmt.hex_digit(d.rest[at + 1])
			if high < 16 && low < 16 {
				c = high << 4 | low
				at += 2
			}
		}
		switch c {
		case 'A' ..= 'Z': value = c - 'A'
		case 'a' ..= 'z': value = c - 'a' + 26
		case '0' ..= '9': value = c - '0' + 52
		case '+':         value = 62
		case '/':         value = 63
		case ' ', '\t', '\n', '\r', '\f', '=': continue
		case:             return count, false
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