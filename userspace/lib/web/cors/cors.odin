#+vet !unused-procedures
/*
Which requests a page may make to other servers, and what it may see of their answers: the rules of the Fetch Standard, on
the lines of a request or an answer (`Name: value\r\n`). Nothing here asks anybody.
https://fetch.spec.whatwg.org/#http-cors-protocol
*/
package cors

import "lib:strings"

NAMES_MOST :: 32 // our choice: fields of one request that need permission

// The next field, or not ok at the end. `at` begins with 0.
field_next :: proc "contextless" (head: string, at: ^int) -> (name, value: string, ok: bool) {
	for at^ < len(head) {
		line: string
		line, at^ = strings.line_at(head, at^)
		for i in 0 ..< len(line) {
			if line[i] == ':' {
				return line[:i], trim(line[i + 1:]), true
			}
		}
	}
	return
}

trim :: proc "contextless" (text: string) -> string {
	text := text
	for text != "" && is_blank(text[0]) {
		text = text[1:]
	}
	for text != "" && is_blank(text[len(text) - 1]) {
		text = text[:len(text) - 1]
	}
	return text
}

@(private)
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.2
is_token :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~':
		case: return false
		}
	}
	return text != ""
}

// What only the browser itself may say. https://fetch.spec.whatwg.org/#forbidden-request-header
is_forbidden :: proc "contextless" (name, value: string) -> bool {
	for one in ([?]string{
		"accept-charset", "accept-encoding", "access-control-request-headers", "access-control-request-method", "connection", "content-length",
		"cookie", "cookie2", "date", "dnt", "expect", "host", "keep-alive", "origin", "referer", "set-cookie", "te", "trailer",
		"transfer-encoding", "upgrade", "via",
	}) {
		if strings.equal_fold(name, one) {
			return true
		}
	}
	if strings.starts_fold(name, "proxy-") || strings.starts_fold(name, "sec-") {
		return true
	}
	if strings.equal_fold(name, "x-http-method") || strings.equal_fold(name, "x-http-method-override") || strings.equal_fold(name, "x-method-override") {
		rest := value
		for rest != "" {
			if is_forbidden_method(item_next(&rest)) {
				return true
			}
		}
	}
	return false
}

// https://fetch.spec.whatwg.org/#forbidden-method
is_forbidden_method :: proc "contextless" (method: string) -> bool {
	return strings.equal_fold(method, "CONNECT") || strings.equal_fold(method, "TRACE") || strings.equal_fold(method, "TRACK")
}

// https://fetch.spec.whatwg.org/#cors-safelisted-method
is_plain_method :: proc "contextless" (method: string) -> bool {
	return method == "GET" || method == "HEAD" || method == "POST"
}

// What a page could send anywhere with a form, so nobody has to be asked. https://fetch.spec.whatwg.org/#cors-safelisted-request-header
is_plain :: proc "contextless" (name, value: string) -> bool {
	if len(value) > 128 {
		return false
	}
	is_accept := strings.equal_fold(name, "accept")
	is_type := strings.equal_fold(name, "content-type")
	switch {
	case is_accept, is_type:
		for c in transmute([]u8)value { // https://fetch.spec.whatwg.org/#cors-unsafe-request-header-byte
			switch c {
			case '"', '(', ')', ':', '<', '>', '?', '@', '[', '\\', ']', '{', '}', 0x7F: return false
			case 0 ..< 0x20:
				if c != '\t' {
					return false
				}
			}
		}
		if is_accept {
			return true
		}
		kind := value
		for i in 0 ..< len(value) {
			if value[i] == ';' {
				kind = trim(value[:i])
				break
			}
		}
		return strings.equal_fold(kind, "application/x-www-form-urlencoded") || strings.equal_fold(kind, "multipart/form-data") || strings.equal_fold(kind, "text/plain")
	case strings.equal_fold(name, "accept-language"), strings.equal_fold(name, "content-language"):
		for c in transmute([]u8)value {
			switch c {
			case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', ' ', '*', ',', '-', '.', ';', '=':
			case: return false
			}
		}
		return true
	case strings.equal_fold(name, "range"): // one with a beginning, and maybe an end
		if !strings.starts_fold(value, "bytes=") || len(value) < 8 || value[6] < '0' || value[6] > '9' {
			return false
		}
		lines := 0
		for c in transmute([]u8)value[6:] {
			lines += int(c == '-')
			if c != '-' && (c < '0' || c > '9') {
				return false
			}
		}
		return lines == 1
	}
	return false
}

