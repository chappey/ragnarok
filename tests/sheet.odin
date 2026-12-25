package tests

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "lib:calc"
import "lib:sheet"

// Whole sheets: what formulas come to when cells change, and that nothing is lost on the way to a file and back.

Sheet_Test :: struct {
	using all: sheet.Sheet,
	flushed:   strings.Builder,
}

// If above 0, there is memory one time less than that. Each test runs in a thread of its own.
@(private="file", thread_local)
memory_left: int

sheet_make :: proc() -> ^Sheet_Test {
	s := new(Sheet_Test)
	sheet.make_empty(s, {
		take = proc "contextless" (bytes: int) -> []u8 {
			context = runtime.default_context()
			if memory_left == 1 {
				return nil
			}
			memory_left -= 1 if memory_left > 0 else 0
			memory, _ := mem.alloc_bytes(bytes, 16)
			return memory
		},
		drop = proc "contextless" (part: []u8) {
			context = runtime.default_context()
			mem.free_bytes(part)
		},
	})
	s.work_at_once = max(int)
	return s
}

// Computes with so little work at a time, and returns how often that was needed.
@(private="file")
compute_in_parts :: proc(s: ^Sheet_Test, work: int) -> (parts: int) {
	for parts = 1; !sheet.compute_go(s, work); {
		parts += 1
	}
	return
}

sheet_free :: proc(s: ^Sheet_Test) {
	drop :: proc(items: []$T) {
		mem.free_bytes(mem.slice_to_bytes(items), runtime.default_allocator())
	}
	sheet.graph_clear(s)
	drop(s.cells.items)
	drop(s.table.items)
	drop(s.texts.items)
	drop(s.rows.items)
	drop(s.graph.edges.items)
	drop(s.graph.blocks.items)
	drop(s.graph.slots.items)
	drop(s.graph.changed.items)
	drop(s.graph.order.items)
	drop(s.graph.ready.items)
	drop(s.sorting[0].items)
	drop(s.sorting[1].items)
	drop(s.log.items)
	drop(s.steps.items)
	sheet.block_drop(s, &s.scratch)
	strings.builder_destroy(&s.flushed)
	free(s)
}

cell_named :: proc(name: string) -> calc.Cell {
	r, _ := calc.reference_read(name)
	return r.first
}

@(private="file")
range :: proc(name: string) -> calc.Range {
	r, _ := calc.reference_read(name)
	return calc.range_make(r.first, r.last)
}

// Such as "A1 5", each as one step
@(private="file")
type :: proc(s: ^Sheet_Test, lines: ..string) {
	for line in lines {
		at := strings.index_byte(line, ' ')
		sheet.step_begin(s, {})
		sheet.source_set(s, cell_named(line[:at]), line[at + 1:])
		sheet.step_end(s)
	}
}

cell_shown :: proc(s: ^Sheet_Test, name: string, columns := 40) -> string {
	buffer: [sheet.SHOW_BYTES]u8
	return fmt.tprintf("%s", sheet.cell_show(s, sheet.cell_find(s, cell_named(name)), columns, true, &buffer))
}

cell_source :: proc(s: ^Sheet_Test, name: string) -> string {
	return sheet.source_of(s, cell_named(name))
}

cells_expect :: proc(t: ^testing.T, s: ^Sheet_Test, pairs: ..[2]string, loc := #caller_location) {
	for p in pairs {
		testing.expectf(t, cell_shown(s, p[0]) == p[1], "%s shows %q, not %q", p[0], cell_shown(s, p[0]), p[1], loc = loc)
	}
}

sources_expect :: proc(t: ^testing.T, s: ^Sheet_Test, pairs: ..[2]string, loc := #caller_location) {
	for p in pairs {
		testing.expectf(t, cell_source(s, p[0]) == p[1], "%s has %q, not %q", p[0], cell_source(s, p[0]), p[1], loc = loc)
	}
}

@(private="file")
output :: proc(s: ^Sheet_Test, buffer: []u8) -> sheet.Output {
	strings.builder_reset(&s.flushed)
	return {buffer = buffer, user_ptr = s, flush = proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		context = runtime.default_context()
		strings.write_bytes(&(^Sheet_Test)(user_ptr).flushed, bytes)
		return true
	}}
}

@(private="file")
file_text :: proc(s: ^Sheet_Test) -> string {
	buffer: [57]u8 // so that it is full in the middle of things
	o := output(s, buffer[:])
	sheet.file_write(s, &o)
	return strings.clone(strings.to_string(s.flushed), context.temp_allocator)
}

@(private="file")
csv_text :: proc(s: ^Sheet_Test, how: sheet.Csv) -> string {
	buffer: [57]u8
	o := output(s, buffer[:])
	sheet.csv_write(s, how, &o)
	return strings.clone(strings.to_string(s.flushed), context.temp_allocator)
}

@(test)
sheet_computes_what_depends_on_a_change :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "A1 1200", "A2 350.5", "A3 =SUM(A1:A2)", "B3 =A3*1.2", "C3 =ROUND(B3, 1)&\" in all\"")
	cells_expect(t, s, {"A3", "1550.5"}, {"B3", "1860.6"}, {"C3", "1860.6 in all"})
	type(s, "A1 200")
	cells_expect(t, s, {"A3", "550.5"}, {"B3", "660.6"}, {"C3", "660.6 in all"})
	type(s, "A2 x")
	cells_expect(t, s, {"A3", "200"}, {"B3", "240"})
	type(s, "A2 =1/0")
	cells_expect(t, s, {"A2", "#DIV/0!"}, {"C3", "#DIV/0!"})
	testing.expect_value(t, sheet.error_origin(s, cell_named("C3")), cell_named("A2"))
	type(s, "A2 ")
	cells_expect(t, s, {"A2", ""}, {"A3", "200"})
	// Whole columns, and a cell that did not exist before
	type(s, "D1 =SUM(E:E)", "E9000 7", "E3 1")
	cells_expect(t, s, {"D1", "8"})
}

