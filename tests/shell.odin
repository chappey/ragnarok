package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:shell"

// A host whose commands are only told. `say` prints its words, `flood` more than there is room for, and `bad` fails.
@(private="file")
Told :: struct {
	m:      ^shell.Machine,
	lines:  strings.Builder, // the commands that ran
	left:   int, // how many may run until the person stops it
	asked:  int, // how often it was looked whether they have. They do it before the 1000th time
	prints: bool, // what commands print is taken
	error:  shell.Error, // the first
	line:   int, // of that
}

@(private="file")
told_of :: proc(text: string, left := 999) -> (lines: string, told: Told, answer: shell.Error) {
	told = {lines = strings.builder_make(context.temp_allocator), left = left}
	m := new(shell.Machine)
	defer free(m)
	told.m = m
	m.host = {
		user_ptr = &told,
		run = proc "contextless" (user_ptr: rawptr, line: ^shell.Line) -> (status: u32) {
			context = runtime.default_context()
			t := (^Told)(user_ptr)
			t.left -= 1
			first := line.stages[0] if len(line.stages) > 0 else {}
			if t.prints && len(first) > 0 && len(line.stages) == 1 {
				switch first[0] {
				case "say":
					shell.output_add(t.m, transmute([]u8)strings.join(first[1:], " ", context.temp_allocator))
					shell.output_add(t.m, {'\r', '\n'})
					return 0
				case "flood":
					for _ in 0 ..= shell.OUTPUT_BYTES / 1000 {
						part: [1000]u8 = 'x'
						shell.output_add(t.m, part[:])
					}
					return 0
				}
			}
			if line.has_text {
				fmt.sbprintf(&t.lines, "%q | ", line.text)
			}
			for words, i in line.stages {
				strings.write_string(&t.lines, " | " if i > 0 else "")
				strings.write_string(&t.lines, strings.join(words, " ", context.temp_allocator))
			}
			if line.input != "" {
				fmt.sbprintf(&t.lines, " < %s", line.input)
			}
			if line.output != "" {
				fmt.sbprintf(&t.lines, " %s%s", ">> " if line.append else "> ", line.output)
			}
			strings.write_string(&t.lines, " 2>&1;" if line.errors else ";")
			return 3 if len(first) > 0 && first[0] == "bad" else 0
		},
		output  = proc "contextless" (user_ptr: rawptr, on: bool) { (^Told)(user_ptr).prints = on },
		read    = proc "contextless" (_: rawptr, path: string, into: []u8) -> (int, bool) {
			switch path {
			case "open.rk":  return copy(into, "a\nif b {"), true
			case "wrong.rk": return copy(into, "a\n\nb }\nc"), true
			case "late.rk":  return copy(into, "a $# $args $1\nx := 1\n\nb $none"), true
			case "good.rk":  return copy(into, "// one\nf :: proc(p) { return $p }\nf 4\nx := $status\nreturn $x + 1"), true
			case "self.rk":  return copy(into, "self.rk"), true
			}
			return 0, false
		},
		look    = proc "contextless" (_: rawptr, path: string) -> shell.Look {
			return .File if path == "file" else .Folder if path == "folder" else .None
		},
		stopped = proc "contextless" (user_ptr: rawptr) -> bool {
			t := (^Told)(user_ptr)
			t.asked += 1
			return t.left <= 0 || t.asked >= 1000
		},
		fail    = proc "contextless" (user_ptr: rawptr, _: string, line: int, error: shell.Error, _: string) {
			t := (^Told)(user_ptr)
			if t.error == .None {
				t.error, t.line = error, line
			}
		},
	}
	answer = shell.do_text(m, text)
	return strings.to_string(told.lines), told, answer
}

// Whatever comes behind a command that was stopped does not run: it may write, and what was before it is not whole.
@(test)
shell_stops :: proc(t: ^testing.T) {
	for line in ([]string{
		"a && b", "bad || b", "a; b", "if a { b }", "for i in 0..<3 { a }", "for { a }", "if a && b { c }", "if bad || b { c }",
		"f :: proc() { a }; f; b", "f :: proc() { a }; f > file", "f :: proc() { a }; f | b", "b $(a)", "b \"1:/$(a)\"", "b > $(a)",
		"for i in $(a) { b }", "x := $(a); b", "if $(a) == \"\" { b }", "switch $(a) { case: b }", "if ! a { b } else { c }",
	}) {
		wanted := "bad;" if strings.contains(line, "bad") else "a;"
		lines, _, _ := told_of(line, 1)
		testing.expectf(t, lines == wanted, "%s: %s", line, lines)
	}
	// Also a loop in which nothing runs
	for line in ([]string{"for i in 0..<100000 { }; a", "for i in 0..=100000 { if false { b } }; a", "for { }; a"}) {
		lines, _, _ := told_of(line, 9)
		testing.expectf(t, lines == "", "%s: %s", line, lines)
	}
}

