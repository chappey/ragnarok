#+vet !unused-procedures
package pattern

// Turns the text of a pattern into instructions. Where POSIX.1-2024, 9.4 leaves a meaning open, or gives a
// backslash in brackets none, this does what most programs do.

@(private)
DEPTH_MOST :: 32 // our choice, of groups within groups
@(private)
NO_LIMIT :: max(int)

@(private)
Source :: struct {
	p:     ^Pattern,
	text:  []u8,
	at:    int,
	depth: int,
	error: Error,
}

// What can be wrong with a pattern
Error :: enum u8 {
	None,
	Paren_Unopened,
	Paren_Unclosed,
	Bracket_Unclosed,
	Nothing_Repeated,
	Shortest_Match,
	Wrong_Count,
	Unknown_Escape,
	Unknown_Class,
	Wrong_Range,
	Not_UTF8,
	Too_Long,
	Too_Many_Ranges,
	Too_Deep,
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None             = "",
		.Paren_Unopened   = "a ) without its (",
		.Paren_Unclosed   = "a ( without its )",
		.Bracket_Unclosed = "a [ without its ]",
		.Nothing_Repeated = "nothing before a *, + or ?",
		.Shortest_Match   = "no ? can follow a *, +, ? or { }",
		.Wrong_Count      = "a wrong number in { }",
		.Unknown_Escape   = "an unknown letter or number after a \\",
		.Unknown_Class    = "an unknown [: :], [. .] or [= =]",
		.Wrong_Range      = "a range in [ ] that ends before it begins",
		.Not_UTF8         = "not UTF-8",
		.Too_Long         = "too long a pattern",
		.Too_Many_Ranges  = "too many characters in [ ]",
		.Too_Deep         = "too many choices or groups",
	}
	return texts[error]
}

// Prepares a search for `text`, or says what is wrong with it. `plain` text has no special characters.
compile :: proc "contextless" (p: ^Pattern, text: string, any_case := false, plain := false) -> (error: Error) {
	p.count, p.range_count, p.groups, p.any_case, p.anywhere = 0, 0, 1, any_case, false
	c := Source{p = p, text = transmute([]u8)text}
	emit(&c, .Save, 0)
	for plain && c.at < len(c.text) {
		literal(&c)
	}
	either(&c)
	if c.at < len(c.text) {
		failed(&c, .Paren_Unopened)
	}
	emit(&c, .Save, 1)
	emit(&c, .Match)
	if c.error == .None {
		first_find(p)
	}
	return c.error
}

@(private)
failed :: proc "contextless" (c: ^Source, error: Error) {
	if c.error == .None {
		c.error = error
	}
	c.at = len(c.text)
}

@(private)
peek :: proc "contextless" (c: ^Source) -> u8 {
	return c.text[c.at] if c.at < len(c.text) else 0
}

@(private)
next_is :: proc "contextless" (c: ^Source, byte: u8) -> bool {
	if c.at < len(c.text) && c.text[c.at] == byte {
		c.at += 1
		return true
	}
	return false
}

@(private)
emit :: proc "contextless" (c: ^Source, kind: Kind, a: int = 0, b: int = 0) {
	if c.p.count == INSTS_MOST {
		failed(c, .Too_Long)
		return
	}
	c.p.insts[c.p.count] = {kind, u32(a), u32(b)}
	c.p.count += 1
}

// Appends instructions again, with what they point to among themselves.
@(private)
again :: proc "contextless" (c: ^Source, from, count: int) {
	by := c.p.count - from
	for i in from ..< from + count {
		inst := inst_moved(c.p.insts[i], by)
		emit(c, inst.kind, int(inst.a), int(inst.b))
	}
}

// The same instruction for code that is `by` further on.
@(private)
inst_moved :: proc "contextless" (inst: Inst, by: int) -> Inst {
	if inst.kind == .Fork || inst.kind == .Jump {
		return {inst.kind, inst.a + u32(by), inst.b + u32(by)}
	}
	return inst
}