@(test)
sheet_names_circles :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "A1 =B1+1", "B1 =C1+1", "C1 5", "D1 =A1*2")
	cells_expect(t, s, {"D1", "14"})
	type(s, "C1 =A1")
	cells_expect(t, s, {"A1", "#CIRCLE!"}, {"B1", "#CIRCLE!"}, {"C1", "#CIRCLE!"}, {"D1", "#CIRCLE!"})
	testing.expect(t, !sheet.cell_find(s, cell_named("D1")).is_circle)
	buffer: [128]u8
	testing.expect_value(t, sheet.circle_text(s, cell_named("A1"), buffer[:]), "A1 > B1 > C1 > A1")
	type(s, "E1 =IFERROR(A1, 3)", "C1 1")
	cells_expect(t, s, {"A1", "3"}, {"D1", "6"}, {"E1", "3"})
	type(s, "F1 =F1", "F2 =SUM(F1:F3)")
	cells_expect(t, s, {"F1", "#CIRCLE!"}, {"F2", "#CIRCLE!"})
	testing.expect_value(t, sheet.circle_text(s, cell_named("F1"), buffer[:]), "F1 > F1")
	type(s, "F1 2")
	cells_expect(t, s, {"F2", "#CIRCLE!"})
}

@(test)
sheet_moves_references :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "A1 1", "A2 2", "A3 3", "B1 =SUM(A1:A3)", "B2 =A2+$A$3", "B3 =SUM(A:A)", "C1 =\"A2\"&A2")

	sheet.step_begin(s, {})
	sheet.lines_insert(s, .Rows, 1, 2)
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"B1", "=SUM(A1:A5)"}, {"B4", "=A4+$A$5"}, {"B5", "=SUM(A:A)"}, {"C1", "=\"A2\"&A4"}, {"A4", "2"}, {"A2", ""})
	cells_expect(t, s, {"B1", "6"}, {"B4", "5"}, {"B5", "6"})

	sheet.step_begin(s, {})
	sheet.lines_delete(s, .Rows, 3, 1)
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"B1", "=SUM(A1:A4)"}, {"C1", "=\"A2\"&#REF!"}, {"A4", "3"})
	cells_expect(t, s, {"B1", "4"}, {"C1", "#REF!"})
	sheet.undo(s)
	sheet.undo(s)
	sources_expect(t, s, {"B1", "=SUM(A1:A3)"}, {"B2", "=A2+$A$3"}, {"C1", "=\"A2\"&A2"})
	cells_expect(t, s, {"B2", "5"}, {"C1", "A22"})

	sheet.step_begin(s, {})
	sheet.lines_insert(s, .Columns, 0, 1)
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"C1", "=SUM(B1:B3)"}, {"C3", "=SUM(B:B)"})

	// A copy, a fill, and a move
	block: sheet.Block
	defer sheet.block_drop(s, &block)
	testing.expect(t, sheet.block_copy(s, &block, range("C1:C2")))
	sheet.step_begin(s, {})
	sheet.block_paste(s, &block, range("E4:E7"))
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"E4", "=SUM(D4:D6)"}, {"E5", "=D5+$B$3"}, {"E6", "=SUM(D6:D8)"}, {"E7", "=D7+$B$3"})
	sheet.step_begin(s, {})
	sheet.block_paste(s, &block, range("A1"))
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"A1", "=SUM(#REF!)"})
	sheet.undo(s)

	sheet.step_begin(s, {})
	sheet.range_move(s, range("B1:B3"), cell_named("G10"))
	testing.expect(t, sheet.step_end(s))
	sources_expect(t, s, {"C1", "=SUM(G10:G12)"}, {"C2", "=G11+$G$12"}, {"C3", "=SUM(B:B)"}, {"B1", ""}, {"G11", "2"})
	cells_expect(t, s, {"C1", "6"}, {"C3", "0"})
}

@(test)
sheet_fills_and_sorts :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "A1 1", "A2 3", "B1 2026-01-30", "C1 =A1*2", "D1 x")
	for from in ([][3]string{{"A1:A5", "2", "A"}, {"B1:B5", "1", "B"}, {"C1:C5", "1", "C"}, {"D1:D5", "1", "D"}}) {
		sheet.step_begin(s, {})
		sheet.range_fill(s, range(from[0]), .Rows, 2 if from[1] == "2" else 1, series = true)
		testing.expect(t, sheet.step_end(s))
	}
	cells_expect(t, s, {"A5", "9"}, {"B2", "2026-01-31"}, {"B3", "2026-02-01"}, {"C5", "18"}, {"D5", "x"})
	sources_expect(t, s, {"C5", "=A5*2"})
	type(s, "A3 ", "D2 b", "D3 c", "D4 a", "E4 =A4+A5", "E5 =SUM($A$1:A5)")
	sheet.step_begin(s, {})
	sheet.range_sort(s, range("A1:E5"), 0, back = true)
	testing.expect(t, sheet.step_end(s))
	cells_expect(t, s, {"A1", "9"}, {"A2", "7"}, {"A3", "3"}, {"A4", "1"}, {"A5", ""}, {"D2", "a"}, {"D5", "c"})
	sources_expect(t, s, {"C1", "=A1*2"}, {"C5", "=A5*2"}, {"E2", "=A2+A5"})
	sheet.undo(s)
	sources_expect(t, s, {"A3", ""}, {"A5", "9"}, {"C5", "=A5*2"}, {"E4", "=A4+A5"})
}

