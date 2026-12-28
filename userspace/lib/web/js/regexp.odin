#+vet !unused-procedures
package js

import "lib:dsa"
import "lib:text/unicode"

/*
Regular expressions: https://262.ecma-international.org/11.0/#sec-regexp-regular-expression-objects

A pattern becomes a program of 32-bit words for a machine that goes back when it cannot go on. What it needs to go back is on the unused end of the stack of values, which nothing else uses meanwhile, so it is
as deep as that and no deeper. Each step costs fuel, as there are patterns that take forever.

All of the 16th edition is there.
*/

Regexp_Flag :: enum u8 { // in the order of `flags`
	Has_Indices,
	Global,
	Ignore_Case,
	Multiline,
	Dot_All,
	Unicode,
	Unicode_Sets, // which makes it one of Unicode as well: see `is_unicode`
	Sticky,
}

Regexp_Flags :: bit_set[Regexp_Flag; u8]

@(private, rodata)
REGEXP_LETTERS := [Regexp_Flag]u8{.Has_Indices = 'd', .Global = 'g', .Ignore_Case = 'i', .Multiline = 'm', .Dot_All = 's', .Unicode = 'u', .Unicode_Sets = 'v', .Sticky = 'y'}

@(private)
is_unicode :: #force_inline proc "contextless" (how: Regexp_Flags) -> bool {
	return how & {.Unicode, .Unicode_Sets} != {}
}

@(private)
WORDS_MOST  :: 1 << 20 // our choice: of one program
@(private="file")
GROUPS_MOST :: 1 << 10 // our choice
@(private="file")
NO_LIMIT    :: max(u32)

// An operand is the upper 24 bits of a word, with a sign. Jumps are relative to the word behind the instruction, so that
// code can move while it is made.
@(private="file")
Inst :: enum u8 {
	Match,
	// These take one character and are not longer than what they say.
	Char, // c
	Char_Fold, // c, as `canonical` has it
	Any, // but the end of a line
	All,
	Class, // how many ranges, each of two words
	Class_Not,
	One_Of, // length * 4, 2 if they end here, 1 if case does not matter, and words: how many strings of so many characters, and these in order
	Run, // words of the one instruction that follows, and two words: least, most. As often as it can
	Jump, // by
	Try, // by: goes on, and there if that fails
	Try_There, // by: goes there, and on if that fails
	Save, // capture: which end of which group
	// https://262.ecma-international.org/11.0/#sec-runtime-semantics-repeatmatcher-abstract-operation
	Forget, // the first group, and a word: how many. As at the start of each round, step 4
	Count_Start, // register
	Count, // register, and words: least, most, whether it is lazy, and by: to the end of the loop. The next register has where the round began
	Count_Next, // register, and words: least, by: back to Count
	Line_Start, Line_End, Text_Start, Text_End,
	Word_Edge, Word_Inside, // whether two more characters are of words, as `has_more_words` says
	Back, // group * 2, and one if case does not matter
	Back_Before, // the same, but what the group has ends here
	Step_Back, // one character
	Look, // register, and a word: by, to behind Look_End. What follows has to match, but is not taken
	Look_Not, // the same, but must not
	Look_End, // register
	Look_Not_End,
}

// -- From the pattern to a program --

@(private="file")
Maker :: struct {
	vm:         ^VM,
	source:     ^String,
	at:         int,
	flags:      Regexp_Flags,
	words:      [^]u32,
	temp:       int, // where the program is in `vm.temps`: see `put`
	count:      int,
	capacity:   int,
	groups:     int, // that are open or closed already, with the whole match
	groups_all: int,
	has_names:  bool,
	backwards:  bool, // in a part that looks behind, which is matched from its end to its beginning
	registers:  int,
	names:      ^Array, // the name of a group is at its index
	hidden:     [GROUPS_MOST / 32]u32, // groups in the other choices than the one that is made
	why:        string,
	is_late:    bool, // it is no mistake of the script
}

@(private="file")
mistake :: proc "contextless" (m: ^Maker, why: string) {
	if m.why == "" {
		m.why = why
	}
	m.at = int(m.source.length)
}

// What is right, but more than this can do
@(private="file")
cannot :: proc "contextless" (m: ^Maker, why: string) {
	m.is_late |= m.why == ""
	mistake(m, why)
}

@(private="file")
put :: proc "contextless" (m: ^Maker, word: u32) {
	if m.count == m.capacity {
		if m.capacity >= WORDS_MOST {
			cannot(m, "Regular expression too large")
			return
		}
		if m.words == nil {
			m.temp = m.vm.temps_count
		}
		capacity := max(m.capacity * 2, 32)
		words := raw_new(m.vm, u32, capacity)
		if words == nil {
			cannot(m, "Out of memory")
			return
		}
		copy(words[:m.count], m.words[:m.count])
		raw_free(m.vm, m.words)
		if m.temp < TEMPS_MOST { // It stays when `temps_count` is set back to what it was before it grew.
			m.vm.temps[m.temp] = header_of(words)
		}
		m.words, m.capacity = words, capacity
	}
	m.words[m.count] = word
	m.count += 1
}

@(private="file")
encode :: #force_inline proc "contextless" (inst: Inst, operand: int) -> u32 {
	return u32(inst) | u32(i32(operand)) << 8
}

@(private="file")
emit :: proc "contextless" (m: ^Maker, inst: Inst, operand := 0, words: ..int) {
	put(m, encode(inst, operand))
	for w in words {
		put(m, u32(w))
	}
}

// Makes room for `count` words in front of what is there from `at` on.
@(private="file")
insert :: proc "contextless" (m: ^Maker, at: int, words: ..u32) -> bool {
	for _ in words {
		put(m, 0)
	}
	if m.why != "" {
		return false
	}
	copy(m.words[at + len(words):m.count], m.words[at:m.count - len(words)])
	copy(m.words[at:at + len(words)], words)
	m.vm.fuel -= i64((m.count - at) >> 3)
	return true
}

@(private="file")
unit :: proc "contextless" (m: ^Maker, ahead := 0) -> u16 {
	return unit_at(m.source, m.at + ahead) if m.at + ahead < int(m.source.length) else 0
}

@(private="file")
more :: proc "contextless" (m: ^Maker) -> bool {
	return m.at < int(m.source.length)
}

@(private="file")
accept :: proc "contextless" (m: ^Maker, c: u16) -> bool {
	if more(m) && unit(m) == c {
		m.at += 1
		return true
	}
	return false
}

@(private="file")
accept_text :: proc "contextless" (m: ^Maker, text: string) -> bool {
	for c, i in transmute([]u8)text {
		if m.at + i >= int(m.source.length) || unit(m, i) != u16(c) {
			return false
		}
	}
	m.at += len(text)
	return true
}

// How many groups there are, which says what \1 means, and their names: one may come after what refers to it.
// https://262.ecma-international.org/16.0/#sec-countleftcapturingparenswithin
@(private="file")
groups_count :: proc "contextless" (m: ^Maker) {
	depth := 0 // of classes
	m.groups_all = 1
	for ; more(m); m.at += 1 {
		switch unit(m) {
		case '\\': m.at += 1
		case '[':  depth = depth + 1 if .Unicode_Sets in m.flags else 1
		case ']':  depth = max(depth - 1, 0) if .Unicode_Sets in m.flags else 0
		case '(':
			if depth > 0 {
				continue
			}
			if m.at + 1 < int(m.source.length) && unit(m, 1) == '?' {
				if unit(m, 2) != '<' || unit(m, 3) == '=' || unit(m, 3) == '!' {
					continue
				}
				m.at += 3
				name_add(m, m.groups_all)
				m.at -= 1
			}
			m.groups_all += 1
			if m.groups_all > GROUPS_MOST {
				cannot(m, "Too many captures")
			}
		}
	}
	m.at = 0
}

// Disjunction. It says whether it can match nothing.
// https://262.ecma-international.org/11.0/#sec-patterns
@(private="file")
choices_make :: proc "contextless" (m: ^Maker) -> (may_be_empty: bool) {
	if !stack_check(m.vm) {
		cannot(m, "Regular expression too large")
		return
	}
	last := -1 // of the jumps to the end. Each has the one before as its operand
	groups := m.groups
	defer for group in groups ..< m.groups {
		m.hidden[group / 32] &~= 1 << uint(group % 32)
	}
	for {
		start := m.count
		may_be_empty |= sequence_make(m)
		if !accept(m, '|') {
			break
		}
		if !insert(m, start, encode(.Try, m.count - start + 1)) {
			return
		}
		for group in groups ..< m.groups {
			m.hidden[group / 32] |= 1 << uint(group % 32)
		}
		emit(m, .Jump, last)
		last = m.count - 1
	}
	for m.why == "" && last >= 0 {
		before := int(i32(m.words[last]) >> 8)
		m.words[last] = encode(.Jump, m.count - last - 1)
		last = before
	}
	return
}

@(private="file")
sequence_make :: proc "contextless" (m: ^Maker) -> (may_be_empty: bool) {
	may_be_empty = true
	first := m.count
	for more(m) && unit(m) != '|' && unit(m) != ')' {
		start, groups, registers := m.count, m.groups, m.registers
		empty, can_repeat := term_make(m)
		if m.why != "" {
			return
		}
		least, most, lazy, has := quantifier_read(m)
		if has {
			if !can_repeat {
				mistake(m, "Nothing to repeat")
				return
			}
			repeat_make(m, start, groups, registers, empty, least, most, lazy)
			empty |= least == 0
		}
		if m.backwards && start > first && m.why == "" { // The last one is first.
			words := m.words[first:m.count]
			m.vm.fuel -= i64(len(words) >> 3)
			slice_reverse(words[:start - first])
			slice_reverse(words[start - first:])
			slice_reverse(words)
		}
		may_be_empty &&= empty
	}
	return
}