// Whether another server has to allow this first, as no form could have sent it. https://fetch.spec.whatwg.org/#cors-preflight-fetch
asks_first :: proc "contextless" (method, fields: string) -> bool {
	names: [NAMES_MOST]string
	return !is_plain_method(method) || names_read(fields, &names) != 0
}

// The names of all that is not plain, or a negative number if there are too many. https://fetch.spec.whatwg.org/#cors-unsafe-request-header-names
@(private)
names_read :: proc "contextless" (fields: string, names: ^[NAMES_MOST]string) -> (count: int) {
	bytes := 0
	for pass in 0 ..< 2 { // plain ones count only up to 1024 bytes together
		at := 0
		for name, value in field_next(fields, &at) {
			plain := is_plain(name, value)
			if pass == 0 {
				bytes += len(value) if plain else 0
				continue
			}
			if plain && bytes <= 1024 {
				continue
			}
			if count == NAMES_MOST {
				return -1
			}
			names[count] = name
			count += 1
		}
	}
	return
}

// The value of Access-Control-Request-Headers: in small letters and in order, as servers compare it with a text they have.
names_write :: proc "contextless" (fields: string, into: []u8) -> (text: string, ok: bool) {
	names: [NAMES_MOST]string
	count := names_read(fields, &names)
	if count < 0 {
		return
	}
	for i in 1 ..< count {
		for j := i; j > 0 && is_before(names[j], names[j - 1]); j -= 1 {
			names[j], names[j - 1] = names[j - 1], names[j]
		}
	}
	at := 0
	for name, i in names[:count] {
		if i > 0 && strings.equal_fold(name, names[i - 1]) {
			continue
		}
		if at + len(name) + 1 > len(into) {
			return
		}
		at += copy(into[at:], "," if at > 0 else "")
		for c in transmute([]u8)name {
			into[at] = strings.lower(c)
			at += 1
		}
	}
	return string(into[:at]), true
}

is_before :: proc "contextless" (a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if x, y := strings.lower(a[i]), strings.lower(b[i]); x != y {
			return x < y
		}
	}
	return len(a) < len(b)
}

// Whether a page from `origin` may see an answer. `with`: cookies were sent, or would have been. https://fetch.spec.whatwg.org/#concept-cors-check
allows :: proc "contextless" (head, origin: string, with: bool) -> bool {
	whose, count := only(head, "access-control-allow-origin")
	if count != 1 { // several are a mistake of the server, and none of them counts
		return false
	}
	if whose == "*" && !with {
		return true
	}
	if whose != origin {
		return false
	}
	said, _ := only(head, "access-control-allow-credentials")
	return !with || said == "true"
}

/*
Whether the server allows the method and the fields, by its answer to the question before a request. With a `*` it allows
Authorization as well: the standard wants that to be named, but other browsers let it pass and servers count on it.
https://fetch.spec.whatwg.org/#cors-preflight-fetch
*/
allows_use :: proc "contextless" (head, method, fields: string, with: bool) -> bool {
	if !is_plain_method(method) && !is_listed(head, "access-control-allow-methods", method, with, folds = false) {
		return false
	}
	names: [NAMES_MOST]string
	count := names_read(fields, &names)
	if count < 0 {
		return false
	}
	for name in names[:count] {
		if !is_listed(head, "access-control-allow-headers", name, with, folds = true) {
			return false
		}
	}
	return true
}

// Whether a page may see that field of an answer from another server. https://fetch.spec.whatwg.org/#cors-safelisted-response-header-name
is_shown :: proc "contextless" (head, name: string, with: bool) -> bool {
	for one in ([?]string{"cache-control", "content-language", "content-length", "content-type", "expires", "last-modified", "pragma"}) {
		if strings.equal_fold(name, one) {
			return true
		}
	}
	return is_listed(head, "access-control-expose-headers", name, with, folds = true)
}

@(private)
only :: proc "contextless" (head, name: string) -> (value: string, count: int) {
	at := 0
	for one, said in field_next(head, &at) {
		if strings.equal_fold(one, name) {
			value = said
			count += 1
		}
	}
	return
}

@(private)
is_listed :: proc "contextless" (head, list, word: string, with, folds: bool) -> bool {
	at := 0
	for name, value in field_next(head, &at) {
		if !strings.equal_fold(name, list) {
			continue
		}
		rest := value
		for rest != "" {
			one := item_next(&rest)
			if one == "*" && !with || one == word || folds && strings.equal_fold(one, word) {
				return true
			}
		}
	}
	return false
}

@(private)
item_next :: proc "contextless" (rest: ^string) -> (item: string) {
	end := 0
	for end < len(rest) && rest[end] != ',' {
		end += 1
	}
	item = trim(rest[:end])
	rest^ = rest[min(end + 1, len(rest)):]
	return
}
