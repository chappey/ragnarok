package layout

/*
Which way each character of a paragraph runs: the Unicode Bidirectional Algorithm, version 17.0.
https://www.unicode.org/reports/tr9/tr9-51.html

Each one gets a level. The odd ones run from right to left, and what has a higher level is in what has a lower one. The
names of the rules are those of the report. What it says about lines is in order.odin, which also puts in the signs that
unicode-bidi stands for. This file knows nothing of boxes.
*/

// https://www.unicode.org/reports/tr9/tr9-51.html#Bidirectional_Character_Types
@(private)
Class :: enum u8 {
	L, R, AL, // strong
	EN, ES, ET, AN, CS, NSM, BN, // weak
	B, S, WS, ON, // neutral
	LRE, LRO, RLE, RLO, PDF, LRI, RLI, FSI, PDI, // signs that nobody sees
}

@(private)
Turn :: struct {
	from:  rune,
	class: Class,
}

// A character of a paragraph
@(private)
Unit :: struct {
	was:    Class,
	class:  Class, // as far as it is worked out. BN: it is as good as not there
	level:  u8,
	starts: bool, // a sequence begins with it
	before: u8, // then: the level of what stands before that
	opens:  bool, // a bracket that opens
	pair:   u16, // the opening one for a bracket, or 0
	next:   u32, // in its sequence, or 0
	mate:   u32, // what closes the bracket, or 0
}

@(private)
LEVELS_MOST :: 125 // max_depth in BD2
@(private)
BRACKETS_MOST :: 63 // in BD16

@(private = "file")
Held :: struct {
	level:   u8,
	over:    Class, // what all in it counts as, or ON
	isolate: bool,
	tail:    u32, // Isolate: the end of the sequence around it, as in Sequences
}

@(private = "file")
Sequences :: struct {
	units: []Unit,
	tail:  u32, // one more than the place of the last unit in the one that goes on, or 0
	last:  u8, // the level of the last unit
}

@(private)
class_of :: proc "contextless" (c: rune) -> Class {
	from, to := 0, len(TURNS)
	for from + 1 < to {
		middle := (from + to) / 2
		if TURNS[middle].from <= c {
			from = middle
		} else {
			to = middle
		}
	}
	return TURNS[from].class
}

@(private)
unit_of :: proc "contextless" (c: rune) -> (u: Unit) {
	u.was = class_of(c)
	if u.was != .ON || c > 0xFFFF {
		return
	}
	c := u16(c)
	c = 0x3008 if c == 0x2329 else 0x3009 if c == 0x232A else c // the same signs: https://www.unicode.org/reports/tr9/tr9-51.html#BD16
	for pair in BRACKETS {
		if c == pair[0] || c == pair[1] {
			u.pair, u.opens = pair[0], c == pair[0]
			break
		}
	}
	return
}

// What is drawn for a character in text from right to left. https://www.unicode.org/reports/tr9/tr9-51.html#L4
mirrored :: proc "contextless" (c: rune) -> rune {
	if c > 0xFFFF {
		return c
	}
	from, to := 0, len(MIRRORS)
	for from < to {
		middle := (from + to) / 2
		if rune(MIRRORS[middle][0]) < c {
			from = middle + 1
		} else {
			to = middle
		}
	}
	return rune(MIRRORS[from][1]) if from < len(MIRRORS) && rune(MIRRORS[from][0]) == c else c
}

// Whether it stands on the character before it, also in text from right to left
hangs :: proc "contextless" (c: rune) -> bool {
	return c >= 0x300 && class_of(c) == .NSM
}

// The first strong character that is not in an isolate, or ON. If it looks inside of one, only up to its end. (P2)
@(private = "file")
strong_first :: proc "contextless" (units: []Unit, inside: bool) -> Class {
	depth := 0
	for u in units {
		#partial switch u.was {
		case .L, .R, .AL:
			if depth == 0 {
				return u.was
			}
		case .LRI, .RLI, .FSI: depth += 1
		case .PDI:
			if depth == 0 && inside {
				return .ON
			}
			depth = max(depth - 1, 0)
		}
	}
	return .ON
}

