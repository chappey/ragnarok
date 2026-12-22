package tools

import "lib:proto"
import "lib:pattern"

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
	for g_script_at < len(g_script) && g_script[g_script_at] >= '0' && g_script[g_script_at] <= '9' {
		g_script_at += 1
	}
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
		c.letter = g_script[g_script_at] if g_script_at < len(g_script) else 0
		g_script_at += 1
		switch c.letter {
		case 's':
			mark := g_script[g_script_at] if g_script_at < len(g_script) else 0
			g_script_at += 1
			if mark == 0 || mark == '\\' || mark == '\n' {
				fail("needs s/pattern/new/")
			}
			old := script_until(mark)
			c.new = script_until(mark)
			any_case := false
			for {
				switch {
				case script_is('g'):                   c.every = true
				case script_is('p'):                   c.print = true
				case script_is('i') || script_is('I'): any_case = true
				case:
					pattern_read(&c.pattern, old, any_case)
				}
				if c.pattern.count != 0 {
					break
				}
			}
			for i := 0; i < len(c.new); i += 1 {
				if c.new[i] == '\\' {
					i += 1
					if c.new[i] >= '0' && c.new[i] <= '9' && int(c.new[i] - '0') >= c.pattern.groups {
						fail("no group ", c.new[i:i + 1], " in ", old)
					}
				}
			}
		case 'd', 'p', 'q':
		case: fail("only s, d, p and q are known, not ", g_script[min(g_script_at - 1, len(g_script)):])
		}
		for script_is(' ') {}
		if g_script_at < len(g_script) && g_script[g_script_at] != ';' && g_script[g_script_at] != '\n' {
			fail("what is ", g_script[g_script_at:], "?")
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
		number := 0
		reading: for {
			text, whole := line() or_break
			number += 1
			lines_kept := text
			gone, over := false, false
			spare := 0
			commands: for &c in g_commands[:g_command_count] {
				if selects(&c, lines_kept, number) == c.other {
					continue
				}
				switch c.letter {
				case 'd':
					gone = true
					break commands
				case 'p':
					put_line(lines_kept, whole)
				case 'q':
					over = true
					break commands
				case 's':
					into := g.work[REST_AT + spare * TEXT_BYTES:][:TEXT_BYTES]
					if count, changed := change(&c, lines_kept, into); changed {
						c.changed = true
						lines_kept = into[:count]
						spare = 1 - spare
						if c.print {
							put_line(lines_kept, whole)
						}
					}
				}
			}
			if !gone && !g_flags['n'] {
				put_line(lines_kept, whole)
			}
			if over {
				break reading
			}
		}
	}
	for &c in g_commands[:g_command_count] {
		if c.letter == 's' && !c.changed {
			proto.status_set("nothing matched for an s in ", g_script)
		}
	}
}

// Puts the line with its matches replaced into `into`.
change :: proc "contextless" (c: ^Command, text, into: []u8) -> (count: int, changed: bool) {
	add :: proc "contextless" (into: []u8, count: ^int, data: []u8) {
		if len(data) > len(into) - count^ {
			fail("a line grows longer than 2 MiB")
		}
		count^ += copy(into[count^:], data)
	}
	done := 0
	for at := 0; at <= len(text); {
		m := pattern.find(&c.pattern, &g_machine, text, at) or_break
		changed = true
		add(into, &count, text[done:m[0]])
		new := transmute([]u8)c.new
		for i := 0; i < len(new); i += 1 {
			group := -1
			switch {
			case new[i] == '&':
				group = 0
			case new[i] == '\\':
				i += 1
				switch new[i] {
				case '0' ..= '9': group = int(new[i] - '0')
				case 'n':         add(into, &count, {'\n'})
				case 't':         add(into, &count, {'\t'})
				case:             add(into, &count, new[i:i + 1])
				}
			case:
				add(into, &count, new[i:i + 1])
			}
			if group >= 0 && m[group * 2] >= 0 && m[group * 2 + 1] >= m[group * 2] {
				add(into, &count, text[m[group * 2]:m[group * 2 + 1]])
			}
		}
		done = int(m[1])
		at = match_after(text, m)
		if !c.every {
			break
		}
	}
	if changed {
		add(into, &count, text[done:])
	}
	return
}
