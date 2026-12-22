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
	if m[1] == m[0] {
		at += 1
		for at < len(text) && text[at] & 0xC0 == 0x80 {
			at += 1
		}
	}
	return at
}

grep :: proc "contextless" () {
	@(static) p: pattern.Pattern
	pattern_read(&p, g_words[0], g_flags['i'], g_flags['F'])
	for file_next() {
		lines_more()
		is_text := true
		for byte in g.work[LINE_AT:][g_from:g_to] {
			is_text &&= byte != 0
		}
		count := u64(0)
		number := u64(0)
		for {
			text, _ := line() or_break
			number += 1
			match, found := pattern.find(&p, &g_machine, text)
			if found == g_flags['v'] {
				continue
			}
			count += 1
			if g_flags['c'] {
				continue
			}
			if g_flags['l'] || !is_text {
				put(file_title())
				put("\n" if g_flags['l'] else ": matches, but is no text\n")
				break
			}
			if !g_flags['o'] || g_flags['v'] {
				prefix(number)
				put_line(text)
				continue
			}
			for found {
				if match[1] > match[0] {
					prefix(number)
					put_line(text[match[0]:match[1]])
				}
				at := match_after(text, match)
				if at > len(text) {
					break
				}
				match, found = pattern.find(&p, &g_machine, text, at)
			}
		}
		if g_flags['c'] {
			if g.input.names {
				put(file_title())
				put(":")
			}
			put_number(count)
			put("\n")
		}
	}
}

// Which file and line it is, as far as that was asked for
prefix :: proc "contextless" (number: u64) {
	if g.input.names {
		put(file_title())
		put(":")
	}
	if g_flags['n'] {
		put_number(number)
		put(":")
	}
}
