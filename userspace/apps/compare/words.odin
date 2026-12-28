package compare

// What differs within two lines that stand opposite each other: which words, and which characters of those that are
// alike. Nothing here knows of a window.

MARKS_MOST  :: 32 // our choice, in one line
TOKENS_MOST :: 256 // our choice, in what is left of a line without its common start and end
GAP_MARKS   :: 3 // that gap_mark makes at most, on each side

Mark :: struct {
	from, to: i32, // bytes, always whole characters
	exact:    bool, // these differ. Otherwise they only stand in the same word as some that do
}

Marks :: struct {
	marks:  [2][MARKS_MOST]Mark, // in order, and none over another. Without the exact ones, both lines are the same
	counts: [2]int,
}

@(private="file")
Class :: enum u8 {
	Word,
	Blank,
	Sign, // each one by itself
}

@(private="file")
Tokens :: struct {
	starts: [TOKENS_MOST + 1]i32, // and the end of the last one
	count:  int,
}

@(private="file")
class_of :: proc "contextless" (b: u8) -> Class {
	switch b {
	case ' ', '\t': return .Blank
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', 0x80 ..= 0xFF: return .Word
	}
	return .Sign
}

// Whether two tokens meet there.
@(private="file")
is_edge :: proc "contextless" (line: []u8, at: int) -> bool {
	if at <= 0 || at >= len(line) {
		return true
	}
	class := class_of(line[at])
	return class == .Sign || class != class_of(line[at - 1])
}

// Not ok if there are too many.
@(private="file")
tokens_cut :: proc "contextless" (t: ^Tokens, line: []u8, from, to: int) -> bool {
	t.count = 0
	for at := from; at < to; {
		if t.count == TOKENS_MOST {
			return false
		}
		t.starts[t.count] = i32(at)
		t.count += 1
		at += 1
		for at < to && !is_edge(line, at) {
			at += 1
		}
	}
	t.starts[t.count] = i32(to)
	return true
}

@(private="file")
token_bytes :: proc "contextless" (t: ^Tokens, line: []u8, at: int) -> []u8 {
	return line[t.starts[at]:t.starts[at + 1]]
}

// How much it is worth that both have this one: a long word more than a sign, and a blank hardly anything.
@(private="file")
weight_of :: proc "contextless" (token: []u8) -> u16 {
	switch class_of(token[0]) {
	case .Blank: return 1
	case .Sign:  return 3
	case .Word:
	}
	return 4 + u16(min(len(token), 16))
}

@(private="file")
mark_add :: proc "contextless" (m: ^Marks, side, from, to: int, exact: bool) {
	if from >= to {
		return
	}
	m.marks[side][m.counts[side]] = Mark{i32(from), i32(to), exact}
	m.counts[side] += 1
}

// The common start and end of two parts, in whole characters.
@(private="file")
ends_trim :: proc "contextless" (old, new: []u8) -> (start, end: int) {
	least := min(len(old), len(new))
	for start < least && old[start] == new[start] {
		start += 1
	}
	for start > 0 && (is_inside(old, start) || is_inside(new, start)) {
		start -= 1
	}
	for end < least - start && old[len(old) - end - 1] == new[len(new) - end - 1] {
		end += 1
	}
	for end > 0 && is_inside(old, len(old) - end) {
		end -= 1
	}
	return
}

// Two parts that are not the same: all of them, or if they are alike, what is not common.
@(private="file")
gap_mark :: proc "contextless" (m: ^Marks, lines: [2][]u8, from, to: [2]int) {
	old, new := lines[0][from[0]:to[0]], lines[1][from[1]:to[1]]
	start, end := ends_trim(old, new)
	if 2 * (start + end) < min(len(old), len(new)) {
		start, end = 0, 0
	}
	for side in 0 ..< 2 {
		mark_add(m, side, from[side], from[side] + start, exact = false)
		mark_add(m, side, from[side] + start, to[side] - end, exact = true)
		mark_add(m, side, to[side] - end, to[side], exact = false)
	}
}

/*
Finds the words that both lines have in the same order, so that they are worth the most: the longest common
subsequence with weights, by a table (Cormen et al., Introduction to Algorithms, "Longest common subsequence").
Not ok if the lines have so little in common that all of both differs.
*/
marks_make :: proc "contextless" (m: ^Marks, old, new: []u8) -> bool {
	@(static) tokens: [2]Tokens
	@(static) worth: [TOKENS_MOST + 1][TOKENS_MOST + 1]u16 // of what is common from these tokens on
	m.counts = {}
	lines := [2][]u8{old, new}

	start, end := ends_trim(old, new)
	if start == len(old) && start == len(new) {
		return true
	}
	// Words stay whole.
	for !is_edge(old, start) || !is_edge(new, start) {
		start -= 1
	}
	for !is_edge(old, len(old) - end) || !is_edge(new, len(new) - end) {
		end -= 1
	}
	from, to := [2]int{start, start}, [2]int{len(old) - end, len(new) - end}

	common, all := 0, [2]int{} // characters that are no blanks
	for line, side in lines {
		for b, at in line {
			if b > ' ' {
				all[side] += 1
				common += 1 if side == 0 && (at < start || at >= to[0]) else 0
			}
		}
	}
	if !tokens_cut(&tokens[0], old, from[0], to[0]) || !tokens_cut(&tokens[1], new, from[1], to[1]) {
		gap_mark(m, lines, from, to)
		return common > 0
	}

	a, b := &tokens[0], &tokens[1]
	for i in 0 ..= a.count {
		worth[i][b.count] = 0
	}
	for j in 0 ..= b.count {
		worth[a.count][j] = 0
	}
	for i := a.count - 1; i >= 0; i -= 1 {
		token := token_bytes(a, old, i)
		weight := weight_of(token)
		for j := b.count - 1; j >= 0; j -= 1 {
			best := max(worth[i + 1][j], worth[i][j + 1])
			if string(token) == string(token_bytes(b, new, j)) {
				best = max(best, worth[i + 1][j + 1] + weight)
			}
			worth[i][j] = best
		}
	}
	i, j := 0, 0
	gap := from
	for i < a.count && j < b.count {
		token := token_bytes(a, old, i)
		if string(token) == string(token_bytes(b, new, j)) && worth[i][j] == worth[i + 1][j + 1] + weight_of(token) {
			at := [2]int{int(a.starts[i]), int(b.starts[j])}
			if at != gap {
				if max(m.counts[0], m.counts[1]) > MARKS_MOST - 2 * GAP_MARKS { // then all that is left is one part
					break
				}
				gap_mark(m, lines, gap, at)
			}
			common += len(token) if token[0] > ' ' else 0
			i, j = i + 1, j + 1
			gap = {int(a.starts[i]), int(b.starts[j])}
		} else if worth[i][j] == worth[i + 1][j] {
			i += 1
		} else {
			j += 1
		}
	}
	if gap != to {
		gap_mark(m, lines, gap, to)
	}
	return common > 0 && 4 * common >= min(all[0], all[1])
}
