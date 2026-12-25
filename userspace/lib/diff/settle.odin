#+vet !unused-procedures
package diff

/*
Moves what `compare` marked to where people would have put it. Lines that come or go can often be moved up or down
without a change to what the difference says, as when a procedure is added behind one with the same last lines.
They then stand beside a change of the other text if there is one in reach, or else begin at the line that is
indented least, behind an empty one if there is a choice, and not at a closing bracket.
*/
settle :: proc "contextless" (a, b: ^Text) {
	text_settle(a, b)
	text_settle(b, a)
}

@(private)
SLIDE_MOST :: 1000 // our choice: lines that one change is moved at most, each way

@(private)
text_settle :: proc "contextless" (t, other: ^Text) {
	at := 0 // where `other` has as many lines that did not change before it as `t` has before `i`
	for i := 0; i < t.count; {
		if !t.lines[i].changed {
			at = place_next(other, at)
			i += 1
			continue
		}
		start, end := i, i
		for end < t.count && t.lines[end].changed {
			end += 1
		}
		moves := 0
		for ; moves < SLIDE_MOST && start > 0 && same_line(t, start - 1, end - 1); moves += 1 {
			t.lines[start - 1].changed, t.lines[end - 1].changed = true, false
			start, end, at = start - 1, end - 1, place_before(other, at)
			for start > 0 && t.lines[start - 1].changed { // now it is one with the change above
				start -= 1
			}
		}
		best, best_score := start, slide_score(t, other, start, end, at)
		for moves = 0; moves < 2 * SLIDE_MOST && end < t.count && same_line(t, start, end); moves += 1 {
			t.lines[start].changed, t.lines[end].changed = false, true
			start, end, at = start + 1, end + 1, place_next(other, at)
			grew := false
			for end < t.count && t.lines[end].changed {
				end, grew = end + 1, true
			}
			if score := slide_score(t, other, start, end, at); score <= best_score || grew {
				best, best_score = start, score
			}
		}
		for start > best {
			t.lines[start - 1].changed, t.lines[end - 1].changed = true, false
			start, end, at = start - 1, end - 1, place_before(other, at)
		}
		i = end
	}
}

@(private)
same_line :: proc "contextless" (t: ^Text, a, b: int) -> bool {
	return t.lines[a].hash == t.lines[b].hash && string(line_bytes(t, a)) == string(line_bytes(t, b))
}

@(private)
place_next :: proc "contextless" (t: ^Text, from: int) -> int {
	at := from
	for at < t.count && t.lines[at].changed {
		at += 1
	}
	return min(at + 1, t.count)
}

@(private)
place_before :: proc "contextless" (t: ^Text, from: int) -> int {
	at := max(from - 1, 0)
	for at > 0 && t.lines[at - 1].changed {
		at -= 1
	}
	return at
}

// The less the better.
@(private)
slide_score :: proc "contextless" (t, other: ^Text, start, end, at: int) -> int {
	if at < other.count && other.lines[at].changed {
		return -1
	}
	score := 0
	for i in start ..< min(end, start + 64) { // the first line that is not empty
		if columns, ok := indent(t, i); ok {
			score = 4 * columns
			break
		}
	}
	_, has_text := indent(t, start)
	score += 0 if has_text else 2
	for c in line_bytes(t, start) {
		if c != ' ' && c != '\t' {
			score += 3 if c == '}' || c == ')' || c == ']' else 0 // the end of something that was there before
			break
		}
	}
	if start > 0 {
		_, has_text = indent(t, start - 1)
		score += 1 if has_text else 0
	}
	return score
}

@(private)
indent :: proc "contextless" (t: ^Text, number: int) -> (columns: int, ok: bool) {
	for c in line_bytes(t, number) {
		switch c {
		case ' ':  columns += 1
		case '\t': columns += 8 - columns % 8
		case '\r', '\n':
			return 0, false
		case:
			return columns, true
		}
		if columns > 256 {
			break
		}
	}
	return columns, columns > 256
}