// Makes room for a Fork before the instructions from `at` on.
@(private)
fork_before :: proc "contextless" (c: ^Source, at: int) {
	emit(c, .Fork)
	if c.error != .None {
		return
	}
	for i := c.p.count - 1; i > at; i -= 1 {
		c.p.insts[i] = inst_moved(c.p.insts[i - 1], 1)
	}
	c.p.insts[at] = {.Fork, u32(at + 1), 0}
}

@(private)
either :: proc "contextless" (c: ^Source) {
	start := c.p.count
	for c.at < len(c.text) && peek(c) != '|' && peek(c) != ')' {
		repeat_parse(c)
	}
	if !next_is(c, '|') {
		return
	}
	fork_before(c, start)
	jump := c.p.count
	emit(c, .Jump)
	if c.depth == DEPTH_MOST {
		failed(c, .Too_Deep)
	}
	if c.error != .None {
		return
	}
	c.p.insts[start].b = u32(c.p.count)
	c.depth += 1
	either(c)
	c.depth -= 1
	c.p.insts[jump].a = u32(c.p.count)
}

// One thing to match, and how often.
@(private)
repeat_parse :: proc "contextless" (c: ^Source) {
	start := c.p.count
	switch {
	case next_is(c, '('):
		group(c)
	case next_is(c, '['):
		brackets(c)
	case next_is(c, '.'):
		emit(c, .Any)
	case next_is(c, '^'):
		emit(c, .Begin)
	case next_is(c, '$'):
		emit(c, .End)
	case next_is(c, '\\'):
		escape(c)
	case peek(c) == '*', peek(c) == '+', peek(c) == '?':
		failed(c, .Nothing_Repeated)
	case:
		literal(c)
	}
	for c.error == .None {
		least, most, ok := how_often(c)
		if !ok {
			return
		}
		if peek(c) == '?' { // POSIX.1-2024, 9.4.6: the shortest match
			failed(c, .Shortest_Match)
			return
		}
		repeat(c, start, least, most)
	}
}

@(private)
group :: proc "contextless" (c: ^Source) {
	number := c.p.groups
	c.p.groups += 1
	if c.depth == DEPTH_MOST {
		failed(c, .Too_Deep)
		return
	}
	if number < GROUPS_MOST {
		emit(c, .Save, number * 2)
	}
	c.depth += 1
	either(c)
	c.depth -= 1
	if !next_is(c, ')') {
		failed(c, .Paren_Unclosed)
	}
	if number < GROUPS_MOST {
		emit(c, .Save, number * 2 + 1)
	}
}

@(private)
literal :: proc "contextless" (c: ^Source) {
	emit(c, .Character, int(character_next(c)))
}

@(private)
character_next :: proc "contextless" (c: ^Source) -> rune {
	r, bytes := character(c.text, c.at)
	if r == BROKEN {
		failed(c, .Not_UTF8)
		return 0
	}
	c.at += bytes
	return r
}

// *, +, ?, {2}, {2,} or {2,5}. Any other { is only a character.
@(private)
how_often :: proc "contextless" (c: ^Source) -> (least, most: int, ok: bool) {
	switch {
	case next_is(c, '*'): return 0, NO_LIMIT, true
	case next_is(c, '+'): return 1, NO_LIMIT, true
	case next_is(c, '?'): return 0, 1, true
	}
	start := c.at
	if next_is(c, '{') {
		digits: int
		least, digits = number(c)
		most = least
		if digits > 0 && next_is(c, ',') {
			most, digits = number(c)
			if digits == 0 {
				most, digits = NO_LIMIT, 1
			}
		}
		if digits > 0 && next_is(c, '}') {
			if least > most || least > REPEAT_MOST || (most != NO_LIMIT && most > REPEAT_MOST) {
				failed(c, .Wrong_Count)
				return
			}
			return least, most, true
		}
		c.at = start
	}
	return
}

@(private)
number :: proc "contextless" (c: ^Source) -> (value, digits: int) {
	for ; peek(c) >= '0' && peek(c) <= '9'; c.at += 1 {
		value = min(value * 10 + int(peek(c) - '0'), REPEAT_MOST + 1)
		digits += 1
	}
	return
}