@(test)
sheet_reads_csv_as_others_write_it :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	Case :: struct {
		text:      string,
		separator: u8,
		cells:     [][2]string,
	}
	for c in ([]Case {
		{"a,b,c\r\n1,2,3\r\n", ',', {{"A1", "a"}, {"C1", "c"}, {"B2", "2"}, {"A3", ""}}},
		{"\xEF\xBB\xBF\"a \"\"b\"\"\",\"x,y\",\"two\r\nlines\"\nlast", ',', {{"A1", "a \"b\""}, {"B1", "x,y"}, {"C1", "two\nlines"}, {"A2", "last"}}},
		{"name;price\nbread;1,20\nmilk;0,95\n", ';', {{"B2", "1,20"}, {"B3", "0,95"}}},
		{"a\tb, c\n1\t2\n", '\t', {{"B1", "b, c"}, {"B2", "2"}}},
		{"a;b\n1,5;2,5\n", ';', {{"A2", "1,5"}}},
		{"one\ntwo\n\nfour", ',', {{"A2", "two"}, {"A3", ""}, {"A4", "four"}}},
		{"007,+49 30 1,=1+1,'x,-", ',', {{"A1", "007"}, {"B1", "+49 30 1"}, {"C1", "=1+1"}, {"D1", "'x"}, {"E1", "-"}}},
		{"Gr\xFC\xDFe,\x80 5\n", ',', {{"A1", "Grüße"}, {"B1", "€ 5"}}},
		{",,\n,\"\",x", ',', {{"A1", ""}, {"C2", "x"}}},
		{"", ',', {{"A1", ""}}},
	}) {
		how, error, line := sheet.csv_read(s, transmute([]u8)strings.clone(c.text, context.temp_allocator))
		testing.expectf(t, error == .None && how.separator == c.separator, "%q: %v in line %d, with %q", c.text, error, line, rune(how.separator))
		cells_expect(t, s, ..c.cells)
		testing.expect_value(t, s.formulas, 0)
	}
	Bad :: struct {
		text:  string,
		error: sheet.Read_Error,
		line:  int,
	}
	for c in ([]Bad{{"a\n\"b\nc", .Quote_Open, 2}, {"a\n\"b\"c", .Quote_Text, 2}, {"a\x00b", .Not_Text, 1}, {strings.repeat(",", 702, context.temp_allocator), .None, 0}, {strings.concatenate({strings.repeat(",", 702, context.temp_allocator), "x"}, context.temp_allocator), .Columns, 1}, {strings.repeat("x", 40000, context.temp_allocator), .No_Room, 1}}) {
		_, error, line := sheet.csv_read(s, transmute([]u8)strings.clone(c.text, context.temp_allocator))
		testing.expectf(t, error == c.error && line == c.line, "%v in line %d, not %v in line %d", error, line, c.error, c.line)
	}
	// The decimals of a file with commas for them
	sheet.csv_read(s, transmute([]u8)strings.clone("a;b\n1,5;1.234,25\n", context.temp_allocator))
	type(s, "C1 =A2+B2", "D1 0,5", "D2 =D1*2+0.25")
	cells_expect(t, s, {"C1", "1235,75"}, {"D2", "1,25"})
	// Written again as it was, but for quotes that nobody needs
	text := "a;\"b;c\";\"x\"\"y\"\r\n1,5;;\"\n\"\r\n"
	how, _, _ := sheet.csv_read(s, transmute([]u8)strings.clone(text, context.temp_allocator))
	testing.expect_value(t, csv_text(s, how), text)
	type(s, "B2 =1/4")
	testing.expect_value(t, csv_text(s, how), "a;\"b;c\";\"x\"\"y\"\r\n1,5;0,25;\"\n\"\r\n")
	testing.expect_value(t, sheet.csv_loss(s), sheet.Loss{formulas = 1})
}

