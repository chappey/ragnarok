#+vet !unused-procedures
package js

import "lib:encoding/hex"
import "lib:strconv"
import "lib:strings"
import "lib:text/unicode"
import "lib:text/utf8"

/*
URL and URLSearchParams: https://url.spec.whatwg.org/

An address is kept as one text in ASCII, with where its parts begin. Setting a part puts the text together again and
reads it as a new one. Left out: hosts that are not ASCII, which would need IDNA and are no valid address here, drive
letters in `file:`, and the shortest form of an IPv6 address.
*/

@(private="file", rodata)
URL_METHODS := [?]Method{{"toJSON", url_href, 0}, {"toString", url_href, 0}}

@(private="file", rodata)
URL_STATICS := [?]Method{{"canParse", url_can_parse, 1}}

@(private="file", rodata)
PARAMS_METHODS := [?]Method {
	{"append", params_append, 2},
	{"delete", params_delete, 1},
	{"entries", params_entries, 0},
	{"forEach", params_for_each, 1},
	{"get", params_get, 1},
	{"getAll", params_get_all, 1},
	{"has", params_has, 1},
	{"keys", params_keys, 0},
	{"set", params_set, 2},
	{"sort", params_sort, 0},
	{"toString", params_to_string, 0},
	{"values", params_values, 0},
}

Address_Part :: enum u8 {
	Href,
	Protocol,
	Username,
	Password,
	Host,
	Hostname,
	Port,
	Pathname,
	Search,
	Hash,
	Origin,
}

@(private="file", rodata)
PART_NAMES := [Address_Part]string {
	.Href = "href", .Protocol = "protocol", .Username = "username", .Password = "password", .Host = "host",
	.Hostname = "hostname", .Port = "port", .Pathname = "pathname", .Search = "search", .Hash = "hash", .Origin = "origin",
}

@(private)
url_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "URL", url_make, 1, .Url, URL_METHODS[:], URL_STATICS[:]) or_return
	proto := vm.protos[.Url]
	tag_add(vm, proto, "URL") or_return
	for name, part in PART_NAMES {
		getter_add(vm, proto, name, part_get, part_set if part != .Origin else nil, int(part)) or_return
		proto.table.entries[proto.table.count - 1].flags += {.Enumerable} // as Web IDL has it
	}
	getter_add(vm, proto, "searchParams", url_search_params) or_return
	class_add(vm, "URLSearchParams", params_make, 0, .Url_Params, PARAMS_METHODS[:]) or_return
	params := vm.protos[.Url_Params]
	tag_add(vm, params, "URLSearchParams") or_return
	getter_add(vm, params, "size", params_size) or_return
	return method_share(vm, params, "entries", params, vm.names[.Iterator])

}

// -- Reading an address --
// https://url.spec.whatwg.org/#url-parsing

@(private="file")
Pieces :: struct {
	scheme, user, password, host, port, path, query, fragment: string,
	folder:        string, // of the base, in front of a path that is relative
	has_authority: bool,
	has_query:     bool,
	has_fragment:  bool,
	is_opaque:     bool, // it is no path with slashes, as in mailto:
}

@(private="file")
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == '\t' || c == '\n' || c == '\r'
}

@(private="file")
is_special :: proc "contextless" (scheme: string) -> (special: bool, port: string) {
	switch scheme {
	case "http", "ws":   return true, "80"
	case "https", "wss": return true, "443"
	case "ftp":          return true, "21"
	case "file":         return true, ""
	}
	return
}

// The length of a scheme in front of a colon, or 0
@(private="file")
scheme_size :: proc "contextless" (text: string) -> int {
	for c, i in transmute([]u8)text {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z':
		case '0' ..= '9', '+', '-', '.':
			if i == 0 {
				return 0
			}
		case ':': return i
		case: return 0
		}
	}
	return 0
}

@(private="file")
index_any :: proc "contextless" (text, any_of: string) -> int {
	for c, i in transmute([]u8)text {
		for wanted in transmute([]u8)any_of {
			if c == wanted {
				return i
			}
		}
	}
	return len(text)
}

@(private="file")
href_text :: proc "contextless" (u: ^Url) -> string {
	return string_text(as_string(u.href), nil)
}

// An address that is read already
@(private="file")
Address :: struct {
	text:  string,
	parts: Url_Parts,
}

@(private="file")
address_of :: proc "contextless" (u: ^Url) -> Address {
	return {href_text(u), u.parts}
}

