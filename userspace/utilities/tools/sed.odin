package tools

import "lib:ipc"
import "lib:text/pattern"

/*
A script of `sed` is some commands with ; between them. Each has at most two addresses in front, a line
number, $ or /pattern/, and perhaps ! for all other lines. Unlike elsewhere every file has line
numbers of its own, and a change that never happens is reported. Services 7.5
*/

COMMANDS_MOST :: 16 // our choice
TEXT_BYTES :: 2 << 20 // our choice, of a line while it changes

Address :: struct {
	kind:    enum {
		None,
		Number,
		Last,
		Match,
	},
	number:  int,
	pattern: pattern.Pattern,
}

Command :: struct {
	from, to:  Address,
	other:     bool,
	within:    bool, // from was found, and to not yet
	letter:    u8, // s, d, p or q
	pattern:   pattern.Pattern,
	new:       string,
	every:     bool,
	print:     bool,
	changed:   bool, // it did something, ever
}

g_commands: [COMMANDS_MOST]Command
g_command_count: int
g_script: string
g_script_at: int

script_is :: proc "contextless" (byte: u8) -> bool {
	if g_script_at < len(g_script) && g_script[g_script_at] == byte {
		g_script_at += 1
		return true
	}
	return false
}

// Up to the next `mark` that has no backslash before it, and behind that.
script_until :: proc "contextless" (mark: u8) -> string {
	start := g_script_at
	for g_script_at < len(g_script) {
		c := g_script[g_script_at]
		g_script_at += 1
		if c == '\\' {
			g_script_at += 1
		} else if c == mark {
			return g_script[start:g_script_at - 1]
		}
	}
	fail("something is not closed in ", g_script)
}

script_address :: proc "contextless" (a: ^Address) -> bool {
	start := g_script_at
	g_script_at = digits_end(g_script, g_script_at)
	switch {
	case g_script_at > start:
		a.kind = .Number
		a.number, _ = number_read(g_script[start:g_script_at])
	case script_is('$'):
		a.kind = .Last
	case script_is('/'):
		a.kind = .Match
		pattern_read(&a.pattern, script_until('/'))
	}
	return a.kind != .None
}

// The next byte of the script, whatever it is; 0 at its end.
script_next :: proc "contextless" () -> (byte: u8) {
	if g_script_at < len(g_script) {
		byte = g_script[g_script_at]
	}
	g_script_at += 1
	return
}

script_read :: proc "contextless" () {
	g_script = g_words[0]
	for {
		for script_is(';') || script_is(' ') || script_is('\n') {}
		if g_script_at == len(g_script) {
			break
		}
		if g_command_count == COMMANDS_MOST {
			fail("more than 16 commands")
		}
		c := &g_commands[g_command_count]
		g_command_count += 1
		if script_address(&c.from) && script_is(',') && !script_address(&c.to) {
			fail("no address behind the , in ", g_script)
		}
		c.other = script_is('!')
		c.letter = script_next()
		switch c.letter {
		case 's': script_substitute(c)
		case 'd', 'p', 'q':
		case: fail("only s, d, p and q are known, not ", g_script[min(g_script_at - 1, len(g_script)):])
		}
		for script_is(' ') {}
		if g_script_at < len(g_script) && g_script[g_script_at] != ';' && g_script[g_script_at] != '\n' {
			fail("what is ", g_script[g_script_at:], "?")
		}
	}
}

// What is behind an s: /pattern/new/ and its flags, with any character for the /.
script_substitute :: proc "contextless" (c: ^Command) {
	mark := script_next()
	if mark == 0 || mark == '\\' || mark == '\n' {
		fail("needs s/pattern/new/")
	}
	old := script_until(mark)
	c.new = script_until(mark)
	any_case := false
	flags: for {
		switch {
		case script_is('g'):                   c.every = true
		case script_is('p'):                   c.print = true
		case script_is('i') || script_is('I'): any_case = true
		case:                                  break flags
		}
	}
	pattern_read(&c.pattern, old, any_case)
	for i := 0; i < len(c.new); i += 1 {
		if c.new[i] == '\\' {
			i += 1
			if c.new[i] >= '0' && c.new[i] <= '9' && int(c.new[i] - '0') >= c.pattern.groups {
				fail("no group ", c.new[i:i + 1], " in ", old)
			}
		}
	}
}