// Services 70
@(test)
shell_language :: proc(t: ^testing.T) {
	for c in ([]struct {text, lines: string} {
		// 70.2 and 70.3
		{`a "b  c" 'd $x "e' f"g"'h' {i} j{ // k`, `a b  c d $x "e fgh {i} j{;`},
		{"a #FF8000 # b\n#c d\nb http://e;c", `a #FF8000;b http://e;c;`},
		{`x := "b  c"; a $x ${x}d "$x" '$x' $`, `a b  c b  cd b  c $x $;`},
		{`x := '$y'; a $x; { x := 2; a $x; x = 3; a $x }; a $x`, `a $y;a 2;a 3;a $y;`},
		{`x := 1; { x = 2 }; a $x$x`, `a 22;`},
		{`x := 2 + 3 * -4 - 1; a $x; x = $x / 2 % 4; a $x`, `a -11;a -1;`},
		{`x := 1:/a*b/c; a $x a=b`, `a 1:/a*b/c a=b;`},
		{`x := 999999999999999999; x = $x - 1; a $x; x = $x + 2; a no`, `a 999999999999999998;`},
		{`x := 1000000000 * 999999999; a $x; x = $x * -2; a no`, `a 999999999000000000;`},
		{`bad; a $status; a $status`, `bad;a 3;a 0;`},
		// 70.4
		{`a $(say b c; say d) "$(say b; say d)" e$(say f; say)`, "a b c d b\nd ef;"},
		{`a $(say "$(say "b c")" $(say $(say d)))`, `a b c d;`},
		{`a $(say b) c`, `a b c;`},
		{`a "$(say)" $(say) b`, `a  b;`},
		{`x := $(say 4) + 1; a $x`, `a 5;`},
		// 70.5
		{"a | b c |\n d < e > f 2>&1", `a | b c | d < e > f 2>&1;`},
		{`a >> b`, `a >> b;`},
		{"a &&\n b; bad && c; bad || d", `a;b;bad;bad;d;`},
		{`a && b || c && d; bad && b || c`, `a;b;d;bad;c;`},
		{`a&b`, `a&b;`},
		// 70.6
		{`if a { b } else { c }; if bad { b } else if bad { c } else { d }`, `a;b;bad;bad;d;`},
		{"if false {\n a\n}\n// c\nelse if true { b }\nelse { c }", `b;`},
		{`if 10 > 9 && "a" < "b" { a }; if "10" == 010 { b }; if 9 >= 10 || x != y { c }`, `a;b;c;`},
		{`if a || b { c }; if bad && a || ! bad && b { d }`, `a;c;bad;bad;b;d;`},
		{`if -f file && -d folder && -e file && -e folder && ! -f folder && ! -d file && ! -e no { a }`, `a;`},
		{`if "" { a }; if 0 { a }; if "false" { a }; if "no" { b }; if ! 0 { c }`, `b;c;`},
		{`if a -f { b }`, `a -f;b;`},
		// 70.7
		{`for x in 1 $(say 2; say "3 4") "5 6" { a $x }`, `a 1;a 2;a 3 4;a 5 6;`},
		{`for i in 0..<3 { if $i == 1 { continue }; a $i }; for i in -1..=1 { a $i }; for i in 3..<3 { a $i }; for i in 3..=1 { a $i }`, `a 0;a 2;a -1;a 0;a 1;`},
		{`n := 3; for i in 1..=$n + 0 { }`, ``},
		{`n := 3; for i in 1..=$n { for { if $i == 2 { break }; a $i; break }; b }`, `a 1;b;b;a 3;b;`},
		{`n := 0; for $n < 3 { n = $n + 1; a $n }; for bad { b }`, `a 1;a 2;a 3;bad;`},
		{`for x in $(say) { a }; for x in "" { a }; b`, `b;`},
		// 70.8
		{`for x in 1 02 b c {
			switch $x {
			case 1, 2: a $x
			case "b":
				b
				if true { continue }
			case: c
			}
			d
		}`, `a 1;d;a 02;d;b;c;d;`},
		// 70.9
		{`f :: proc(a, b) { say $b $a; return 5 }; f 1 "2 3" | c; f 4 5 > d; bad $(f 6 7); f 8 9; a $status`, "\"2 3 1\\r\\n\" | c;\"5 4\\r\\n\" |  > d;bad 7 6;say 9 8;a 5;"},
		{`x := 1; f :: proc() { x = $x + $#; y := 7; g }; g :: proc() { a $x }; f b c d; a $x`, `a 4;a 4;`},
		{`f :: proc() { a $args "$args"; if true { return 2 }; b }; f "c d" e; a $status`, `a c d e c d e;a 2;`},
		{`f :: proc(n) { a $n; if $n > 0 { f $n - 1 } }`, ``},
		{`f :: proc(n) { a $n; if $n > 0 { m := $n - 1; f $m }; b $n }; f 2`, `a 2;a 1;a 0;b 0;b 1;b 2;`},
		// 70.10
		{`good.rk; a $status`, `a 5;`},
		{`shell good.rk && a || b $status`, `b 5;`},
		{`none.rk; a $status`, `a 1;`},
		{`late.rk c "d e"; a`, `a 2 c d e c;`},
	}) {
		lines, _, _ := told_of(c.text)
		testing.expectf(t, lines == c.lines, "%s\n gives %s\n and not %s", c.text, lines, c.lines)
	}
}