// Repeats the instructions from `start` on.
@(private)
repeat :: proc "contextless" (c: ^Source, start, least, most: int) {
	p := c.p
	count := p.count - start
	if most == 0 {
		p.count = start
		return
	}
	block, last := start, start // the first copy, and the one that is repeated
	open := 0 // the last Fork that is to go to the end, plus 1; its b has the one before
	if least == 0 {
		fork_before(c, start)
		if c.error != .None {
			return
		}
		block, open = start + 1, start + 1
	}
	for _ in 1 ..< least {
		last = p.count
		again(c, block, count)
	}
	if most == NO_LIMIT {
		if least == 0 {
			emit(c, .Jump, start)
		} else {
			emit(c, .Fork, last, p.count + 1)
		}
	} else {
		for _ in max(least, 1) ..< most {
			emit(c, .Fork, p.count + 1, open)
			open = p.count
			again(c, block, count)
		}
	}
	for open != 0 && c.error == .None {
		fork := &p.insts[open - 1]
		open = int(fork.b)
		fork.b = u32(p.count)
	}
}

@(private)
WORD_RANGES := [?]Range{{'a', 'z'}, {'A', 'Z'}, {'0', '9'}, {'_', '_'}, {0x80, 0x10FFFF}}
@(private)
DIGIT_RANGES := [?]Range{{'0', '9'}}
@(private)
SPACE_RANGES := [?]Range{{'\t', '\r'}, {' ', ' '}}

@(private)
range_add :: proc "contextless" (c: ^Source, ranges: ..Range) {
	for r in ranges {
		if c.p.range_count == RANGES_MOST {
			failed(c, .Too_Many_Ranges)
			return
		}
		c.p.ranges[c.p.range_count] = r
		c.p.range_count += 1
	}
}

// What \w and the like stand for; nothing for any other letter.
@(private)
letter_ranges :: proc "contextless" (letter: u8) -> []Range {
	switch letter {
	case 'w', 'W': return WORD_RANGES[:]
	case 'd', 'D': return DIGIT_RANGES[:]
	case 's', 'S': return SPACE_RANGES[:]
	}
	return nil
}

// The character that is meant behind a backslash.
@(private)
escaped :: proc "contextless" (c: ^Source) -> rune {
	switch {
	case next_is(c, 't'): return '\t'
	case next_is(c, 'n'): return '\n'
	case next_is(c, 'r'): return '\r'
	}
	switch peek(c) {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', 0:
		failed(c, .Unknown_Escape)
		return 0
	}
	return character_next(c)
}

@(private)
escape :: proc "contextless" (c: ^Source) {
	letter := peek(c)
	if letter == 'b' || letter == '<' || letter == '>' {
		c.at += 1
		emit(c, .Word_Edge if letter == 'b' else .Word_Begin if letter == '<' else .Word_End)
	} else if ranges := letter_ranges(letter); ranges != nil {
		c.at += 1
		first := c.p.range_count
		range_add(c, ..ranges)
		emit(c, .Set if letter >= 'a' else .Other_Set, first, c.p.range_count)
	} else {
		emit(c, .Character, int(escaped(c)))
	}
}

// POSIX.1-2024, 9.3.5
@(private)
brackets :: proc "contextless" (c: ^Source) {
	other := next_is(c, '^')
	first := c.p.range_count
	for start := c.at; c.error == .None; {
		if c.at == len(c.text) {
			failed(c, .Bracket_Unclosed)
			return
		}
		if c.at > start && next_is(c, ']') {
			break
		}
		if class_add(c) {
			continue
		}
		from := bracket_character(c)
		if from < 0 {
			continue // \w or the like
		}
		to := from
		if c.at + 1 < len(c.text) && c.text[c.at] == '-' && c.text[c.at + 1] != ']' {
			c.at += 1
			to = bracket_character(c)
		}
		if to < from {
			failed(c, .Wrong_Range)
			return
		}
		range_add(c, {from, to})
	}
	emit(c, .Other_Set if other else .Set, first, c.p.range_count)
}