// Finds the level of each unit and that of the paragraph, which is `base`, or -1 if its text says that.
@(private)
bidi_resolve :: proc "contextless" (units: []Unit, base: int) -> u8 {
	level := u8(max(base, 0))
	if base < 0 { // P3
		first := strong_first(units, false)
		level = 1 if first == .R || first == .AL else 0
	}
	levels_explicit(units, level)
	for &u, i in units {
		if u.starts {
			sequence_resolve(units, u32(i), level)
		}
	}
	last := level
	for &u in units { // https://www.unicode.org/reports/tr9/tr9-51.html#Retaining_Explicit_Formatting_Characters
		if u.class == .BN {
			u.level = last
		}
		last = u.level
	}
	return level
}

// X1 to X8, and the sequences of X10: each is a list, so that what is in an isolate is passed over.
@(private = "file")
levels_explicit :: proc "contextless" (units: []Unit, base: u8) {
	stack: [LEVELS_MOST + 2]Held
	stack[0] = {level = base, over = .ON}
	top := 0
	lost_isolates, lost_embeddings, isolates := 0, 0, 0 // the first two: for which there was no level
	all := Sequences{units = units, last = base}
	add :: proc "contextless" (all: ^Sequences, i: int, held: ^Held, neutral := false) {
		u := &all.units[i]
		u.level = held.level
		u.class = held.over if held.over != .ON else .ON if neutral else u.was
		if all.tail != 0 && all.units[all.tail - 1].level == u.level {
			all.units[all.tail - 1].next = u32(i)
		} else {
			u.starts, u.before = true, all.last
		}
		all.tail, all.last = u32(i) + 1, u.level
	}
	level_after :: proc "contextless" (level: u8, right: bool) -> u8 {
		return (level + 1) | 1 if right else (level + 2) &~ 1
	}
	for &u, i in units {
		u.next, u.mate, u.starts = 0, 0, false
		u.class = .BN
		#partial switch u.was {
		case .BN:
		case .LRE, .RLE, .LRO, .RLO: // X2 to X5
			level := level_after(stack[top].level, u.was == .RLE || u.was == .RLO)
			if level <= LEVELS_MOST && lost_isolates == 0 && lost_embeddings == 0 {
				top += 1
				stack[top] = {level = level, over = .R if u.was == .RLO else .L if u.was == .LRO else .ON}
			} else if lost_isolates == 0 {
				lost_embeddings += 1
			}
		case .PDF: // X7
			if lost_isolates > 0 {
			} else if lost_embeddings > 0 {
				lost_embeddings -= 1
			} else if top > 0 && !stack[top].isolate {
				top -= 1
			}
		case .LRI, .RLI, .FSI: // X5a to X5c
			add(&all, i, &stack[top], true)
			if lost_isolates > 0 || lost_embeddings > 0 {
				lost_isolates += 1
				continue
			}
			right := u.was == .RLI
			if u.was == .FSI {
				first := strong_first(units[i + 1:], true)
				right = first == .R || first == .AL
			}
			level := level_after(stack[top].level, right)
			if level > LEVELS_MOST {
				lost_isolates += 1
				continue
			}
			isolates += 1
			top += 1
			stack[top] = {level = level, over = .ON, isolate = true, tail = all.tail}
			all.tail = 0
		case .PDI: // X6a
			if lost_isolates > 0 {
				lost_isolates -= 1
			} else if isolates > 0 {
				lost_embeddings = 0
				for !stack[top].isolate {
					top -= 1
				}
				all.tail = stack[top].tail
				top -= 1
				isolates -= 1
			}
			add(&all, i, &stack[top], true)
		case .B: u.class, u.level = .B, base // X8
		case: add(&all, i, &stack[top])
		}
	}
}

// What a class is for the neutrals beside it: numbers count as text from right to left. (N0, N1)
@(private = "file")
strong_of :: #force_inline proc "contextless" (class: Class) -> Class {
	#partial switch class {
	case .L: return .L
	case .R, .EN, .AN: return .R
	}
	return .ON
}

@(private = "file")
is_number :: #force_inline proc "contextless" (class: Class) -> bool {
	return class == .EN || class == .AN
}

