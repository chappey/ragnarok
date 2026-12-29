// The names that an issuer may vouch for. What we cannot read or compare fails the chain, critical or not.
// RFC 5280, 4.2.1.10: https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.10
package certificate

import "../../strings"

// The kinds of GeneralName that we compare, by their tags. RFC 5280, 4.2.1.6
NAME_MAIL      :: CONTEXT | 1
NAME_DNS       :: CONTEXT | 2
NAME_DIRECTORY :: CONTEXT | CONSTRUCTED | 4
NAME_URI       :: CONTEXT | 6
NAME_ADDRESS   :: CONTEXT | 7

// Our choice: bytes compared for one chain, as every name is held against every constraint above it, and a server can
// send thousands of both.
COMPARED_MOST :: 1 << 24

name_constraints_read :: proc "contextless" (c: ^Certificate, value: ^Der) -> bool {
	fields := Der{data = der_read(value, SEQUENCE)}
	for trees, i in ([2]^[]u8{&c.permitted, &c.excluded}) {
		tag := CONTEXT | CONSTRUCTED | u8(i)
		if !der_is(&fields, tag) {
			continue
		}
		trees^ = der_read(&fields, tag)
		list := Der{data = trees^}
		for der_more(&list) {
			// Only the name: `minimum` must be its default, which DER leaves out, and `maximum` absent.
			tree := Der{data = der_read(&list, SEQUENCE)}
			der_next(&tree)
			if !der_done(&tree) {
				return false
			}
		}
		if list.failed || len(trees^) == 0 {
			return false
		}
	}
	return der_done(&fields) && len(c.permitted) + len(c.excluded) > 0
}

// Whether `issuer` allows the names of all[at] and of those that `child` leads to from there, down to all[0].
constraints_check :: proc "contextless" (issuer: ^Certificate, all: []Certificate, child: []int, at: int, left: ^int) -> Error {
	if .Name_Constraints not_in issuer.present {
		return .None
	}
	for i := at; i != 0; i = child[i] {
		if string(all[i].issuer) != string(all[i].subject) { // those issued to their own issuer's name are exempt
			names_check(issuer, &all[i], left) or_return
		}
	}
	return names_check(issuer, &all[0], left)
}

// The subject and every alternative name of one certificate.
@(private="file")
names_check :: proc "contextless" (issuer, c: ^Certificate, left: ^int) -> Error {
	EMAIL_ADDRESS :: "\x2a\x86\x48\x86\xf7\x0d\x01\x09\x01" // RFC 5280, appendix A.1

	outer := Der{data = c.subject}
	subject := Der{data = der_read(&outer, SEQUENCE)}
	if len(subject.data) > 0 {
		name_check(issuer, NAME_DIRECTORY, c.subject, left) or_return
	}
	// Old certificates have their mail address there.
	for (.Alt_Name not_in c.present) && der_more(&subject) {
		part := Der{data = der_read(&subject, SET)}
		for der_more(&part) {
			kind, _, text := attribute_next(&part)
			if kind == EMAIL_ADDRESS {
				name_check(issuer, NAME_MAIL, transmute([]u8)text, left) or_return
			}
		}
		if part.failed {
			return .Malformed
		}
	}
	if outer.failed || subject.failed {
		return .Malformed
	}

	names := Der{data = c.alt_names}
	for der_more(&names) {
		tag, name, _ := der_next(&names)
		name_check(issuer, tag, name, left) or_return
	}
	return .None
}

// A name must be in no excluded tree, and in a permitted one if there are any of its kind.
@(private="file")
name_check :: proc "contextless" (issuer: ^Certificate, tag: u8, name: []u8, left: ^int) -> Error {
	for data, i in ([2][]u8{issuer.permitted, issuer.excluded}) {
		excluded := i == 1
		limited, within := false, false
		trees := Der{data = data}
		for der_more(&trees) {
			tree := Der{data = der_read(&trees, SEQUENCE)}
			kind, base, _ := der_next(&tree)
			left^ -= 1 + len(name) + len(base)
			if left^ < 0 {
				return .Unsupported
			}
			if kind != tag {
				continue
			}
			inside, known := name_within(tag, name, base, excluded)
			if !known {
				return .Unsupported
			}
			limited = true
			within ||= inside
		}
		if within if excluded else limited && !within {
			return .Untrusted
		}
	}
	return .None
}

// Whether a name is in the tree under `base`. Not `known` if either is malformed or of a kind that we cannot compare.
@(private="file")
name_within :: proc "contextless" (tag: u8, name, base: []u8, excluded: bool) -> (within, known: bool) {
	switch tag {
	case NAME_DNS:
		return dns_within(string(name), string(base), excluded)
	case NAME_ADDRESS:
		return address_within(name, base)
	case NAME_DIRECTORY:
		return directory_within(name, base)
	case NAME_URI:
		return host_within(uri_host(string(name)), string(base))
	case NAME_MAIL:
		user, host := mail_split(string(name))
		base_user, base_host := mail_split(string(base))
		if user == "" {
			return false, false
		}
		if base_user == "" {
			return host_within(host, string(base))
		}
		return user == base_user && strings.equal_fold(host, base_host), name_usable(host) && name_usable(base_host)
	}
	return false, false
}

