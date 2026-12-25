package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:vt"

// What programs print, and what is on a screen of 10 x 4 then. | stands between rows, and no blanks are at their ends.
// ECMA-48 and what xterm does, by the names in lib/vt/vt.odin
@(test)
vt_sequences :: proc(t: ^testing.T) {
	terminal := new(vt.Terminal, context.temp_allocator)
	cells := make([]vt.Cell, 2 * 40, context.temp_allocator)
	Case :: struct {
		text, shown: string,
		row, column: int, // of the cursor
	}
	FULL :: "a\r\nb\r\nc\r\nd"
	for c in ([]Case {
			{"abc", "abc|||", 0, 3},
			{"ab\r\ncd\be", "ab|ce||", 1, 2},
			{"a\tb", "a       b|||", 0, 9},
			{"abcdefghi\x1B[Zx\x1B[2Zy", "ybcdefghx|||", 0, 1},
			{"a\x1B[Ib\x1B[99999Zc\x1B[99999Id", "c       bd|||", 0, 9},
			{"0123456789", "0123456789|||", 0, 9}, // the next row begins with the next character
			{"0123456789a", "0123456789|a||", 1, 1},
			{"0123456789\ra", "a123456789|||", 0, 1},
			{"0123456789\bx", "01234567x9|||", 0, 9},
			{"\x1B[?7l0123456789ab", "012345678b|||", 0, 9},
			{FULL + "\r\ne", "b|c|d|e", 3, 1},
			{"\x1B[3;4Hx", "||   x|", 2, 4},
			{"\x1B[99;99Hx", "|||         x", 3, 9},
			{"\x1B[;Hx\x1B[0;0Hy", "y|||", 0, 1},
			{"\x1B[2;5H\x1B[A\x1B[2C\x1B[3Dx", "   x|||", 0, 4},
			{"\x1B[2;5H\x1B[99A\x1B[99Dx", "x|||", 0, 1},
			{"\x1B[2;5H\x1B[Ex\x1B[Fy", "|y|x|", 1, 1},
			{"\x1B[5Gx\x1B[3dy", "    x||     y|", 2, 6},
			{"abcdef\x1B[3G\x1B[K", "ab|||", 0, 2},
			{"abcdef\x1B[3G\x1B[1K", "   def|||", 0, 2},
			{"abcdef\x1B[3G\x1B[2K", "|||", 0, 2},
			{FULL + "\x1B[2;1H\x1B[J", "a|||", 1, 0},
			{FULL + "\x1B[2;1H\x1B[1J", "||c|d", 1, 0},
			{FULL + "\x1B[2J", "|||", 3, 1},
			{"abcdef\x1B[3G\x1B[2P", "abef|||", 0, 2},
			{"abcdef\x1B[3G\x1B[2@", "ab  cdef|||", 0, 2},
			{"abcdef\x1B[3G\x1B[2X", "ab  ef|||", 0, 2},
			{"abcdef\x1B[3G\x1B[4hxy\x1B[4lz", "abxyzdef|||", 0, 5},
			{FULL + "\x1B[2;1H\x1B[L", "a||b|c", 1, 0},
			{FULL + "\x1B[2;1H\x1B[2M", "a|d||", 1, 0},
			{FULL + "\x1B[S", "b|c|d|", 3, 1},
			{FULL + "\x1B[2T", "||a|b", 3, 1},
			{FULL + "\x1B[H\x1BMx", "x|a|b|c", 0, 1},
			{FULL + "\x1B[2;3r\x1B[3;1H\nx", "a|c|x|d", 2, 1}, // rows 2 and 3 scroll
			{FULL + "\x1B[2;3r\x1B[2;1H\x1BMx", "a|x|b|d", 1, 1},
			{FULL + "\x1B[2;3r\x1B[4;1H\nx", "a|b|c|x", 3, 1},
			{FULL + "\x1B[2;3r\x1B[?6h\x1B[Hx\x1B[9;1Hy", "a|x|y|d", 2, 1},
			{"\x1B[18446744073709551618Cx", "         x|||", 0, 9}, // 2 to the power of 64, and 2
			{FULL + "\x1B[3;2rx", "a|b|c|dx", 3, 2}, // no such rows
			{"ab\x1B7\x1B[3;3Hx\x1B8y", "aby||  x|", 0, 3},
			{"ab\x1B[?1049hxy\x1B[?1049lc", "abc|||", 0, 3},
			{"ab\x1B[?1049hxy", "  xy|||", 0, 4},
			{"a\x1B[3b", "aaaa|||", 0, 4},
			{"a\x1B[99999b", "aaaaaaaaaa|a||", 1, 1}, // our choice: a row at most
			{"\x1B[3b", "|||", 0, 0},
			{"\x1B(0qx\x1B(Bq", "─│q|||", 0, 3},
			{"\x1B)0q\x0Eq\x0Fq", "q─q|||", 0, 3},
			{"é漢b", "é漢 b|||", 0, 4},
			{"012345678漢", "012345678|漢||", 1, 2}, // both halves on one row
			{"漢\x1B[2Gx", " x|||", 0, 2},
			{"漢\rx", "x|||", 0, 1},
			{"a漢b\x1B[3G\x1B[K", "a|||", 0, 2}, // nor does half of one stay, wherever it is parted
			{"a漢b\x1B[2G\x1B[X", "a  b|||", 0, 1},
			{"a漢b\x1B[3G\x1B[P", "a b|||", 0, 2},
			{"a漢b\x1B[3G\x1B[@", "a   b|||", 0, 2},
			{"abcdefg漢x\r\x1B[2P", "cdefg漢 x|||", 0, 0},
			{"\x1B[9G漢\r\x1B[@", "|||", 0, 0},
			{"a\u0301b", "ab|||", 0, 2},
			{"\xFF\xC3(\xED\xA0\x80\xC0\x80x", "\uFFFD\uFFFD(\uFFFD\uFFFD\uFFFDx|||", 0, 7},
			{"a\x1B[1\n2Cb", "a|         b||", 1, 9}, // a control within a sequence counts at once
			{"a\x1B[1\x18Cb", "aCb|||", 0, 3},
			{"a\x1B]0;title\x07b\x1B]2;more\x1B\\c\x1BPq#1\x1B\\d\x1B_x\x1B[1me", "abcde|||", 0, 5},
			{FULL + "\x1Bc", "|||", 0, 0},
			{"\x1B[1;2;3;4;5;6;7;8;9;10;11;12;13;14;15;16;17;18;19;20;21;22;23;24;25;26;27;28;29;30;31;32;33;34;35mx", "x|||", 0, 1},
			{"\x1B[>4;1m\x1B[?25l\x1B[ q\x1B#8\x1B%Gx", "x|||", 0, 1},
		}) {
		vt.open(terminal, cells, 10, 4)
		vt.write(terminal, transmute([]u8)c.text)
		shown := vt_shown(terminal)

		at := terminal.at
		testing.expectf(t, shown == c.shown && at.row == c.row && at.column == c.column, "%q: %q with the cursor at %d, %d, and not %q at %d, %d", c.text, shown, at.row, at.column, c.shown, c.row, c.column)
	}
}