@(private="file")
pieces_of :: proc "contextless" (a: Address) -> (p: Pieces) {
	t, at := a.text, a.parts
	p.scheme = t[:at.scheme_end]
	p.has_authority = at.user > at.scheme_end + 1
	if p.has_authority {
		p.user = t[at.user:at.password]
		end := at.host - 1 if at.host > at.user else at.host
		p.password = t[at.password + 1:end] if end > at.password else ""
		p.host = t[at.host:at.port]
		p.port = t[at.port + 1:at.path] if at.path > at.port else ""
	}
	p.path = t[at.path:at.query]
	p.has_query = at.fragment > at.query
	p.query = t[at.query + 1:at.fragment] if p.has_query else ""
	p.has_fragment = len(t) > int(at.fragment)
	p.fragment = t[at.fragment + 1:] if p.has_fragment else ""
	p.is_opaque = !p.has_authority && (p.path == "" || p.path[0] != '/')
	return
}

// `text` has no blanks at its ends or within. `lower` has room for a scheme.
@(private="file")
split :: proc "contextless" (text: string, base: ^Address, lower: []u8) -> (p: Pieces, valid: bool) {
	rest := text
	b: Pieces
	if base != nil {
		b = pieces_of(base^)
	}
	size := scheme_size(rest)
	if size > len(lower) {
		return
	}
	if size > 0 {
		for i in 0 ..< size {
			lower[i] = u8(unicode.lower_of(rune(rest[i])))
		}
		p.scheme = string(lower[:size])
		rest = rest[size + 1:]
	}
	special, _ := is_special(p.scheme if size > 0 else b.scheme)
	ends := "/\\?#" if special else "/?#"
	is_slash :: proc "contextless" (text: string, at: int, special: bool) -> bool {
		return at < len(text) && (text[at] == '/' || special && text[at] == '\\')
	}
	// With the scheme of the base, and no slashes, it is relative all the same: "special relative or authority"
	// https://url.spec.whatwg.org/#url-parsing
	is_relative := size == 0 || special && base != nil && p.scheme == b.scheme && !is_slash(rest, 0, true)
	if is_relative && base == nil {
		return
	}
	hash := index_any(rest, "#")
	if hash < len(rest) {
		p.fragment, p.has_fragment = rest[hash + 1:], true
		rest = rest[:hash]
	}
	if is_relative && b.is_opaque {
		if rest != "" || !p.has_fragment {
			return
		}
		fragment := p.fragment
		p = b
		p.fragment, p.has_fragment = fragment, true
		return p, true
	}
	query := index_any(rest, "?")
	if query < len(rest) {
		p.query, p.has_query = rest[query + 1:], true
		rest = rest[:query]
	}
	slashes := 0
	for is_slash(rest, slashes, special) {
		slashes += 1
	}
	if slashes >= 2 || !is_relative && special {
		p.has_authority = true
		if special && p.scheme != "file" && (size > 0 || b.scheme != "file") {
			rest = rest[slashes:]
		} else {
			rest = rest[min(slashes, 2):]
		}
		end := index_any(rest, ends)
		authority := rest[:end]
		p.path = rest[end:]
		if size == 0 {
			p.scheme = b.scheme
		}
		for i := len(authority) - 1; i >= 0; i -= 1 {
			if authority[i] == '@' {
				p.user = authority[:i]
				authority = authority[i + 1:]
				if colon := index_any(p.user, ":"); colon < len(p.user) {
					p.password = p.user[colon + 1:]
					p.user = p.user[:colon]
				}
				break
			}
		}
		p.host = authority
		for i := len(authority) - 1; i >= 0 && authority[i] != ']'; i -= 1 {
			if authority[i] == ':' {
				p.host, p.port = authority[:i], authority[i + 1:]
				break
			}
		}
		return p, true
	}
	if !is_relative {
		p.path = rest
		p.is_opaque = slashes == 0
		return p, true
	}
	q := b
	q.fragment, q.has_fragment = p.fragment, p.has_fragment
	if rest == "" {
		if p.has_query {
			q.query, q.has_query = p.query, true
		}
		return q, true
	}
	q.query, q.has_query = p.query, p.has_query
	q.path = rest
	if slashes == 0 {
		for i := len(b.path); i > 0; i -= 1 {
			if b.path[i - 1] == '/' {
				q.folder = b.path[:i]
				break
			}
		}
	}
	return q, true
}

// `strange` are the characters in ASCII that are written as % and two digits, besides those that nobody can see.
// https://url.spec.whatwg.org/#percent-encoded-bytes
@(private="file")
encoded_put :: proc "contextless" (b: ^Builder, text, strange: string) {
	next: for c in transmute([]u8)text {
		is_strange := c <= ' ' || c >= 0x7F
		for s in transmute([]u8)strange {
			is_strange |= c == s
		}
		if is_strange {
			put_unit(b, '%')
			put_unit(b, u16(hex.digit(c >> 4, true)))
			put_unit(b, u16(hex.digit(c, true)))
		} else {
			put_unit(b, u16(c))
		}
	}
}

PATH_STRANGE :: "\"#<>?`{}^"
USER_STRANGE :: PATH_STRANGE + "/:;=@[\\]|"

