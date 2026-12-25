package tests

import "core:strings"
import "core:testing"
import "lib:pattern"

/*
What a pattern matches, worked out a second time the slow way: patterns are made at random as trees, and for each part of
the tree and each place in the text, `ends` says all the places where it can end. The match has to begin at the first
place where there is any, and to go to the last of them. POSIX.1-2024, 9.1
*/

@(private = "file")
Node :: struct {
	kind:        enum {Character, Any, Set, Begin, End, Word_Edge, Word_Begin, Word_End, Row, Either, Repeat, Group},
	c:           rune, // of Character, and the first of a Set
	last:        rune, // of a Set
	other:       bool, // a Set of all but these
	parts:       []^Node,
	least, most: int, // -1: without an end
	number:      int, // of a Group
}

@(private = "file")
Ends :: bit_set[0 ..< 64; u64]

@(private = "file")
node_roll :: proc(d: ^Dice, depth: int) -> ^Node {
	n := new(Node, context.temp_allocator)
	letters := [?]rune{'a', 'b', 'B', ' ', 'é'}
	n.c = letters[roll(d, len(letters))]
	switch what := roll(d, 20 if depth < 4 else 9); what {
	case 0 ..= 4: n.kind = .Character
	case 5:       n.kind = .Any
	case 6, 7:
		n.kind, n.other, n.last = .Set, roll(d, 3) == 0, n.c + rune(roll(d, 3))
	case 8:
		n.kind = .Begin + type_of(n.kind)(roll(d, 5))
	case 9 ..= 12, 13, 14:
		n.kind = .Row if what < 13 else .Either
		n.parts = make([]^Node, roll(d, 4) if what < 13 else 2 + roll(d, 2), context.temp_allocator)
		for &part in n.parts {
			part = node_roll(d, depth + 1)
		}
	case 15 ..= 17:
		n.kind = .Repeat
		n.least, n.most = roll(d, 3), -1
		if roll(d, 2) == 0 {
			n.most = n.least + roll(d, 3)
		}
		n.parts = make([]^Node, 1, context.temp_allocator)
		n.parts[0] = node_roll(d, depth + 1)
	case:
		n.kind = .Group
		n.parts = make([]^Node, 1, context.temp_allocator)
		n.parts[0] = node_roll(d, depth + 1)
	}
	return n
}

// As text. What stands in for one thing gets a group around it, and groups are counted as they open.
@(private = "file")
node_write :: proc(b: ^strings.Builder, n: ^Node, groups: ^[dynamic]^Node, alone := false) {
	if alone && (n.kind == .Row || n.kind == .Either || n.kind == .Repeat) {
		append(groups, n)
		strings.write_byte(b, '(')
		node_write(b, n, groups)
		strings.write_byte(b, ')')
		return
	}
	switch n.kind {
	case .Character: strings.write_rune(b, n.c)
	case .Any:       strings.write_byte(b, '.')
	case .Set:
		strings.write_string(b, "[^" if n.other else "[")
		strings.write_rune(b, n.c)
		strings.write_byte(b, '-')
		strings.write_rune(b, n.last)
		strings.write_byte(b, ']')
	case .Begin:      strings.write_byte(b, '^')
	case .End:        strings.write_byte(b, '$')
	case .Word_Edge:  strings.write_string(b, `\b`)
	case .Word_Begin: strings.write_string(b, `\<`)
	case .Word_End:   strings.write_string(b, `\>`)
	case .Row:
		for part in n.parts {
			if part.kind == .Either {
				node_write(b, part, groups, true)
			} else {
				node_write(b, part, groups)
			}
		}
	case .Either:
		for part, i in n.parts {
			strings.write_string(b, "|" if i > 0 else "")
			node_write(b, part, groups)
		}
	case .Repeat:
		node_write(b, n.parts[0], groups, true)
		switch {
		case n.least == 0 && n.most < 0:  strings.write_byte(b, '*')
		case n.least == 1 && n.most < 0:  strings.write_byte(b, '+')
		case n.least == 0 && n.most == 1: strings.write_byte(b, '?')
		case:
			strings.write_byte(b, '{')
			strings.write_int(b, n.least)
			if n.most != n.least {
				strings.write_byte(b, ',')
				if n.most >= 0 {
					strings.write_int(b, n.most)
				}
			}
			strings.write_byte(b, '}')
		}
	case .Group:
		append(groups, n.parts[0])
		strings.write_byte(b, '(')
		node_write(b, n.parts[0], groups)
		strings.write_byte(b, ')')
	}
}