@(private = "file")
vt_shown :: proc(terminal: ^vt.Terminal) -> string {
	b := strings.builder_make(context.temp_allocator)
	for number in 0 ..< terminal.rows {
		if number > 0 {
			strings.write_byte(&b, '|')
		}
		line := strings.builder_make(context.temp_allocator)
		for cell in vt.row(terminal, number) {
			strings.write_rune(&line, cell.character if cell.character != 0 else ' ')
		}
		strings.write_string(&b, strings.trim_right(strings.to_string(line), " "))
	}
	return strings.to_string(b)
}

// A window that changes its size: what was on the screen, and what left it at the top. Nothing is lost between them.
@(test)
vt_resizes :: proc(t: ^testing.T) {
	terminal := new(vt.Terminal, context.temp_allocator)
	cells := make([]vt.Cell, 2 * 200, context.temp_allocator)
	left :: proc "contextless" (user_ptr: rawptr, row: []vt.Cell) {
		context = {}
		b := (^strings.Builder)(user_ptr)
		for cell in row {
			if cell.character != 0 && b.buf != nil && len(b.buf) < cap(b.buf) {
				append(&b.buf, u8(cell.character))
			}
		}
	}
	FULL :: "a\r\nb\r\nc\r\nd"
	for c in ([]struct {before: string, columns, rows: int, after, shown, left: string} {
			{"0123456789", 12, 4, "x", "0123456789x|||", ""}, // the last column was full, and is no longer the last
			{"0123456789", 10, 5, "x", "0123456789|x|||", ""},
			{"0123456789", 6, 4, "", "012345|||", ""},
			{FULL, 10, 2, "x", "c|dx", "ab"},
			{FULL + "\x1B[H", 10, 2, "x", "x|b", ""},
			{FULL + "\x1B[2;3r\x1B[4;1H", 10, 2, "x", "c|x", "ab"}, // whichever rows scroll
			{FULL + "\x1B[?1049h", 10, 2, "e\x1B[?1049lx", "c|dx", "ab"}, // an editor is on the other screen
			{FULL + "\x1B[?1049h\x1B[Hef", 10, 2, "\r\nx", "ef|x", "ab"},
			{FULL + "\x1B[?1049h\x1B[He\x1B[4;1H\n\n", 10, 4, "\x1B[?1049l", "a|b|c|d", ""}, // what leaves that one is not kept
			{"a漢b", 2, 4, "", "a|||", ""},
		}) {
		b := strings.builder_make(0, 64, context.temp_allocator)
		vt.open(terminal, cells, 10, 4, left, &b)
		vt.write(terminal, transmute([]u8)c.before)
		vt.resize(terminal, c.columns, c.rows)
		vt.write(terminal, transmute([]u8)c.after)
		shown := vt_shown(terminal)
		testing.expectf(t, shown == c.shown && strings.to_string(b) == c.left, "%q in %d x %d, then %q: %q after %q, and not %q after %q", c.before, c.columns, c.rows, c.after, shown, strings.to_string(b), c.shown, c.left)
	}
}

