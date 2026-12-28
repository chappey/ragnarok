#+vet !unused-procedures
package diff

import "lib:strconv"

// Unified diffs: "--- old", "+++ new", and for each place "@@ -line,count +line,count @@" and its lines, with
// ' ', '-' or '+' in front. POSIX.1-2024, diff, "Diff -u or -U Output Format". What is said of a last line without
// a newline is not in there: it is what GNU diff writes.

CONTEXT :: 3 // equal lines around what differs
@(private)
HEAD_BYTES_MOST :: 80
@(private)
NO_NEWLINE :: "\\ No newline at end of file\n"

Put :: proc "contextless" (bytes: []u8)

// Writes what `compare` marked. Nothing at all if nothing differs. `heads`: behind each place comes the last line above
// it that begins with a letter, as git has it, which is often the start of the procedure that it is in.
unified_write :: proc "contextless" (a, b: ^Text, name_a, name_b: string, put: Put, heads := false) {
	named := false
	head: []u8
	head_at := 0 // the next line that could be one
	i, j := 0, 0 // the next line of each
	last := 0 // behind the lines of `a` that were written
	for {
		for i < a.count && j < b.count && !a.lines[i].changed && !b.lines[j].changed {
			i += 1
			j += 1
		}
		if i == a.count && j == b.count {
			return
		}
		if !named {
			named = true
			name_write("--- ", name_a, put)
			name_write("+++ ", name_b, put)
		}
		before := min(CONTEXT, i - last)
		end_i, end_j, after := i, j, 0
		for { // differences with little between them are one place
			for end_i < a.count && a.lines[end_i].changed {
				end_i += 1
			}
			for end_j < b.count && b.lines[end_j].changed {
				end_j += 1
			}
			equal := 0
			for equal <= 2 * CONTEXT && end_i + equal < a.count && !a.lines[end_i + equal].changed && !b.lines[end_j + equal].changed {
				equal += 1
			}
			if equal > 2 * CONTEXT || (end_i + equal == a.count && end_j + equal == b.count) {
				after = min(equal, CONTEXT)
				break
			}
			end_i += equal
			end_j += equal
		}
		i, j = i - before, j - before
		end_i, end_j = end_i + after, end_j + after

		string_put("@@ -", put)
		range_write(i, end_i - i, put)
		string_put(" +", put)
		range_write(j, end_j - j, put)
		string_put(" @@", put)
		for ; heads && head_at < i; head_at += 1 {
			switch line := line_bytes(a, head_at); line[0] {
			case 'a' ..= 'z', 'A' ..= 'Z', '_', '$': head = line
			}
		}
		if len(head) > 0 {
			end := min(len(head), HEAD_BYTES_MOST)
			for head[end - 1] <= ' ' {
				end -= 1
			}
			string_put(" ", put)
			put(head[:end])
		}
		string_put("\n", put)
		for i < end_i || j < end_j {
			switch {
			case i < end_i && a.lines[i].changed:
				line_write('-', line_bytes(a, i), put)
				i += 1
			case j < end_j && b.lines[j].changed:
				line_write('+', line_bytes(b, j), put)
				j += 1
			case:
				line_write(' ', line_bytes(a, i), put)
				i += 1
				j += 1
			}
		}
		last = i
	}
}

@(private)
string_put :: proc "contextless" (text: string, put: Put) {
	put(transmute([]u8)text)
}

// A tab ends a name that has spaces, as other programs would take those for its end.
@(private)
name_write :: proc "contextless" (mark, name: string, put: Put) {
	string_put(mark, put)
	string_put(name, put)
	for c in transmute([]u8)name {
		if c == ' ' {
			string_put("\t", put)
			break
		}
	}
	string_put("\n", put)
}

@(private)
line_write :: proc "contextless" (mark: u8, line: []u8, put: Put) {
	put({mark})
	put(line)
	if line[len(line) - 1] != '\n' {
		string_put("\n" + NO_NEWLINE, put)
	}
}