// How many dots a segment of a path is, or 0 if it is no such one
@(private="file")
dots_of :: proc "contextless" (segment: string) -> (dots: int) {
	for i := 0; i < len(segment); dots += 1 {
		if segment[i] == '.' {
			i += 1
		} else if len(segment) >= i + 3 && segment[i] == '%' && segment[i + 1] == '2' && segment[i + 2] | 32 == 'e' {
			i += 3
		} else {
			return 0
		}
	}
	return dots if dots <= 2 else 0
}

@(private="file")
path_put :: proc "contextless" (b: ^Builder, start: int, path: string, special, is_folder: bool) {
	rest := path
	if rest != "" && (rest[0] == '/' || special && rest[0] == '\\') {
		rest = rest[1:]
	}
	for {
		end := index_any(rest, "/\\" if special else "/")
		last := end == len(rest)
		if last && is_folder { // what is behind the last slash of the base does not count
			return
		}
		dots := dots_of(rest[:end])
		if dots == 2 {
			bytes := ([^]u8)(b.raw)
			for b.count > start {
				b.count -= 1
				if bytes[b.count] == '/' {
					break
				}
			}
		}
		if dots == 0 {
			put_unit(b, '/')
			encoded_put(b, rest[:end], PATH_STRANGE)
		} else if last {
			put_unit(b, '/')
		}
		if last {
			return
		}
		rest = rest[end + 1:]
	}
}

// For ASCII
// https://url.spec.whatwg.org/#host-parsing
@(private="file")
host_put :: proc "contextless" (b: ^Builder, host: string, special: bool) -> bool {
	if host == "" {
		return true
	}
	if host[0] == '[' {
		if len(host) < 4 || host[len(host) - 1] != ']' {
			return false
		}
		put_unit(b, '[')
		colons := 0
		for c in transmute([]u8)host[1:len(host) - 1] {
			if c != ':' && c != '.' && digit_of(c) > 15 {
				return false
			}
			colons += int(c == ':')
			put_unit(b, u16(unicode.lower_of(rune(c))))
		}
		put_unit(b, ']')
		return colons >= 2 && colons <= 8
	}
	start := b.count
	for i := 0; i < len(host); i += 1 {
		c := host[i]
		if c == '%' && special {
			size: int
			if c, size = hex.percent_next(host[i:]); size == 1 {
				return false
			}
			i += size - 1
		}
		if c <= ' ' || c == 0x7F || index_any("#/:<>?@[\\]^|", string([]u8{c})) < 12 || special && (c == '%' || c >= 0x80) {
			return false
		}
		if c >= 0x80 {
			encoded_put(b, string([]u8{c}), "")
		} else {
			put_unit(b, u16(unicode.lower_of(rune(c)) if special else rune(c)))
		}
	}
	if b.failed {
		return true
	}
	if special {
		return address_check(b, start)
	}
	return true
}

// "Ends in a number": then it is an IPv4 address, or no host at all.
// https://url.spec.whatwg.org/#host-parsing
@(private="file")
address_check :: proc "contextless" (b: ^Builder, start: int) -> bool {
	text := string(([^]u8)(b.raw)[start:b.count])
	if text[len(text) - 1] == '.' {
		text = text[:len(text) - 1]
	}
	last := 0
	for c, i in transmute([]u8)text {
		if c == '.' {
			last = i + 1
		}
	}
	is_number := last < len(text)
	for c in transmute([]u8)text[last:] {
		is_number &&= c >= '0' && c <= '9' // 09 too, which is none below
	}
	if _, size := number_read(text[last:]); size == 0 && !is_number {
		return true
	}
	parts: [4]u64
	count := 0
	for rest := text; true; {
		end := index_any(rest, ".")
		number, size := number_read(rest[:end])
		if count == 4 || size == 0 {
			return false
		}
		parts[count] = number
		count += 1
		if end == len(rest) {
			break
		}
		rest = rest[end + 1:]
	}
	address := parts[count - 1]
	if address >= 1 << uint(8 * (5 - count)) {
		return false
	}
	for part, i in parts[:count - 1] {
		if part > 255 {
			return false
		}
		address += part << uint(8 * (3 - i))
	}
	b.count = start
	for i in 0 ..< 4 {
		if i > 0 {
			put_unit(b, '.')
		}
		buffer: [20]u8
		put_text(b, integer_text(buffer[:], i64(address >> uint(8 * (3 - i)) & 255)))
	}
	return true

	number_read :: proc "contextless" (text: string) -> (number: u64, size: int) {
		radix, digits := 10, text
		if len(text) > 1 && text[0] == '0' {
			radix, digits = 8, text[1:]
			if text[1] | 32 == 'x' {
				radix, digits = 16, text[2:]
			}
		}
		if digits == "" {
			return 0, len(text)
		}
		f, read := radix_parse(digits, radix)
		if read != len(digits) {
			return 0, 0
		}
		return u64(min(f, 1 << 40)), len(text)
	}
}

