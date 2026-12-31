#+vet !unused-procedures
/*
URLs, after RFC 3986 (January 2005): splitting one into its five parts (3 and Appendix B), and resolving a reference against
a base (5.2). `parse` takes only http and https, and refuses user names (RFC 9110, 4.2.4). Services 57
https://www.rfc-editor.org/rfc/rfc3986.html

  url.odin          split, parse, resolve
  data.odin         data: URLs
  names.odin        host names outside ASCII (IDNA), with their tables in names_table.odin and punycode.odin

Percent-encoding is in lib:encoding/hex. The URL class for scripts has a parser of its own, lib:web/js/url.odin.
*/
// [spec:rfc-3986] [spec:rfc-9110#4.2.4] [doc:services/57#57]
package url

import "lib:encoding/hex"
import "lib:strconv"
import "lib:strings"

BYTES_MOST :: 12 * 1024 // our choice: a form can send 400 Japanese letters. At least 8000: [spec:rfc-9110#4.1]

// What a request needs. The strings are slices of the text that was parsed.
Url :: struct {
	secure:    bool, // https
	authority: string, // host and port as written
	host:      string, // without the brackets of an IPv6 address
	port:      u16,
	path:      string, // with the query
}

// Without a scheme it is http, as a person writes it.
parse :: proc "contextless" (text: string) -> (url: Url, ok: bool) {
	rest := text
	url.port = 80
	if strings.starts_fold(rest, "http://") {
		rest = rest[7:]
	} else if strings.starts_fold(rest, "https://") {
		rest = rest[8:]
		url.secure, url.port = true, 443
	} else if web_scheme(split(rest).scheme) { // or a machine called http would be asked
		return
	}
	for c, i in transmute([]u8)rest {
		if c <= ' ' || c > '~' {
			return
		}
		if c == '#' {
			rest = rest[:i]
			break
		}
	}
	end := 0
	for end < len(rest) && rest[end] != '/' && rest[end] != '?' {
		end += 1
	}
	url.authority, url.path = rest[:end], rest[end:]
	url.host = url.authority
	if len(url.host) > 0 && url.host[0] == '[' { // an IPv6 address, 3.2.2
		close := find(url.host, "]")
		if close < 0 {
			return
		}
		rest = url.authority[close + 1:]
		url.host = url.authority[1:close]
	} else {
		rest = ""
		if colon := find(url.host, ":"); colon >= 0 {
			rest = url.authority[colon:]
			url.host = url.authority[:colon]
		}
	}
	if len(rest) > 1 {
		port, digits := strconv.read_u64(rest[1:])
		if rest[0] != ':' || digits != len(rest) - 1 || port == 0 || port > 65535 {
			return
		}
		url.port = u16(port)
	} else if rest != "" && rest != ":" {
		return
	}
	is_literal := url.authority != "" && url.authority[0] == '[' // 3.2.2: only for addresses with colons
	for c in transmute([]u8)url.host {
		if is_literal && c != ':' && c != '.' && hex.digit_value(c) >= 16 {
			return
		}
	}
	// No name has these, and others read some of them as the end of it, or what is behind a % as another one.
	// https://url.spec.whatwg.org/#forbidden-domain-code-point
	return url, url.host != "" && find(url.host, "%<>@[\\]^|") < 0 && (find(url.host, ":") >= 0 if is_literal else number_ok(url.host))
}

@(private)
web_scheme :: proc "contextless" (scheme: string) -> bool {
	return strings.equal_fold(scheme, "http") || strings.equal_fold(scheme, "https")
}

/*
Others read 010.0.0.1, 0x7f.1 or 2130706433 as an address too, each in its own way, and one of them at home could look
like a public one. So a host whose last part is a number has to be the four plain numbers of an IPv4 address (3.2.2).
https://url.spec.whatwg.org/#ends-in-a-number-checker
*/
@(private)
number_ok :: proc "contextless" (host: string) -> bool {
	end := len(host)
	if end > 1 && host[end - 1] == '.' {
		end -= 1
	}
	last := end
	for last > 0 && host[last - 1] != '.' {
		last -= 1
	}
	label := host[last:end]
	is_hex := len(label) >= 2 && label[0] == '0' && label[1] | 32 == 'x'
	for c in transmute([]u8)label[2 if is_hex else 0:] {
		if hex.digit_value(c) >= (16 if is_hex else 10) {
			return true // a name
		}
	}
	rest := host
	for i in 0 ..< 4 {
		dot := find(rest, ".")
		if (dot < 0) != (i == 3) {
			return false
		}
		part := rest if dot < 0 else rest[:dot]
		value, digits := strconv.read_u64(part)
		if digits == 0 || digits != len(part) || value > 255 || digits > 1 && part[0] == '0' {
			return false
		}
		rest = rest[dot + 1:]
	}
	return true
}