address_is :: proc "contextless" (a: ^Address, text: []u8, number: int) -> bool {
	switch a.kind {
	case .None:   return true
	case .Number: return number == a.number
	case .Last:   return at_end()
	case .Match:
		_, found := pattern.find(&a.pattern, &g_machine, text)
		return found
	}
	return false
}

selects :: proc "contextless" (c: ^Command, text: []u8, number: int) -> bool {
	if c.to.kind == .None {
		return address_is(&c.from, text, number)
	}
	if c.within && c.to.kind == .Number && number > c.to.number {
		c.within = false // another command dropped the last line of the range
	}
	if c.within {
		c.within = !(number >= c.to.number if c.to.kind == .Number else address_is(&c.to, text, number))
		return true
	}
	if address_is(&c.from, text, number) {
		// The end is looked for from the next line on, unless it is a line that is already here.
		c.within = !(c.to.kind == .Number && number >= c.to.number) && !(c.to.kind == .Last && at_end())
		return true
	}
	return false
}

sed :: proc "contextless" () {
	script_read()
	for file_next() {
		for &c in g_commands[:g_command_count] {
			c.within = false
		}
		for number := 1; ; number += 1 {
			text, whole := line() or_break
			changed, gone, over := commands_run(text, whole, number)
			if !gone && !g_flags['n'] {
				put_line(changed, whole)
			}
			if over {
				break
			}
		}
	}
	for &c in g_commands[:g_command_count] {
		if c.letter == 's' && !c.changed {
			ipc.status_set("nothing matched for an s in ", g_script)
		}
	}
}

// Does to one line what the script says, and returns what became of it. `gone`: it is not to be shown.
// `over`: nothing of the file is wanted behind it.
commands_run :: proc "contextless" (line: []u8, whole: bool, number: int) -> (text: []u8, gone, over: bool) {
	text = line
	spare := 0 // which of two places the next change goes to, as `text` may be in the other
	for &c in g_commands[:g_command_count] {
		if selects(&c, text, number) == c.other {
			continue
		}
		switch c.letter {
		case 'd': return text, true, false
		case 'q': return text, false, true
		case 'p': put_line(text, whole)
		case 's':
			into := g.work[REST_AT + spare * TEXT_BYTES:][:TEXT_BYTES]
			count := change(&c, text, into) or_continue
			c.changed = true
			text = into[:count]
			spare = 1 - spare
			if c.print {
				put_line(text, whole)
			}
		}
	}
	return
}

// Puts the line with its matches replaced into `into`.
change :: proc "contextless" (c: ^Command, text, into: []u8) -> (count: int, changed: bool) {
	done := 0
	for at := 0; at <= len(text); {
		m := pattern.find(&c.pattern, &g_machine, text, at) or_break
		if changed && m[0] == m[1] && int(m[0]) == done { // nothing, right behind a match
			at = pattern.after(text, m)
			continue
		}
		changed = true
		text_add(into, &count, text[done:m[0]])
		new_add(into, &count, transmute([]u8)c.new, text, m)
		done = int(m[1])
		at = pattern.after(text, m)
		if !c.every {
			break
		}
	}
	if changed {
		text_add(into, &count, text[done:])
	}
	return
}

// Adds what takes the place of the match `m`: `new`, with the groups of the match for \1 and &.
new_add :: proc "contextless" (into: []u8, count: ^int, new, text: []u8, m: pattern.Places) {
	for i := 0; i < len(new); i += 1 {
		group := -1
		switch {
		case new[i] == '&':
			group = 0
		case new[i] == '\\':
			i += 1
			switch new[i] {
			case '0' ..= '9': group = int(new[i] - '0')
			case 'n':         text_add(into, count, {'\n'})
			case 't':         text_add(into, count, {'\t'})
			case:             text_add(into, count, new[i:i + 1])
			}
		case:
			text_add(into, count, new[i:i + 1])
		}
		if group >= 0 && m[group * 2] >= 0 && m[group * 2 + 1] >= m[group * 2] {
			text_add(into, count, text[m[group * 2]:m[group * 2 + 1]])
		}
	}
}

text_add :: proc "contextless" (into: []u8, count: ^int, data: []u8) {
	if len(data) > len(into) - count^ {
		fail("a line grows longer than 2 MiB")
	}
	count^ += copy(into[count^:], data)
}
