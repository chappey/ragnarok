#+vet !unused-procedures
/*
Regular expressions: the extended ones of POSIX.1-2024, 9.4, and \w \d \s \b \< \>. All ways to match
are followed at once, so the time is at most the text times the pattern, whatever either holds.
*/
package regex

import "base:intrinsics"
import "lib:text/utf8"

INSTS_MOST  :: 1024 // our choice
RANGES_MOST :: 512 // our choice, of all sets in brackets together
GROUPS_MOST :: 10 // the whole match and \1 to \9
REPEAT_MOST :: 255 // the least that POSIX.1-2024 lets RE_DUP_MAX be

Kind :: enum u8 {
	Match,
	Character, // a
	Any,
	Set, // ranges a to b
	Other_Set, // a character in none of them
	Fork, // to a, or else to b
	Jump, // to a
	Save, // the place, as number a
	Begin,
	End,
	Word_Edge,
	Word_Begin,
	Word_End,
}

Inst :: struct {
	kind: Kind,
	a, b: u32,
}

Range :: struct {
	first, last: rune,
}

Pattern :: struct {
	insts:       [INSTS_MOST]Inst,
	ranges:      [RANGES_MOST]Range,
	count:       int,
	range_count: int,
	groups:      int, // with the whole match
	any_case:    bool, // only of ASCII letters
	first:       [256]bool, // the bytes a match can start with
	anywhere:    bool, // it can be empty, so `first` says nothing
}

// A thread of the search, at one instruction.
Thread :: struct {
	inst:   u32,
	places: Places,
}

Places :: [GROUPS_MOST * 2]i32 // where each group begins and ends; -1: nowhere

Threads :: struct {
	items: [INSTS_MOST]Thread,
	count: int,
}

// What a search needs. Its contents mean nothing between two.
Machine :: struct {
	lists:   [2]Threads,
	seen:    [INSTS_MOST]u32, // the round in which an instruction was reached last
	round:   u32,
	pending: [INSTS_MOST * 2]Pending,
}

@(private)
Pending :: struct {
	inst:  u32,
	place: i32, // of the Save to undo
	undo:  bool,
}

// Finds the leftmost match that begins at `from` or later, and of those the longest.
find :: proc "contextless" (p: ^Pattern, m: ^Machine, text: []u8, from := 0) -> (found: Places, ok: bool) {
	if from > len(text) {
		return
	}
	now, next := &m.lists[0], &m.lists[1]
	now.count = 0
	at := from
	for {
		if now.count == 0 {
			if ok {
				return
			}
			for !p.anywhere && at < len(text) && !p.first[text[at]] {
				at += 1
			}
		}
		if !ok {
			none: Places
			for &place in none {
				place = -1
			}
			if now.count == 0 {
				round_begin(m)
			}
			follow(p, m, now, 0, text, at, none)
		}
		c, bytes := character(text, at)
		round_begin(m)
		next.count = 0
		for &thread in now.items[:now.count] {
			if ok && thread.places[0] > found[0] {
				break // the rest began later still
			}
			inst := p.insts[thread.inst]
			if inst.kind == .Match {
				if !ok || at > int(found[1]) {
					found, ok = thread.places, true
					found[1] = i32(at)
				}
			} else if bytes > 0 && takes(p, inst, c) {
				follow(p, m, next, thread.inst + 1, text, at + bytes, thread.places)
			}
		}
		if bytes == 0 {
			return
		}
		at += bytes
		now, next = next, now
	}
}

// Where to look on after a match: behind it, or a character further if it was empty. That can be one
// beyond the text, where find finds nothing.
after :: proc "contextless" (text: []u8, match: Places) -> int {
	end := int(match[1])
	if match[1] > match[0] {
		return end
	}
	_, bytes := character(text, end)
	return end + max(bytes, 1)
}

@(private)
round_begin :: proc "contextless" (m: ^Machine) {
	m.round += 1
	if m.round == 0 { // it wrapped
		intrinsics.mem_zero(&m.seen, size_of(m.seen))
		m.round = 1
	}
}

// Adds a thread for every instruction that takes a character, or is the end, and can be reached from `start`.
@(private)
follow :: proc "contextless" (p: ^Pattern, m: ^Machine, list: ^Threads, start: u32, text: []u8, at: int, places: Places) {
	places := places
	m.pending[0] = {inst = start}
	for count := 1; count > 0; {
		count -= 1
		one := m.pending[count]
		if one.undo {
			places[one.inst] = one.place
			continue
		}
		if m.seen[one.inst] == m.round {
			continue
		}
		m.seen[one.inst] = m.round
		inst := p.insts[one.inst]
		go := false
		#partial switch inst.kind {
		case .Jump:
			m.pending[count] = {inst = inst.a}
			count += 1
		case .Fork: // the last one added is followed first
			m.pending[count] = {inst = inst.b}
			m.pending[count + 1] = {inst = inst.a}
			count += 2
		case .Save:
			m.pending[count] = {inst = inst.a, place = places[inst.a], undo = true}
			m.pending[count + 1] = {inst = one.inst + 1}
			count += 2
			places[inst.a] = i32(at)
		case .Begin:      go = at == 0
		case .End:        go = at == len(text)
		case .Word_Edge:  go = is_word(text, at - 1) != is_word(text, at)
		case .Word_Begin: go = !is_word(text, at - 1) && is_word(text, at)
		case .Word_End:   go = is_word(text, at - 1) && !is_word(text, at)
		case:
			list.items[list.count] = {one.inst, places}
			list.count += 1
		}
		if go {
			m.pending[count] = {inst = one.inst + 1}
			count += 1
		}
	}
}

@(private)
takes :: proc "contextless" (p: ^Pattern, inst: Inst, c: rune) -> bool {
	#partial switch inst.kind {
	case .Character: return rune(inst.a) == c || (p.any_case && other_case(rune(inst.a)) == c)
	case .Any:       return true
	case .Set:       return in_ranges(p, inst, c) || (p.any_case && in_ranges(p, inst, other_case(c)))
	case .Other_Set: return !in_ranges(p, inst, c) && !(p.any_case && in_ranges(p, inst, other_case(c)))
	}
	return false
}

@(private)
in_ranges :: proc "contextless" (p: ^Pattern, inst: Inst, c: rune) -> bool {
	for r in p.ranges[inst.a:inst.b] {
		if c >= r.first && c <= r.last {
			return true
		}
	}
	return false
}

@(private)
other_case :: proc "contextless" (c: rune) -> rune {
	switch c {
	case 'a' ..= 'z': return c - 32
	case 'A' ..= 'Z': return c + 32
	}
	return c
}

// Every character that is not ASCII counts as part of a word: most of them are letters. No word
// goes beyond the text.
@(private)
is_word :: proc "contextless" (text: []u8, at: int) -> bool {
	if at < 0 || at >= len(text) {
		return false
	}
	c := text[at]
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c >= 0x80
}

// The character at a byte of UTF-8; one that is broken counts as BROKEN, a byte long. No bytes at the end.
@(private)
character :: proc "contextless" (text: []u8, at: int) -> (c: rune, bytes: int) {
	if at >= len(text) {
		return 0, 0
	}
	if c, bytes = utf8.decode_rune(text[at:]); bytes == 0 {
		return BROKEN, 1
	}
	return
}

@(private)
BROKEN :: rune(0x110000) // beyond all characters, so only Any and Other_Set take it