// What is wrong is told once, with its line in a script, and before anything has happened where that can be.
@(test)
shell_errors :: proc(t: ^testing.T) {
	for c in ([]struct {text: string, error: shell.Error, lines: string, line: int} {
		{`a; b "c`, .Quote_Open, ``, 0},
		{`a; b |`, .Incomplete, ``, 0},
		{`a; b &&`, .Incomplete, ``, 0},
		{`a; if b {`, .Incomplete, ``, 0},
		{`a; b $(c`, .Incomplete, ``, 0},
		{`a; switch b { case c: d`, .Incomplete, ``, 0},
		{`a; }`, .Word_Missing, ``, 0},
		{`a; | b`, .Word_Missing, ``, 0},
		{`a >`, .Word_Missing, ``, 0},
		{`a; if b c`, .Block_Missing, ``, 0},
		{`a; if b { c } d`, .Unexpected, ``, 0},
		{`a; else { b }`, .Unexpected, ``, 0},
		{`a; if := 1`, .Block_Missing, ``, 0},
		{`a; status := 1`, .Name_Invalid, ``, 0},
		{`a; nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn := 1`, .Name_Invalid, ``, 0},
		{`a; break`, .Not_In_Loop, ``, 0},
		{`a; for { f :: proc() { break } }`, .Not_In_Loop, ``, 0},
		{`a; for { b $(break) }`, .Not_In_Loop, ``, 0},
		{`a; b $c; d`, .Unknown_Name, `a;`, 0},
		{`a; c = 1; d`, .Unknown_Name, `a;`, 0},
		{`a; b $1; d`, .Unknown_Name, `a;`, 0},
		{`a; x := b + 1; d`, .Not_A_Number, `a;`, 0},
		{`a; x := 1 % 0; d`, .Divided_By_Zero, `a;`, 0},
		{`a; x := 999999999999999999 + 1; d`, .Too_Large, `a;`, 0},
		{`a; f :: proc(x) { }; f; d`, .Wrong_Count, `a;`, 0},
		{`a; f :: proc() { }; b | f; d`, .Not_In_Pipe, `a;`, 0},
		{`a; f :: proc() { f }; f; d`, .Too_Deep, `a;`, 0},
		{`a; b $(flood); d`, .Too_Long, `a;`, 0}, // half of it could be the path of something else
		{`a; f :: proc() { flood }; f > file; d`, .Too_Long, `a;`, 0},
		{`a; x := $(flood); d`, .Too_Long, `a;`, 0},
		{`b; open.rk; d`, .Broken, `b;`, 2},
		{`b; wrong.rk; d`, .Word_Missing, `b;`, 3},
		{`b; late.rk c; d`, .Unknown_Name, `b;a 1 c c;`, 4},
		{`b; self.rk; d`, .Too_Deep, `b;`, 1},
	}) {
		lines, told, answer := told_of(c.text)
		testing.expectf(t, lines == c.lines, "%s: %s", c.text, lines)
		// More can only be asked for where nothing has happened, as all of it is done again with that.
		testing.expectf(t, answer == c.error && told.error == (.None if c.error == .Incomplete else c.error) && told.line == c.line,
			"%s: %v, %v in line %d", c.text, answer, told.error, told.line)
	}
}

// Anything at all ends, and what is asked to go on had done nothing.
@(test)
shell_of_anything :: proc(t: ^testing.T) {
	dice: Dice
	parts := []string{
		"a", "bad", "say", "x", "$x", "\"$x\"", "'", "\"", "$(", ")", "{", "}", "{", "}", "\n", ";", "|", "&&", "||", ">", "<", "2>&1", "if", "else", "for",
		"in", "0..<3", "..=", "switch", "case", ":", "case:", ",", "x :=", "x =", "+ 1", "* 2", "/ 0", "==", "<", "!", "f :: proc(x) {", "f :: proc() {", "f", "f 1",
		"return", "return $x", "break", "continue", "$args", "$#", "$1", "${x}", "// b", "# c", "late.rk", "good.rk", "open.rk", "-f file", "true", "1",
	}
	for _ in 0 ..< #config(SHELL_ROUNDS, 1500) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "x := 1\n")
		for _ in 0 ..< roll(&dice, 30) + 1 {
			strings.write_string(&b, parts[roll(&dice, len(parts))])
			strings.write_string(&b, " " if roll(&dice, 8) > 0 else "")
		}
		text := strings.to_string(b)
		lines, told, answer := told_of(text)
		testing.expectf(t, answer != .Incomplete || (lines == "" && told.error == .None), "%q gives %s", text, lines)
		testing.expectf(t, told.asked <= 1100, "%q is asked %d times", text, told.asked)
	}
}
