#+vet !unused-procedures
/*
Compares two texts line by line, writes the difference as a unified diff, and applies such a diff. The
caller has all the memory and says how much work a comparison may be. Services 26
*/
package diff

Line :: struct {
	start:   u32, // in the text
	hash:    u32,
	changed: b32, // it is in this text only
}

// A line ends behind its newline. The last one may have none, which makes it another line than one with it.
Text :: struct {
	bytes: []u8,
	lines: []Line,
	count: int, // of lines
}

// Finds the lines. Not ok if there are more than fit into `lines`.
text_split :: proc "contextless" (bytes: []u8, lines: []Line) -> (text: Text, ok: bool) {
	text = {bytes = bytes, lines = lines}
	hash := HASH_FIRST
	start := 0
	for c, i in bytes {
		hash = (hash ~ u32(c)) * 0x01000193 // FNV-1a
		if c == '\n' || i == len(bytes) - 1 {
			if text.count == len(lines) {
				return text, false
			}
			lines[text.count] = {start = u32(start), hash = hash}
			text.count += 1
			hash, start = HASH_FIRST, i + 1
		}
	}
	return text, true
}

@(private)
HASH_FIRST :: u32(0x811C9DC5)

// A line with its newline
@(private)
line_bytes :: proc "contextless" (t: ^Text, number: int) -> []u8 {
	end := int(t.lines[number + 1].start) if number + 1 < t.count else len(t.bytes)
	return t.bytes[t.lines[number].start:end]
}

// -- Comparing --

// How many numbers `compare` needs to work with.
work_count :: proc "contextless" (a, b: ^Text) -> int {
	return 2 * (a.count + b.count + 3)
}

@(private)
Compare :: struct {
	a, b:              ^Text,
	// For each diagonal, how far down `a` the furthest path on it has come: from the start, and from the end
	forward, backward: []i32,
	steps:             int, // that are left
}

// Some lines of `a` and some of `b`, up to but without the ends
@(private)
Box :: struct {
	a, a_end, b, b_end: int,
}

@(private)
NOWHERE :: i32(-1)

/*
Marks the lines that have to go from `a` and to come from `b`. They are as few as can be: Myers, An O(ND)
Difference Algorithm and Its Variations (1986), 4b. That takes time by the number of differences squared, so
once `steps` are used up, whatever is still open counts as changed. That is a correct difference too, and
only longer.
*/
compare :: proc "contextless" (a, b: ^Text, work: []i32, steps: int) {
	half := len(work) / 2
	c := Compare{a, b, work[:half], work[half:], steps}
	box_compare(&c, {0, a.count, 0, b.count})
}

// Goes into itself for half of the differences each time, so not deep.
@(private)
box_compare :: proc "contextless" (c: ^Compare, whole: Box) {
	box := whole
	for {
		for box.a < box.a_end && box.b < box.b_end && line_same(c, box.a, box.b) {
			box.a += 1
			box.b += 1
		}
		for box.a < box.a_end && box.b < box.b_end && line_same(c, box.a_end - 1, box.b_end - 1) {
			box.a_end -= 1
			box.b_end -= 1
		}
		if box.a == box.a_end || box.b == box.b_end {
			break
		}
		before, after := box_split(c, box) or_break
		box_compare(c, before)
		box = after
	}
	for &line in c.a.lines[box.a:box.a_end] {
		line.changed = true
	}
	for &line in c.b.lines[box.b:box.b_end] {
		line.changed = true
	}
}

@(private)
line_same :: #force_inline proc "contextless" (c: ^Compare, a, b: int) -> bool {
	return c.a.lines[a].hash == c.b.lines[b].hash && string(line_bytes(c.a, a)) == string(line_bytes(c.b, b))
}

// Finds a run of equal lines in the middle of a shortest path from corner to corner, and returns what is
// before and behind it. Not ok if there are no steps left. Both begin and end with different lines, so each
// part has some of the differences. Myers, 4b
@(private)
box_split :: proc "contextless" (c: ^Compare, box: Box) -> (before, after: Box, ok: bool) {
	n, m := box.a_end - box.a, box.b_end - box.b
	delta := n - m // the diagonal of the far corner. On diagonal k, x - y is k
	c.forward[m + 1], c.backward[m + 1] = 0, 0
	for d := 0; ; d += 1 {
		for side in 0 ..< 2 {
			mine, others := c.forward, c.backward
			if side == 1 {
				mine, others = others, mine
			}
			// Nothing was further out yet.
			if d <= m {
				mine[m + 1 - d - 1] = NOWHERE
			}
			if d <= n {
				mine[m + 1 + d + 1] = NOWHERE
			}
			first := -d if d <= m else -m + (d - m) % 2 // of those within the box
			for k := first; k <= min(d, n); k += 2 {
				c.steps -= 1
				x := 0
				if d > 0 {
					from_left, from_above := mine[m + 1 + k - 1], mine[m + 1 + k + 1]
					x = int(from_left) + 1 if from_left >= 0 && int(from_left) < n else int(NOWHERE)
					if from_above >= 0 && int(from_above) - k <= m {
						x = max(x, int(from_above))
					}
				}
				if x < 0 {
					mine[m + 1 + k] = NOWHERE
					continue
				}
				start := x
				for x < n && x - k < m && (line_same(c, box.a + x, box.b + x - k) if side == 0 else line_same(c, box.a_end - 1 - x, box.b_end - 1 - x + k)) {
					x += 1
					c.steps -= 1
				}
				mine[m + 1 + k] = i32(x)
				// The other side has gone d steps already if it is its turn that comes first, or else one less.
				reach := d - 1 if side == 0 else d
				if (delta % 2 == 0) == (side == 0) || abs(delta - k) > reach {
					continue
				}
				if other := others[m + 1 + delta - k]; other < 0 || x + int(other) < n {
					continue
				}
				if side == 0 {
					return {box.a, box.a + start, box.b, box.b + start - k}, {box.a + x, box.a_end, box.b + x - k, box.b_end}, true
				}
				return {box.a, box.a_end - x, box.b, box.b_end - x + k}, {box.a_end - start, box.a_end, box.b_end - start + k, box.b_end}, true
			}
			if c.steps < 0 {
				return
			}
		}
	}
}
