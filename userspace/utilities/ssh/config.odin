package ssh

import "lib:strings"

/*
Other names for machines, in 1:/.ssh/config, with who to be there and how. The lines are those of OpenSSH, as its
manual page ssh_config(5) has them: below a `Host` with patterns stands what counts for the names that fit, and the
first value for something wins. Services 59.8
*/

Alias :: struct {
	host, user, port, key: string, // "" is none
}

CONFIG       :: "config"
CONFIG_BYTES :: 32 * 1024 // our choice
WORDS_MOST   :: 64 // our choice: patterns of one Host

// What the file has for a host, by the name that was typed. It is up to the caller whether that makes sense.
// `line` is the one that is wrong if it is not ok.
config_find :: proc "contextless" (file, name: string) -> (a: Alias, line: int, ok: bool) {
	rest := file
	fits := true // what is above the first Host is for all
	for rest != "" {
		line += 1
		text := rest
		for c, i in transmute([]u8)rest {
			if c == '\n' {
				text = rest[:i]
				break
			}
		}
		rest = rest[min(len(text) + 1, len(rest)):]
		words: [WORDS_MOST]string
		count, whole := words_read(text, words[:])
		if count == 0 {
			if !whole {
				return
			}
			continue
		}
		key, values := words[0], words[1:count]
		value := &a.host
		switch {
		case strings.equal_fold(key, "Host"):
			fits = false
			for pattern in values {
				is_not := pattern != "" && pattern[0] == '!'
				if !pattern_fits(pattern[1:] if is_not else pattern, name) {
					continue
				}
				if is_not { // whatever else fits
					fits = false
					break
				}
				fits = true
			}
			if !whole || len(values) == 0 {
				return
			}
			continue
		case strings.equal_fold(key, "Match"): // of its conditions we only know that all is all
			fits = len(values) == 1 && strings.equal_fold(values[0], "all")
			continue
		case strings.equal_fold(key, "HostName"):
		case strings.equal_fold(key, "User"):         value = &a.user
		case strings.equal_fold(key, "Port"):         value = &a.port
		case strings.equal_fold(key, "IdentityFile"): value = &a.key
		case:                                     continue // there are a hundred more, with values of all kinds
		}
		if !whole || len(values) != 1 || values[0] == "" {
			return
		}
		if fits && value^ == "" {
			value^ = values[0]
		}
	}
	return a, 0, true
}

// The words of a line, of which the first can have a = behind it. Quotes keep spaces, and # begins a comment.
@(private="file")
words_read :: proc "contextless" (text: string, into: []string) -> (count: int, ok: bool) {
	is_space :: proc "contextless" (c: u8) -> bool {
		return c == ' ' || c == '\t' || c == '\r'
	}
	for at := 0; at < len(text); {
		if is_space(text[at]) {
			at += 1
			continue
		}
		if text[at] == '#' {
			break
		}
		if count == len(into) {
			return
		}
		start := at
		if text[at] == '"' && count > 0 {
			start += 1
			for at = start; at < len(text) && text[at] != '"'; at += 1 {}
			if at == len(text) {
				return
			}
			into[count] = text[start:at]
			at += 1
		} else {
			for at < len(text) && !is_space(text[at]) && !(count == 0 && text[at] == '=') {
				if text[at] == '"' { // within a word: nobody means that
					return
				}
				at += 1
			}
			into[count] = text[start:at]
		}
		count += 1
		if count == 1 {
			for at < len(text) && is_space(text[at]) {
				at += 1
			}
			at += 1 if at < len(text) && text[at] == '=' else 0
		}
	}
	return count, true
}

// `*` is any characters, `?` one, and all others are themselves.
@(private="file")
pattern_fits :: proc "contextless" (pattern, name: string) -> bool {
	p, n := 0, 0
	star, from := -1, 0 // the last `*`, and what it has taken so far
	for n < len(name) {
		switch {
		case p < len(pattern) && pattern[p] == '*':
			star, from = p, n
			p += 1
		case p < len(pattern) && (pattern[p] == '?' || pattern[p] == name[n]):
			p += 1
			n += 1
		case star >= 0:
			from += 1
			p, n = star + 1, from
		case:
			return false
		}
	}
	for p < len(pattern) && pattern[p] == '*' {
		p += 1
	}
	return p == len(pattern)
}

// The name of a host with what stands for %h, which is the one that was typed, and %%.
host_expand :: proc "contextless" (text, name: string, into: []u8) -> (host: string, ok: bool) {
	count := 0
	for at := 0; at < len(text); at += 1 {
		part := text[at:at + 1]
		if part == "%" {
			at += 1
			if at == len(text) || (text[at] != 'h' && text[at] != '%') {
				return
			}
			part = name if text[at] == 'h' else "%"
		}
		if len(part) > len(into) - count {
			return
		}
		count += copy(into[count:], part)
	}
	return string(into[:count]), count > 0
}

// Where a key is in our folder. Not ok if it is anywhere else, as that is all that we can read.
key_path :: proc "contextless" (text: string) -> (path: string, ok: bool) {
	path = text
	for start in ([?]string{"~/.ssh/", "1:/.ssh/", "%d/.ssh/"}) {
		if len(text) > len(start) && text[:len(start)] == start {
			return text[len(start):], true
		}
	}
	for c in transmute([]u8)text {
		if c == '/' || c == '\\' || c == ':' || c == '%' || c == '~' {
			return
		}
	}
	return text, true
}