@(test)
vt_colors :: proc(t: ^testing.T) {
	terminal := new(vt.Terminal, context.temp_allocator)
	cells := make([]vt.Cell, 2 * 40, context.temp_allocator)
	for c in ([]struct {text: string, pen: vt.Pen} {
			{"1;4;31;42", {vt.INDEXED | 1, vt.INDEXED | 2, {.Bold, .Underline}}},
			{"1;31;42;", {}},
			{"1;2;7;22", {marks = {.Reverse}}},
			{"97;100", {color = vt.INDEXED | 15, ground = vt.INDEXED | 8}},
			{"38;5;200;4", {color = vt.INDEXED | 200, marks = {.Underline}}},
			{"38;2;1;2;3;4", {color = vt.DIRECT | 0x010203, marks = {.Underline}}},
			{"38:2::1:2:3;4", {color = vt.DIRECT | 0x010203, marks = {.Underline}}},
			{"38:2:1:2:3;4", {color = vt.DIRECT | 0x010203, marks = {.Underline}}},
			{"48;2;999;0;0", {ground = vt.DIRECT | 0xFF0000}},
			{"4;4:0", {}},
			{"4:3", {marks = {.Underline}}},
			{"38;5", {}},
			{"58;5;1;7", {marks = {.Reverse}}},
			{"31;39;42;49", {}},
		}) {
		vt.open(terminal, cells, 10, 4)
		vt.write(terminal, transmute([]u8)fmt.tprintf("\x1B[%sm", c.text))
		testing.expectf(t, terminal.pen == c.pen, "%s: %v and not %v", c.text, terminal.pen, c.pen)
	}
}