// Lines count from 1. A range without lines has the number of the one before it, and a count of 1 is left out.
@(private)
range_write :: proc "contextless" (start, count: int, put: Put) {
	number_write(start + 1 if count > 0 else start, put)
	if count != 1 {
		string_put(",", put)
		number_write(count, put)
	}
}

@(private)
number_write :: proc "contextless" (value: int, put: Put) {
	digits: [20]u8
	string_put(strconv.format_u64(&digits, u64(value)), put)
}

// -- Applying --

// The next line without its newline, which stays until the next call; `whole` if there was one. Not ok is the
// end of the text and nothing else: a reader that fails must not return.
Read :: proc "contextless" () -> (line: []u8, whole, ok: bool)

Error :: enum u8 {
	None,
	Not_A_Diff,
	Malformed,
	Cut_Off,
	Several_Files,
	Mismatch, // with the text
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None          = "",
		.Not_A_Diff    = "not a unified diff",
		.Malformed     = "the patch is malformed",
		.Cut_Off       = "the patch breaks off",
		.Several_Files = "the patch is for more than one file",
		.Mismatch      = "the text is not what the patch was made for",
	}
	return texts[error]
}

Report :: struct {
	error:          Error, // if there is one, what was written is worth nothing
	patch_line:     int, // where that was: this line of the patch,
	line:           int, // and this one of the text
	places:         int, // that were changed
	added, removed: int, // lines
}

@(private)
Apply :: struct {
	old, patch:   Read,
	put:          Put,
	using report: Report,
	written:      int, // lines
	over:         bool, // the last line written has no newline, so nothing can follow
	// Of the last line of the patch, as only the one behind it tells whether it has a newline
	kind:         u8, // 0: it is done with
	old_whole:    bool, // the line of the text that it matched
}

/*
Applies a unified diff to a text that is read once from start to end, and puts the new one. Every place has to
be exactly where the diff says and exactly as it says: nothing is searched for and nothing left out. A diff
of nothing changes nothing.
*/
unified_apply :: proc "contextless" (old, patch: Read, put: Put) -> Report {
	s := Apply{old = old, patch = patch, put = put}
	if patch_read(&s) {
		s.patch_line, s.line = 0, 0
	}
	return s.report
}

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
error_note :: proc "contextless" (s: ^Apply, error: Error) -> bool {
	if s.error == .None {
		s.error = error
	}
	return false
}

@(private)
patch_next :: proc "contextless" (s: ^Apply) -> (line: string, ok: bool) {
	bytes, whole, more := s.patch()
	if !more {
		return
	}
	s.patch_line += 1
	if !whole { // so nobody can tell whether it is all of it
		s.error = .Cut_Off
	}
	return string(bytes), whole
}

@(private)
patch_read :: proc "contextless" (s: ^Apply) -> bool {
	line, ok := patch_next(s)
	if !ok {
		return s.error == .None && rest_copy(s)
	}
	for ok && !begins(line, "--- ") { // what other programs write in front, such as "index"
		if begins(line, "@@ ") {
			return error_note(s, .Malformed)
		}
		line, ok = patch_next(s)
	}
	if !ok {
		return error_note(s, .Not_A_Diff)
	}
	line, ok = patch_next(s)
	if !ok {
		return error_note(s, .Cut_Off)
	}
	if !begins(line, "+++ ") {
		return error_note(s, .Malformed)
	}
	line, ok = patch_next(s)
	if !ok {
		return error_note(s, .Cut_Off)
	}
	for ok {
		if !begins(line, "@@ ") {
			return error_note(s, .Several_Files if begins(line, "--- ") || begins(line, "diff ") else .Malformed)
		}
		place_apply(s, line) or_return
		line, ok = patch_next(s)
		if ok && begins(line, "\\") {
			line_settle(s, newline = false) or_return
			line, ok = patch_next(s)
		} else {
			line_settle(s, newline = true) or_return
		}
	}
	return s.error == .None && rest_copy(s)
}

// What is behind the last place
@(private)
rest_copy :: proc "contextless" (s: ^Apply) -> bool {
	for {
		more := old_copy(s) or_return
		if !more {
			return true
		}
	}
}