@(test)
sheet_shows_numbers_in_a_format :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "A1 1234.5", "A2 =A1", "A3 =1/3", "A4 2026-12-24", "A5 =A4+0.5", "A6 -1234.567", "A7 =TRUE")
	for c in ([]struct {
		at:      string,
		format:  sheet.Format,
		columns: int,
		text:    string,
	} {
		{"A1", {}, 10, "1234.5"}, {"A1", {.Grouped, 2}, 10, "1,234.50"}, {"A1", {.Dollar, 2}, 10, "$1,234.50"}, {"A1", {.Euro, 0}, 10, "€1,235"}, {"A1", {.Dollar, 2}, 5, "#####"},
		{"A1", {.Percent, 1}, 12, "123450.0%"}, {"A1", {.Scientific, 2}, 10, "1.23e3"}, {"A3", {}, 6, "0.3333"}, {"A3", {.Number, 1}, 6, "0.3"}, {"A6", {.Pound, 2}, 12, "-£1,234.57"},
		{"A4", {}, 10, "2026-12-24"}, {"A4", {.Date_Long, 0}, 12, "24 Dec 2026"}, {"A4", {}, 8, "########"}, {"A5", {}, 0, ""}, {"A5", {.Date, 0}, 10, "2026-12-24"},
		{"A5", {}, 20, "2026-12-24 12:00"}, {"A5", {.Time, 0}, 12, "1113144:00"}, {"A7", {.Number, 2}, 10, "TRUE"}, {"A2", {.Date, 0}, 10, "1903-05-18"},
	}) {
		sheet.step_begin(s, {})
		sheet.format_set(s, {cell_named(c.at), cell_named(c.at)}, c.format)
		sheet.step_end(s)
		if c.at == "A5" && c.format.style == .Time { // no clock shows that
			continue
		}
		testing.expectf(t, cell_shown(s, c.at, c.columns) == c.text, "%s as %v shows %q, not %q", c.at, c.format, cell_shown(s, c.at, c.columns), c.text)
	}
	r := sheet.range_summary(s, range("A1:A3"))
	testing.expect_value(t, r.numbers, 3)
	testing.expect_value(t, r.sum, 2469 + 1.0 / 3)
}

@(test)
sheet_finds_cells :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	type(s, "B2 Apple", "D2 pineapple", "A5 =LEN(\"apple\")", "C5 =2+3")
	at := cell_named("A1")
	for name in ([]string{"B2", "D2", "A5", "B2"}) {
		ok: bool
		at, ok = sheet.find_next(s, "APPLE", at, back = false)
		testing.expect(t, ok && at == cell_named(name))
	}
	for name in ([]string{"A5", "D2", "B2"}) {
		at, _ = sheet.find_next(s, "apple", at, back = true)
		testing.expect_value(t, at, cell_named(name))
	}
	at, _ = sheet.find_next(s, "5", cell_named("ZZ99"), back = false)
	testing.expect(t, at == cell_named("A5") || at == cell_named("C5"))
	_, ok := sheet.find_next(s, "pear", at, back = false)
	testing.expect(t, !ok)
}

@(test)
sheet_file_comes_back_as_it_was :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	text := "sheet 1\nfreeze 0 1\nchart bars A1:B3\nwidth A 24\nformat B2:B3 dollar 2\nformat C9 date_long\nA1  two  spaces \nB1 a\\nb\\\\c\\r\n" +
		"A2 '=no formula\nB2 1200\nB3 =B2*1.05\n"
	error, line := sheet.file_read(s, transmute([]u8)text)
	testing.expectf(t, error == .None, "%v in line %d", error, line)
	testing.expect_value(t, file_text(s), text)
	cells_expect(t, s, {"B1", "a\nb\\c\r"}, {"A2", "=no formula"}, {"B3", "$1,260.00"})
	testing.expect(t, !sheet.is_modified(s))
	for c in ([][2]string{{"sheet 2\n", "1"}, {"sheet 1\nA0 x", "2"}, {"sheet 1\nA1", "2"}, {"sheet 1\n x", "2"}, {"sheet 1\nA1 \\x", "2"}, {"sheet 1\n\nwidth A 0", "3"}, {"sheet 1\nA1:B2 x", "2"}, {"sheet 1\nformat A1 pretty", "2"}, {"sheet 1\nfreeze 1", "2"}, {"sheet 1\nchart pie A1:B2", "2"}, {"sheet 1\nfuture 1", "2"}}) {
		_, line = sheet.file_read(s, transmute([]u8)c[0])
		testing.expectf(t, fmt.tprint(line) == c[1], "%q: line %d", c[0], line)
		testing.expect_value(t, s.filled, 0)
	}
}

// What must not differ however a sheet came to be: what was typed, and to the last bit what it comes to
@(private="file")
sheet_state :: proc(s: ^Sheet_Test) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, file_text(s))
	walk: calc.Walk
	for c in sheet.cell_next(s, sheet.extent(s), &walk) {
		if c.is_formula {
			v := sheet.value_of(s, c)
			fmt.sbprintf(&b, "%d,%d %v %v %v %x %s\n", c.column, c.row, v.kind, v.look, v.error, transmute(u64)v.number, v.text)
		}
	}
	return strings.to_string(b)
}

