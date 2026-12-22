package tools

import "lib:pattern"

g_machine: pattern.Machine

pattern_read :: proc "contextless" (p: ^pattern.Pattern, text: string, any_case := false, plain := false) {
	if error := pattern.compile(p, text, any_case, plain); error != "" {
		fail(error, " in ", text)
	}
}

// Where to look on after a match: behind it, or a character further if it was empty.
match_after :: proc "contextless" (text: []u8, m: pattern.Places) -> int {
	at := int(m[1])
	return at if m[1] > m[0] else character_end(text, at)
}

grep :: proc "contextless" () {
	@(static) p: pattern.Pattern
	pattern_read(&p, g_words[0], g_flags['i'], g_flags['F'])
	for file_next() {
		count := grep_file(&p)
		if g_flags['c'] {
			file_prefix()
			put_number(count)
			put("\n")
		}
	}
}

// Shows what was asked for of one file, and returns how many lines were chosen until it was left.
grep_file :: proc "contextless" (p: ^pattern.Pattern) -> (count: u64) {
	lines_more()
	is_text := true
	for byte in g.work[LINE_AT:][g_from:g_to] {
		is_text &&= byte != 0
	}
	for number := u64(1); ; number += 1 {
		text, _ := line() or_break
		match, found := pattern.find(p, &g_machine, text)
		if found == g_flags['v'] {
			continue
		}
		count += 1
		switch {
		case g_flags['c']:
		case g_flags['l']:
			put(file_title())
			put("\n")
			return
		case !is_text:
			put(file_title())
			put(": matches, but is no text\n")
			return
		case g_flags['o'] && !g_flags['v']:
			matches_put(p, text, match, number)
		case:
			line_prefix(number)
			put_line(text)
		}
	}
	return
}

// Shows every match in a line that is not empty, each as a line of its own. `match` is the first.
matches_put :: proc "contextless" (p: ^pattern.Pattern, text: []u8, match: pattern.Places, number: u64) {
	match := match
	for {
		if match[1] > match[0] {
			line_prefix(number)
			put_line(text[match[0]:match[1]])
		}
		at := match_after(text, match)
		if at > len(text) {
			return
		}
		match = pattern.find(p, &g_machine, text, at) or_break
	}
}

// Which file and line it is, as far as that is wanted
line_prefix :: proc "contextless" (number: u64) {
	file_prefix()
	if g_flags['n'] {
		put_number(number)
		put(":")
	}
}

file_prefix :: proc "contextless" () {
	if g.input.names {
		put(file_title())
		put(":")
	}
}