@(private="file")
slice_reverse :: proc "contextless" (words: []u32) {
	for i in 0 ..< len(words) / 2 {
		words[i], words[len(words) - 1 - i] = words[len(words) - 1 - i], words[i]
	}
}

// What takes one character goes forwards over it. Looking behind, it steps back first, and once more when it matched.
@(private="file")
step_back :: proc "contextless" (m: ^Maker) {
	if m.backwards {
		emit(m, .Step_Back)
	}
}

// Quantifier
// https://262.ecma-international.org/11.0/#sec-patterns
@(private="file")
quantifier_read :: proc "contextless" (m: ^Maker) -> (least, most: u32, lazy, has: bool) {
	if !more(m) {
		return
	}
	switch unit(m) {
	case '*': least, most = 0, NO_LIMIT
	case '+': least, most = 1, NO_LIMIT
	case '?': least, most = 0, 1
	case '{':
		start := m.at
		m.at += 1
		number, digits := decimal_read(m)
		least, most = number, number
		if accept(m, ',') {
			most = NO_LIMIT
			if upper, more_digits := decimal_read(m); more_digits > 0 {
				most = upper
			}
		}
		// https://262.ecma-international.org/11.0/#sec-regular-expressions-patterns
		if digits == 0 || !more(m) || unit(m) != '}' { // an ordinary character
			m.at = start
			return
		}
		if most < least {
			mistake(m, "numbers out of order in {} quantifier")
			return
		}
	case: return
	}
	m.at += 1
	return least, most, accept(m, '?'), true
}

@(private="file")
decimal_read :: proc "contextless" (m: ^Maker) -> (number: u32, digits: int) {
	for more(m) && unit(m) >= '0' && unit(m) <= '9' {
		number = min(number * 10 + u32(unit(m) - '0'), 1 << 24)
		m.at += 1
		digits += 1
	}
	return
}

@(private="file")
is_single :: proc "contextless" (word: u32) -> bool {
	inst := Inst(word & 0xFF)
	return inst >= .Char && inst <= .Class_Not
}

@(private="file")
single_words :: proc "contextless" (word: u32) -> int {
	return 1 + int(word >> 8) * 2 if Inst(word & 0xFF) >= .Class else 1
}

// What was made from `start` on, so many times
// https://262.ecma-international.org/11.0/#sec-term
@(private="file")
repeat_make :: proc "contextless" (m: ^Maker, start, groups, registers: int, empty: bool, least, most: u32, lazy: bool) {
	size := m.count - start
	if most == 0 {
		m.count = start
		return
	}
	if size == 0 || least == 1 && most == 1 {
		return
	}
	if !lazy && is_single(m.words[start]) && single_words(m.words[start]) == size {
		insert(m, start, encode(.Run, size), least, most)
		return
	}
	forget := m.groups > groups
	if forget {
		insert(m, start, encode(.Forget, groups), u32(m.groups - groups))
	}
	if m.why != "" {
		return
	}
	size = m.count - start
	first, there := Inst.Try, Inst.Try_There
	if lazy {
		first, there = there, first
	}
	switch {
	case least == 0 && most == 1 && !empty:
		insert(m, start, encode(first, size))
	case least == 0 && most == NO_LIMIT && !empty:
		insert(m, start, encode(first, size + 1))
		emit(m, .Jump, -(m.count + 1 - start))
	case least == 1 && most == NO_LIMIT && !empty:
		emit(m, there, -(size + 1))
	case:
		r := m.registers
		m.registers += 2
		// The loop is: Count_Start; Count least most lazy by; ...; Count_Next least by
		if insert(m, start, encode(.Count_Start, r), encode(.Count, r), least, most, u32(lazy), u32(size + 3)) {
			emit(m, .Count_Next, r, int(least), 0)
			m.words[m.count - 1] = u32(i32(start + 1 - m.count))
		}
	}
}

// Term, but for the quantifier
// https://262.ecma-international.org/11.0/#sec-patterns
@(private="file")
term_make :: proc "contextless" (m: ^Maker) -> (may_be_empty, can_repeat: bool) {
	c := unit(m)
	switch c {
	case '^':
		m.at += 1
		emit(m, .Line_Start if .Multiline in m.flags else .Text_Start)
		return true, false
	case '$':
		m.at += 1
		emit(m, .Line_End if .Multiline in m.flags else .Text_End)
		return true, false
	case '(':
		return group_make(m)
	case '.':
		m.at += 1
		step_back(m)
		emit(m, .All if .Dot_All in m.flags else .Any)
		step_back(m)
		return false, true
	case '[':
		m.at += 1
		if .Unicode_Sets in m.flags {
			return sets_make(m, class_read), true
		}
		step_back(m)
		class_make(m)
		step_back(m)
		return false, true
	case '\\':
		m.at += 1
		return escape_make(m)
	case '*', '+', '?':
		mistake(m, "Nothing to repeat")
		return
	case '{':
		if _, _, _, has := quantifier_read(m); has || .Unicode in m.flags {
			mistake(m, "Nothing to repeat")
			return
		}
	case '}', ']':
		if .Unicode in m.flags {
			mistake(m, "Lone quantifier brackets")
			return
		}
	}
	step_back(m)
	char_make(m, char_read(m))
	step_back(m)
	return false, true
}

@(private="file")
char_read :: proc "contextless" (m: ^Maker) -> rune {
	c, units := rune(unit(m)), 1
	if .Unicode in m.flags && more(m) {
		c, units = rune_at(m.source, m.at)
	}
	m.at += units
	return c
}

@(private="file")
char_make :: proc "contextless" (m: ^Maker, c: rune) {
	if .Ignore_Case in m.flags {
		if folded := canonical(c, .Unicode in m.flags); c >= 0x80 || folded != c || unicode.lower_of(c) != c || unicode.upper_of(c) != c {
			emit(m, .Char_Fold, int(folded))
			return
		}
	}
	emit(m, .Char, int(c))
}

// With /u it is case folding, and otherwise upper case, but no character becomes one of ASCII by that.
// https://262.ecma-international.org/11.0/#sec-runtime-semantics-canonicalize-ch
@(private="file")
canonical :: proc "contextless" (c: rune, by_unicode: bool) -> rune {
	if by_unicode {
		return unicode.fold_of(c)
	}
	upper := unicode.upper_of(c)
	return c if c >= 0x80 && upper < 0x80 else upper
}

@(private="file")
group_make :: proc "contextless" (m: ^Maker) -> (may_be_empty, can_repeat: bool) {
	m.at += 1
	switch {
	case accept_text(m, "?:"):
		may_be_empty = choices_make(m)
	case accept_text(m, "?-"), unit(m) == '?' && (unit(m, 1) == 'i' || unit(m, 1) == 'm' || unit(m, 1) == 's'):
		if unit_at(m.source, m.at - 1) != '-' {
			m.at += 1
		}
		before := m.flags
		m.flags = modifiers_read(m)
		may_be_empty = choices_make(m)
		m.flags = before
	case accept_text(m, "?="), accept_text(m, "?!"), accept_text(m, "?<="), accept_text(m, "?<!"):
		is_not, is_behind := unit_at(m.source, m.at - 1) == '!', unit_at(m.source, m.at - 2) == '<'
		was := m.backwards
		m.backwards = is_behind
		r := m.registers
		m.registers += 1
		start := m.count
		emit(m, .Look_Not if is_not else .Look, r, 0)
		choices_make(m)
		emit(m, .Look_Not_End if is_not else .Look_End, r)
		if m.why == "" {
			m.words[start + 1] = u32(m.count - start - 2)
		}
		m.backwards = was
		if !accept(m, ')') {
			mistake(m, "Unterminated group")
		}
		// Only looking ahead may be repeated, and only in old patterns.
		// https://262.ecma-international.org/16.0/#sec-regular-expressions-patterns
		return true, !is_behind && .Unicode not_in m.flags
	case:
		if m.groups >= GROUPS_MOST {
			cannot(m, "Too many captures")
			return
		}
		group := m.groups
		m.groups += 1
		if accept_text(m, "?<") {
			for more(m) && !accept(m, '>') { // It is read already.
				m.at += 1
			}
			name_check(m, group)
			if m.why != "" {
				return
			}
		} else if accept(m, '?') {
			mistake(m, "Invalid group")
			return
		}
		emit(m, .Save, group * 2 + int(m.backwards))
		may_be_empty = choices_make(m)
		emit(m, .Save, group * 2 + int(!m.backwards))
	}
	if !accept(m, ')') {
		mistake(m, "Unterminated group")
	}
	return may_be_empty, true
}

/*
Other flags for a part: those before the minus are added, those behind it taken away. Behind the question mark, and the
minus if it comes at once, up to the colon.
https://262.ecma-international.org/16.0/#sec-patterns-static-semantics-early-errors
https://262.ecma-international.org/16.0/#sec-updatemodifiers
*/
@(private="file")
modifiers_read :: proc "contextless" (m: ^Maker) -> Regexp_Flags {
	taken := unit_at(m.source, m.at - 1) == '-'
	flags := m.flags
	known: Regexp_Flags
	for !accept(m, ':') {
		flag: Regexp_Flag
		switch unit(m) {
		case 'i': flag = .Ignore_Case
		case 'm': flag = .Multiline
		case 's': flag = .Dot_All
		case '-':
			if !taken {
				taken = true
				m.at += 1
				continue
			}
			fallthrough
		case:
			mistake(m, "Invalid group")
			return flags
		}
		if flag in known {
			mistake(m, "Repeated flag in a group")
			return flags
		}
		m.at += 1
		known += {flag}
		if taken {
			flags -= {flag}
		} else {
			flags += {flag}
		}
	}
	if known == {} {
		mistake(m, "Invalid group")
	}
	return flags
}