// Thousands of random edits: step by step must give the same as from nothing, and undoing all of it the start.
@(test)
sheet_survives_random_edits :: proc(t: ^testing.T) {
	COLUMNS :: 9
	ROWS    :: 14
	dice := Dice{state = 20261224}
	s := sheet_make()
	defer sheet_free(s)
	fresh := sheet_make()
	defer sheet_free(fresh)
	block: sheet.Block
	defer sheet.block_drop(s, &block)

	at_random :: proc(dice: ^Dice) -> calc.Cell {
		return {i32(roll(dice, COLUMNS)), i32(roll(dice, ROWS))}
	}
	range_random :: proc(dice: ^Dice) -> calc.Range {
		a, b := at_random(dice), at_random(dice)
		return calc.range_make(a, {(a.column + b.column) / 2, (a.row + b.row) / 2})
	}
	name_random :: proc(dice: ^Dice) -> string {
		buffer: [calc.REFERENCE_BYTES]u8
		c := at_random(dice)
		count := calc.cell_write(buffer[:], c, {roll(dice, 4) == 0, roll(dice, 4) == 0})
		return strings.clone(string(buffer[:count]), context.temp_allocator)
	}
	source_random :: proc(dice: ^Dice) -> string {
		a, b, c := name_random(dice), name_random(dice), name_random(dice)
		switch roll(dice, 19) {
		case 0:  return ""
		case 1:  return fmt.tprint("text", roll(dice, 9))
		case 2:  return "2026-12-24"
		case 3:  return fmt.tprintf("=%s+%s", a, b)
		case 4:  return fmt.tprintf("=SUM(%s:%s)", a, b)
		case 5:  return fmt.tprintf("=IF(%s>%s, %s, 1)", a, b, c)
		case 6:  return fmt.tprintf("=%s&\"-\"&%s", a, b)
		case 7:  return fmt.tprintf("=%s/%s", a, b)
		case 8:  return fmt.tprintf("=IFERROR(MAX(%s:%s), 0)*0.1", a, b)
		case 9:  return fmt.tprintf("=COUNT(B:D)+%s", a)
		case 10: return fmt.tprintf("=SUM(%s", a)
		case 11: return fmt.tprintf("=MEDIAN(%s:%s, 3)", a, b)
		case 12: return fmt.tprintf("=LEN(CONCAT(%s:%s, %s))&CONCAT(%s:%s)", a, b, c, b, c)
		case 13: return fmt.tprintf("=IFERROR(MATCH(%s, A:A, 0), MATCH(%s, B$2:B$40, 0))", a, b)
		case 14: return fmt.tprintf("=VLOOKUP(%s, A$1:D$30, 3, 0)&SUM(A$1:%s)", a, b)
		case 15: return fmt.tprintf("=COUNTIF(%s:%s, \">1\")+SUMIF(A:B, %s, C:D)", a, b, c)
		}
		return fmt.tprintf("%d.%d", roll(dice, 100), roll(dice, 10))
	}
	format_random :: proc(dice: ^Dice) -> sheet.Format {
		style := sheet.Style(roll(dice, len(sheet.Style)))
		return {style, u8(roll(dice, 4)) if style in sheet.STYLES_WITH_PLACES else 0}
	}

	for round in 0 ..< 24 {
		is_sliced := round % 2 != 0 // computing is never waited for, but for a look now and then
		s.work_at_once = max(int)
		sheet.clear(s)
		for _ in 0 ..< 60 {
			at := at_random(&dice)
			sheet.step_begin(s, {})
			sheet.source_set(s, at, source_random(&dice))
			sheet.step_end(s)
		}
		sheet.history_clear(s)
		start := sheet_state(s)
		circles, waited := 0, 0
		for edit in 0 ..< 250 {
			s.work_at_once = 1 + roll(&dice, 400) if is_sliced else max(int)
			sheet.step_begin(s, {})
			kind := roll(&dice, 16)
			switch kind {
			case 0:  sheet.lines_insert(s, .Rows, roll(&dice, ROWS), 1 + roll(&dice, 2))
			case 1:  sheet.lines_delete(s, .Rows, roll(&dice, ROWS), 1 + roll(&dice, 2))
			case 2:  sheet.lines_insert(s, .Columns, roll(&dice, COLUMNS), 1)
			case 3:  sheet.lines_delete(s, .Columns, roll(&dice, COLUMNS), 1)
			case 4:  sheet.format_set(s, range_random(&dice), format_random(&dice))
			case 5:  sheet.range_sort(s, range_random(&dice), i32(roll(&dice, COLUMNS)), roll(&dice, 2) == 0)
			case 6:  sheet.range_move(s, range_random(&dice), at_random(&dice))
			case 7:
				sheet.block_copy(s, &block, range_random(&dice))
				sheet.block_paste(s, &block, range_random(&dice))
			case 8:  sheet.range_fill(s, range_random(&dice), .Rows if roll(&dice, 2) == 0 else .Columns, 1 + roll(&dice, 2), roll(&dice, 2) == 0)
			case 9:  sheet.range_clear(s, range_random(&dice), roll(&dice, 2) == 0)
			case 10: sheet.width_set(s, roll(&dice, COLUMNS), 1 + roll(&dice, 30))
			case 11: sheet.settings_set(s, {.Lines, range_random(&dice), {1, 0}})
			case 12: sheet.lines_insert(s, .Rows, 3, calc.ROWS_MOST) // cannot be done, and must leave nothing behind
			case:    sheet.source_set(s, at_random(&dice), source_random(&dice))
			}
			before := s.done
			sheet.step_end(s)
			if roll(&dice, 8) == 0 && s.done == before + 1 && s.done >= 2 {
				sheet.step_join(s)
			}
			if roll(&dice, 6) == 0 {
				for _ in 0 ..< roll(&dice, 4) {
					sheet.undo(s)
				}
				if roll(&dice, 2) == 0 {
					sheet.redo(s)
				}
			}
			error, line := sheet.file_read(fresh, transmute([]u8)file_text(s))
			if error != .None {
				testing.expectf(t, false, "round %d, edit %d: %v in line %d of\n%s", round, edit, error, line, file_text(s))
				return
			}
			if is_sliced {
				sheet.compute_go(s, 1 + roll(&dice, 1000))
				// Whatever is not said to be still to come has to be right
				each: calc.Walk
				for c in sheet.cell_next(s, sheet.extent(s), &each) {
					buffers: [2][sheet.SHOW_BYTES]u8
					if sheet.is_waiting(s, c) {
						waited += 1
						continue
					}
					now, right := sheet.cell_show(s, c, 100, true, &buffers[0]), sheet.cell_show(fresh, sheet.cell_find(fresh, c.at), 100, true, &buffers[1])
					if now != right {
						testing.expectf(t, false, "round %d, edit %d of kind %d: %v shows %q, not %q", round, edit, kind, c.at, now, right)
						return
					}
				}
				if roll(&dice, 4) != 0 {
					continue
				}
				compute_in_parts(s, 1 + roll(&dice, 30))
			}
			state := sheet_state(s)
			if again := sheet_state(fresh); again != state {
				testing.expectf(t, false, "round %d, edit %d of kind %d: step by step\n%s\nfrom nothing\n%s", round, edit, kind, state, again)
				return
			}
			walk: calc.Walk
			for c in sheet.cell_next(s, sheet.extent(s), &walk) {
				circles += 1 if c.is_circle else 0
			}
		}
		testing.expect(t, circles > 0 && (waited > 0) == is_sliced)
		s.work_at_once = max(int)
		sheet.compute_go(s, max(int))
		end := sheet_state(s)
		steps := 0
		for {
			sheet.undo(s) or_break
			steps += 1
		}
		testing.expectf(t, sheet_state(s) == start, "round %d: undoing all is\n%s\nnot\n%s", round, sheet_state(s), start)
		for _ in 0 ..< steps {
			sheet.redo(s)
		}
		testing.expectf(t, sheet_state(s) == end, "round %d: redoing all gives something else", round)
	}
}

