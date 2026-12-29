// Whether a certificate names a server. Only its subjectAltName dNSName entries count, never the
// common name. RFC 9525, 6.3: https://www.rfc-editor.org/rfc/rfc9525.html#section-6.3
package certificate

import "../../strings"

NAME_BYTES_MOST :: 253 // of a domain name written with dots

// `name` is a domain name in ASCII without a dot at the end; addresses are not supported.
server_named :: proc "contextless" (alt_names: []u8, name: string) -> bool {
	if !name_usable(name) {
		return false
	}
	first_dot := label_length(name)

	names := Der{data = alt_names}
	for der_more(&names) {
		tag, body, _ := der_next(&names)
		if tag != CONTEXT | 2 { // dNSName
			continue
		}
		presented := string(body)
		if strings.equal_fold(presented, name) {
			return true
		}
		// A wildcard is the whole leftmost label and stands for one label. We also ask for two
		// labels after it, so that "*.com" names nothing.
		if len(presented) > 2 && presented[:2] == "*." && strings.equal_fold(presented[1:], name[first_dot:]) {
			for c in body[2:] {
				if c == '.' {
					return true
				}
			}
		}
	}
	return false
}

// Of the leftmost label, without a dot.
label_length :: proc "contextless" (name: string) -> (length: int) {
	for length < len(name) && name[length] != '.' {
		length += 1
	}
	return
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