// GroupName, behind the <
// https://262.ecma-international.org/16.0/#sec-patterns
@(private="file")
name_read :: proc "contextless" (m: ^Maker) -> (name: Value, ok: bool) {
	b := builder(m.vm, 16)
	for is_first := true; more(m); is_first = false {
		if !is_first && accept(m, '>') {
			name = builder_done(&b) or_return
			s := string_atom(m.vm, as_string(name))
			return string_value(s), s != nil
		}
		c, units := rune_at(m.source, m.at)
		m.at += units
		if c == '\\' {
			c = name_escape(m) or_return
		}
		if !is_name_char(m.vm, c, is_first) {
			return
		}
		put_rune(&b, c)
	}
	return
}

// With or without the flag u it may be of more than four digits, or of two halves.
// https://262.ecma-international.org/16.0/#prod-RegExpIdentifierStart
@(private="file")
name_escape :: proc "contextless" (m: ^Maker) -> (c: rune, ok: bool) {
	before := m.flags
	defer m.flags = before
	m.flags += {.Unicode}
	if unit(m) != 'u' {
		return
	}
	return char_escape(m, false)
}

@(private="file")
is_name_char :: proc "contextless" (vm: ^VM, c: rune, is_first: bool) -> bool {
	switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '$', '_': return true
	case '0' ..= '9', 0x200C, 0x200D: return !is_first
	}
	if c < 0x80 {
		return false
	}
	vm.fuel -= 500
	p := unicode.property_find("ID_Start" if is_first else "ID_Continue", "", false) or_return
	return unicode.has_property(c, p)
}

@(private="file")
name_add :: proc "contextless" (m: ^Maker, group: int) {
	name, ok := name_read(m)
	if !ok {
		mistake(m, "Invalid capture group name")
		return
	}
	m.has_names = true
	if m.names == nil {
		m.names = array_new(m.vm)
	}
	if m.names == nil || !array_put(m.vm, m.names, group, name) {
		cannot(m, "Out of memory")
	}
}

// Two groups may have a name if they are in different choices, so that at most one of them can take part.
// https://262.ecma-international.org/16.0/#sec-patterns-static-semantics-early-errors
@(private="file")
name_check :: proc "contextless" (m: ^Maker, group: int) {
	if m.names == nil || group >= int(m.names.count) {
		mistake(m, "Invalid capture group name")
		return
	}
	name := m.names.items[group]
	for other in 1 ..< group {
		if m.names.items[other] == name && m.hidden[other / 32] >> uint(other % 32) & 1 == 0 {
			mistake(m, "Duplicate capture group name")
			return
		}
	}
	m.vm.fuel -= i64(group >> 2)
}

// AtomEscape, and what Annex B adds
// https://262.ecma-international.org/11.0/#sec-patterns
// https://262.ecma-international.org/11.0/#sec-regular-expressions-patterns
@(private="file")
escape_make :: proc "contextless" (m: ^Maker) -> (may_be_empty, can_repeat: bool) {
	if !more(m) {
		mistake(m, "\\ at end of pattern")
		return
	}
	c := unit(m)
	switch c {
	case 'b', 'B':
		m.at += 1
		emit(m, .Word_Edge if c == 'b' else .Word_Inside, int(has_more_words(m)))
		return true, false
	case 'd', 'D', 's', 'S', 'w', 'W':
		m.at += 1
		step_back(m)
		start := m.count + 1
		put(m, 0)
		class_add(m, u8(c))
		set_done(m, start, false)
		step_back(m)
		return false, true
	case 'p', 'P':
		if .Unicode_Sets in m.flags {
			return sets_make(m, class_escape), true
		}
		if .Unicode in m.flags {
			m.at += 1
			step_back(m)
			start := m.count + 1
			put(m, 0)
			property_add(m, c == 'P')
			set_done(m, start, false)
			step_back(m)
			return false, true
		}
	case '1' ..= '9':
		start := m.at
		group, _ := decimal_read(m)
		if int(group) < m.groups_all {
			emit(m, .Back_Before if m.backwards else .Back, back_operand(m, int(group)))
			return true, true
		}
		if .Unicode in m.flags {
			mistake(m, "Invalid escape")
			return
		}
		m.at = start
	case 'k':
		if m.has_names || .Unicode in m.flags {
			m.at += 1
			name: Value
			ok := accept(m, '<')
			if ok {
				name, ok = name_read(m)
			}
			found := false
			if ok && m.names != nil {
				for other, group in m.names.items[:m.names.count] {
					if other == name { // Of more than one all but one took no part, and match nothing.
						emit(m, .Back_Before if m.backwards else .Back, back_operand(m, group))
						found = true
					}
				}
			}
			if !found {
				mistake(m, "Invalid named reference")
			}
			return true, true
		}
	}
	r, ok := char_escape(m, false)
	if !ok {
		mistake(m, "Invalid escape")
		return
	}
	step_back(m)
	char_make(m, r)
	step_back(m)
	return false, true
}

@(private="file")
back_operand :: proc "contextless" (m: ^Maker, group: int) -> int {
	return group * 2 + int(.Ignore_Case in m.flags)
}

// Folding makes an s and a k of two characters outside of ASCII.
// https://262.ecma-international.org/16.0/#sec-runtime-semantics-wordcharacters-abstract-operation
@(private="file")
has_more_words :: proc "contextless" (m: ^Maker) -> bool {
	return m.flags & {.Ignore_Case, .Unicode} == {.Ignore_Case, .Unicode}
}

// The one character that an escape stands for. What is before it is taken already.
@(private="file")
char_escape :: proc "contextless" (m: ^Maker, in_class: bool) -> (r: rune, ok: bool) {
	unicode := .Unicode in m.flags
	c := unit(m)
	m.at += 1
	switch c {
	case 't': return '\t', true
	case 'n': return '\n', true
	case 'v': return 11, true
	case 'f': return 12, true
	case 'r': return '\r', true
	case 'b':
		if in_class {
			return 8, true
		}
	case '-':
		if in_class || !unicode {
			return '-', true
		}
	case 'c':
		if letter := unit(m) | 32; more(m) && letter >= 'a' && letter <= 'z' || in_class && !unicode && more(m) && (unit(m) >= '0' && unit(m) <= '9' || unit(m) == '_') {
			r = rune(unit(m) & 31)
			m.at += 1
			return r, true
		}
		if unicode {
			return
		}
		m.at -= 1
		return '\\', true
	case '0' ..= '7':
		if unicode {
			return 0, c == '0' && !(unit(m) >= '0' && unit(m) <= '9')
		}
		r = rune(c - '0')
		for _ in 0 ..< (2 if c < '4' else 1) {
			if !more(m) || unit(m) < '0' || unit(m) > '7' {
				break
			}
			r = r * 8 + rune(unit(m) - '0')
			m.at += 1
		}
		return r, true
	case 'x', 'u':
		start := m.at
		if c == 'u' && unicode && accept(m, '{') {
			digits := 0
			for ; more(m) && hex_of(unit(m)) < 16; digits += 1 {
				r = min(r * 16 + rune(hex_of(unit(m))), 0x110000)
				m.at += 1
			}
			return r, digits > 0 && r <= 0x10FFFF && accept(m, '}')
		}
		if r, ok = hex_take(m, 2 if c == 'x' else 4); ok {
			if unicode && r >= 0xD800 && r < 0xDC00 && unit(m) == '\\' && unit(m, 1) == 'u' {
				at := m.at
				m.at += 2
				if low, is_hex := hex_take(m, 4); is_hex && low >= 0xDC00 && low < 0xE000 {
					return 0x10000 + (r - 0xD800) << 10 + (low - 0xDC00), true
				}
				m.at = at
			}
			return r, true
		}
		m.at = start
		return rune(c), !unicode
	}
	if unicode { // only what has a meaning of its own needs an escape
		switch c {
		case '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/': return rune(c), true
		}
		return
	}
	return rune(c), true
}

@(private="file")
hex_of :: proc "contextless" (c: u16) -> int {
	return digit_of(u8(c)) if c < 0x80 else 99
}

@(private="file")
hex_take :: proc "contextless" (m: ^Maker, digits: int) -> (r: rune, ok: bool) {
	for _ in 0 ..< digits {
		if !more(m) || hex_of(unit(m)) > 15 {
			return
		}
		r = r << 4 | rune(hex_of(unit(m)))
		m.at += 1
	}
	return r, true
}

// -- Sets of characters --

// A set is some ranges at the end of the program, from `start` on, while it is made: two words each, the first character and
// the last. A class has them behind its instruction.

@(private="file")
range_add :: proc "contextless" (m: ^Maker, low, high: rune) {
	put(m, u32(low))
	put(m, u32(high))
}