@(private="file")
has_blanks :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		if is_blank(c) {
			return true
		}
	}
	return false
}

// Step 3: they are taken out, wherever they are. `into` is as long as the text.
// https://url.spec.whatwg.org/#url-parsing
@(private="file")
without_blanks :: proc "contextless" (into: []u8, text: string) -> string {
	count := 0
	for c in transmute([]u8)text {
		if !is_blank(c) {
			into[count] = c
			count += 1
		}
	}
	return string(into[:count])
}

// Reads an address, relative to another one if there is one. `valid` is false if it is none.
@(private="file")
address_read :: proc "contextless" (vm: ^VM, given: string, base: ^Address) -> (href: Value, at: Url_Parts, valid: bool, ok: bool) {
	burn(vm, len(given) >> 3) or_return
	text := strings.trim_controls(given)
	if has_blanks(text) {
		clean := raw_new(vm, u8, len(text))
		(clean != nil) or_return
		text = without_blanks(clean[:len(text)], text)
	}
	b := builder(vm, len(text) + 64)
	at, valid = address_put(&b, text, base)
	if !valid {
		return UNDEFINED, at, false, true
	}
	href = builder_done(&b) or_return
	return href, at, true, true
}

Address_Result :: enum u8 {
	Valid,
	Invalid, // `new URL` would throw
	No_Room, // The buffer is too small, and nothing is said about the address.
}

/*
What `new URL(text, base).href` is, for the host, or `new URL(text).href` if `base` is empty. It needs no VM: no script
runs or can change it, nothing is allocated, and it takes as long as the texts are. They are UTF-8 and may not lie in
`buffer`, where the result begins at the start.

The base stands in front of the result until that is done. So the buffer has to be larger than the result: 6 bytes for
each of the base, 4 for each of the text and 64 are always enough.
*/
address_resolve :: proc "contextless" (text, base: string, buffer: []u8) -> (href: string, result: Address_Result) {
	from: Address
	if base != "" {
		from, result = address_write(buffer, base, nil)
		if result != .Valid {
			return "", result
		}
	}
	to: Address
	to, result = address_write(buffer[len(from.text):], text, &from if base != "" else nil)
	if result != .Valid {
		return "", result
	}
	return string(buffer[:copy(buffer, to.text)]), .Valid
}

@(private="file")
address_write :: proc "contextless" (buffer: []u8, given: string, base: ^Address) -> (a: Address, result: Address_Result) {
	room, text := buffer, strings.trim_controls(given) // step 1: https://url.spec.whatwg.org/#url-parsing
	if has_blanks(text) {
		if len(text) > len(room) {
			return {}, .No_Room
		}
		at := len(room) - len(text)
		text = without_blanks(room[at:], text)
		room = room[:at]
	}
	b := Builder{raw = raw_data(room), capacity = len(room)}
	valid: bool
	a.parts, valid = address_put(&b, text, base)
	if b.failed {
		return {}, .No_Room
	}
	if !valid {
		return {}, .Invalid
	}
	a.text = string(room[:b.count])
	return a, .Valid
}

// `text` is as `split` wants it.
@(private="file")
address_put :: proc "contextless" (b: ^Builder, text: string, base: ^Address) -> (at: Url_Parts, valid: bool) {
	lower: [32]u8
	p, is_one := split(text, base, lower[:])
	if !is_one {
		return at, false
	}
	special, usual := is_special(p.scheme)
	put_text(b, p.scheme)
	at.scheme_end = u32(b.count)
	put_unit(b, ':')
	at.user, at.password, at.host, at.port = u32(b.count), u32(b.count), u32(b.count), u32(b.count)
	if p.has_authority {
		put_text(b, "//")
		at.user = u32(b.count)
		encoded_put(b, p.user, USER_STRANGE)
		at.password = u32(b.count)
		if p.password != "" {
			put_unit(b, ':')
			encoded_put(b, p.password, USER_STRANGE)
		}
		if p.user != "" || p.password != "" {
			put_unit(b, '@')
		}
		at.host = u32(b.count)
		if !host_put(b, "" if p.scheme == "file" && p.host == "localhost" else p.host, special) || special && p.scheme != "file" && p.host == "" {
			return at, false
		}
		if p.host == "" && (p.user != "" || p.password != "" || p.port != "") {
			return at, false
		}
		at.port = u32(b.count)
		if p.port != "" {
			port, size := strconv.read_u64(p.port)
			if size != len(p.port) || port > 65535 {
				return at, false
			}
			buffer: [20]u8
			if digits := integer_text(buffer[:], i64(port)); digits != usual {
				put_unit(b, ':')
				put_text(b, digits)
			}
		}
	}
	at.path = u32(b.count)
	if p.is_opaque {
		for c in transmute([]u8)p.path {
			if c == ' ' { // only here it stays as it is
				put_unit(b, ' ')
			} else {
				encoded_put(b, string([]u8{c}), "")
			}
		}
	} else if p.path != "" || special {
		if p.folder != "" {
			path_put(b, int(at.path), p.folder, special, true)
		}
		path_put(b, int(at.path), p.path, special, false)
	}
	at.query = u32(b.count)
	if p.has_query {
		put_unit(b, '?')
		encoded_put(b, p.query, "\"#<>'" if special else "\"#<>")
	}
	at.fragment = u32(b.count)
	if p.has_fragment {
		put_unit(b, '#')
		encoded_put(b, p.fragment, "\"<>`")
	}
	return at, true
}