@(private = "file")
is_word :: proc(text: string, at: int) -> bool {
	if at < 0 || at >= len(text) {
		return false
	}
	switch text[at] {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', 0x80 ..= 0xFF: return true
	}
	return false
}

@(private = "file")
ends :: proc(n: ^Node, text: string, at: int, any_case: bool) -> Ends {
	lower :: proc(c: rune) -> rune {
		return c + 32 if c >= 'A' && c <= 'Z' else c
	}
	from_all :: proc(n: ^Node, text: string, starts: Ends, any_case: bool) -> (all: Ends) {
		for at in starts {
			all += ends(n, text, at, any_case)
		}
		return
	}
	good: bool
	switch n.kind {
	case .Character, .Any, .Set:
		if at == len(text) {
			return {}
		}
		c, size := rune(text[at]), 1
		if c >= 0x80 {
			c, size = 'é', 2 // the only one here
		}
		switch n.kind {
		case .Character: good = c == n.c || (any_case && lower(c) == lower(n.c))
		case .Any:       good = true
		case .Set, .Begin, .End, .Word_Edge, .Word_Begin, .Word_End, .Row, .Either, .Repeat, .Group:
			for x in n.c ..= n.last {
				good ||= c == x || (any_case && lower(c) == lower(x))
			}
			good = good != n.other
		}
		return {at + size} if good else {}
	case .Begin:      good = at == 0
	case .End:        good = at == len(text)
	case .Word_Edge:  good = is_word(text, at - 1) != is_word(text, at)
	case .Word_Begin: good = !is_word(text, at - 1) && is_word(text, at)
	case .Word_End:   good = is_word(text, at - 1) && !is_word(text, at)
	case .Row:
		all := Ends{at}
		for part in n.parts {
			all = from_all(part, text, all, any_case)
		}
		return all
	case .Either:
		all: Ends
		for part in n.parts {
			all += ends(part, text, at, any_case)
		}
		return all
	case .Repeat:
		now := Ends{at}
		for _ in 0 ..< n.least {
			now = from_all(n.parts[0], text, now, any_case)
		}
		all := now
		for i := n.least; n.most < 0 || i < n.most; i += 1 {
			now = from_all(n.parts[0], text, now, any_case)
			if now <= all && n.most < 0 {
				break
			}
			all += now
		}
		return all
	case .Group: return ends(n.parts[0], text, at, any_case)
	}
	return {at} if good else {}
}