// If both have the same scheme, host and port: what one of them gets, the other may have as well.
// [spec:rfc-9110#4.3.1]
same_origin :: proc "contextless" (a, b: Url) -> bool {
	return a.secure == b.secure && a.port == b.port && strings.equal_fold(a.host, b.host)
}

// Appendix B. A part that is not there differs from one that is empty.
Parts :: struct {
	scheme, authority, path, query, fragment: string,
	has_scheme, has_authority, has_query, has_fragment: bool,
}

split :: proc "contextless" (text: string) -> (p: Parts) {
	rest := text
	if at := find(rest, "#"); at >= 0 {
		p.fragment, p.has_fragment = rest[at + 1:], true
		rest = rest[:at]
	}
	if at := find(rest, "?"); at >= 0 {
		p.query, p.has_query = rest[at + 1:], true
		rest = rest[:at]
	}
	if at := find(rest, ":/"); at > 0 && rest[at] == ':' && is_scheme(rest[:at]) {
		p.scheme, p.has_scheme = rest[:at], true
		rest = rest[at + 1:]
	}
	if len(rest) >= 2 && rest[:2] == "//" {
		rest = rest[2:]
		end := find(rest, "/")
		end = end if end >= 0 else len(rest)
		p.authority, p.has_authority = rest[:end], true
		rest = rest[end:]
	}
	p.path = rest
	return
}

/*
Where a reference in the page at `base` leads, 5.2.2, with its fragment. False if it does not fit. Characters that no
address has are written as % and two digits, as pages have them anyway:
https://url.spec.whatwg.org/#percent-encoded-bytes

On the web it leads where browsers go, or else people and programs could read another place out of it: a \ in front of the
query is a /, of more than two / before a host the others do not count, and http: without // is not strict (5.2.2).
https://url.spec.whatwg.org/#special-authority-slashes-state
A host there in letters beyond ASCII becomes the xn-- name that all else is about: names.odin. One that cannot stays, and
`parse` refuses it.
*/
resolve :: proc "contextless" (into: []u8, base, reference: string) -> (text: string, ok: bool) {
	return resolve_with(into, base, reference, host_ascii)
}