// https://262.ecma-international.org/16.0/#sec-compiletocharset
@(private="file")
class_add :: proc "contextless" (m: ^Maker, letter: u8) {
	@(static, rodata) DIGITS := [?][2]rune{{'0', '9'}}
	@(static, rodata) WORDS := [?][2]rune{{'0', '9'}, {'A', 'Z'}, {'_', '_'}, {'a', 'z'}, {0x17F, 0x17F}, {0x212A, 0x212A}}
	@(static, rodata) SPACES := [?][2]rune {
		{9, 13}, {' ', ' '}, {0xA0, 0xA0}, {0x1680, 0x1680}, {0x2000, 0x200A}, {0x2028, 0x2029}, {0x202F, 0x202F},
		{0x205F, 0x205F}, {0x3000, 0x3000}, {0xFEFF, 0xFEFF},
	}
	ranges := DIGITS[:]
	switch letter | 32 {
	case 's': ranges = SPACES[:]
	case 'w':
		ranges = WORDS[:]
		if !has_more_words(m) {
			ranges = ranges[:4]
		}
	}
	start := m.count
	for r in ranges {
		range_add(m, r[0], r[1])
	}
	if letter < 'a' {
		set_not(m, start)
	}
}

// All other characters. With the flag v no two characters that are the same but for their case are treated differently.
// https://262.ecma-international.org/16.0/#sec-maybesimplecasefolding
@(private="file")
set_not :: proc "contextless" (m: ^Maker, start: int) {
	if m.flags & {.Unicode_Sets, .Ignore_Case} == {.Unicode_Sets, .Ignore_Case} {
		set_fold(m, start)
	}
	set_invert(m, start)
}

// UnicodePropertyValueExpression, behind the p. It gives back the strings, if the property has any.
// https://262.ecma-international.org/16.0/#sec-patterns
@(private="file")
property_add :: proc "contextless" (m: ^Maker, is_not: bool) -> (strings: ^Object) {
	texts: [2][64]u8
	lengths: [2]int
	which := 0
	has := accept(m, '{')
	for has && more(m) && unit(m) != '}' {
		c := unit(m)
		m.at += 1
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
			has = lengths[which] < len(texts[0])
			if has {
				texts[which][lengths[which]] = u8(c)
				lengths[which] += 1
			}
		case '=':
			has = which == 0
			which = 1
		case: has = false
		}
	}
	p: unicode.Property
	if has && accept(m, '}') {
		name, value := string(texts[0][:lengths[0]]), string(texts[1][:lengths[1]])
		p, has = unicode.property_find(name, value, which == 1)
		if !has && .Unicode_Sets in m.flags && which == 0 && !is_not {
			p, has = unicode.property_find(name, "", false, true)
			if has {
				return strings_add(m, p)
			}
		}
	} else {
		has = false
	}
	if !has {
		mistake(m, "Invalid property name")
		return
	}
	start := m.count
	unicode.property_ends(p, m, proc "contextless" (data: rawptr, end: u32) {
		put((^Maker)(data), end)
	})
	if m.why != "" {
		return
	}
	// Two at the same place are none, and then they are the first character of a range and the one behind it.
	ends := m.words[start:m.count]
	m.vm.fuel -= i64(len(ends)) + 100
	words_sort(m, ends)
	count := 0
	for end in ends {
		if count > 0 && ends[count - 1] == end {
			count -= 1
		} else {
			ends[count] = end
			count += 1
		}
	}
	for i := 1; i < count; i += 2 {
		ends[i] -= 1
	}
	m.count = start + count
	if is_not {
		set_not(m, start)
	}
	return
}

@(private="file")
words_sort :: proc "contextless" (m: ^Maker, words: []u32) {
	for i in 1 ..< len(words) {
		if words[i] < words[i - 1] {
			m.vm.fuel -= i64(len(words)) * 4
			dsa.sort(words, proc "contextless" (a, b: ^u32) -> bool { return a^ < b^ })
			return
		}
	}
}

// Sorts the ranges and joins those that touch.
@(private="file")
set_sort :: proc "contextless" (m: ^Maker, start: int) {
	ranges := ([^][2]u32)(m.words[start:])[:(m.count - start) / 2]
	is_sorted := true
	for i in 1 ..< len(ranges) {
		is_sorted &&= ranges[i][0] >= ranges[i - 1][0]
	}
	m.vm.fuel -= i64(len(ranges))
	if !is_sorted {
		m.vm.fuel -= i64(len(ranges)) * 4
		dsa.sort(ranges, proc "contextless" (a, b: ^[2]u32) -> bool { return a[0] < b[0] })
	}
	count := 0
	for r in ranges {
		if count > 0 && r[0] <= ranges[count - 1][1] + 1 {
			ranges[count - 1][1] = max(ranges[count - 1][1], r[1])
		} else {
			ranges[count] = r
			count += 1
		}
	}
	m.count = start + count * 2
}

// All characters that are not in the set
@(private="file")
set_invert :: proc "contextless" (m: ^Maker, start: int) {
	if m.why != "" {
		return
	}
	set_sort(m, start)
	ranges := ([^][2]u32)(m.words[start:])[:(m.count - start) / 2]
	count := 0
	from := u32(0)
	for r in ranges {
		if r[0] > from {
			ranges[count] = {from, r[0] - 1}
			count += 1
		}
		from = r[1] + 1
	}
	m.count = start + count * 2
	if from <= 0x10FFFF {
		range_add(m, rune(from), 0x10FFFF)
	}
}