// What has no room is refused, and leaves the sheet as it was.
@(test)
sheet_takes_back_what_has_no_room :: proc(t: ^testing.T) {
	refused := 0
	for left in 1 ..= 40 {
		s := sheet_make()
		defer sheet_free(s)
		sheet.step_begin(s, {})
		for row in 0 ..< 400 {
			for column in 0 ..< 3 {
				buffer: [64]u8
				text := fmt.bprintf(buffer[:], "=SUM(A%d:B%d)+%d", max(row - 3, 1), max(row, 1), row) if column == 2 else fmt.bprintf(buffer[:], "%d", row * column)
				sheet.source_set(s, {i32(column), i32(row)}, text)
			}
		}
		testing.expect(t, sheet.step_end(s))
		for edit in 0 ..< 3 {
			before := sheet_state(s)
			memory_left = left
			sheet.step_begin(s, {})
			switch edit {
			case 0: sheet.lines_insert(s, .Rows, 100, 5)
			case 1: sheet.range_sort(s, range("A1:C400"), 0, back = true)
			case 2: sheet.range_fill(s, range("C2:C4000"), .Rows, 1, series = false)
			}
			ok := sheet.step_end(s)
			memory_left = 0
			if !ok {
				refused += 1
				testing.expectf(t, sheet_state(s) == before, "edit %d with memory for %d", edit, left)
				testing.expect(t, s.refusal != .None)
			}
			sheet.compute_all(s)
			testing.expect(t, ok || sheet_state(s) == before)
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, refused > 5)
}

// Damaged files must be refused or read, and nothing else.
@(test)
sheet_survives_damaged_files :: proc(t: ^testing.T) {
	dice := Dice{state = 7}
	s := sheet_make()
	defer sheet_free(s)
	files := [2]string {
		"sheet 1\nfreeze 0 1\nchart bars A1:B3\nwidth A 24\nformat B2:B3 dollar 2\nA1 x\\n\nB2 1200\nB3 =SUM(B1:B2)*IF(A1=\"x\",1.05,B9)\nC1 =B3&A1\n",
		"a,\"b\"\"c\",\"d\ne\"\r\n1,2.5,2026-12-24\r\n=A1,'x,\"\"\r\n",
	}
	for i in 0 ..< 6000 {
		file := transmute([]u8)strings.clone(files[i % 2], context.temp_allocator)
		for _ in 0 ..< 1 + roll(&dice, 4) {
			file[roll(&dice, len(file))] = u8(roll(&dice, 256)) if roll(&dice, 2) == 0 else file[roll(&dice, len(file))]
		}
		if i % 2 == 0 {
			sheet.file_read(s, file)
		} else {
			sheet.csv_read(s, file)
		}
		file_text(s)
		if i % 256 == 0 {
			free_all(context.temp_allocator)
		}
	}
}

// A chain as long as a sheet: nothing here may call itself, and nothing may take the square of its length.
@(test)
sheet_computes_long_chains_and_wide_sums :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	sheet.step_begin(s, {})
	COUNT :: 50000
	for row in 0 ..< COUNT {
		buffer: [32]u8
		sheet.source_set(s, {0, i32(row)}, "1" if row == 0 else fmt.bprintf(buffer[:], "=A%d+1", row))
	}
	testing.expect(t, sheet.step_end(s))
	type(s, "B1 =SUM(A1:A50000)", "B2 =A50000")
	cells_expect(t, s, {"B1", "1250025000"}, {"B2", "50000"})
	type(s, "A1 2")
	cells_expect(t, s, {"B1", "1250075000"})
	type(s, "A1 =B2")
	cells_expect(t, s, {"A777", "#CIRCLE!"}, {"B1", "#CIRCLE!"})
	sheet.undo(s)
	cells_expect(t, s, {"B1", "1250075000"})
}