@(private="file")
invalid :: proc "contextless" (vm: ^VM) -> bool {
	return throw_type(vm, "Invalid URL")
}

// What the constructor and `canParse` are given
@(private="file")
address_from :: proc "contextless" (vm: ^VM, args: []Value) -> (href: Value, at: Url_Parts, valid: bool, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	text := string_utf8(vm, s) or_return
	if arg(args, 1) == UNDEFINED {
		return address_read(vm, text, nil)
	}
	t := to_string(vm, args[1]) or_return
	other := string_utf8(vm, t) or_return
	base: Address
	whole: Value
	whole, base.parts, valid = address_read(vm, other, nil) or_return
	if !valid {
		return UNDEFINED, at, false, true
	}
	base.text = string_text(as_string(whole), nil)
	return address_read(vm, text, &base)
}

@(private="file")
url_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor URL requires 'new'")
	}
	proto := proto_for(vm, vm.new_target, .Url) or_return
	href, parts, valid := address_from(vm, args) or_return
	if !valid {
		return UNDEFINED, invalid(vm)
	}
	u := object_new(vm, Url, .Url, proto)
	(u != nil) or_return
	u.href, u.parts = href, parts
	return object_value(u), true
}

@(private="file")
url_can_parse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, valid := address_from(vm, args) or_return
	return bool_value(valid), true
}

@(private="file")
this_url :: proc "contextless" (vm: ^VM, this: Value) -> (u: ^Url, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Url {
		return nil, throw_type(vm, "Receiver is not a URL")
	}
	return (^Url)(as_object(this)), true
}

@(private="file")
url_href :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	u := this_url(vm, this) or_return
	return u.href, true
}

@(private="file")
part_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	u := this_url(vm, this) or_return
	p, at, t := pieces_of(address_of(u)), u.parts, href_text(u)
	part: string
	switch Address_Part(as_int(vm.callee.data[0])) {
	case .Href:     return u.href, true
	case .Protocol: part = t[:at.scheme_end + 1]
	case .Username: part = p.user
	case .Password: part = p.password
	case .Host:     part = t[at.host:at.path]
	case .Hostname: part = p.host
	case .Port:     part = p.port
	case .Pathname: part = p.path
	case .Search:   part = t[at.query:at.fragment] if len(p.query) > 0 else ""
	case .Hash:     part = t[at.fragment:] if len(p.fragment) > 0 else ""
	case .Origin: // https://url.spec.whatwg.org/#origin
		if special, _ := is_special(p.scheme); !special || p.scheme == "file" {
			part = "null"
			break
		}
		b := builder(vm)
		put_text(&b, p.scheme)
		put_text(&b, "://")
		put_text(&b, t[at.host:at.path])
		return builder_done(&b)
	}
	s := string_new(vm, part)
	return string_value(s), s != nil
}

// What makes no valid address is ignored, but for `href`.
// https://url.spec.whatwg.org/#url-class
@(private="file")
part_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	part := Address_Part(as_int(vm.callee.data[0]))
	u := this_url(vm, this) or_return
	s := to_string(vm, arg(args, 0)) or_return
	text := string_utf8(vm, s) or_return
	if part == .Href {
		href, parts, valid := address_read(vm, text, nil) or_return
		if !valid {
			return UNDEFINED, invalid(vm)
		}
		u.href, u.parts = href, parts
		return UNDEFINED, params_read(vm, u)
	}
	href, parts, valid := part_put(vm, address_of(u), part, text) or_return
	if valid {
		u.href, u.parts = href, parts
		if part == .Search {
			params_read(vm, u) or_return
		}
	}
	return UNDEFINED, true
}

// What an address is once a part of it is another one, for the host. `valid` is false if it stays as it is.
// https://html.spec.whatwg.org/multipage/links.html#htmlhyperlinkelementutils
address_change :: proc "contextless" (vm: ^VM, address: string, part: Address_Part, text: string) -> (href: Value, valid: bool, ok: bool) {
	whole, at, fits := address_read(vm, address, nil) or_return
	if !fits {
		return UNDEFINED, false, true
	}
	href, _, valid = part_put(vm, {string_text(as_string(whole), nil), at}, part, text) or_return
	return href, valid, true
}

