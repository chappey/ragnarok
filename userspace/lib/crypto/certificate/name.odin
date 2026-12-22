// Whether a certificate names a server. Only its subjectAltName dNSName entries count, never the
// common name. RFC 9525, 6.3: https://www.rfc-editor.org/rfc/rfc9525.html#section-6.3
package certificate

NAME_BYTES_MOST :: 253 // of a domain name written with dots

// `server` is a domain name in ASCII, with or without the last dot; addresses are not supported.
server_named :: proc "contextless" (alt_names: []u8, server: string) -> bool {
	name := server
	if len(name) > 0 && name[len(name) - 1] == '.' {
		name = name[:len(name) - 1]
	}
	if !name_usable(name) {
		return false
	}
	first_dot := 0
	for first_dot < len(name) && name[first_dot] != '.' {
		first_dot += 1
	}

	names := Der{data = alt_names}
	for !names.failed && names.at < len(names.data) {
		tag, body, _ := der_next(&names)
		if tag != CONTEXT | 2 { // dNSName
			continue
		}
		presented := string(body)
		if same_name(presented, name) {
			return true
		}
		// A wildcard is the whole leftmost label and stands for one label. We also ask for two
		// labels after it, so that "*.com" names nothing.
		if len(presented) > 2 && presented[:2] == "*." && same_name(presented[1:], name[first_dot:]) {
			for c in body[2:] {
				if c == '.' {
					return true
				}
			}
		}
	}
	return false
}

// Labels of letters, digits, '-' and '_', none empty, the last not a number as in 192.0.2.1.
name_usable :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || len(name) > NAME_BYTES_MOST {
		return false
	}
	label, digits := 0, true
	for i in 0 ..< len(name) {
		switch name[i] {
		case '.':
			if label == 0 {
				return false
			}
			label, digits = 0, true
			continue
		case '0' ..= '9':
		case 'a' ..= 'z', 'A' ..= 'Z', '-', '_':
			digits = false
		case:
			return false
		}
		label += 1
	}
	return label > 0 && !digits
}

// ASCII without regard to case.
same_name :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 'A' && x <= 'Z' {
			x += 'a' - 'A'
		}
		if y >= 'A' && y <= 'Z' {
			y += 'a' - 'A'
		}
		if x != y {
			return false
		}
	}
	return true
}
