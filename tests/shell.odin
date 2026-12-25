package tests

import "base:runtime"
import "core:strings"
import "core:testing"
import "lib:shell"

@(private="file")
Told :: struct {
	lines: strings.Builder, // the commands that ran
	left:  int, // how many may run until the person stops it
	asked: int, // how often it was looked whether they have. They do it before the 1000th time
}

@(private="file")
told_of :: proc(text: string, left: int) -> string {
	told := Told{lines = strings.builder_make(context.temp_allocator), left = left}
	m := new(shell.Machine)
	defer free(m)
	m.host = {
		user_ptr = &told,
		run = proc "contextless" (user_ptr: rawptr, line: ^shell.Line) -> (status: u32) {
			context = runtime.default_context()
			t := (^Told)(user_ptr)
			strings.write_string(&t.lines, strings.join(line.stages[0], " ", context.temp_allocator))
			strings.write_string(&t.lines, ";")
			t.left -= 1
			return 1 if line.stages[0][0] == "bad" else 0
		},
		output  = proc "contextless" (_: rawptr, _: bool) {},
		read    = proc "contextless" (_: rawptr, _: string, _: []u8) -> (int, bool) { return 0, false },
		look    = proc "contextless" (_: rawptr, _: string) -> shell.Look { return .None },
		stopped = proc "contextless" (user_ptr: rawptr) -> bool {
			t := (^Told)(user_ptr)
			t.asked += 1
			return t.left <= 0 || t.asked >= 1000
		},
		fail    = proc "contextless" (_: rawptr, _: string, _: int, _: shell.Error, _: string) {},
	}
	shell.do_text(m, text)
	return strings.to_string(told.lines)
}

// Whatever comes behind a command that was stopped does not run: it may write, and what was before it is not whole.
@(test)
shell_stops :: proc(t: ^testing.T) {
	testing.expect_value(t, told_of("a && b || c && d", 9), "a;b;d;")
	testing.expect_value(t, told_of("bad && b || c", 9), "bad;c;")
	for line in ([]string{"a && b", "bad || b", "a; b", "if a { b }", "for i in 0..<3 { a }", "for { a }"}) {
		wanted := "bad;" if strings.has_prefix(line, "bad") else "a;"
		testing.expectf(t, told_of(line, 1) == wanted, "%s: %s", line, told_of(line, 1))
	}
	// Also a loop in which nothing runs
	for line in ([]string{"for i in 0..<100000 { }; a", "for i in 0..=100000 { if false { b } }; a", "for { }; a"}) {
		testing.expectf(t, told_of(line, 9) == "", "%s: %s", line, told_of(line, 9))
	}
}