// The base and all names that end in it after a dot. A wildcard is permitted if all it stands for is, and excluded if
// any of it is. Unlike in host_within, a base that begins with a dot is malformed.
@(private="file")
dns_within :: proc "contextless" (name, base: string, excluded: bool) -> (within, known: bool) {
	is_wildcard := len(name) > 2 && name[:2] == "*."
	if !name_usable(name[2:] if is_wildcard else name) || base != "" && !name_usable(base) {
		return false, false
	}
	if base == "" || strings.equal_fold(name, base) {
		return true, true
	}
	if len(name) > len(base) && name[len(name) - len(base) - 1] == '.' && strings.ends_fold(name, base) {
		return true, true
	}
	return excluded && is_wildcard && strings.equal_fold(name[1:], base[label_length(base):]), true
}

// For the hosts of addresses of mail and of URIs: exactly the base, or if that begins with a dot, all names that end in it.
@(private="file")
host_within :: proc "contextless" (host, base: string) -> (within, known: bool) {
	if base == "" {
		return true, name_usable(host)
	}
	if base[0] == '.' {
		return len(host) > len(base) && strings.ends_fold(host, base), name_usable(host) && name_usable(base[1:])
	}
	return strings.equal_fold(host, base), name_usable(host) && name_usable(base)
}

// The base is an address and a mask of the same size.
@(private="file")
address_within :: proc "contextless" (name, base: []u8) -> (within, known: bool) {
	if (len(name) != 4 && len(name) != 16) || (len(base) != 8 && len(base) != 32) {
		return false, false
	}
	if len(base) != 2 * len(name) {
		return false, true
	}
	for b, i in name {
		if (b ~ base[i]) & base[len(name) + i] != 0 {
			return false, true
		}
	}
	return true, true
}

// Both are a Name, and that of the base is where the other must begin.
@(private="file")
directory_within :: proc "contextless" (name, base: []u8) -> (within, known: bool) {
	name_outer, base_outer := Der{data = name}, Der{data = base}
	name_parts := Der{data = der_read(&name_outer, SEQUENCE)}
	base_parts := Der{data = der_read(&base_outer, SEQUENCE)}
	if !der_done(&name_outer) || !der_done(&base_outer) {
		return false, false
	}
	for der_more(&base_parts) {
		if !der_more(&name_parts) {
			return false, !name_parts.failed
		}
		a, b := Der{data = der_read(&name_parts, SET)}, Der{data = der_read(&base_parts, SET)}
		if name_parts.failed || base_parts.failed {
			return false, false
		}
		if string(a.data) == string(b.data) {
			continue
		}
		a_kind, a_tag, a_text := attribute_next(&a)
		b_kind, b_tag, b_text := attribute_next(&b)
		if !der_done(&a) || !der_done(&b) { // several at once may come in any order
			return false, false
		}
		if a_kind != b_kind {
			return false, true
		}
		if !is_text(a_tag) || !is_text(b_tag) {
			return false, false
		}
		if !text_equal(a_text, b_text) {
			return false, true
		}
	}
	return true, !base_parts.failed
}

// The next AttributeTypeAndValue of one part of a Name. RFC 5280, 4.1.2.4
@(private="file")
attribute_next :: proc "contextless" (part: ^Der) -> (kind: string, tag: u8, text: string) {
	one := Der{data = der_read(part, SEQUENCE)}
	kind = string(der_read(&one, OID))
	value: []u8
	tag, value, _ = der_next(&one)
	part.failed |= !der_done(&one)
	return kind, tag, string(value)
}

// Kinds of string in which ASCII is ASCII.
@(private="file")
is_text :: proc "contextless" (tag: u8) -> bool {
	return tag == UTF8_STRING || tag == PRINTABLE_STRING || tag == IA5_STRING
}

// Without regard to case and to how many spaces there are. RFC 5280, 7.1
@(private="file")
text_equal :: proc "contextless" (one, other: string) -> bool {
	a, b := strings.trim(one), strings.trim(other)
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		if strings.lower(a[i]) != strings.lower(b[j]) {
			return false
		}
		is_space := a[i] == ' '
		i += 1
		j += 1
		for is_space && a[i] == ' ' { // ends, as the last byte is no space
			i += 1
		}
		for is_space && b[j] == ' ' {
			j += 1
		}
	}
	return i == len(a) && j == len(b)
}

// Both are empty if it is not a mail address.
@(private="file")
mail_split :: proc "contextless" (mail: string) -> (user, host: string) {
	for i := len(mail) - 1; i > 0; i -= 1 {
		if mail[i] == '@' {
			return mail[:i], mail[i + 1:]
		}
	}
	return
}

// Empty if it names none. RFC 3986, 3.2: https://www.rfc-editor.org/rfc/rfc3986.html#section-3.2
@(private="file")
uri_host :: proc "contextless" (uri: string) -> string {
	at := 0
	for at < len(uri) && uri[at] != ':' {
		at += 1
	}
	if len(uri) - at < 3 || uri[at:][:3] != "://" {
		return ""
	}
	host := uri[at + 3:]
	for i in 0 ..< len(host) {
		if host[i] == '/' || host[i] == '?' || host[i] == '#' {
			host = host[:i]
			break
		}
	}
	for i := len(host) - 1; i >= 0; i -= 1 {
		if host[i] == '@' {
			host = host[i + 1:]
			break
		}
	}
	for i in 0 ..< len(host) {
		if host[i] == ':' {
			return host[:i]
		}
	}
	return host
}