/*
Whatever a server sends, in windows of any size: the cursor stays within, and so do the rows that scroll. All that it
can make the terminal send, as if somebody had typed it, is where the cursor is and what kind of terminal this is.
*/
@(test)
vt_stays_within :: proc(t: ^testing.T) {
	dice: Dice
	SPARE :: 7 // cells around the memory, which stay as they are
	most := 2 * 600
	memory := make([]vt.Cell, most + 2 * SPARE, context.temp_allocator)
	for &cell in memory {
		cell.character = 'S'
	}
	terminal := new(vt.Terminal, context.temp_allocator)
	left :: proc "contextless" (count: rawptr, row: []vt.Cell) {
		(^int)(count)^ += len(row)
	}
	count := 0
	vt.open(terminal, memory[SPARE:][:most], 20, 8, left, &count)
	ends := "@ABCDEFGHJKLMPSTX`abcdefhlmnprsu"
	signs := "?!<>= $:"
	modes := [?]int{1, 6, 7, 25, 47, 1047, 1048, 1049, 2004}
	others := [?]string{"\x1B7", "\x1B8", "\x1BM", "\x1BD", "\x1BE", "\x1Bc", "\x1B(0", "\x1B)0", "\x0E", "\x0F", "\r", "\n", "\b", "\t", "漢", "é", "e\u0301", "\x1B]0;x", "\x07", "\x1B\\", "\x1BP", "\x18"}
	for round in 0 ..< 60_000 {
		b := strings.builder_make(context.temp_allocator)
		switch roll(&dice, 12) {
		case 0: vt.resize(terminal, roll(&dice, 60) - 2, roll(&dice, 40) - 2)
		case 1, 2: fmt.sbprintf(&b, "\x1B[?%d%s", modes[roll(&dice, len(modes))], "h" if roll(&dice, 2) == 0 else "l")
		case 3: strings.write_string(&b, strings.repeat("\x1B[6n\x1B[5n\x1B[c", 1 + roll(&dice, 8), context.temp_allocator)) // more than fit
		case 4: strings.write_string(&b, others[roll(&dice, len(others))])
		case 5: strings.write_string(&b, string(roll_bytes(&dice, roll(&dice, 8))))
		case 6: strings.write_string(&b, strings.repeat("x" if roll(&dice, 2) == 0 else "漢", roll(&dice, 40), context.temp_allocator))
		case:
			strings.write_string(&b, "\x1B[")
			if roll(&dice, 20) == 0 {
				strings.write_byte(&b, signs[roll(&dice, len(signs))])
			}
			for i in 0 ..< roll(&dice, 4) {
				fmt.sbprintf(&b, "%s%d", ";" if i > 0 else "", roll(&dice, 12) if roll(&dice, 20) > 0 else 1 << uint(roll(&dice, 40)))
			}
			strings.write_byte(&b, ends[roll(&dice, len(ends))])
		}
		vt.write(terminal, b.buf[:])

		s := terminal
		good := s.columns >= 2 && s.rows >= 1 && s.columns * s.rows <= most / 2
		good &&= s.top >= 0 && s.top < s.bottom && s.bottom <= s.rows
		good &&= s.at.row >= (s.top if s.origin else 0) && s.at.row < (s.bottom if s.origin else s.rows)
		good &&= s.at.column >= 0 && s.at.column < s.columns
		if !testing.expectf(t, good, "%q in round %d: %d x %d, rows %d to %d, cursor %d, %d", string(b.buf[:]), round, s.columns, s.rows, s.top, s.bottom, s.at.row, s.at.column) {
			break
		}
		for number in 0 ..< s.rows {
			line := vt.row(s, number)
			for cell, i in line {
				wide := cell.character != 0 && vt.width_of(cell.character) == 2 && .Second not_in cell.marks
				good &&= !wide || i + 1 < len(line) && .Second in line[i + 1].marks
				good &&= .Second not_in cell.marks || i > 0 && vt.width_of(line[i - 1].character) == 2
			}
		}
		if !testing.expectf(t, good, "%q in round %d leaves half of a character", string(b.buf[:]), round) {
			break
		}
		// \x1B[0n, \x1B[?6c, or \x1B[ row ; column R
		for rest := string(s.answer[:s.answer_count]); rest != ""; {
			end := strings.index_any(rest, "ncR")
			if !testing.expectf(t, end > 0 && strings.has_prefix(rest, "\x1B["), "it sends %q", rest) {
				break
			}
			one := rest[2:end + 1]
			row, _, column := strings.partition(one[:len(one) - 1], ";")
			testing.expectf(t, one == "0n" || one == "?6c" || (vt_number(row, s.rows) && vt_number(column, s.columns) && one[len(one) - 1] == 'R'), "it sends %q", one)
			rest = rest[end + 1:]
		}
		s.answer_count = 0
	}
	testing.expect(t, count > 0) // some rows have left
	for i in 0 ..< SPARE {
		testing.expect(t, memory[i].character == 'S' && memory[len(memory) - 1 - i].character == 'S')
	}
}

@(private = "file")
vt_number :: proc(text: string, most: int) -> bool {
	number := 0
	for c in text {
		if c < '0' || c > '9' {
			return false
		}
		number = number * 10 + int(c - '0')
	}
	return number >= 1 && number <= most
}
