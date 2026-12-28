package tools

import "lib:fmt"
import "lib:text/pattern"

g_machine: pattern.Machine

pattern_read :: proc "contextless" (p: ^pattern.Pattern, text: string, any_case := false, plain := false) {
	if error := pattern.compile(p, text, any_case, plain); error != .None {
		fail(pattern.error_text(error), " in ", text)
	}
}

// The lines around those that were chosen, with -C
g_context: struct {
	on:              bool,
	most:            int, // before and after each
	colored:         bool,
	from, to, count: int, // lines in g.work[REST_AT:] that nothing has shown yet, each with its end
	after:           int, // how many more to show behind the last that was chosen
	shown:           u64, // the number of the last line of this file that was shown
	any:             bool, // some of any file
}

grep :: proc "contextless" () {
	@(static) p: pattern.Pattern
	pattern_read(&p, g_words[0], g_flags['i'], g_flags['F'])
	c := &g_context
	c.colored = colors_wanted()
	if text := g_values['C']; text != "" {
		if c.most, c.on = number_read(text); !c.on {
			fail("-C needs a number, not ", text)
		}
		c.on = !g_flags['c'] && !g_flags['l']
	}
	any := false
	for file_next() {
		c.from, c.to, c.count, c.after, c.shown = 0, 0, 0, 0, 0
		count := grep_file(&p)
		any |= count > 0
		if g_flags['c'] {
			file_prefix(":")
			put_number(count)
			put("\n")
		}
	}
	finish(code = 0 if any else 1) // POSIX.1-2024, XCU grep, EXIT STATUS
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
			if g_context.on && is_text {
				context_line(text, number)
			}
			continue
		}
		count += 1
		switch {
		case g_flags['c']:
		case g_flags['l']:
			put_colored(file_title(), .Magenta, g_context.colored)
			put("\n")
			return
		case !is_text:
			put(file_title())
			put(": binary file matches\n")
			return
		case:
			if g_context.on {
				context_before(number)
			}
			if g_flags['o'] && !g_flags['v'] {
				matches_put(p, text, match, number)
				continue
			}
			line_prefix(number)
			if g_context.colored && !g_flags['v'] {
				line_colored(p, text, match)
			} else {
				put_line(text)
			}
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
			put_colored(string(text[match[0]:match[1]]), .Red, g_context.colored)
			put("\n")
		}
		match = pattern.find(p, &g_machine, text, pattern.after(text, match)) or_break
	}
}

line_colored :: proc "contextless" (p: ^pattern.Pattern, text: []u8, match: pattern.Places) {
	match, shown := match, 0
	for {
		if match[1] > match[0] {
			put(text[shown:match[0]])
			put_colored(string(text[match[0]:match[1]]), .Red, true)
			shown = int(match[1])
		}
		match = pattern.find(p, &g_machine, text, pattern.after(text, match)) or_break
	}
	put_line(text[shown:])
}

// A line that was not chosen: it is behind one that was, or may turn out to be in front of one.
context_line :: proc "contextless" (text: []u8, number: u64) {
	c := &g_context
	if c.after > 0 {
		c.after -= 1
		context_put(text, number)
		return
	}
	if c.most == 0 {
		return
	}
	kept := g.work[REST_AT:]
	if c.count == c.most {
		c.from = byte_find(string(kept[:c.to]), c.from, '\n') + 1
		c.count -= 1
	}
	if c.to + len(text) + 1 > len(kept) {
		copy(kept, kept[c.from:c.to])
		c.from, c.to = 0, c.to - c.from
		if c.to + len(text) + 1 > len(kept) {
			fail("the lines for -C are longer than 7 MiB")
		}
	}
	c.to += copy(kept[c.to:], text)
	kept[c.to] = '\n'
	c.to += 1
	c.count += 1
}

// Shows what stands in front of a line that was chosen, and "--" if lines before that are left out.
context_before :: proc "contextless" (number: u64) {
	c := &g_context
	first := number - u64(c.count)
	if c.any && (c.shown == 0 || first > c.shown + 1) {
		put_colored("--", .Cyan, c.colored)
		put("\n")
	}
	kept := string(g.work[REST_AT:][:c.to])
	for i in first ..< number {
		end := byte_find(kept, c.from, '\n')
		context_put(transmute([]u8)kept[c.from:end], i)
		c.from = end + 1
	}
	c.from, c.to, c.count = 0, 0, 0
	c.after, c.shown, c.any = c.most, number, true
}

context_put :: proc "contextless" (text: []u8, number: u64) {
	g_context.shown = number
	if !g_flags['o'] || g_flags['v'] {
		line_prefix(number, "-")
		put_line(text)
	}
}

// Which file and line it is, as far as that is wanted
line_prefix :: proc "contextless" (number: u64, mark := ":") {
	file_prefix(mark)
	if g_flags['n'] {
		digits: [20]u8
		put_colored(fmt.format_u64(&digits, number), .Green, g_context.colored)
		put_colored(mark, .Cyan, g_context.colored)
	}
}

file_prefix :: proc "contextless" (mark: string) {
	if g.input.names {
		put_colored(file_title(), .Magenta, g_context.colored)
		put_colored(mark, .Cyan, g_context.colored)
	}
}
