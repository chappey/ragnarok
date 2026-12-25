package html

import "lib:charset"
import "lib:fmt"

// From the bytes of a page to UTF-8. https://html.spec.whatwg.org/multipage/parsing.html#the-input-byte-stream

// Looks for charset= in a value such as text/html; charset=utf-8.
// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#extracting-character-encodings-from-meta-elements
charset_in :: proc "contextless" (value: string) -> charset.Encoding {
	NAME :: "charset"
	for i := 0; i + len(NAME) < len(value); i += 1 {
		if !same(value[i:][:len(NAME)], NAME) {
			continue
		}
		at := i + len(NAME)
		for at < len(value) && is_space(value[at]) {
			at += 1
		}
		if at < len(value) && value[at] == '=' {
			return charset.find(value[at + 1:])
		}
	}
	return .Unknown
}

// https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding, where the first 1024 bytes
// are searched for a <meta>. Here any charset= in one of them counts, whatever stands around it.
@(private)
charset_guess :: proc "contextless" (data: []u8) -> charset.Encoding {
	start := string(data[:min(len(data), 1024)])
	for i := 0; i + 6 < len(start); i += 1 {
		if start[i] != '<' || !same(start[i + 1:][:4], "meta") {
			continue
		}
		end := i
		for end < len(start) && start[end] != '>' {
			end += 1
		}
		if found := charset_in(start[i:end]); found != .Unknown {
			return .Utf8 if found == .Utf16_Le || found == .Utf16_Be else found // it could be read as it is
		}
	}
	// A page that says nothing is an old one, unless all in it is valid.
	return .Utf8 if charset.is_utf8(data) else .Windows_1252
}

// Puts a file into d.bytes. https://html.spec.whatwg.org/multipage/parsing.html#preprocessing-the-input-stream
@(private)
input_take :: proc "contextless" (d: ^Document, data: []u8, said: charset.Encoding) {
	kind, size := charset.marked(data)
	if size == 0 {
		kind = said if said != .Unknown else charset_guess(data)
	}
	d.charset = kind
	count: int
	count, d.cut = charset.decode(d.bytes[d.used:], data[size:], kind)
	d.used += count
}

// Adds a character behind all others.
@(private)
rune_add :: proc "contextless" (d: ^Document, c: rune) {
	bytes, size := fmt.utf8_put(c)
	bytes_add(d, bytes[:size])
}

@(private)
bytes_add :: proc "contextless" (d: ^Document, bytes: []u8) {
	if d.used + len(bytes) > len(d.bytes) {
		d.cut = true
		return
	}
	d.used += copy(d.bytes[d.used:], bytes)
}