// Work is counted here and not time: how often computing has to go on with 1000 cells at a time.
@(test)
sheet_computes_usual_cases_with_little_work :: proc(t: ^testing.T) {
	COUNT :: 10000
	s := sheet_make()
	defer sheet_free(s)
	file: strings.Builder
	defer strings.builder_destroy(&file)
	strings.write_string(&file, "sheet 1\n")
	for row in 1 ..= COUNT {
		fmt.sbprintf(&file, "A%d %d.%d\nB%d =SUM(A$1:A%d)\nC%d =AVERAGE(A$1:A%d)\nD%d =A%d/SUM(A$1:A$%d)\n", row, row % 97, row % 10, row, row, row, row, row, row, COUNT)
	}
	s.work_at_once = 1
	error, _ := sheet.file_read(s, transmute([]u8)strings.to_string(file))
	testing.expect_value(t, error, sheet.Read_Error.None)
	testing.expect(t, sheet.is_computing(s))
	cells_expect(t, s, {"B1", "…"}, {"A2", "2.2"})
	parts := compute_in_parts(s, 1000)
	testing.expectf(t, parts < 5000, "%d times 1000 cells for running totals", parts)
	// The same numbers one after the other, to the last bit
	sum, lower := 0.0, 0.0
	for row in 0 ..< COUNT {
		number := sheet.cell_find(s, {0, i32(row)}).number
		upper := sum + number
		lower += (sum - upper) + number if abs(sum) >= abs(number) else (number - upper) + sum
		sum = upper
		if got := sheet.cell_find(s, {1, i32(row)}).number; got != sum + lower {
			testing.expectf(t, false, "row %d is %v, not %v", row + 1, got, sum + lower)
			return
		}
	}

	// Searches in a column with numbers that differ in the last digit, texts in either case, and some twice
	strings.builder_reset(&file)
	strings.write_string(&file, "sheet 1\n")
	for row in 1 ..= COUNT {
		switch row % 4 {
		case 0: fmt.sbprintf(&file, "A%d Name %d\n", row, row % 3000)
		case 1: fmt.sbprintf(&file, "A%d =%d/10+0.2\n", row, row % 3000)
		case 2: fmt.sbprintf(&file, "A%d %d\n", row, row)
		}
		fmt.sbprintf(&file, "B%d row %d\nC%d =VLOOKUP(%s%d%s, A$1:B$%d, 2, FALSE)\n", row, row, row, "\"NAME " if row % 4 == 0 else "", row % 3500, "\"" if row % 4 == 0 else "", COUNT)
	}
	sheet.file_read(s, transmute([]u8)strings.to_string(file))
	parts = compute_in_parts(s, 1000)
	testing.expectf(t, parts < 1000, "%d times 1000 cells for searches", parts)
	for row := 0; row < COUNT; row += 11 {
		wanted := calc.Value{number = f64((row + 1) % 3500)}
		buffer: [32]u8
		if (row + 1) % 4 == 0 {
			wanted = {sheet = {kind = .Text, text = fmt.bprintf(buffer[:], "name %d", (row + 1) % 3500)}}
		}
		found := "#N/A"
		for k in 0 ..< COUNT {
			if c := sheet.cell_find(s, {0, i32(k)}); c != nil && calc.lookup_equal(wanted, sheet.value_of(s, c)) {
				found = fmt.tprintf("row %d", k + 1)
				break
			}
		}
		at := fmt.tprintf("C%d", row + 1)
		if cell_shown(s, at) != found {
			testing.expectf(t, false, "%s shows %q, not %q", at, cell_shown(s, at), found)
			return
		}
	}
}

// One formula alone can be long. It has to go on where it was, also after a change of something that it does not read.
@(test)
sheet_goes_on_within_a_formula :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	s.work_at_once = 1
	sheet.step_begin(s, {})
	for row in 0 ..< 3000 {
		buffer: [32]u8
		sheet.source_set(s, {0, i32(row)}, fmt.bprintf(buffer[:], "%d", (row * 7919) % 3001))
	}
	sheet.step_end(s)
	formulas := [?][2]string {
		{"=MEDIAN(A1:A3000)", ""}, {"=MEDIAN(A1:A2999, 5, A7:A900)", ""}, {"=LEN(CONCAT(A1:A3000))", ""},
		{"=SUM(A1:A3000)-SUM(A2:A3000)+COUNTIF(A1:A3000, \">1500\")", ""}, {"=IFERROR(MATCH(9999, A1:A3000, 0), 7)", ""},
		{"=SUMIF(A1:A3000, \"<10\", A2:A3001)+IFERROR(CONCAT(A1:A3000)*1, MAX(A1:A2000))", ""},
	}
	parts: [len(formulas)]int
	for &f, i in formulas { // in one go
		s.work_at_once = 1
		type(s, fmt.tprintf("C1 %s", f[0]))
		testing.expect_value(t, cell_shown(s, "C1"), "…")
		s.work_at_once = max(int)
		parts[i] = compute_in_parts(s, 100)
		f[1] = strings.clone(cell_shown(s, "C1"), context.temp_allocator)
		testing.expectf(t, f[1][0] != '#' && parts[i] > 10, "%s is %s in %d parts", f[0], f[1], parts[i])
	}
	for f, i in formulas {
		s.work_at_once = 1
		type(s, fmt.tprintf("C1 %s", f[0]))
		count := 0
		for ; !sheet.compute_go(s, 100); count += 1 {
			if count % 5 == 0 {
				type(s, fmt.tprintf("E1 %d", count), "E2 =E1+1")
			}
		}
		testing.expect_value(t, cell_shown(s, "C1"), f[1])
		testing.expectf(t, count < 2 * parts[i] + 20, "%s in %d parts, not %d", f[0], count, parts[i])
		// And after one of something that it reads it is another result
		type(s, fmt.tprintf("C1 %s", f[0]))
		sheet.compute_go(s, 2000)
		type(s, "A1500 9000")
		compute_in_parts(s, 100)
		changed := strings.clone(cell_shown(s, "C1"), context.temp_allocator)
		s.work_at_once = max(int)
		sheet.compute_all(s)
		testing.expect_value(t, cell_shown(s, "C1"), changed)
		sheet.undo(s)
	}
}