// Whether none of these characters is in the ranges, and whether they are all in one of them
@(private="file")
ranges_meet :: proc "contextless" (ranges: [][2]u32, low, high: rune) -> (is_apart, is_inside: bool) {
	from, to := 0, len(ranges) // the first that does not end before them
	for from < to {
		middle := (from + to) / 2
		if ranges[middle][1] < u32(low) {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from == len(ranges) || ranges[from][0] > u32(high) {
		return true, false
	}
	return false, ranges[from][0] <= u32(low) && ranges[from][1] >= u32(high)
}

/*
Adds all characters that are the same as one in the set but for their case, so that nothing has to be folded when the set
is asked. With upper case instead of folding, no character counts as one of ASCII.
https://262.ecma-international.org/16.0/#sec-runtime-semantics-canonicalize-ch
*/
@(private="file")
set_fold :: proc "contextless" (m: ^Maker, start: int) {
	by_unicode := .Unicode in m.flags
	set_sort(m, start)
	if m.count == start || m.why != "" {
		return
	}
	if m.words[m.count - 1] < 0x80 { // as nearly all of them are
		for i := (m.count - start) / 2 - 1; i >= 0; i -= 1 {
			low, high := rune(m.words[start + i * 2]), rune(m.words[start + i * 2 + 1])
			if from, to := max(low, 'A'), min(high, 'Z'); from <= to {
				range_add(m, from + 32, to + 32)
			}
			if from, to := max(low, 'a'), min(high, 'z'); from <= to {
				range_add(m, from - 32, to - 32)
			}
			for pair in ([2][2]rune{{'k', 0x212A}, {'s', 0x17F}}) {
				if by_unicode && (low <= pair[0] && pair[0] <= high || low <= pair[0] - 32 && pair[0] - 32 <= high) {
					range_add(m, pair[1], pair[1])
				}
			}
		}
		set_sort(m, start)
		return
	}
	// First what they become, and then all that become one of those.
	for backwards in ([2]bool{false, true}) {
		count := (m.count - start) / 2
		w := unicode.Case_Walk{unicode = by_unicode}
		for m.why == "" {
			c, other := unicode.case_next(&w) or_break
			if !by_unicode && other < 0x80 {
				continue
			}
			m.vm.fuel -= 1
			from, to := (other if backwards else c), (c if backwards else other)
			ranges := ([^][2]u32)(m.words[start:])
			if c == w.run.first && w.run.stride < w.run.last - c { // Most runs change nothing.
				length := w.run.last - c
				is_apart, _ := ranges_meet(ranges[:count], from, from + length)
				_, is_inside := ranges_meet(ranges[:count], to, to + length)
				if is_apart || is_inside {
					w.next = w.run.last + 1
					continue
				}
			}
			if in_ranges(ranges, count, from) && !in_ranges(ranges, count, to) {
				range_add(m, to, to)
			}
		}
		if !backwards { // ASCII is in no table.
			for i in 0 ..< count {
				low, high := rune(m.words[start + i * 2]), rune(m.words[start + i * 2 + 1])
				if from, to := max(low, 'A'), min(high, 'Z'); from <= to {
					range_add(m, from + 32, to + 32)
				}
				if from, to := max(low, 'a'), min(high, 'z'); from <= to {
					range_add(m, from - 32, to - 32)
				}
			}
		}
		if m.why != "" {
			return
		}
		set_sort(m, start)
	}
}

// Writes the instruction in front of the ranges.
@(private="file")
set_done :: proc "contextless" (m: ^Maker, start: int, is_not: bool) {
	if m.why != "" {
		return
	}
	if .Ignore_Case in m.flags {
		set_fold(m, start)
	} else {
		set_sort(m, start)
	}
	if m.why == "" {
		m.words[start - 1] = encode(.Class_Not if is_not else .Class, (m.count - start) / 2)
	}
}

// CharacterClass, behind the bracket
// https://262.ecma-international.org/11.0/#sec-patterns
@(private="file")
class_make :: proc "contextless" (m: ^Maker) {
	start := m.count + 1
	put(m, 0)
	is_not := accept(m, '^')
	for {
		if !more(m) {
			mistake(m, "Unterminated character class")
			return
		}
		if accept(m, ']') {
			break
		}
		low, low_is_set := class_atom(m)
		if m.why != "" {
			return
		}
		if !(more(m) && unit(m) == '-' && unit(m, 1) != ']' && m.at + 1 < int(m.source.length)) {
			if !low_is_set {
				range_add(m, low, low)
			}
			continue
		}
		m.at += 1
		high, high_is_set := class_atom(m)
		if m.why != "" {
			return
		}
		// https://262.ecma-international.org/11.0/#sec-regular-expressions-patterns
		if low_is_set || high_is_set { // the - is one of them
			if .Unicode in m.flags {
				mistake(m, "Invalid character class")
				return
			}
			range_add(m, '-', '-')
			if !low_is_set {
				range_add(m, low, low)
			}
			if !high_is_set {
				range_add(m, high, high)
			}
			continue
		}
		if high < low {
			mistake(m, "Range out of order in character class")
			return
		}
		range_add(m, low, high)
	}
	set_done(m, start, is_not)
}

// One character, or a set that is added already
@(private="file")
class_atom :: proc "contextless" (m: ^Maker) -> (c: rune, is_set: bool) {
	if !accept(m, '\\') {
		return char_read(m), false
	}
	if !more(m) {
		mistake(m, "\\ at end of pattern")
		return
	}
	switch letter := unit(m); letter {
	case 'd', 'D', 's', 'S', 'w', 'W':
		m.at += 1
		class_add(m, u8(letter))
		return 0, true
	case 'p', 'P':
		if .Unicode in m.flags {
			m.at += 1
			property_add(m, letter == 'P')
			return 0, true
		}
	}
	ok: bool
	c, ok = char_escape(m, true)
	if !ok {
		mistake(m, "Invalid escape")
	}
	return
}

// -- Sets of characters and strings --

/*
With the flag v a class is made of others by adding, taking away and what is in both, and may have strings. Those are the
keys of an object, or nil if there cannot be any; the characters are the end of the program, as above.
https://262.ecma-international.org/16.0/#prod-ClassSetExpression
*/
@(private="file")
Set_Proc :: #type proc "contextless" (m: ^Maker) -> (strings: ^Object, is_not: bool)

// Strings come before single characters, longer ones first, and nothing at all comes last.
// https://262.ecma-international.org/16.0/#sec-compileatom
@(private="file")
sets_make :: proc "contextless" (m: ^Maker, set_read: Set_Proc) -> (may_be_empty: bool) {
	mark := m.vm.temps_count
	block := m.count
	step_back(m)
	start := m.count + 1
	put(m, 0)
	strings, is_not := set_read(m)
	set_done(m, start, is_not)
	step_back(m)
	if m.why != "" || strings == nil || strings.table.live == 0 {
		m.vm.temps_count = mark
		return
	}
	list := raw_new(m.vm, ^String, int(strings.table.live))
	if list == nil {
		cannot(m, "Out of memory")
		return
	}
	count := 0
	size := 0 // of what is put in front of the class
	for entry in strings.table.entries[:strings.table.count] {
		if entry.key != HOLE {
			list[count] = as_string(entry.key)
			size += chars_count(list[count])
			m.vm.fuel -= 1 + i64(list[count].length >> 2)
			count += 1
		}
	}
	m.vm.fuel -= i64(count) * 4 + i64(size) * 2
	dsa.sort(list[:count], proc "contextless" (a, b: ^^String) -> bool {
		long, other := chars_count(a^), chars_count(b^)
		if long != other {
			return long > other
		}
		return chars_compare(a^, b^) < 0
	})
	if chars_count(list[count - 1]) == 0 {
		may_be_empty = true
		count -= 1
		insert(m, block, encode(.Try, m.count - block))
	}
	for i in 0 ..< count {
		if i == 0 || chars_count(list[i]) != chars_count(list[i - 1]) {
			size += 4
		}
	}
	class_size := m.count - block
	for _ in 0 ..< size {
		put(m, 0)
	}
	if m.why != "" {
		return
	}
	copy(m.words[block + size:m.count], m.words[block:block + class_size])
	at := block
	for i := 0; i < count; {
		length := chars_count(list[i])
		same := i
		for same < count && chars_count(list[same]) == length {
			same += 1
		}
		words := (same - i) * length
		m.words[at] = encode(.Try, words + 3)
		m.words[at + 1] = encode(.One_Of, length * 4 + int(m.backwards) * 2 + int(.Ignore_Case in m.flags))
		m.words[at + 2] = u32(same - i)
		at += 3
		for s in list[i:same] {
			for unit := 0; unit < int(s.length); at += 1 {
				c, units := rune_at(s, unit)
				m.words[at] = u32(c)
				unit += units
			}
		}
		at += 1
		m.words[at - 1] = encode(.Jump, m.count - at)
		i = same
	}
	raw_free(m.vm, list)
	m.vm.temps_count = mark
	return
}

@(private="file")
chars_count :: proc "contextless" (s: ^String) -> (count: int) {
	for at := 0; at < int(s.length); count += 1 {
		_, units := rune_at(s, at)
		at += units
	}
	return
}

@(private="file")
chars_compare :: proc "contextless" (a, b: ^String) -> int {
	i, k := 0, 0
	for i < int(a.length) && k < int(b.length) {
		x, units := rune_at(a, i)
		y, more_units := rune_at(b, k)
		if x != y {
			return int(x) - int(y)
		}
		i += units
		k += more_units
	}
	return (int(a.length) - i) - (int(b.length) - k)
}

// One string of a set, which was in memory before its builder. A single character is one of the characters.
@(private="file")
string_add :: proc "contextless" (m: ^Maker, strings: ^Object, chars: ^Builder) -> bool {
	v, ok := builder_done(chars)
	if ok {
		s := as_string(v)
		if s.length > 0 && chars_count(s) == 1 {
			c, _ := rune_at(s, 0)
			range_add(m, c, c)
			m.vm.temps_count = chars.temp
			return true
		}
		atom := string_atom(m.vm, s)
		if ok = atom != nil; ok && table_find(&strings.table, string_value(atom)) == nil {
			ok = entry_add(m.vm, strings, string_value(atom), TRUE, PLAIN) != nil
		}
	}
	if !ok {
		cannot(m, "Out of memory")
	}
	m.vm.temps_count = chars.temp
	return ok
}

@(private="file")
strings_new :: proc "contextless" (m: ^Maker) -> ^Object {
	o := object_new(m.vm, Object, .Object, nil)
	if o == nil {
		cannot(m, "Out of memory")
	}
	return o
}

@(private="file")
strings_add :: proc "contextless" (m: ^Maker, p: unicode.Property) -> ^Object {
	Into :: struct {
		m:       ^Maker,
		strings: ^Object,
	}
	into := Into{m, strings_new(m)}
	if into.strings == nil {
		return nil
	}
	unicode.property_strings(p, &into, proc "contextless" (data: rawptr, chars: []rune) -> bool {
		into := (^Into)(data)
		vm := into.m.vm
		vm.fuel -= 4
		b := builder(vm, 32)
		for c in chars {
			put_rune(&b, canonical(c, true) if .Ignore_Case in into.m.flags else c)
		}
		return string_add(into.m, into.strings, &b) && vm.fuel > 0
	})
	return into.strings
}

// \d, \w and the like, and \p, from its letter on
@(private="file")
class_escape :: proc "contextless" (m: ^Maker) -> (strings: ^Object, is_not: bool) {
	letter := unit(m)
	m.at += 1
	if letter == 'p' || letter == 'P' {
		return property_add(m, letter == 'P'), false
	}
	class_add(m, u8(letter))
	return
}

// ClassContents, behind the bracket
// https://262.ecma-international.org/16.0/#prod-ClassUnion
@(private="file")
class_read :: proc "contextless" (m: ^Maker) -> (strings: ^Object, is_not: bool) {
	if !stack_check(m.vm) {
		cannot(m, "Regular expression too large")
		return
	}
	start := m.count
	is_not = accept(m, '^')
	for count := 0; m.why == ""; count += 1 {
		if accept(m, ']') {
			break
		}
		if !more(m) {
			mistake(m, "Unterminated character class")
			return
		}
		c, is_char, more_strings := operand_read(m)
		if m.why != "" {
			return
		}
		if is_char {
			high := c
			if unit(m) == '-' && unit(m, 1) != '-' {
				m.at += 1
				if high, is_char, _ = operand_read(m); !is_char || high < c {
					mistake(m, "Invalid range in character class")
					return
				}
				count += 1 // Nothing can be taken from it.
			}
			range_add(m, c, high)
		}
		strings = strings_join(m, strings, more_strings)
		if count == 0 && (unit(m) == '&' && unit(m, 1) == '&' || unit(m) == '-' && unit(m, 1) == '-') {
			strings = operations_read(m, start, strings, unit(m))
			break
		}
	}
	if is_not && strings != nil {
		mistake(m, "Negated character class may contain strings")
	}
	return
}

@(private="file")
strings_join :: proc "contextless" (m: ^Maker, a, b: ^Object) -> ^Object {
	if a == nil || b == nil {
		return a if b == nil else b
	}
	for i in 0 ..< b.table.count {
		key := b.table.entries[i].key
		if key != HOLE && table_find(&a.table, key) == nil && entry_add(m.vm, a, key, TRUE, PLAIN) == nil {
			cannot(m, "Out of memory")
			break
		}
	}
	m.vm.fuel -= i64(b.table.count)
	return a
}

// All && or all --, up to the bracket
// https://262.ecma-international.org/16.0/#prod-ClassIntersection
// https://262.ecma-international.org/16.0/#prod-ClassSubtraction
@(private="file")
operations_read :: proc "contextless" (m: ^Maker, start: int, first: ^Object, sign: u16) -> (strings: ^Object) {
	strings = first
	for m.why == "" && !accept(m, ']') {
		if unit(m) != sign || unit(m, 1) != sign || sign == '&' && unit(m, 2) == '&' {
			mistake(m, "Invalid set operation in character class")
			return
		}
		m.at += 2
		set_ready(m, start)
		middle := m.count
		c, is_char, others := operand_read(m)
		if is_char {
			range_add(m, c, c)
		}
		if m.why != "" {
			return
		}
		if sign == '-' {
			set_not(m, middle)
		} else {
			set_ready(m, middle)
		}
		sets_cut(m, start, middle)
		if strings == nil {
			continue
		}
		if others == nil {
			if sign == '&' {
				strings = nil
			}
			continue
		}
		for i in 0 ..< strings.table.count {
			entry := &strings.table.entries[i]
			if entry.key != HOLE && (table_find(&others.table, entry.key) != nil) != (sign == '&') {
				table_remove(&strings.table, entry)
			}
		}
		m.vm.fuel -= i64(strings.table.count)
	}
	return
}

@(private="file")
set_ready :: proc "contextless" (m: ^Maker, start: int) {
	if .Ignore_Case in m.flags {
		set_fold(m, start)
	} else {
		set_sort(m, start)
	}
}

// Leaves what is in both sets, of which the second begins where the first ends.
@(private="file")
sets_cut :: proc "contextless" (m: ^Maker, start, middle: int) {
	end := m.count
	for i, k := start, middle; i < middle && k < end && m.why == ""; {
		low, high := max(m.words[i], m.words[k]), min(m.words[i + 1], m.words[k + 1])
		if low <= high {
			range_add(m, rune(low), rune(high))
		}
		if m.words[i + 1] < m.words[k + 1] {
			i += 2
		} else {
			k += 2
		}
	}
	if m.why != "" {
		return
	}
	m.vm.fuel -= i64(m.count - start) >> 2
	copy(m.words[start:m.count], m.words[end:m.count])
	m.count = start + m.count - end
}

// ClassSetOperand. A set is added already, but one character is not, as it may begin a range.
// https://262.ecma-international.org/16.0/#prod-ClassSetOperand
@(private="file")
operand_read :: proc "contextless" (m: ^Maker) -> (c: rune, is_char: bool, strings: ^Object) {
	start := m.count
	if accept(m, '[') {
		is_not: bool
		strings, is_not = class_read(m)
		if is_not && m.why == "" {
			set_not(m, start)
		}
		return
	}
	if unit(m) == '\\' {
		switch unit(m, 1) {
		case 'd', 'D', 's', 'S', 'w', 'W', 'p', 'P':
			m.at += 1
			strings, _ = class_escape(m)
			return
		case 'q':
			m.at += 2
			strings = quoted_read(m)
			return
		}
	}
	return set_char(m), true, nil
}

// ClassStringDisjunction, behind the q
// https://262.ecma-international.org/16.0/#prod-ClassStringDisjunction
@(private="file")
quoted_read :: proc "contextless" (m: ^Maker) -> (strings: ^Object) {
	if !accept(m, '{') {
		mistake(m, "Invalid escape")
		return
	}
	made := strings_new(m)
	for m.why == "" {
		b := builder(m.vm, 32)
		count := 0
		for more(m) && unit(m) != '|' && unit(m) != '}' && m.why == "" {
			c := set_char(m)
			put_rune(&b, canonical(c, true) if .Ignore_Case in m.flags else c)
			count += 1
		}
		if count != 1 {
			strings = made
		}
		if m.why != "" || !string_add(m, made, &b) || accept(m, '}') {
			break
		}
		if !accept(m, '|') {
			mistake(m, "Invalid escape")
		}
	}
	return
}

// ClassSetCharacter
// https://262.ecma-international.org/16.0/#prod-ClassSetCharacter
@(private="file")
set_char :: proc "contextless" (m: ^Maker) -> (c: rune) {
	if accept(m, '\\') {
		switch unit(m) {
		case '&', '-', '!', '#', '%', ',', ':', ';', '<', '=', '>', '@', '`', '~':
			m.at += 1
			return rune(unit_at(m.source, m.at - 1))
		}
		ok := more(m)
		if ok {
			c, ok = char_escape(m, true)
		}
		if !ok {
			mistake(m, "Invalid escape")
		}
		return
	}
	switch first := unit(m); first {
	case '(', ')', '[', ']', '{', '}', '/', '-', '|':
		mistake(m, "Invalid character in character class")
		return
	case '&', '!', '#', '$', '%', '*', '+', ',', '.', ':', ';', '<', '=', '>', '?', '@', '^', '`', '~':
		if unit(m, 1) == first {
			mistake(m, "Invalid set operation in character class")
			return
		}
	}
	return char_read(m)
}

@(private="file")
flags_read :: proc "contextless" (flags: ^String) -> (how: Regexp_Flags, ok: bool) {
	for i in 0 ..< int(flags.length) {
		c := unit_at(flags, i)
		known := false
		for letter, flag in REGEXP_LETTERS {
			if u16(letter) == c && flag not_in how {
				how += {flag}
				known = true
			}
		}
		known or_return
	}
	return how, how & {.Unicode, .Unicode_Sets} != {.Unicode, .Unicode_Sets}
}

// The program for a pattern, or `why` there is none
@(private="file")
program_make :: proc "contextless" (vm: ^VM, source: ^String, how: Regexp_Flags) -> (m: Maker) {
	m = {vm = vm, source = source, flags = how, groups = 1}
	if is_unicode(how) {
		m.flags += {.Unicode}
	}
	groups_count(&m)
	if m.why != "" {
		return
	}
	emit(&m, .Save, 0)
	choices_make(&m)
	if more(&m) {
		mistake(&m, "Unmatched ')'")
	}
	emit(&m, .Save, 1)
	emit(&m, .Match)
	vm.fuel -= i64(10 + m.count >> 4 + int(source.length) >> 2)
	return
}

// Without flags of its own the caller gives none, or an empty string.
// https://262.ecma-international.org/16.0/#sec-regexpinitialize
@(private)
regexp_new :: proc "contextless" (vm: ^VM, source, flags: ^String, proto: ^Object) -> (r: ^Regexp, ok: bool) {
	buffer: [100]u8
	how, known := flags_read(flags)
	if !known {
		return nil, throw_error(vm, .Syntax_Error, "Invalid regular expression flags '%s'", string_text(flags, buffer[:32]))
	}
	r = object_new(vm, Regexp, .Regexp, proto)
	(r != nil) or_return
	defer if !ok {
		r = nil
	}
	r.source, r.how = string_value(source), how
	(entry_add(vm, r, vm.names[.Last_Index], int_value(0), {.Writable}) != nil) or_return
	m := program_make(vm, source, how)
	length := m.count
	if m.why == "" {
		firsts_put(&m)
	}
	if m.why != "" {
		return nil, throw_error(vm, .Syntax_Error, "Invalid regular expression: /%s/: %s", string_text(source, buffer[:]), m.why)
	}
	if m.capacity - m.count >= 64 { // Large sets need more on the way.
		words := raw_new(vm, u32, m.count)
		if words == nil {
			return nil, false
		}
		copy(words[:m.count], m.words[:m.count])
		raw_free(vm, m.words)
		m.words = words
	}
	r.program, r.length = m.words, u32(length)
	r.groups, r.registers, r.names = u32(m.groups), u32(m.registers), m.names
	return r, burn(vm, 0)
}

// What is wrong with a literal, which has to be known before anything of the script runs. What this engine cannot do is only an
// error when the literal is used, as the rest of the page can work without.
// https://262.ecma-international.org/16.0/#sec-primary-expression-regular-expression-literals-static-semantics-early-errors
@(private)
regexp_mistake :: proc "contextless" (vm: ^VM, source, flags: ^String) -> (why: string) {
	how, known := flags_read(flags)
	if !known {
		return "Invalid regular expression flags"
	}
	mark := vm.temps_count
	m := program_make(vm, source, how)
	raw_free(vm, m.words)
	vm.temps_count = mark
	return m.why if !m.is_late else ""
}

// -- What a match can begin with --

/*
Most places of a text can be ruled out by the character that is there, without the machine. So behind each program are five
words: a bit for each character of ASCII that a match can begin with, and whether it can with any other. If it may take
nothing, or if that is not easy to say, all places count.
*/
@(private="file")
FIRSTS_WORDS :: 5

@(private="file")
Firsts :: struct {
	bits:   [4]u32,
	others: bool,
}

@(private="file")
firsts_put :: proc "contextless" (m: ^Maker) {
	f, known := firsts_of(m)
	for word in f.bits {
		put(m, word if known else max(u32))
	}
	put(m, 2 if !known else u32(f.others)) // 2: all places, the end as well
}

@(private="file")
first_add :: proc "contextless" (f: ^Firsts, c: rune, folds, by_unicode: bool) {
	if !folds {
		if c < 0x80 {
			f.bits[c >> 5] |= 1 << uint(c & 31)
		} else {
			f.others = true
		}
		return
	}
	for other in rune(0) ..< 0x80 {
		if canonical(other, by_unicode) == c {
			f.bits[other >> 5] |= 1 << uint(other & 31)
		}
	}
	f.others ||= c >= 0x80 || by_unicode && (c == 'k' || c == 's') // which two characters outside of ASCII become
}

// Goes all ways through the program up to the first character of each. What only looks is taken to match.
@(private="file")
firsts_of :: proc "contextless" (m: ^Maker) -> (f: Firsts, known: bool) {
	STEPS :: 1 << 12 // our choice
	WAYS  :: 32
	by_unicode := .Unicode in m.flags
	ways: [WAYS]int
	count := 1
	steps := 0
	defer m.vm.fuel -= i64(steps)
	next: for count > 0 {
		count -= 1
		pc := ways[count]
		for {
			if steps += 1; steps > STEPS {
				return
			}
			word := m.words[pc]
			inst, operand := Inst(word & 0xFF), int(i32(word) >> 8)
			pc += 1
			other := -1 // one more way
			switch inst {
			case .Char, .Char_Fold, .Any, .All, .Class, .Class_Not:
				steps += single_add(m, &f, pc - 1, by_unicode)
				continue next
			case .Run:
				steps += single_add(m, &f, pc + 2, by_unicode)
				if m.words[pc] > 0 {
					continue next
				}
				pc += 2 + operand
			case .One_Of:
				if operand & 2 != 0 {
					return
				}
				length := operand >> 2
				for i in 0 ..< int(m.words[pc]) {
					c := rune(m.words[pc + 1 + i * length])
					if i == 0 || c != rune(m.words[pc + 1 + (i - 1) * length]) {
						first_add(&f, c, operand & 1 != 0, by_unicode)
						steps += 16 if operand & 1 != 0 else 1
					}
				}
				continue next
			case .Jump:                          pc += operand
			case .Try, .Try_There:               other = pc + operand
			case .Save, .Count_Start:
			case .Forget:                        pc += 1
			case .Count:
				if m.words[pc] == 0 {
					other = pc + 4 + int(i32(m.words[pc + 3]))
				}
				pc += 4
			case .Count_Next:                    pc += 2 // after a round that took nothing
			case .Look, .Look_Not:               pc += 1 + int(i32(m.words[pc]))
			case .Line_Start, .Line_End, .Text_Start, .Text_End, .Word_Edge, .Word_Inside:
			case .Match, .Back, .Back_Before, .Step_Back, .Look_End, .Look_Not_End:
				return
			}
			if other >= 0 {
				if count == WAYS {
					return
				}
				ways[count] = other
				count += 1
			}
		}
	}
	return f, true
}

@(private="file")
single_add :: proc "contextless" (m: ^Maker, f: ^Firsts, pc: int, by_unicode: bool) -> (steps: int) {
	word := m.words[pc]
	c := rune(word >> 8)
	#partial switch inst := Inst(word & 0xFF); inst {
	case .Char:
		first_add(f, c, false, by_unicode)
	case .Char_Fold:
		first_add(f, c, true, by_unicode)
		return 16
	case .Class, .Class_Not:
		bits: [4]u32
		others := false
		for range in ([^][2]u32)(m.words[pc + 1:])[:int(c)] {
			for at := range[0]; at < 0x80 && at <= range[1]; at += 1 {
				bits[at >> 5] |= 1 << (at & 31)
			}
			if range[1] >= 0x80 { // and so has any behind it
				others = true
				break
			}
		}
		for &b, i in bits {
			f.bits[i] |= ~b if inst == .Class_Not else b
		}
		f.others ||= others || inst == .Class_Not
		return 16
	case .Any:
		f.bits = max(u32)
		f.bits[0] &~= 1 << '\n' | 1 << '\r'
		f.others = true
	case:
		f.bits = max(u32)
		f.others = true
	}
	return
}

// Another object for the same expression, as a literal makes one each time
@(private)
regexp_copy :: proc "contextless" (vm: ^VM, from: ^Regexp) -> ^Regexp {
	r := object_new(vm, Regexp, .Regexp, vm.protos[.Regexp])
	if r == nil || entry_add(vm, r, vm.names[.Last_Index], int_value(0), {.Writable}) == nil {
		return nil
	}
	r.source, r.how, r.program, r.length = from.source, from.how, from.program, from.length
	r.groups, r.registers, r.names = from.groups, from.registers, from.names
	return r
}

// -- The machine --

// What is needed to go back, in two words of the stack of values
@(private="file")
Undo_Kind :: enum u32 {
	Choice, // goes on at `pc` with `position`
	Run, // the same, and once more with each position down to `old`
	Cell, // cell `pc` was `old`
	Look, // where one begins: nothing to go on with
}

@(private="file")
Undo :: struct {
	kind:     Undo_Kind,
	pc:       u32,
	position: i32,
	old:      i32,
}

@(private="file")
Machine :: struct {
	text:     ^String,
	length:   int,
	words:    [^]u32,
	unicode:  bool,
	cells:    [^]i32, // both ends of each group, and behind them the registers
	first_register: int,
	vm:       ^VM,
	ended:    bool, // for lack of fuel
	undo:     [^]Undo,
	count:    int, // of undo
	most:     int,
	full:     bool,
	steps:    int,
}

STEPS_MOST :: 1 << 12 // that are done before they are paid for

@(private="file")
steps_burn :: proc "contextless" (x: ^Machine) -> bool {
	steps := x.steps
	x.steps = 0
	x.ended = !burn(x.vm, steps >> 2)
	return !x.ended
}

@(private="file")
undo_push :: #force_inline proc "contextless" (x: ^Machine, u: Undo) {
	if x.count == x.most {
		x.full = true
		return
	}
	x.undo[x.count] = u
	x.count += 1
}