// The same with another way to such a name, for a program that is too small to carry the tables: Services 57.4
// [doc:services/57#57]
resolve_with :: proc "contextless" (into: []u8, base, reference: string, host_reader: Host_Reader) -> (text: string, ok: bool) {
	b, r := split(base), split(strings.trim_controls(reference))
	bytes: [BYTES_MOST]u8
	if len(reference) <= len(bytes) { // of the web, a longer one fits nowhere
		w := Writer{into = bytes[:], plain = true}
		write(&w, strings.trim_controls(reference))
		r = split(string(bytes[:w.count]))
		if web_scheme(r.scheme if r.has_scheme else b.scheme) {
			for &c in bytes[:w.count] {
				if c == '?' || c == '#' {
					break
				}
				c = '/' if c == '\\' else c
			}
			r = split(string(bytes[:w.count]))
			if r.has_scheme && !r.has_authority && strings.equal_fold(r.scheme, b.scheme) {
				r.has_scheme = false
			} else if r.has_authority && r.authority == "" || r.has_scheme && !r.has_authority {
				start := 0
				for start < len(r.path) && r.path[start] == '/' {
					start += 1
				}
				end := start
				for end < len(r.path) && r.path[end] != '/' {
					end += 1
				}
				r.authority, r.has_authority, r.path = r.path[start:end], true, r.path[end:]
			}
		}
	}
	t := r
	if !r.has_scheme {
		t.scheme, t.has_scheme = b.scheme, b.has_scheme
		if !r.has_authority {
			t.authority, t.has_authority = b.authority, b.has_authority
			if r.path == "" {
				t.path = b.path
				if !r.has_query {
					t.query, t.has_query = b.query, b.has_query
				}
			}
		}
	}
	// The path, 5.2.3: a relative one goes behind the last / of the one in the base.
	before := ""
	if !r.has_scheme && !r.has_authority && r.path != "" && r.path[0] != '/' {
		for i := len(b.path); i > 0; i -= 1 {
			if b.path[i - 1] == '/' {
				before = b.path[:i]
				break
			}
		}
		if before == "" && b.has_authority {
			before = "/"
		}
	}
	// 5.3
	w := Writer{into = into}
	if t.has_scheme {
		write(&w, t.scheme)
		write(&w, ":")
	}
	if t.has_authority {
		write(&w, "//")
		host := t.authority
		name: [HOST_BYTES + 1]u8
		if web_scheme(t.scheme) && is_foreign(host) {
			if colon := find(host, ":"); colon >= 0 {
				host = host[:colon]
			}
			if ascii, fault := host_reader(name[:], host); fault == .None {
				write(&w, ascii)
				host = t.authority[len(host):]
			} else {
				host = t.authority
			}
		}
		write(&w, host)
	}
	start := w.count
	write(&w, before)
	write(&w, t.path)
	if !w.full {
		w.count = start + dots_remove(into[start:w.count])
	}
	if t.has_query {
		write(&w, "?")
		write(&w, t.query)
	}
	if t.has_fragment {
		write(&w, "#")
		write(&w, t.fragment)
	}
	return string(into[:w.count]), !w.full
}

Host_Reader :: proc "contextless" (into: []u8, host: string) -> (text: string, fault: Fault)

// Whether a host is not in ASCII as it stands, and could be made so
is_foreign :: proc "contextless" (authority: string) -> bool {
	found := false
	for c in transmute([]u8)authority {
		if c == '@' || c == '[' {
			return false
		}
		found ||= c >= 0x80 || c == '%'
	}
	return found
}

// Takes out the segments . and .. in place, 5.2.4, and returns how much is left. A path of its own keeps them, as
// it leads nowhere without a base.
dots_remove :: proc "contextless" (path: []u8) -> (count: int) {
	if len(path) == 0 || path[0] != '/' {
		return len(path)
	}
	for at := 0; at < len(path); {
		end := at + 1
		for end < len(path) && path[end] != '/' {
			end += 1
		}
		last := end == len(path)
		switch string(path[at + 1:end]) {
		case ".":
			if last {
				path[count] = '/'
				count += 1
			}
		case "..":
			for count > 0 {
				count -= 1
				if path[count] == '/' {
					break
				}
			}
			if last {
				path[count] = '/'
				count += 1
			}
		case:
			count += copy(path[count:], path[at:end])
		}
		at = end
	}
	return
}

// -- Helpers --

@(private)
Writer :: struct {
	into:  []u8,
	count: int,
	full:  bool,
	plain: bool, // only leave out what counts nowhere
}

@(private)
write :: proc "contextless" (w: ^Writer, text: string) {
	for c in transmute([]u8)text {
		if c == '\t' || c == '\n' || c == '\r' { // https://url.spec.whatwg.org/#concept-basic-url-parser, 3
			continue
		}
		strange := !w.plain && (c <= ' ' || c > '~' || c == '"' || c == '<' || c == '>')
		if w.count + (3 if strange else 1) > len(w.into) {
			w.full = true
			return
		}
		if strange {
			code := hex.percent_encode(c)
			w.count += copy(w.into[w.count:], code[:])
		} else {
			w.into[w.count] = c
			w.count += 1
		}
	}
}

// 3.1
@(private)
is_scheme :: proc "contextless" (text: string) -> bool {
	for c, i in transmute([]u8)text {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z':
		case '0' ..= '9', '+', '-', '.':
			if i == 0 {
				return false
			}
		case:
			return false
		}
	}
	return text != ""
}

// The first of any of these characters, or -1
@(private)
find :: proc "contextless" (text, any_of: string) -> int {
	for c, i in transmute([]u8)text {
		for wanted in transmute([]u8)any_of {
			if c == wanted {
				return i
			}
		}
	}
	return -1
}