// The same for any part but .Href and .Origin
@(private="file")
part_put :: proc "contextless" (vm: ^VM, a: Address, part: Address_Part, text: string) -> (href: Value, parts: Url_Parts, valid: bool, ok: bool) {
	p := pieces_of(a)
	old_special, _ := is_special(p.scheme)
	strange := ""
	#partial switch part {
	case .Protocol:
		size := index_any(text, ":")
		if special, _ := is_special(text[:size]); special != old_special || size == 0 {
			return UNDEFINED, {}, false, true
		}
		p.scheme = text[:size]
	case .Pathname:
		if p.is_opaque {
			return UNDEFINED, {}, false, true
		}
		p.path, strange = text, "?#"
	case .Search:
		p.query = text[1:] if text != "" && text[0] == '?' else text
		p.has_query, strange = text != "", "#"
	case .Hash:
		p.fragment = text[1:] if text != "" && text[0] == '#' else text
		p.has_fragment = text != ""
	case:
		if !p.has_authority || p.host == "" || p.scheme == "file" {
			return UNDEFINED, {}, false, true
		}
		#partial switch part {
		case .Username: p.user, strange = text, USER_STRANGE
		case .Password: p.password, strange = text, USER_STRANGE
		case .Port:     p.port = text[:digits_size(text)]
			if text != "" && p.port == "" {
				return UNDEFINED, {}, false, true
			}
		case .Hostname, .Host:
			end := index_any(text, "/\\?#")
			p.host = text[:end]
			if colon := index_any(p.host, ":"); part == .Host && colon < len(p.host) && p.host[0] != '[' {
				p.port = p.host[colon + 1:]
				p.host = p.host[:colon]
				p.port = p.port[:digits_size(p.port)]
			}
			if p.host == "" || index_any(p.host, "@") < len(p.host) {
				return UNDEFINED, {}, false, true
			}
		}
	}
	return pieces_join(vm, p, part, strange)
}

@(private="file")
digits_size :: proc "contextless" (text: string) -> int {
	_, size := strconv.read_u64(text)
	return size
}

@(private="file")
pieces_join :: proc "contextless" (vm: ^VM, p: Pieces, changed: Address_Part, strange: string) -> (href: Value, parts: Url_Parts, valid: bool, ok: bool) {
	burn(vm, (len(p.path) + len(p.query) + len(p.fragment)) >> 3) or_return
	b := builder(vm, 128)
	piece :: proc "contextless" (b: ^Builder, text: string, is_changed: bool, strange: string) {
		if is_changed && strange != "" {
			encoded_put(b, text, strange)
		} else {
			put_text(b, text)
		}
	}
	put_text(&b, p.scheme)
	put_unit(&b, ':')
	if p.has_authority {
		put_text(&b, "//")
		piece(&b, p.user, changed == .Username, strange)
		if p.password != "" {
			put_unit(&b, ':')
			piece(&b, p.password, changed == .Password, strange)
		}
		if p.user != "" || p.password != "" {
			put_unit(&b, '@')
		}
		put_text(&b, p.host)
		if p.port != "" {
			put_unit(&b, ':')
			put_text(&b, p.port)
		}
	}
	if !p.is_opaque && (p.path == "" || p.path[0] != '/') {
		put_unit(&b, '/')
	}
	piece(&b, p.path, changed == .Pathname, strange)
	if p.has_query {
		put_unit(&b, '?')
		piece(&b, p.query, changed == .Search, strange)
	}
	if p.has_fragment {
		put_unit(&b, '#')
		put_text(&b, p.fragment)
	}
	whole := builder_done(&b) or_return
	text := string_utf8(vm, as_string(whole)) or_return
	return address_read(vm, text, nil)
}

// -- URLSearchParams, and what forms send --
// https://url.spec.whatwg.org/#interface-urlsearchparams

@(private="file")
params_new :: proc "contextless" (vm: ^VM, proto: ^Object) -> ^Url_Params {
	list := array_new(vm)
	if list == nil {
		return nil
	}
	p := object_new(vm, Url_Params, .Url_Params, proto)
	if p != nil {
		p.list = list
	}
	return p
}

@(private="file")
url_search_params :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	u := this_url(vm, this) or_return
	if u.params == nil {
		p := params_new(vm, vm.protos[.Url_Params])
		(p != nil) or_return
		p.url, u.params = u, p
		params_read(vm, u) or_return
	}
	return object_value(u.params), true
}

// The address has another query now.
@(private="file")
params_read :: proc "contextless" (vm: ^VM, u: ^Url) -> bool {
	if u.params == nil {
		return true
	}
	u.params.list.count, u.params.list.length = 0, 0
	keep(vm, u.href)
	return query_read(vm, u.params.list, pieces_of(address_of(u)).query)
}