@(private="file")
cell_set :: #force_inline proc "contextless" (x: ^Machine, cell: int, value: int) {
	undo_push(x, {.Cell, u32(cell), 0, x.cells[cell]})
	x.cells[cell] = i32(value)
}

@(private="file")
char_at :: #force_inline proc "contextless" (x: ^Machine, at: int) -> (c: rune, units: int) {
	if !x.unicode {
		return rune(unit_at(x.text, at)), 1
	}
	return rune_at(x.text, at)
}

@(private="file")
in_ranges :: proc "contextless" (ranges: [^][2]u32, count: int, c: rune) -> bool {
	low, high := 0, count
	for low < high {
		middle := (low + high) / 2
		if u32(c) > ranges[middle][1] {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low < count && ranges[low][0] <= u32(c)
}

// How many units the instruction takes at that position, or 0 if it does not match
@(private="file")
single_match :: proc "contextless" (x: ^Machine, pc, at: int) -> int {
	if at >= x.length {
		return 0
	}
	word := x.words[pc]
	c, units := char_at(x, at)
	matches: bool
	#partial switch Inst(word & 0xFF) {
	case .Char:      matches = u32(c) == word >> 8
	case .Char_Fold: matches = u32(canonical(c, x.unicode)) == word >> 8
	case .Any:       matches = !is_line_end(c)
	case .All:       matches = true
	case .Class:     matches = in_ranges(([^][2]u32)(x.words[pc + 1:]), int(word >> 8), c)
	case .Class_Not: matches = !in_ranges(([^][2]u32)(x.words[pc + 1:]), int(word >> 8), c)
	}
	return units if matches else 0
}

@(private="file")
is_line_end :: #force_inline proc "contextless" (c: rune) -> bool {
	return c == '\n' || c == '\r' || c == 0x2028 || c == 0x2029
}

