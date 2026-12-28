#+vet !unused-procedures
// Trims and compares text. Case and white space are those of ASCII. Nothing is allocated.
package lib_strings // not strings: meta/ also uses core:strings, and package names must be unique

import "../strconv"

// Removes spaces and tabs from both ends.
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[first:end]
}

// Removes spaces and control characters, line ends among them, from both ends.
trim_controls :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && text[first] <= ' ' {
		first += 1
	}
	for end > first && text[end - 1] <= ' ' {
		end -= 1
	}
	return text[first:end]
}

contains_byte :: proc "contextless" (text: string, wanted: u8) -> bool {
	for i in 0 ..< len(text) {
		if text[i] == wanted {
			return true
		}
	}
	return false
}

// -- Kinds of bytes in ASCII --

is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

is_letter :: proc "contextless" (c: u8) -> bool {
	return c | 0x20 >= 'a' && c | 0x20 <= 'z'
}

// The white space of C's isspace: also \t, \n, \v, \f, and \r. Formats that define it differently have their own test.
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= '\t' && c <= '\r'
}

// -- Ignoring the case of ASCII letters --

lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

equal_fold :: proc "contextless" (a, b: string) -> bool {
	return len(a) == len(b) && find_fold(a, b) == 0
}

starts_fold :: proc "contextless" (text, start: string) -> bool {
	return len(text) >= len(start) && equal_fold(text[:len(start)], start)
}

ends_fold :: proc "contextless" (text, end: string) -> bool {
	return len(text) >= len(end) && equal_fold(text[len(text) - len(end):], end)
}

// Whether a sorts before b.
before_fold :: proc "contextless" (a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if lower(a[i]) != lower(b[i]) {
			return lower(a[i]) < lower(b[i])
		}
	}
	return len(a) < len(b)
}

// Natural order, for lists that people read: a2 sorts before a10. A / sorts first, which keeps a folder's paths together.
before_natural :: proc "contextless" (a, b: string) -> bool {
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		if is_digit(a[i]) && is_digit(b[j]) {
			v, v_digits := strconv.read_u64(a[i:])
			w, w_digits := strconv.read_u64(b[j:])
			if v != w {
				return v < w
			}
			i += v_digits
			j += w_digits
			continue
		}
		p, q := lower(a[i]), lower(b[j])
		if p != q {
			return p == '/' || (q != '/' && p < q)
		}
		i += 1
		j += 1
	}
	return len(a) - i < len(b) - j
}

// The index of the first match, or -1
find_fold :: proc "contextless" (text, part: string) -> int {
	outer: for start in 0 ..= len(text) - len(part) {
		for i in 0 ..< len(part) {
			if lower(text[start + i]) != lower(part[i]) {
				continue outer
			}
		}
		return start
	}
	return -1
}
