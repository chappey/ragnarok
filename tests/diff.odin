package tests

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:diff"

@(private = "file")
g_out: [dynamic]u8
@(private = "file")
g_context: runtime.Context
@(private = "file")
g_left: [2]string // of the text and of the patch, for unified_apply

@(private = "file")
out_put :: proc "contextless" (bytes: []u8) {
	context = g_context
	append(&g_out, ..bytes)
}

@(private = "file")
line_next :: proc "contextless" (rest: ^string) -> (line: []u8, whole, ok: bool) {
	if rest^ == "" {
		return
	}
	for c, i in transmute([]u8)rest^ {
		if c == '\n' {
			line = transmute([]u8)rest[:i]
			rest^ = rest[i + 1:]
			return line, true, true
		}
	}
	line = transmute([]u8)rest^
	rest^ = ""
	return line, false, true
}

@(private = "file")
old_next :: proc "contextless" () -> (line: []u8, whole, ok: bool) {
	return line_next(&g_left[0])
}

@(private = "file")
patch_next :: proc "contextless" () -> (line: []u8, whole, ok: bool) {
	return line_next(&g_left[1])
}

@(private = "file")
diff_of :: proc(t: ^testing.T, a, b: string, steps := 1 << 20, settles := false) -> (patch: string, changed: int) {
	texts: [2]diff.Text
	for text, i in ([2]string{a, b}) {
		lines := make([]diff.Line, len(text) + 1, context.temp_allocator)
		ok: bool
		texts[i], ok = diff.text_split(transmute([]u8)text, lines)
		testing.expect(t, ok)
	}
	// Exactly as much as it says that it needs
	diff.compare(&texts[0], &texts[1], make([]i32, diff.work_count(&texts[0], &texts[1]), context.temp_allocator), steps)
	if settles {
		diff.settle(&texts[0], &texts[1])
	}
	for text in texts {
		for line in text.lines[:text.count] {
			changed += 1 if line.changed else 0
		}
	}
	g_out = make([dynamic]u8, context.temp_allocator)
	diff.unified_write(&texts[0], &texts[1], "a", "b c", out_put)
	return string(g_out[:]), changed
}

@(private = "file")
apply_to :: proc(a, patch: string) -> (b: string, report: diff.Report) {
	g_left = {a, patch}
	g_out = make([dynamic]u8, context.temp_allocator)
	report = diff.unified_apply(old_next, patch_next, out_put)
	return string(g_out[:]), report
}

// How many lines have to go or come at least, by the table that every textbook has
@(private = "file")
changes_least :: proc(a, b: string) -> int {
	// Each line with its newline; the last has one only if the text ends with it.
	split :: proc(text: string) -> []string {
		parts := strings.split_after(text, "\n", context.temp_allocator)
		return parts[:len(parts) - 1] if len(parts) > 0 && parts[len(parts) - 1] == "" else parts
	}
	x, y := split(a), split(b)
	row := make([]int, len(y) + 1, context.temp_allocator)
	for l in x {
		corner := 0
		for r, j in y {
			above := row[j + 1]
			row[j + 1] = corner + 1 if l == r else max(above, row[j])
			corner = above
		}
	}
	return len(x) + len(y) - 2 * row[len(y)]
}

// Lines of a few kinds, so that many are the same
@(private = "file")
text_random :: proc(d: ^Dice, count: int) -> string {
	lines := []string{"a\n", "b\n", "\n", "\r\n", "a\r\n", "--- a\n", "+++ b\n", "\\ x\n", " \n", "@@ -1 +1 @@\n", "long \x00\xFF line\n"}
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< count {
		strings.write_string(&b, lines[roll(d, len(lines))])
	}
	text := strings.to_string(b)
	return text[:max(len(text) - 1, 0)] if roll(d, 3) == 0 else text
}