@(private="file")
is_word_at :: proc "contextless" (x: ^Machine, at: int, has_more: bool) -> bool {
	if at < 0 || at >= x.length {
		return false
	}
	switch unit_at(x.text, at) {
	case '0' ..= '9', 'A' ..= 'Z', 'a' ..= 'z', '_': return true
	case 0x17F, 0x212A: return has_more
	}
	return false
}

@(private="file")
char_before :: proc "contextless" (x: ^Machine, at: int) -> (before: int, fails: bool) {
	if at == 0 {
		return 0, true
	}
	if x.unicode && at > 1 {
		if _, units := rune_at(x.text, at - 2); units == 2 {
			return at - 2, false
		}
	}
	return at - 1, false
}

// Whether one of those strings, which are in order and equally long, is at that position, and how many units it takes
@(private="file")
one_of :: proc "contextless" (x: ^Machine, at, length, count, rows: int, folds: bool) -> (units: int, matches: bool) {
	low, high := 0, count
	for low < high {
		middle := (low + high) / 2
		row := x.words[rows + middle * length:][:length]
		order := 0
		here := at
		for wanted in row {
			if here >= x.length {
				order = -1
				break
			}
			c, n := char_at(x, here)
			if folds {
				c = canonical(c, x.unicode)
			}
			here += n
			if order = int(c) - int(wanted); order != 0 {
				break
			}
		}
		x.steps += 1 + length >> 2
		switch {
		case order == 0: return here - at, true
		case order < 0:  high = middle
		case:            low = middle + 1
		}
	}
	return
}