// W1 to W7, N0 to N2, and I1 and I2, for the sequence from `first` on
@(private = "file")
sequence_resolve :: proc "contextless" (units: []Unit, first: u32, base: u8) {
	side :: proc "contextless" (level: u8) -> Class {
		return .R if level & 1 == 1 else .L
	}
	level := units[first].level
	own := side(level)
	start := side(max(level, units[first].before)) // sos
	last, strong := start, start
	end := first
	for i := first;; i = units[i].next { // W1 to W3
		u := &units[i]
		u.class = last if u.class == .NSM else u.class
		last = u.class
		#partial switch u.class {
		case .L, .R: strong = u.class
		case .AL: strong, u.class = .AL, .R
		case .EN: u.class = .AN if strong == .AL else .EN
		}
		end = i
		if u.next == 0 {
			break
		}
	}
	after := base
	#partial switch units[end].was {
	case .LRI, .RLI, .FSI: // nothing closes it
	case:
		for u in units[end + 1:] {
			if u.class != .BN {
				after = u.level
				break
			}
		}
	}
	stop := side(max(level, after)) // eos
	last = .ON
	for i := first;; i = units[i].next { // W4
		u := &units[i]
		if (u.class == .CS || u.class == .ES) && u.next != 0 && is_number(last) && units[u.next].class == last && (u.class == .CS || last == .EN) {
			u.class = last
		}
		last = u.class
		if u.next == 0 {
			break
		}
	}
	strong = start
	is_behind := false // a European number
	i := first
	for { // W5 to W7
		u := &units[i]
		next := u.next
		was_behind := is_behind
		is_behind = false
		#partial switch u.class {
		case .L, .R: strong = u.class
		case .ES, .CS: u.class = .ON
		case .EN:
			is_behind = true
			u.class = .L if strong == .L else .EN
		case .ET:
			to := i // what follows all of them
			is_open := true
			for units[to].class == .ET {
				if units[to].next == 0 {
					is_open = false
					break
				}
				to = units[to].next
			}
			is_behind = was_behind || is_open && units[to].class == .EN
			class := Class.ON if !is_behind else .L if strong == .L else .EN
			for at := i;; at = units[at].next {
				if units[at].class != .ET {
					break
				}
				units[at].class = class
				next = units[at].next
				if next == 0 {
					break
				}
			}
		}
		if next == 0 {
			break
		}
		i = next
	}
	brackets_resolve(units, first, own, start)
	last = start
	i = first
	for { // N1, N2
		next := units[i].next
		if strong_of(units[i].class) != .ON {
			last = strong_of(units[i].class)
		} else {
			to := next
			for to != 0 && strong_of(units[to].class) == .ON {
				to = units[to].next
			}
			behind := strong_of(units[to].class) if to != 0 else stop
			class := last if last == behind else own
			for at := i; at != to || at == i; at = units[at].next {
				units[at].class = class
				if units[at].next == 0 {
					break
				}
			}
			next = to
		}
		if next == 0 {
			break
		}
		i = next
	}
	for at := first;; at = units[at].next { // I1, I2
		u := &units[at]
		if level & 1 == 0 {
			u.level += 1 if u.class == .R else 2 if is_number(u.class) else 0
		} else {
			u.level += 1 if u.class != .R else 0
		}
		if u.next == 0 {
			break
		}
	}
}

// N0: both brackets of a pair run the same way. `own` is that of the sequence.
@(private = "file")
brackets_resolve :: proc "contextless" (units: []Unit, first: u32, own, start: Class) {
	open: [BRACKETS_MOST]u32
	count := 0
	has_some := false
	pairs: for i := first;; i = units[i].next { // BD16
		if u := &units[i]; u.pair != 0 && u.class == .ON {
			if u.opens {
				if count == len(open) {
					break
				}
				open[count] = i
				count += 1
			} else {
				for at := count - 1; at >= 0; at -= 1 {
					if units[open[at]].pair == u.pair {
						units[open[at]].mate = i
						count, has_some = at, true
						break
					}
				}
			}
		}
		if units[i].next == 0 {
			break
		}
	}
	if !has_some {
		return
	}
	give :: proc "contextless" (units: []Unit, at: u32, class: Class) {
		units[at].class = class
		for i := units[at].next; i != 0 && units[i].was == .NSM; i = units[i].next {
			units[i].class = class
		}
	}
	last := start
	for i := first;; i = units[i].next {
		u := &units[i]
		if u.mate != 0 {
			has_own, has_other := false, false
			for at := u.next; at != u.mate && !has_own; at = units[at].next {
				strong := strong_of(units[at].class)
				has_own |= strong == own
				has_other |= strong != own && strong != .ON
			}
			if has_own || has_other {
				class := own if has_own || last == own else last
				give(units, i, class)
				give(units, u.mate, class)
			}
		}
		if strong := strong_of(u.class); strong != .ON {
			last = strong
		}
		if u.next == 0 {
			break
		}
	}
}
