package browse

import "lib:html"

/*
Pictures that are in the page itself, as data URLs: https://www.rfc-editor.org/rfc/rfc2397.html#section-3
*/

// Finds such a picture, or makes one as if it had come from a server.
data_picture :: proc "contextless" (reference: string) -> (k: Key, ok: bool) {
	comma := 0
	for comma < len(reference) && reference[comma] != ',' {
		comma += 1
	}
	BASE64 :: ";base64"
	if comma == len(reference) {
		return
	}
	is_base64 := comma >= len(BASE64) && html.same(reference[comma - len(BASE64):comma], BASE64)
	// It is far too long to be an address, so its hash stands for it.
	name: [len("data:") + 16]u8
	at := copy(name[:], "data:")
	hash := address_hash(reference)
	hex := "0123456789abcdef"
	for i in 0 ..< uint(16) {
		name[at + int(i)] = hex[hash >> (60 - 4 * i) & 15]
	}
	if k, ok = resource_find(string(name[:])); ok {
		return
	}
	if k, ok = resource_new(string(name[:]), part = true); !ok {
		return
	}
	r := resource_of(k)
	r.type, r.state = .Picture, .Body // so that nothing takes its place meanwhile
	text := reference[comma + 1:]
	if base64_add(r, text) if is_base64 else plain_add(r, text) {
		r.state = .Done
	} else {
		resource_fail(r, "The picture in the page is damaged")
	}
	return k, true
}

// https://www.rfc-editor.org/rfc/rfc4648.html#section-4
// White space between the letters is left out, as https://infra.spec.whatwg.org/#forgiving-base64-decode has it.
@(private = "file")
base64_add :: proc "contextless" (r: ^Resource, text: string) -> bool {
	part: [3 * 256]u8
	count, bits := 0, 0
	group: u32
	for i in 0 ..< len(text) {
		value: u8
		switch c := text[i]; c {
		case 'A' ..= 'Z':             value = c - 'A'
		case 'a' ..= 'z':             value = c - 'a' + 26
		case '0' ..= '9':             value = c - '0' + 52
		case '+':                     value = 62
		case '/':                     value = 63
		case ' ', '\t', '\n', '\r', '\f', '=': continue
		case:                         return false
		}
		group = group << 6 | u32(value)
		bits += 6
		if bits >= 8 {
			bits -= 8
			part[count] = u8(group >> uint(bits))
			count += 1
			if count == len(part) {
				resource_add(r, part[:]) or_return
				count = 0
			}
		}
	}
	return resource_add(r, part[:count])
}
// https://url.spec.whatwg.org/#percent-decode, up to a fragment
@(private = "file")
plain_add :: proc "contextless" (r: ^Resource, text: string) -> bool {
	digit :: proc "contextless" (c: u8) -> (value: u8, ok: bool) {
		switch c {
		case '0' ..= '9': return c - '0', true
		case 'a' ..= 'f': return c - 'a' + 10, true
		case 'A' ..= 'F': return c - 'A' + 10, true
		}
		return
	}
	part: [512]u8
	count := 0
	for at := 0; at < len(text) && text[at] != '#'; at += 1 {
		part[count] = text[at]
		if text[at] == '%' && at + 2 < len(text) {
			high, is_high := digit(text[at + 1])
			low, is_low := digit(text[at + 2])
			if is_high && is_low {
				part[count] = high << 4 | low
				at += 2
			}
		}
		count += 1
		if count == len(part) {
			resource_add(r, part[:]) or_return
			count = 0
		}
	}
	return resource_add(r, part[:count])
}