// -1 if it stands for several, which are then added.
@(private)
bracket_character :: proc "contextless" (c: ^Source) -> rune {
	if next_is(c, '\\') {
		letter := peek(c)
		if ranges := letter_ranges(letter); ranges != nil && letter >= 'a' {
			c.at += 1
			range_add(c, ..ranges)
			return -1
		}
		return escaped(c)
	}
	if peek(c) == '[' && c.at + 1 < len(c.text) { // POSIX.1-2024, 9.3.5: these begin something of their own
		switch c.text[c.at + 1] {
		case '.', '=', ':':
			failed(c, .Unknown_Class)
			return 0
		}
	}
	return character_next(c)
}

// [:alpha:] and the others of POSIX.1-2024, 7.3.1, for ASCII
@(private)
class_add :: proc "contextless" (c: ^Source) -> bool {
	Class :: struct {
		name:   string,
		ranges: [4]Range,
		count:  int,
	}
	@(static, rodata) classes := [?]Class {
		{"[:alpha:]", {0 = {'a', 'z'}, 1 = {'A', 'Z'}}, 2},
		{"[:digit:]", {0 = {'0', '9'}}, 1},
		{"[:alnum:]", {0 = {'a', 'z'}, 1 = {'A', 'Z'}, 2 = {'0', '9'}}, 3},
		{"[:upper:]", {0 = {'A', 'Z'}}, 1},
		{"[:lower:]", {0 = {'a', 'z'}}, 1},
		{"[:space:]", {0 = {'\t', '\r'}, 1 = {' ', ' '}}, 2},
		{"[:blank:]", {0 = {'\t', '\t'}, 1 = {' ', ' '}}, 2},
		{"[:punct:]", {{'!', '/'}, {':', '@'}, {'[', '`'}, {'{', '~'}}, 4},
		{"[:xdigit:]", {0 = {'0', '9'}, 1 = {'a', 'f'}, 2 = {'A', 'F'}}, 3},
		{"[:cntrl:]", {0 = {0, 0x1F}, 1 = {0x7F, 0x7F}}, 2},
		{"[:print:]", {0 = {' ', '~'}}, 1},
		{"[:graph:]", {0 = {'!', '~'}}, 1},
	}
	rest := string(c.text[c.at:])
	if len(rest) < 2 || rest[:2] != "[:" {
		return false
	}
	for &class in classes {
		if len(rest) >= len(class.name) && rest[:len(class.name)] == class.name {
			c.at += len(class.name)
			range_add(c, ..class.ranges[:class.count])
			return true
		}
	}
	return false
}

// Which bytes a match can start with, so that a search can skip the others.
@(private)
first_find :: proc "contextless" (p: ^Pattern) {
	p.first = {}
	@(static) seen: [INSTS_MOST]bool
	@(static) pending: [INSTS_MOST * 2]u16
	seen, pending[0] = {}, 0
	for count := 1; count > 0; {
		count -= 1
		at := pending[count]
		if seen[at] {
			continue
		}
		seen[at] = true
		inst := p.insts[at]
		switch inst.kind {
		case .Match:
			p.anywhere = true
		case .Character:
			first_add(p, rune(inst.a), rune(inst.a))
		case .Set:
			for r in p.ranges[inst.a:inst.b] {
				first_add(p, r.first, r.last)
			}
		case .Any, .Other_Set:
			for &one in p.first {
				one = true
			}
		case .Fork:
			pending[count], pending[count + 1] = u16(inst.b), u16(inst.a)
			count += 2
		case .Jump:
			pending[count] = u16(inst.a)
			count += 1
		case .Save, .Begin, .End, .Word_Edge, .Word_Begin, .Word_End:
			pending[count] = at + 1
			count += 1
		}
	}
}

@(private)
first_add :: proc "contextless" (p: ^Pattern, first, last: rune) {
	for c := first; c <= last && c < 0x80; c += 1 {
		p.first[c] = true
		p.first[other_case(c)] ||= p.any_case
	}
	if last >= 0x80 {
		for &one in p.first[0x80:] {
			one = true
		}
	}
}