@(private = "file")
text_edited :: proc(d: ^Dice, text: string) -> string {
	lines := strings.split_after(text, "\n", context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for line in lines {
		switch roll(d, 12) {
		case 0:
		case 1: strings.write_string(&b, text_random(d, 1 + roll(d, 3)))
		case 2:
			strings.write_string(&b, line)
			strings.write_string(&b, line)
		case: strings.write_string(&b, line)
		}
	}
	return strings.to_string(b)
}

// What diff finds, patch puts back; and no shorter difference exists.
@(test)
diff_leads_from_one_to_the_other :: proc(t: ^testing.T) {
	g_context = context
	d: Dice
	for round in 0 ..< 3000 {
		a := text_random(&d, roll(&d, 40 if round % 8 == 0 else 12))
		b := text_edited(&d, a) if round % 3 != 0 else text_random(&d, roll(&d, 12))
		g_context = context
		patch, changed := diff_of(t, a, b)
		least := changes_least(a, b)
		testing.expectf(t, changed == least, "%q to %q: %d lines and not %d", a, b, changed, least)
		testing.expect(t, (patch == "") == (a == b))
		made, report := apply_to(a, patch)
		testing.expectf(t, report.error == .None && made == b, "%q to %q by %q: %v, %q", a, b, patch, report, made)
		testing.expect_value(t, report.added + report.removed, changed)

		// Moved to where it reads better, it says the same with as many lines.
		patch, changed = diff_of(t, a, b, settles = true)
		made, report = apply_to(a, patch)
		testing.expectf(t, report.error == .None && made == b && changed == least, "%q to %q by %q: %v", a, b, patch, report)

		// With hardly any work allowed it is longer, but still right.
		patch, changed = diff_of(t, a, b, roll(&d, 30))
		made, report = apply_to(a, patch)
		testing.expectf(t, report.error == .None && made == b && changed >= least, "%q to %q by %q: %v", a, b, patch, report)

		// Changed or cut off, it says so or gives a text, and comes to an end.
		if patch != "" {
			bytes := slice.clone(transmute([]u8)patch, context.temp_allocator)
			damage(&d, bytes)
			apply_to(a, string(bytes[:roll(&d, len(bytes) + 1)]))
			_, report = apply_to(a, patch[:len(patch) - 1])
			testing.expect_value(t, report.error, diff.Error.Cut_Off)
		}
		free_all(context.temp_allocator)
	}
}

// As GNU diff writes them
@(test)
diff_is_written_as_others_do :: proc(t: ^testing.T) {
	g_context = context
	HEAD :: "--- a\n+++ b c\t\n"
	Case :: struct {
		a, b, wanted: string,
	}
	for c in ([]Case {
		{"", "", ""},
		{"x\n", "x\n", ""},
		{"", "x\n", HEAD + "@@ -0,0 +1 @@\n+x\n"},
		{"x\n", "", HEAD + "@@ -1 +0,0 @@\n-x\n"},
		{"x", "x\n", HEAD + "@@ -1 +1 @@\n-x\n\\ No newline at end of file\n+x\n"},
		{"1\nx", "2\nx", HEAD + "@@ -1,2 +1,2 @@\n-1\n+2\n x\n\\ No newline at end of file\n"},
		{"x\r\n", "x\n", HEAD + "@@ -1 +1 @@\n-x\r\n+x\n"},
		{"1\n2\n3\n4\n5\n6\n7\n8\n9\n", "1\n2\n3\n4\nx\n6\n7\n8\n9\n", HEAD + "@@ -2,7 +2,7 @@\n 2\n 3\n 4\n-5\n+x\n 6\n 7\n 8\n"},
		// Six equal lines in between are one place, and seven are two.
		{"a\n1\n2\n3\n4\n5\n6\nb\n", "1\n2\n3\n4\n5\n6\n", HEAD + "@@ -1,8 +1,6 @@\n-a\n 1\n 2\n 3\n 4\n 5\n 6\n-b\n"},
		{"a\n1\n2\n3\n4\n5\n6\n7\nb\n", "1\n2\n3\n4\n5\n6\n7\n", HEAD + "@@ -1,4 +1,3 @@\n-a\n 1\n 2\n 3\n@@ -6,4 +5,3 @@\n 5\n 6\n 7\n-b\n"},
	}) {
		patch, _ := diff_of(t, c.a, c.b)
		testing.expect_value(t, patch, c.wanted)
		made, report := apply_to(c.a, patch)
		testing.expect(t, report.error == .None && made == c.b)
	}

	// The same change can stand in five places. It belongs where a person would have made it.
	patch, _ := diff_of(t, "f {\n\tx\n}\n\ng {\n\tx\n}\n", "f {\n\tx\n}\n\nh {\n\tx\n}\n\ng {\n\tx\n}\n", settles = true)
	testing.expect_value(t, patch, HEAD + "@@ -2,6 +2,10 @@\n \tx\n }\n \n+h {\n+\tx\n+}\n+\n g {\n \tx\n }\n")

	// Lines with the same hash are not the same.
	_, changed := diff_of(t, "costarring\nx\nmacallums\n", "liquid\nx\ndeclinate\n")
	testing.expect_value(t, changed, 4)

	// Too many lines for the room there is
	lines: [2]diff.Line
	_, ok := diff.text_split(transmute([]u8)string("1\n2\n3"), lines[:])
	testing.expect(t, !ok)
	_, ok = diff.text_split(transmute([]u8)string("1\n2"), lines[:])
	testing.expect(t, ok)
}

@(test)
diff_that_does_not_fit :: proc(t: ^testing.T) {
	g_context = context
	TEXT :: "1\n2\n3\n4\n5\n"
	Case :: struct {
		patch:       string,
		error:       diff.Error,
		patch_line:  int,
		line:        int,
	}
	for c in ([]Case {
		{"", .None, 0, 0},
		{"hello\n", .Not_A_Diff, 1, 0},
		{"index 1\n--- a\n+++ b\n@@ -2 +2 @@\n-2\n+x\n", .None, 0, 0},
		{"--- a\n+++ b\n@@ -2,2 +2,2 @@\n-2\n+x\n\\ no\n 3\n", .Mismatch, 7, 3},
		{"--- a\n+++ b\n@@ -2 +2 @@\n-3\n+x\n", .Mismatch, 4, 2},
		{"--- a\n+++ b\n@@ -9 +9 @@\n-9\n+x\n", .Mismatch, 3, 5},
		{"--- a\n+++ b\n@@ -2 +3 @@\n-2\n+x\n", .Malformed, 3, 1},
		{"--- a\n+++ b\n@@ -2 +2 @@\n-2\n", .Cut_Off, 4, 2},
		{"--- a\n+++ b\n@@ -2 +2 @@\n-2\n+x", .Cut_Off, 5, 2},
		{"--- a\n@@ -2 +2 @@\n", .Malformed, 2, 0},
		{"--- a\n+++ b\n@@ -3 +3 @@\n-3\n+x\n@@ -2 +2 @@\n-2\n+y\n", .Malformed, 6, 3},
		{"--- a\n+++ b\n@@ -3 +3 @@\n-3\n+x\n@@ -2 +4 @@\n-2\n+y\n", .Malformed, 6, 3},
		{"--- a\n+++ b\n@@ -2,0 +3 @@\n 3\n", .Malformed, 4, 2},
		{"--- a\n+++ b\n@@ -2,3 +2 @@\n+2\n+3\n", .Malformed, 5, 1},
		{"--- a\n+++ b\n@@ -2 +2 @@\n-2\n+x\n--- c\n+++ d\n", .Several_Files, 6, 2},
		{"--- a\n+++ b\n@@ -0 +1 @@\n-2\n+x\n", .Malformed, 3, 0},
		{"--- a\n+++ b\n@@ -99999999999 +1 @@\n-2\n+x\n", .Malformed, 3, 0},
		{"--- a\n+++ b\n@@ -5 +5 @@\n-5\n\\ No newline at end of file\n+x\n", .Mismatch, 5, 5},
	}) {
		_, report := apply_to(TEXT, c.patch)
		testing.expectf(t, report.error == c.error && report.patch_line == c.patch_line && report.line == c.line, "%q: %v", c.patch, report)
	}
}