@(test)
pattern_finds_leftmost_longest :: proc(t: ^testing.T) {
	dice: Dice
	p := new(pattern.Pattern, context.temp_allocator)
	m := new(pattern.Machine, context.temp_allocator)
	found_count := 0
	for _ in 0 ..< 6000 {
		tree := node_roll(&dice, 0)
		groups := make([dynamic]^Node, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		node_write(&b, tree, &groups)
		source, any_case := strings.to_string(b), roll(&dice, 3) == 0
		if error := pattern.compile(p, source, any_case); error != .None {
			testing.expectf(t, error == .Too_Long, "%s: %s", source, pattern.error_text(error))
			continue
		}
		for _ in 0 ..< 4 {
			line := strings.builder_make(context.temp_allocator)
			letters := [?]rune{'a', 'a', 'b', 'B', 'c', ' ', 'é', '\n'}
			for _ in 0 ..< roll(&dice, 12) {
				strings.write_rune(&line, letters[roll(&dice, len(letters))])
			}
			text := strings.to_string(line)
			// All matches of the text, one behind the other
			for from := 0; from <= len(text); {
				first, last := -1, -1
				for at := from; at <= len(text) && first < 0; at += 1 {
					if at < len(text) && text[at] & 0xC0 == 0x80 {
						continue
					}
					for end in ends(tree, text, at, any_case) {
						first, last = at, end
					}
				}
				found, ok := pattern.find(p, m, transmute([]u8)text, from)
				if !testing.expectf(t, ok == (first >= 0) && (!ok || (int(found[0]) == first && int(found[1]) == last)), "%s in %q from %d: %v, %d to %d, and not %d to %d", source, text, from, ok, found[0], found[1], first, last) || !ok {
					break
				}
				found_count += 1
				// What a group has is something that its part of the pattern can match.
				for group, i in groups[:min(len(groups), pattern.GROUPS_MOST - 1)] {
					a, z := int(found[2 * i + 2]), int(found[2 * i + 3])
					if a >= 0 || z >= 0 {
						testing.expectf(t, a >= first && z >= a && z <= last && z in ends(group, text, a, any_case), "%s in %q: group %d is %d to %d", source, text, i + 1, a, z)
					}
				}
				from = pattern.after(transmute([]u8)text, found)
			}
		}
	}
	testing.expectf(t, found_count > 5000, "only %d matches", found_count) // or else this shows little
}

// Each character of the text is looked at once, or once more at the start of a search, whatever the pattern. Programs
// that try one way after another need years for these.
@(test)
pattern_never_goes_back :: proc(t: ^testing.T) {
	p := new(pattern.Pattern, context.temp_allocator)
	m := new(pattern.Machine, context.temp_allocator)
	text := strings.repeat("a", 5000, context.temp_allocator)
	for source in ([]string{"(a*)*b", "(a|a)*b", "(a+a+)+b", "((a*)*)*b", "(a?){50}a{50}b", "(.*)(.*)(.*)(.*)b", "(a|aa)+$b"}) {
		testing.expect_value(t, pattern.compile(p, source), pattern.Error.None)
		m.round = 0
		_, ok := pattern.find(p, m, transmute([]u8)text)
		testing.expect(t, !ok)
		testing.expectf(t, int(m.round) <= 2 * (len(text) + 1), "%s takes %d rounds", source, m.round)
	}
}

@(test)
pattern_says_what_is_wrong :: proc(t: ^testing.T) {
	p := new(pattern.Pattern, context.temp_allocator)
	m := new(pattern.Machine, context.temp_allocator)
	deep :: proc(depth: int) -> string {
		return strings.concatenate({strings.repeat("(", depth, context.temp_allocator), "a", strings.repeat(")", depth, context.temp_allocator)}, context.temp_allocator)
	}
	for c in ([]struct {source: string, error: pattern.Error} {
			{"", .None},
			{"a{,2}", .None}, // only characters
			{"a{", .None},
			{"[]a]", .None},
			{"[^]a]", .None},
			{"[[:alpha:]_-]", .None},
			{"a)", .Paren_Unopened},
			{"(a", .Paren_Unclosed},
			{"[a", .Bracket_Unclosed},
			{"[]", .Bracket_Unclosed},
			{"*a", .Nothing_Repeated},
			{"(+)", .Nothing_Repeated},
			{"a|?", .Nothing_Repeated},
			{"a*?", .Shortest_Match},
			{"a{3,2}", .Wrong_Count},
			{"a{256}", .Wrong_Count},
			{"a{99999999999999999999999}", .Wrong_Count},
			{`\q`, .Unknown_Escape},
			{`\`, .Unknown_Escape},
			{"[[:word:]]", .Unknown_Class},
			{"[b-a]", .Wrong_Range},
			{"a\xFF", .Not_UTF8},
			{"((a{255}){255}){255}", .Too_Long},
			{deep(32), .None},
			{deep(33), .Too_Deep},
			{strings.repeat("[a-z]", 513, context.temp_allocator), .Too_Many_Ranges},
			{strings.repeat("a|", 33, context.temp_allocator), .Too_Deep},
		}) {
		error := pattern.compile(p, c.source)
		testing.expectf(t, error == c.error, "%s: %v and not %v", c.source, error, c.error)
	}

	// Any signs in a row: a pattern or an error, and never a break.
	dice: Dice
	signs := `()[]{}|*+?\^$.-,:=029ab<b `
	for _ in 0 ..< 20_000 {
		source := make([]u8, roll(&dice, 16), context.temp_allocator)
		for &b in source {
			b = signs[roll(&dice, len(signs))] if roll(&dice, 40) > 0 else u8(roll(&dice, 256))
		}
		if pattern.compile(p, string(source), roll(&dice, 2) == 0) == .None {
			pattern.find(p, m, roll_bytes(&dice, 20))
			pattern.find(p, m, source)
		}
		// Without special characters it finds itself, if it is text.
		if pattern.compile(p, string(source), plain = true) == .None {
			found, ok := pattern.find(p, m, source)
			testing.expectf(t, ok && found[0] == 0 && int(found[1]) == len(source), "%q does not find itself", string(source))
		}
	}
}