@(private)
place_apply :: proc "contextless" (s: ^Apply, header: string) -> bool {
	rest := header[3:]
	old_start, old_left, old_good := range_read(&rest, '-')
	new_start, new_left, new_good := range_read(&rest, '+')
	if !old_good || !new_good || !begins(rest, "@@") || (old_left == 0 && new_left == 0) {
		return error_note(s, .Malformed)
	}
	if old_start < s.line { // places come in order
		return error_note(s, .Malformed)
	}
	for s.line < old_start {
		more := old_copy(s) or_return
		if !more {
			return error_note(s, .Mismatch)
		}
	}
	if new_start != s.written {
		return error_note(s, .Malformed)
	}
	s.places += 1
	for old_left > 0 || new_left > 0 {
		line, ok := patch_next(s)
		if !ok {
			return error_note(s, .Cut_Off)
		}
		if line == "" { // an empty line of both may be written like that
			line = " "
		}
		kind := line[0]
		line_settle(s, newline = kind != '\\') or_return
		if kind == '\\' {
			continue
		}
		in_old, in_new := kind == ' ' || kind == '-', kind == ' ' || kind == '+'
		if (!in_old && !in_new) || (in_old && old_left == 0) || (in_new && new_left == 0) {
			return error_note(s, .Malformed)
		}
		s.kind = kind
		if in_old {
			text, whole, more := s.old()
			if !more {
				return error_note(s, .Mismatch)
			}
			s.line += 1
			if string(text) != line[1:] {
				return error_note(s, .Mismatch)
			}
			s.old_whole = whole
			old_left -= 1
			s.removed += 1 if kind == '-' else 0
		}
		if in_new {
			line_put(s, transmute([]u8)line[1:]) or_return
			new_left -= 1
			s.added += 1 if kind == '+' else 0
		}
	}
	return true
}

// Now it is known whether the last line of the patch has a newline.
@(private)
line_settle :: proc "contextless" (s: ^Apply, newline: bool) -> bool {
	kind := s.kind
	s.kind = 0
	if kind == 0 {
		return newline || error_note(s, .Malformed)
	}
	if kind != '+' && s.old_whole != newline {
		return error_note(s, .Mismatch)
	}
	if kind != '-' {
		if newline {
			s.put({'\n'})
		} else {
			s.over = true
		}
	}
	return true
}

@(private)
line_put :: proc "contextless" (s: ^Apply, line: []u8) -> bool {
	if s.over {
		return error_note(s, .Mismatch)
	}
	s.put(line)
	s.written += 1
	return true
}

// Takes a line of the text as it is. False behind the last one.
@(private)
old_copy :: proc "contextless" (s: ^Apply) -> (more, ok: bool) {
	line, whole, found := s.old()
	if !found {
		return false, true
	}
	s.line += 1
	line_put(s, line) or_return
	if whole {
		s.put({'\n'})
	} else {
		s.over = true
	}
	return true, true
}

// Reads "-12,3 ". Returns how many lines are before the range, and how many are in it.
@(private)
range_read :: proc "contextless" (text: ^string, mark: u8) -> (before, count: int, ok: bool) {
	if text^ == "" || text[0] != mark {
		return
	}
	text^ = text[1:]
	before = number_take(text) or_return
	count = 1
	if text^ != "" && text[0] == ',' {
		text^ = text[1:]
		count = number_take(text) or_return
	}
	if text^ == "" || text[0] != ' ' || (count > 0 && before == 0) {
		return
	}
	text^ = text[1:]
	return before - 1 if count > 0 else before, count, true
}

@(private)
number_take :: proc "contextless" (text: ^string) -> (value: int, ok: bool) {
	number, digits := strconv.read_u64(text^)
	text^ = text[digits:]
	return int(number), digits > 0 && digits <= 10
}

@(private)
begins :: proc "contextless" (text, start: string) -> bool {
	return len(text) >= len(start) && text[:len(start)] == start
}