// Whether it matches at exactly that position. What it captured is in the cells then.
@(private="file")
match_at :: proc "contextless" (x: ^Machine, start: int) -> bool {
	pc, at := 0, start
	x.count = 0
	for {
		x.steps += 1
		if x.steps >= STEPS_MOST && !steps_burn(x) {
			return false
		}
		word := x.words[pc]
		operand := int(i32(word) >> 8)
		pc += 1
		fails := false
		switch Inst(word & 0xFF) {
		case .Match:
			return true
		case .Char, .Char_Fold, .Any, .All, .Class, .Class_Not:
			units := single_match(x, pc - 1, at)
			at += units
			pc += single_words(word) - 1
			fails = units == 0
		case .One_Of:
			length := operand >> 2
			for i := 0; operand & 2 != 0 && i < length && !fails; i += 1 {
				at, fails = char_before(x, at)
			}
			if !fails {
				units, matches := one_of(x, at, length, int(x.words[pc]), pc + 1, operand & 1 != 0)
				fails = !matches
				at += units if operand & 2 == 0 else 0
			}
			pc += 1 + length * int(x.words[pc])
			if x.steps >= STEPS_MOST && !steps_burn(x) {
				return false
			}
		case .Run:
			least, most := int(x.words[pc]), int(x.words[pc + 1])
			pc += 2
			count := 0
			lowest := at // the shortest that it may be
			for count < most {
				units := single_match(x, pc, at)
				if units == 0 {
					break
				}
				at += units
				count += 1
				if count == least {
					lowest = at
				}
				if count & 15 == 0 {
					x.steps += 8
					if x.steps >= STEPS_MOST && !steps_burn(x) {
						return false
					}
				}
			}
			fails = count < least
			pc += operand
			if !fails && at > lowest {
				undo_push(x, {.Run, u32(pc), i32(at), i32(lowest)})
			}
		case .Jump:
			pc += operand
		case .Try:
			undo_push(x, {.Choice, u32(pc + operand), i32(at), 0})
		case .Try_There:
			undo_push(x, {.Choice, u32(pc), i32(at), 0})
			pc += operand
		case .Save:
			cell_set(x, operand, at)
		case .Forget:
			for cell in operand * 2 ..< (operand + int(x.words[pc])) * 2 {
				if x.cells[cell] >= 0 {
					cell_set(x, cell, -1)
				}
			}
			pc += 1
		case .Count_Start:
			cell_set(x, register(x, operand), 0)
			cell_set(x, register(x, operand + 1), at)
		case .Count:
			least, most, lazy, by := x.words[pc], x.words[pc + 1], x.words[pc + 2] != 0, int(x.words[pc + 3])
			pc += 4
			done := u32(x.cells[register(x, operand)])
			cell_set(x, register(x, operand + 1), at)
			switch {
			case done < least:
			case done >= most:
				pc += by
				continue
			case lazy:
				undo_push(x, {.Choice, u32(pc), i32(at), 0})
				pc += by
				continue
			case:
				undo_push(x, {.Choice, u32(pc + by), i32(at), 0})
			}
		case .Count_Next:
			count := x.cells[register(x, operand)]
			// A round beyond the least that took nothing would go on forever: step 2
			// https://262.ecma-international.org/11.0/#sec-runtime-semantics-repeatmatcher-abstract-operation
			fails = u32(count) >= x.words[pc] && int(x.cells[register(x, operand + 1)]) == at
			cell_set(x, register(x, operand), int(min(count, 1 << 30)) + 1)
			pc += 2 + int(i32(x.words[pc + 1]))
		case .Text_Start:
			fails = at != 0
		case .Text_End:
			fails = at != x.length
		case .Line_Start:
			fails = at != 0 && !is_line_end(rune(unit_at(x.text, at - 1)))
		case .Line_End:
			fails = at != x.length && !is_line_end(rune(unit_at(x.text, at)))
		case .Word_Edge:
			fails = is_word_at(x, at - 1, operand != 0) == is_word_at(x, at, operand != 0)
		case .Word_Inside:
			fails = is_word_at(x, at - 1, operand != 0) != is_word_at(x, at, operand != 0)
		case .Back, .Back_Before:
			from, to := int(x.cells[operand &~ 1]), int(x.cells[operand | 1])
			if from < 0 || to < 0 {
				break
			}
			if Inst(word & 0xFF) == .Back_Before {
				fails = to - from > at
				at -= to - from
			} else {
				fails = at + to - from > x.length
			}
			for i, count := 0, 1; !fails && i < to - from; count += 1 {
				a, units := char_at(x, from + i)
				b, _ := char_at(x, at + i)
				fails = a != b && (operand & 1 == 0 || canonical(a, x.unicode) != canonical(b, x.unicode))
				i += units
				if count & 15 == 0 {
					x.steps += 4
					if x.steps >= STEPS_MOST && !steps_burn(x) {
						return false
					}
				}
			}
			if Inst(word & 0xFF) == .Back {
				at += to - from
			}
		case .Step_Back:
			at, fails = char_before(x, at)
		case .Look, .Look_Not:
			by := int(x.words[pc])
			pc += 1
			cell_set(x, register(x, operand), x.count + 1) // where the next one goes
			undo_push(x, {.Choice if Inst(word & 0xFF) == .Look_Not else .Look, u32(pc + by), i32(at), 0})
		case .Look_End:
			// It matched. Other ways to do that do not matter, but its captures can still be undone.
			first := int(x.cells[register(x, operand)])
			at = int(x.undo[first].position)
			count := first
			for u in x.undo[first:x.count] {
				if u.kind == .Cell {
					x.undo[count] = u
					count += 1
				}
			}
			x.steps += (x.count - first) >> 2
			x.count = count
		case .Look_Not_End:
			first := int(x.cells[register(x, operand)])
			for x.count > first {
				x.count -= 1
				if u := x.undo[x.count]; u.kind == .Cell {
					x.cells[u.pc] = u.old
				}
			}
			fails = true
		}
		if x.full {
			return false
		}
		if !fails {
			continue
		}
		back: for {
			if x.count == 0 {
				return false
			}
			x.count -= 1
			u := &x.undo[x.count]
			switch u.kind {
			case .Cell:
				x.cells[u.pc] = u.old
			case .Look:
			case .Choice:
				pc, at = int(u.pc), int(u.position)
				break back
			case .Run:
				pc, at = int(u.pc), int(u.position) - 1
				if x.unicode && at > int(u.old) {
					if _, units := rune_at(x.text, at - 1); units == 2 {
						at -= 1
					}
				}
				if at > int(u.old) {
					u.position = i32(at)
					x.count += 1
				}
				break back
			}
		}
	}
}

@(private="file")
register :: #force_inline proc "contextless" (x: ^Machine, index: int) -> int {
	return x.first_register + index
}

/*
Looks for the first match from `start` on, or only there if `exactly`. Both ends of each group are in `ends` then, or -1
for one that took no part. They are on the unused part of the stack, and gone as soon as anything of a script runs.
*/
@(private)
regexp_match :: proc "contextless" (vm: ^VM, r: ^Regexp, text: ^String, start: int, exactly: bool) -> (ends: [^]i32, found: bool, ok: bool) {
	cells := int(r.groups) * 2 + int(r.registers)
	from := vm.top + 1
	room := vm.stack_size - from - cells
	if room < 64 {
		return nil, false, throw_too_deep(vm)
	}
	x := Machine {
		text           = text,
		length         = int(text.length),
		words          = r.program,
		unicode        = is_unicode(r.how),
		cells          = ([^]i32)(vm.stack[from:]),
		first_register = int(r.groups) * 2,
		undo           = ([^]Undo)(vm.stack[from + (cells + 1) / 2:]),
		most           = room / 2,
		vm             = vm,
	}
	for &cell in x.cells[:cells] {
		cell = -1
	}
	start := start
	if x.unicode && start > 0 && start < x.length && unit_at(text, start) & 0xFC00 == 0xDC00 && unit_at(text, start - 1) & 0xFC00 == 0xD800 {
		start -= 1 // The input is a list of characters there, and this is in the middle of one.
	}
	// Most places can be ruled out by the first character alone.
	only := -1
	if len := int(r.length); len > 1 && Inst(r.program[1] & 0xFF) == .Char && r.program[1] >> 8 < 0x10000 {
		only = int(r.program[1] >> 8)
		if x.unicode && only & 0xFC00 == 0xDC00 {
			only = -1 // It may be the second half of a character.
		}
	}
	firsts := r.program[r.length:][:FIRSTS_WORDS]
	for at := start; at <= x.length; at += 1 {
		if only >= 0 && !exactly {
			begin := at
			for at < x.length && int(unit_at(text, at)) != only {
				at += 1
				if at & 0xFFFF == 0 {
					burn(vm, 1 << 12) or_return
				}
			}
			x.steps += (at - begin) & 0xFFFF >> 2
			if at == x.length {
				break
			}
		} else if firsts[4] < 2 && !exactly {
			begin := at
			for at < x.length {
				if c := unit_at(text, at); firsts[c >> 5] >> (c & 31) & 1 != 0 if c < 0x80 else firsts[4] != 0 {
					break
				}
				at += 1
				if at & 0xFFFF == 0 {
					burn(vm, 1 << 13) or_return
				}
			}
			x.steps += (at - begin) & 0xFFFF >> 1
			if at == x.length {
				break
			}
		}
		if match_at(&x, at) {
			burn(vm, x.steps >> 2 + 1) or_return
			last := &vm.last_match
			last.text, last.input, last.groups = text, text, r.groups
			ends := ([^][2]i32)(x.cells)
			for i in 0 ..< min(int(r.groups), 10) {
				last.ends[i] = ends[i]
			}
			last.ends[10] = ends[r.groups - 1]
			return x.cells, true, true
		}
		if x.ended {
			return
		}
		if x.full {
			return nil, false, throw_range(vm, "Regular expression needs too much memory")
		}
		if exactly {
			break
		}
		if x.unicode && at < x.length {
			_, units := rune_at(text, at)
			at += units - 1
		}
	}
	return nil, false, burn(vm, x.steps >> 2 + 1)
}

// For the program around: whether a whole text fits an expression without flags, as `pattern` has it. One that is not valid
// fits everything. https://html.spec.whatwg.org/multipage/input.html#compiled-pattern-regular-expression
vm_fits :: proc "contextless" (vm: ^VM, source, text: ^String) -> (fits, ok: bool) {
	flags := string_new(vm, "v")
	(flags != nil) or_return
	keep(vm, string_value(flags))
	if regexp_mistake(vm, source, flags) != "" {
		return true, vm.error == .None
	}
	whole := source
	for part, i in ([2]string{"^(?:", ")$"}) {
		s := string_new(vm, part)
		(s != nil) or_return
		keep(vm, string_value(s))
		whole = string_join(vm, s if i == 0 else whole, whole if i == 0 else s)
		(whole != nil) or_return
		keep(vm, string_value(whole))
	}
	r := regexp_new(vm, whole, flags, vm.protos[.Regexp]) or_return
	keep(vm, object_value(r))
	_, fits = regexp_match(vm, r, text, 0, true) or_return
	return fits, true
}
