#+vet !unused-procedures
package git

import "lib:encoding/hex"
import "lib:strings"

// Which files nobody wants to hear of: the lines of .gitignore in each folder, and of .git/info/exclude. gitignore(5)

@(private)
Ignores :: struct {
	folder: string, // where the file is
	text:   string,
	above:  int, // the one for the folders around it, or -1
}

// Whether the nearest line that says something about a path says so. The last one of a file counts, and one with an !
// takes it back.
@(private)
is_ignored :: proc "contextless" (all: []Ignores, from: int, path: string, is_folder, ignore_case: bool) -> bool {
	for at := from; at >= 0; at = all[at].above {
		file := &all[at]
		below := path if file.folder == "" else path[len(file.folder) + 1:]
		for end := len(file.text); end > 0; {
			start := end
			for start > 0 && file.text[start - 1] != '\n' {
				start -= 1
			}
			line := file.text[start:end]
			end = start - 1
			if fits, takes_back := ignore_fits(line, below, is_folder, ignore_case); fits {
				return !takes_back
			}
		}
	}
	return false
}

@(private)
ignore_fits :: proc "contextless" (line, path: string, is_folder, ignore_case: bool) -> (fits, takes_back: bool) {
	p := line
	if len(p) > 0 && p[len(p) - 1] == '\r' {
		p = p[:len(p) - 1]
	}
	for len(p) > 0 && p[len(p) - 1] == ' ' && !(len(p) > 1 && p[len(p) - 2] == '\\') {
		p = p[:len(p) - 1]
	}
	if p == "" || p[0] == '#' {
		return
	}
	if p[0] == '!' {
		takes_back = true
		p = p[1:]
	}
	if len(p) > 0 && p[len(p) - 1] == '/' {
		if !is_folder {
			return
		}
		p = p[:len(p) - 1]
	}
	if p == "" {
		return
	}
	has_slash := to_first(p, '/') != p
	if p[0] == '/' {
		p = p[1:]
	}
	text := path
	if !has_slash { // it is about names, at any depth
		for i := len(path); i > 0; i -= 1 {
			if path[i - 1] == '/' {
				text = path[i:]
				break
			}
		}
	}
	return glob_fits(p, text, ignore_case), takes_back
}

@(private)
GLOB_STEPS_MOST :: 1 << 18 // our choice: some lines could take longer than anybody waits

/*
Whether a whole path fits a pattern: * and ? stand for anything but a slash, [a-z] for one of these, and ** alone
between slashes for any number of folders. It remembers the last * and the last **, and gives them more
of the path when what is behind them does not fit.
*/
glob_fits :: proc "contextless" (pattern, path: string, ignore_case := false) -> bool {
	p, t := 0, 0
	star, star_t := -1, 0
	deep, deep_t := -1, 0
	for _ in 0 ..< GLOB_STEPS_MOST {
		if p == len(pattern) && t == len(path) {
			return true
		}
		fits := false
		if p < len(pattern) {
			c := pattern[p]
			if c == '*' {
				stars := p
				for stars < len(pattern) && pattern[stars] == '*' {
					stars += 1
				}
				if stars - p >= 2 && (p == 0 || pattern[p - 1] == '/') && (stars == len(pattern) || pattern[stars] == '/') {
					if stars == len(pattern) {
						return t < len(path) // all that is inside
					}
					p = stars + 1
					deep, deep_t = p, t
					star = -1
					continue
				}
				p = stars
				star, star_t = p, t
				continue
			}
			if t < len(path) {
				next := p
				fits, next = one_fits(pattern, p, path[t], ignore_case)
				if fits {
					p, t = next, t + 1
					continue
				}
			}
		}
		if star >= 0 && star_t < len(path) && path[star_t] != '/' {
			star_t += 1
			p, t = star, star_t
			continue
		}
		if deep < 0 {
			return false
		}
		for deep_t < len(path) && path[deep_t] != '/' {
			deep_t += 1
		}
		if deep_t == len(path) {
			return false
		}
		deep_t += 1
		p, t = deep, deep_t
		star = -1
	}
	return false
}

// Whether a character fits what is at `at` in a pattern, and where that goes on.
@(private)
one_fits :: proc "contextless" (pattern: string, at: int, c: u8, ignore_case: bool) -> (fits: bool, next: int) {
	same :: proc "contextless" (a, b: u8, ignore_case: bool) -> bool {
		return a == b || (ignore_case && strings.lower(a) == strings.lower(b))
	}
	switch pattern[at] {
	case '?':
		return c != '/', at + 1
	case '\\':
		if at + 1 == len(pattern) {
			return false, at
		}
		return same(pattern[at + 1], c, ignore_case), at + 2
	case '[':
		i := at + 1
		is_not := i < len(pattern) && (pattern[i] == '!' || pattern[i] == '^')
		i += 1 if is_not else 0
		first := i
		for i < len(pattern) && (pattern[i] != ']' || i == first) {
			if begins(pattern[i:], "[:") {
				name := to_first(pattern[i + 2:], ':')
				end := i + 2 + len(name)
				if begins(pattern[end:], ":]") {
					fits |= class_has(name, c)
					i = end + 2
					continue
				}
			}
			low := pattern[i]
			if low == '\\' && i + 1 < len(pattern) {
				i += 1
				low = pattern[i]
			}
			i += 1
			high := low
			if i + 1 < len(pattern) && pattern[i] == '-' && pattern[i + 1] != ']' {
				high = pattern[i + 1]
				i += 2
				if high == '\\' && i < len(pattern) {
					high = pattern[i]
					i += 1
				}
			}
			fits |= c >= low && c <= high
			fits |= ignore_case && (strings.lower(c) >= low && strings.lower(c) <= high || upper(c) >= low && upper(c) <= high)
		}
		if i >= len(pattern) {
			return false, at // it has no end
		}
		return fits != is_not && c != '/', i + 1
	}
	return same(pattern[at], c, ignore_case), at + 1
}

@(private)
upper :: proc "contextless" (c: u8) -> u8 {
	return c - 32 if c >= 'a' && c <= 'z' else c
}

@(private)
class_has :: proc "contextless" (name: string, c: u8) -> bool {
	is_digit := c >= '0' && c <= '9'
	is_small, is_big := c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z'
	switch name {
	case "alpha":  return is_small || is_big
	case "digit":  return is_digit
	case "alnum":  return is_small || is_big || is_digit
	case "lower":  return is_small
	case "upper":  return is_big
	case "space":  return c == ' ' || (c >= 9 && c <= 13)
	case "blank":  return c == ' ' || c == '\t'
	case "punct":  return c > ' ' && c < 0x7F && !is_small && !is_big && !is_digit
	case "xdigit": return hex.digit_value(c) < 16
	case "print":  return c >= ' ' && c < 0x7F
	case "graph":  return c > ' ' && c < 0x7F
	case "cntrl":  return c < ' ' || c == 0x7F
	}
	return false
}