// https://url.spec.whatwg.org/#urlencoded-parsing
query_read :: proc "contextless" (vm: ^VM, list: ^Array, query: string) -> bool {
	burn(vm, len(query) >> 3) or_return
	mark := vm.temps_count
	for rest := query; rest != ""; {
		end := index_any(rest, "&")
		pair := rest[:end]
		rest = rest[min(end + 1, len(rest)):]
		if pair == "" {
			continue
		}
		equal := index_any(pair, "=")
		values: [2]Value
		for part, side in ([2]string{pair[:equal], pair[min(equal + 1, len(pair)):]}) {
			bytes := raw_new(vm, u8, max(len(part), 1))
			(bytes != nil) or_return
			count := 0
			for i := 0; i < len(part); {
				c, size := hex.percent_next(part[i:])
				bytes[count] = ' ' if part[i] == '+' else c
				count += 1
				i += size
			}
			s := string_new(vm, string(bytes[:count]))
			(s != nil) or_return
			values[side] = string_value(s)
		}
		array_push_all(vm, list, values[0], values[1]) or_return
		vm.temps_count = mark
	}
	return true
}

// https://url.spec.whatwg.org/#urlencoded-serializing
@(private="file")
query_write :: proc "contextless" (vm: ^VM, list: ^Array) -> (result: Value, ok: bool) {
	b := builder(vm)
	for v, i in list.items[:list.count] {
		if i > 0 {
			put_unit(&b, '=' if i & 1 == 1 else '&')
		}
		s := as_string(v)
		for at := 0; at < int(s.length); {
			c, units := rune_at(s, at)
			at += units
			bytes, size := utf8.encode_rune(0xFFFD if c >= 0xD800 && c < 0xE000 else c)
			for byte in bytes[:size] {
				switch byte {
				case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '*', '-', '.', '_': put_unit(&b, u16(byte))
				case ' ': put_unit(&b, '+')
				case:
					put_unit(&b, '%')
					put_unit(&b, u16(hex.digit(byte >> 4, true)))
					put_unit(&b, u16(hex.digit(byte, true)))
				}
			}
		}
		burn(vm, int(s.length) >> 3) or_return
	}
	return builder_done(&b)
}

// The address that it belongs to gets the new query, as in its "update".
// https://url.spec.whatwg.org/#interface-urlsearchparams
@(private="file")
params_changed :: proc "contextless" (vm: ^VM, params: ^Url_Params) -> bool {
	if params.url == nil {
		return true
	}
	query := query_write(vm, params.list) or_return
	p := pieces_of(address_of(params.url))
	p.query = string_text(as_string(query), nil)
	p.has_query = p.query != ""
	href, parts, valid := pieces_join(vm, p, .Search, "") or_return
	if valid {
		params.url.href, params.url.parts = href, parts
	}
	return true
}

// Names and values as strings, one after the other, from an object that has them as properties or that gives pairs of them.
// https://webidl.spec.whatwg.org/#js-union, for (sequence<sequence<T>> or record<K, V>)
pairs_read :: proc "contextless" (vm: ^VM, list: ^Array, from: Value) -> bool {
	method := get(vm, from, vm.names[.Iterator]) or_return
	mark := vm.temps_count
	if is_nullish(method) {
		keys := own_keys(vm, as_object(from), .Strings, true) or_return
		mark = vm.temps_count
		for i in 0 ..< keys.count {
			vm.temps_count = mark
			key := keys.items[i]
			v := get(vm, from, key) or_return
			name := to_string(vm, key) or_return
			value := to_string(vm, v) or_return
			array_push_all(vm, list, string_value(name), string_value(value)) or_return
		}
		return true
	}
	iterator, next := iterator_open(vm, from) or_return
	mark = vm.temps_count
	for {
		vm.temps_count = mark
		pair, done := iterator_next(vm, iterator, next) or_return
		if done {
			return true
		}
		both := array_new(vm)
		(both != nil) or_return
		array_spread(vm, both, pair) or_return
		if both.count != 2 {
			return throw_type(vm, "Each pair must be an iterable [name, value] tuple")
		}
		values := [2]Value{both.items[0], both.items[1]}
		name := to_string(vm, values[0]) or_return
		value := to_string(vm, values[1]) or_return
		array_push_all(vm, list, string_value(name), string_value(value)) or_return
	}
}

// What a URLSearchParams sends as the body of a request. False in `is_params` if the value is none.
params_text :: proc "contextless" (vm: ^VM, v: Value) -> (text: Value, is_params, ok: bool) {
	if !is_object(v) || as_object(v).kind != .Url_Params {
		return UNDEFINED, false, true
	}
	text, ok = query_write(vm, (^Url_Params)(as_object(v)).list)
	return text, true, ok
}

@(private="file")
params_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor URLSearchParams requires 'new'")
	}
	proto := proto_for(vm, vm.new_target, .Url_Params) or_return
	p := params_new(vm, proto)
	(p != nil) or_return
	from := arg(args, 0)
	if from == UNDEFINED {
		return object_value(p), true
	}
	if !is_object(from) {
		s := to_string(vm, from) or_return
		text := string_utf8(vm, s) or_return
		if text != "" && text[0] == '?' {
			text = text[1:]
		}
		return object_value(p), query_read(vm, p.list, text)
	}
	return object_value(p), pairs_read(vm, p.list, from)
}