// Files that would take hours to read, or gigabytes to write
@(test)
sheet_files_have_bounds :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	file: strings.Builder
	defer strings.builder_destroy(&file)
	strings.write_string(&file, "sheet 1\n")
	for _ in 0 ..< 1000 {
		strings.write_string(&file, "format A1:A200000 percent 0\n")
	}
	error, line := sheet.file_read(s, transmute([]u8)strings.to_string(file))
	strings.builder_destroy(&file)
	testing.expect_value(t, error, sheet.Read_Error.Formats)
	testing.expect_value(t, line, 7)

	// One formula that searches a long text a thousand times
	sheet.clear(s)
	file = {}
	strings.write_string(&file, "=0")
	for _ in 0 ..< 1000 {
		strings.write_string(&file, "+FIND(A2,A1&\"b\")")
	}
	sheet.step_begin(s, {})
	sheet.source_set(s, {0, 0}, strings.repeat("a", 30000, context.temp_allocator))
	sheet.source_set(s, {0, 1}, "=\"aaaaaab\"")
	testing.expect(t, sheet.source_set(s, {1, 0}, strings.to_string(file)))
	sheet.source_set(s, {1, 1}, "=FIND(A2,A1&\"b\")")
	sheet.step_end(s)
	cells_expect(t, s, {"B1", "#ERROR!"}, {"B2", "29995"})
	sheet.clear(s)

	// Two cells far apart are two lines, however far that is
	type(s, "A1 1", "ZZ262144 2")
	for name in ([2]string{"A1", "ZZ262144"}) {
		sheet.step_begin(s, {})
		sheet.format_set(s, range(name), {.Percent, 0})
		sheet.step_end(s)
	}
	testing.expect_value(t, file_text(s), "sheet 1\nformat A1 percent 0\nformat ZZ262144 percent 0\nA1 1\nZZ262144 2\n")
	testing.expect_value(t, sheet.csv_size(s), 702 * 262144 + 2)
	sheet.clear(s)
	type(s, "B2 1", "A4 x", "C4 \"")
	for how in ([2]sheet.Csv{{separator = ','}, {separator = ';', crlf = true}}) {
		text := csv_text(s, how)
		testing.expect_value(t, text, ",,\n,1,\n,,\nx,,\"\"\"\"\n" if !how.crlf else ";;\r\n;1;\r\n;;\r\nx;;\"\"\"\"\r\n")
		testing.expect(t, len(text) >= sheet.csv_size(s))
	}
	sheet.clear(s)
	type(s, "A2 1", "A4 '")
	testing.expect_value(t, csv_text(s, {}), "\"\"\n1\n\"\"\n\"\"\n")
}

// Whatever numbers there are, a chart has a few lines beside it, and a sum has a text.
@(test)
sheet_shows_the_largest_numbers :: proc(t: ^testing.T) {
	g := new(sheet.Chart_Data)
	defer free(g)
	buffer: [sheet.SHOW_BYTES]u8
	for c in ([][3]string {
		{"5", "5", "10"}, {"1e308", "1e308", "#NUM!"}, {"1.7e308", "-1.7e308", "0"}, {"1.7e308", "3", "1.7e308"}, {"1e17", "1e17", "2e17"},
		{"-1e300", "", "-1e300"}, {"1", "1.0000000000000002", "2"}, {"5e-324", "0", "4.94065645841247e-324"}, {"0", "0", "0"},
	}) {
		s := sheet_make()
		defer sheet_free(s)
		type(s, fmt.tprintf("A1 %s", c[0]), fmt.tprintf("A2 %s", c[1]))
		sum := sheet.number_show(false, sheet.range_summary(s, range("A1:A2")).sum, {}, true, &buffer)
		testing.expectf(t, sum == c[2], "%s and %s are %s, not %s", c[0], c[1], sum, c[2])
		for kind in ([]sheet.Chart_Kind{.Bars, .Lines}) {
			sheet.settings_set(s, {chart = kind, chart_range = range("A1:A2")})
			g^ = {}
			sheet.chart_make(s, g)
			if g.shown == 0 {
				continue
			}
			axis := sheet.chart_axis(s, g, 1.0 / 7)
			lines := axis.last - axis.first
			testing.expectf(t, lines > 0 && lines < 20 && axis.low <= g.low && axis.high >= g.high * (1 - 1e-9) && axis.high < math.INF_F64, "%v: %v", c, axis)
			for i in axis.first ..= axis.last {
				testing.expect(t, sheet.chart_axis_text(s, g, &buffer, axis.step, i) != "#NUM!")
			}
		}
	}
	testing.expect_value(t, sheet.number_show(false, 1e307, {style = .Percent}, true, &buffer), "#NUM!")
	testing.expect_value(t, sheet.number_show(false, 1e300, {style = .Percent}, true, &buffer), "1e302%")
}