@(private="file")
this_params :: proc "contextless" (vm: ^VM, this: Value) -> (p: ^Url_Params, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Url_Params {
		return nil, throw_type(vm, "Receiver is not a URLSearchParams")
	}
	return (^Url_Params)(as_object(this)), true
}

@(private="file")
params_append :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	value := to_string(vm, arg(args, 1)) or_return
	array_push_all(vm, p.list, string_value(name), string_value(value)) or_return
	return UNDEFINED, params_changed(vm, p)
}

@(private="file")
params_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	remove_from(vm, p, name, 0)
	return UNDEFINED, params_changed(vm, p)
}

// Takes out all with that name from an index on.
@(private="file")
remove_from :: proc "contextless" (vm: ^VM, p: ^Url_Params, name: ^String, from: int) {
	list := p.list
	count := from
	for i := from; i < int(list.count); i += 2 {
		if !string_equal(vm, as_string(list.items[i]), name) {
			list.items[count], list.items[count + 1] = list.items[i], list.items[i + 1]
			count += 2
		}
	}
	vm.fuel -= i64(list.count)
	list.count, list.length = u32(count), u32(count)
}

@(private="file")
params_find :: proc "contextless" (vm: ^VM, p: ^Url_Params, name: ^String) -> int {
	vm.fuel -= i64(p.list.count >> 1)
	for i := 0; i < int(p.list.count); i += 2 {
		if string_equal(vm, as_string(p.list.items[i]), name) {
			return i
		}
	}
	return -1
}

@(private="file")
params_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	at := params_find(vm, p, name)
	return p.list.items[at + 1] if at >= 0 else NULL, true
}

@(private="file")
params_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	return bool_value(params_find(vm, p, name) >= 0), true
}

@(private="file")
params_get_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	a := array_new(vm)
	(a != nil) or_return
	for i := 0; i < int(p.list.count); i += 2 {
		if string_equal(vm, as_string(p.list.items[i]), name) {
			array_push(vm, a, p.list.items[i + 1]) or_return
		}
	}
	return object_value(a), burn(vm, int(p.list.count))
}

@(private="file")
params_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	name := to_string(vm, arg(args, 0)) or_return
	value := to_string(vm, arg(args, 1)) or_return
	if at := params_find(vm, p, name); at >= 0 {
		p.list.items[at + 1] = string_value(value)
		remove_from(vm, p, name, at + 2)
	} else {
		array_push_all(vm, p.list, string_value(name), string_value(value)) or_return
	}
	return UNDEFINED, params_changed(vm, p)
}

// By the units of the names, and equal ones stay in order. There are few, so each is put where it belongs.
@(private="file")
params_sort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	pairs := ([^][2]Value)(p.list.items)[:p.list.count / 2]
	for i in 1 ..< len(pairs) {
		pair := pairs[i]
		at := i
		for at > 0 && string_compare(vm, as_string(pairs[at - 1][0]), as_string(pair[0])) > 0 {
			pairs[at] = pairs[at - 1]
			at -= 1
		}
		pairs[at] = pair
		burn(vm, i - at + 1) or_return
	}
	return UNDEFINED, params_changed(vm, p)
}

@(private="file")
params_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	return query_write(vm, p.list)
}

@(private="file")
params_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	return count_value(int(p.list.count) / 2), true
}

@(private="file")
params_for_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	callable_check(vm, arg(args, 0)) or_return
	mark := vm.temps_count
	for i := 0; i < int(p.list.count); i += 2 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		call(vm, args[0], arg(args, 1), p.list.items[i + 1], p.list.items[i], this) or_return
	}
	return UNDEFINED, true
}

// These go through a copy of what is there now.
@(private="file")
params_iterator :: proc "contextless" (vm: ^VM, this: Value, what: Iterator_Kind) -> (result: Value, ok: bool) {
	p := this_params(vm, this) or_return
	a := array_new(vm, int(p.list.count) / 2)
	(a != nil) or_return
	mark := vm.temps_count
	for i := 0; i < int(p.list.count); i += 2 {
		vm.temps_count = mark
		v := p.list.items[i if what == .Keys else i + 1]
		if what == .Entries {
			pair := array_of(vm, p.list.items[i], p.list.items[i + 1])
			(pair != nil) or_return
			v = object_value(pair)
		}
		array_push(vm, a, v) or_return
	}
	burn(vm, int(p.list.count)) or_return
	return iterator_new(vm, object_value(a), .Values)
}

@(private="file")
params_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return params_iterator(vm, this, .Entries)
}

@(private="file")
params_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return params_iterator(vm, this, .Keys)
}

@(private="file")
params_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return params_iterator(vm, this, .Values)
}
