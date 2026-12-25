package tests

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:calc"

// Formulas and what they come to. The numbers are those that other spreadsheets show, or that a definition gives.

FEW_COLUMNS :: 6
FEW_ROWS    :: 8

// A sheet of a few cells that are only read
Few_Cells :: struct {
	using cells: calc.Cells,
	values:      [FEW_ROWS][FEW_COLUMNS]calc.Value,
	room:        [4096]u8,
}

few_cells_make :: proc(f: ^Few_Cells, rows: []string) {
	f.read = proc "contextless" (cells: ^calc.Cells, at: calc.Cell, tab: i32) -> calc.Value {
		f := (^Few_Cells)(cells)
		if tab == 1 { // the other sheet, "It's 2", has 101 to 108 in A and 201 to 208 in B
			return {number = f64(100 * at.column + at.row + 101)} if at.column < 2 && at.row < FEW_ROWS else {sheet = {kind = .Blank}}
		}
		if at.column >= FEW_COLUMNS || at.row >= FEW_ROWS {
			return {sheet = {kind = .Blank}}
		}
		return f.values[at.row][at.column]
	}
	f.tab_find = proc "contextless" (cells: ^calc.Cells, prefix: string) -> i32 {
		return 1 if prefix == "'It''s 2'!" || prefix == "Other!" else 0 if prefix == "This!" else -1
	}
	f.next = proc "contextless" (cells: ^calc.Cells, r: calc.Area, walk: ^calc.Walk) -> (value: calc.Value, at: calc.Cell, ok: bool) {
		if !walk.started {
			walk.at, walk.started = r.first, true
		}
		for walk.row <= min(r.last.row, FEW_ROWS - 1) {
			at = walk.at
			walk.column += 1
			if walk.column > r.last.column {
				walk.at = {r.first.column, walk.row + 1}
			}
			if value = cells->read(at, r.tab); value.kind != .Blank {
				return value, at, true
			}
		}
		return
	}
	f.texts = f.room[:]
	f.now = 46380.75
	for &row in f.values {
		for &value in row {
			value = {sheet = {kind = .Blank}}
		}
	}
	for row, y in rows {
		parts := strings.split(row, "|", context.temp_allocator)
		for part, x in parts {
			if part == "!" {
				f.values[y][x] = calc.error_value(.Zero_Division)
			} else if part != "" {
				f.values[y][x] = calc.input_read(part)
			}
		}
	}
}

formula_text :: proc(f: ^Few_Cells, text: string) -> string {
	f.used = 0
	value, _, _ := calc.evaluate(text, {cells = f})
	buffer: [calc.FORMAT_BYTES]u8
	return fmt.tprintf("%s", calc.value_text(&buffer, value))
}

@(test)
calc_formulas_give_known_results :: proc(t: ^testing.T) {
	f := new(Few_Cells, context.temp_allocator)
	few_cells_make(f, {
		"1|10|apple|2026-01-31|0.1|TRUE",
		"2|20|pear|2026-02-28|0.2|",
		"3|30|Apple|2024-02-29|0.3|FALSE",
		"4|40|fig|14:30|-0.6|",
		"|50|||!|",
		"6|60|x y  z|2026-12-24 18:00||",
	})
	cases := [][2]string {
		// Values and order of operators
		{"1+2*3", "7"}, {"-2^2", "-4"}, {"2^3^2", "512"}, {"10%", "0.1"}, {"200*5%", "10"}, {"(1+2)*3", "9"}, {"7/2", "3.5"},
		{"0.1+0.2=0.3", "TRUE"}, {"0.1+0.2-0.3", "0"}, {"1=1=TRUE", "TRUE"}, {"2>1", "TRUE"}, {"2<=1", "FALSE"}, {"1<>2", "TRUE"},
		{"1&2+3", "15"}, {"\"a\"&\"b\"\"c\"", "ab\"c"}, {"\"Ab\"=\"aB\"", "TRUE"}, {"\"a\"<\"b\"", "TRUE"}, {"1<\"a\"", "TRUE"},
		// Cells
		{"A1+B2", "21"}, {"$A$1+b$2", "21"}, {"A5+1", "1"}, {"A5=0", "TRUE"}, {"A5=\"\"", "TRUE"}, {"A5&\"x\"", "x"}, {"C1", "apple"},
		{"C1+1", "#VALUE!"}, {"E5+1", "#DIV/0!"}, {"A1:A3+1", "#VALUE!"}, {"A1:A3", "#VALUE!"}, {"#REF!+1", "#REF!"}, {"AAA1", "#REF!"},
		{"#N/A", "#N/A"}, {"#DIV/0!+1", "#DIV/0!"}, {"IFERROR(#n/a, 3)", "3"}, {"IF(A1>5, #NUM!, 7)", "7"}, {"ISERROR(#NAME?)&#VALUE!", "#VALUE!"},
		{"F1+1", "2"}, {"1/0", "#DIV/0!"}, {"0^-1", "#DIV/0!"}, {"(-1)^0.5", "#NUM!"}, {"1e308*10", "#NUM!"},
		// Totals
		{"SUM(A1:A6)", "16"}, {"SUM(B2:B4)*1.2", "108"}, {"sum(a1:a3, 4, B1)", "20"}, {"SUM(A1;A2)", "3"}, {"SUM(E1:E4)", "0"}, {"SUM(C1:C4)", "0"},
		{"SUM(E1:E6)", "#DIV/0!"}, {"SUM(\"x\")", "#VALUE!"}, {"SUM(B:B)", "210"}, {"AVERAGE(A1:A6)", "3.2"}, {"AVERAGE(C1:C3)", "#DIV/0!"},
		{"MIN(A1:B6)", "1"}, {"MAX(A1:B6, 99)", "99"}, {"MIN(E1:E4)", "-0.6"}, {"COUNT(A1:F6)", "20"}, {"COUNTA(A1:F6)", "28"}, {"COUNTA(A5)", "0"},
		{"MEDIAN(A1:A6)", "3"}, {"MEDIAN(A1:A4)", "2.5"}, {"MEDIAN(5, 1, 9)", "5"}, {"MEDIAN(E1:E4)", "0.15"}, {"MEDIAN(1e308, 1.4e308)", "1.2e308"}, {"PRODUCT(A1:A4)", "24"},
		{"ROUND(STDEV(2,4,4,4,5,5,7,9), 6)", "2.13809"}, {"AND(A1>0, A2>0)", "TRUE"}, {"OR(A1>5, A2>5)", "FALSE"}, {"MAX(D1:D3)", "2026-02-28"},
		{"CONCAT(A1, \"-\", C1:C2, F1)", "1-applepearTRUE"}, {"CONCAT(CONCAT(\"a\",\"b\"),CONCAT(\"c\",1))", "abc1"},
		// Choices
		{"IF(A1>0, \"yes\", 1/0)", "yes"}, {"IF(A1>5, 1/0, 7)", "7"}, {"IF(A1>5, 1)", "FALSE"}, {"IF(E5, 1, 2)", "#DIV/0!"}, {"IF(C1, 1, 2)", "#VALUE!"},
		{"IFERROR(1/0, \"none\")", "none"}, {"IFERROR(5, 1/0)", "5"}, {"NOT(A1=1)", "FALSE"}, {"ISBLANK(A5)", "TRUE"}, {"ISNUMBER(C1)", "FALSE"},
		{"ISERROR(E5)", "TRUE"}, {"IF(A1=1, IF(A2=2, \"both\", \"one\"), \"none\")", "both"},
		// Conditions
		{"COUNTIF(A1:A6, \">2\")", "3"}, {"COUNTIF(C1:C6, \"apple\")", "2"}, {"COUNTIF(A1:A6, 3)", "1"}, {"COUNTIF(A1:A6, \"\")", "1"},
		{"COUNTIF(C1:C6, \"<>apple\")", "4"}, {"SUMIF(C1:C6, \"apple\", B1:B6)", "40"}, {"SUMIF(A1:A6, \">=3\")", "13"}, {"AVERAGEIF(A1:A6, \"<3\", B1:B6)", "15"},
		{"COUNTIF(D1:D6, \">=2026-01-01\")", "3"},
		// Search
		{"INDEX(A1:B6, 2, 2)", "20"}, {"INDEX(B1:B6, 9)", "#REF!"}, {"MATCH(\"pear\", C1:C6, 0)", "2"}, {"MATCH(7, A1:A6, 0)", "#N/A"},
		{"MATCH(1, A1:A6, 1)", "#N/A"}, {"VLOOKUP(3, A1:C6, 3, FALSE)", "Apple"}, {"VLOOKUP(9, A1:C6, 3, 0)", "#N/A"}, {"VLOOKUP(3, A1:C6, 4, 0)", "#REF!"},
		{"ROWS(A1:B6)", "6"}, {"COLUMNS(A1:B6)", "2"},
		// Numbers
		{"ROUND(2.675, 2)", "2.68"}, {"ROUND(1.005, 2)", "1.01"}, {"ROUND(-2.5)", "-3"}, {"ROUND(1234.5, -2)", "1200"}, {"ROUND(0.4)", "0"},
		{"ROUNDUP(2.101, 1)", "2.2"}, {"ROUNDUP(0.0001, 0)", "1"}, {"ROUNDDOWN(-2.99, 0)", "-2"}, {"INT(-1.5)", "-2"}, {"INT(3)", "3"}, {"INT((0.1+0.7)*10)", "8"},
		{"MOD(-3, 2)", "1"}, {"MOD(3, -2)", "-1"}, {"MOD(3, 0)", "#DIV/0!"}, {"POWER(2, 10)", "1024"}, {"LOG(100)", "2"}, {"ROUND(LOG(8, 2), 9)", "3"},
		{"LOG10(1000)", "3"}, {"ABS(-4)", "4"}, {"SQRT(-1)", "#NUM!"}, {"SQRT(16)", "4"}, {"ROUND(PI(), 4)", "3.1416"}, {"SIGN(-3)", "-1"},
		{"ROUND(PMT(5%/12, 360, 200000), 2)", "-1073.64"}, {"PMT(0, 10, 1000)", "-100"},
		// Texts
		{"LEN(\"Grüße\")", "5"}, {"LEFT(\"Grüße\", 3)", "Grü"}, {"RIGHT(\"Grüße\", 2)", "ße"}, {"MID(\"Grüße\", 3, 2)", "üß"}, {"UPPER(\"aé1\")", "AÉ1"},
		{"LOWER(\"AÉ1\")", "aé1"}, {"TRIM(\"  a   b \")", "a b"}, {"FIND(\"b\", \"abcb\")", "2"}, {"FIND(\"b\", \"abcb\", 3)", "4"}, {"FIND(\"x\", \"abc\")", "#N/A"},
		{"SUBSTITUTE(\"a-b-c\", \"-\", \"+\")", "a+b+c"}, {"FIXED(1234.567)", "1,234.57"}, {"FIXED(-0.001, 1)", "0.0"}, {"VALUE(\"1,234.5\")", "1234.5"},
		{"VALUE(\"x\")", "#VALUE!"}, {"RIGHT(\"abc\", 9)", "abc"},
		// Dates
		{"D1+1", "2026-02-01"}, {"D1-D2", "-28"}, {"D2-D1", "28"}, {"YEAR(D3)", "2024"}, {"MONTH(D3)", "2"}, {"DAY(D3)", "29"}, {"WEEKDAY(DATE(2026,12,24))", "5"},
		{"WEEKDAY(DATE(2026,12,24), 2)", "4"}, {"DATE(2026, 14, 1)", "2027-02-01"}, {"DATE(2026, 3, 0)", "2026-02-28"}, {"EDATE(D1, 1)", "2026-02-28"},
		{"EDATE(D3, 12)", "2025-02-28"}, {"TODAY()", "2026-12-24"}, {"NOW()", "2026-12-24 18:00"}, {"D1&\"\"", "2026-01-31"}, {"HOUR(D4)", "14"}, {"MINUTE(D4)", "30"},
		{"D4+D4", "29:00"}, {"D4*24", "14.5"}, {"D1+D4", "2026-01-31 14:30"}, {"DATE(1900,3,1)+0-DATE(1899,12,30)", "61"}, {"D6-D1-0", "327.75"},
		{"D1>DATE(2025,1,1)", "TRUE"}, {"DATE(1969,7,20)", "1969-07-20"},
		// Cells of another sheet
		{"Other!A1", "101"}, {"'It''s 2'!$B$2+A1", "203"}, {"This!A2", "2"}, {"Gone!A2", "#NAME?"}, {"Other!#REF!", "#REF!"}, {"-Other!A1^1", "-101"},
		{"SUM(Other!A1:A3, A1:A3)", "312"}, {"SUM(A1:A3, Other!A1:A3)", "312"}, {"SUM(Other!A:A)", "836"}, {"MEDIAN(Other!A1:A3)", "102"}, {"MEDIAN(A1:A3, Other!A1:A2)", "3"},
		{"SUMIF(A1:A3, \">1\", Other!A1:A3)", "205"}, {"SUMIF(Other!A1:A3, \">101\", A1:A3)", "5"}, {"COUNTIF(Other!B1:B3, \">201\")", "2"},
		{"VLOOKUP(102, Other!A1:B8, 2, 0)", "202"}, {"INDEX(Other!A1:B8, 3, 2)", "203"}, {"MATCH(103, Other!A:A, 0)", "3"}, {"CONCAT(Other!A1:B1, \"x\")", "101201x"},
		{"IFERROR(Gone!A1, 5)", "5"}, {"COUNT(Gone!A:A)", "0"}, {"Gone!#REF!", "#REF!"}, {"SUM(Gone!A:A)", "#NAME?"}, {"ROWS(Other!A1:A4)", "4"},
	}
	for c in cases {
		testing.expectf(t, formula_text(f, c[0]) == c[1], "%s gives %q, not %q", c[0], formula_text(f, c[0]), c[1])
	}
}

@(test)
calc_formulas_name_a_mistake_and_its_place :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		error: calc.Error,
		at:    int,
	}
	for c in ([]Case {
		{"", .Unfinished, 0}, {"1+", .Unfinished, 2}, {"SUM(A1", .Unclosed, 6}, {"SUM(A1:A2", .Unclosed, 9}, {"SUM()", .Arguments, 0}, {"PI(1)", .Arguments, 0}, {"PI()", .None, 0}, {"IF(1)", .Arguments, 0},
		{"IF(1,2,3,4)", .Arguments, 0}, {"FOO(1)", .Unknown_Name, 0}, {"1+foo", .Unknown_Name, 2}, {"SUM 1", .No_Argument, 4}, {"\"abc", .Unclosed, 0},
		{"1 2", .Unexpected, 2}, {"A1 A2", .Unexpected, 3}, {"@", .Unexpected, 0}, {"(1", .Unclosed, 0}, {"1)", .Unexpected, 1}, {"IF(1,,2)", .Unexpected, 5},
		{"IF(FALSE, foo, 2)", .Unknown_Name, 10}, {"'a b'!A1", .None, 0}, {"'a b' !A1", .Unexpected, 0}, {"'a b!A1", .Unexpected, 0}, {"''!A1", .Unexpected, 0},
		{"Costs!", .Unknown_Name, 0}, {"Größe!A1", .None, 0}, {"Größe", .Unknown_Name, 0}, {"Costs!A1:B2", .None, 0}, {"2026!A1", .Unexpected, 4}, {"'2026'!A1", .None, 0},
	}) {
		error, at := calc.formula_check(c.text)
		testing.expectf(t, error == c.error && at == c.at, "%q: %v at %d", c.text, error, at)
	}
	// As deep as it gets, and one deeper
	for depth in ([]int{31, 200}) {
		text := strings.concatenate({strings.repeat("SUM(", depth, context.temp_allocator), "1", strings.repeat(")", depth, context.temp_allocator)}, context.temp_allocator)
		error, _ := calc.formula_check(text)
		testing.expect_value(t, error, calc.Error.None if depth < calc.DEPTH_MOST else .Too_Deep)
	}
}

@(test)
calc_takes_only_clear_input_for_numbers :: proc(t: ^testing.T) {
	buffer: [calc.FORMAT_BYTES]u8
	for c in ([][2]string {
		{"12", "12"}, {" 12 ", "12"}, {"-1.5", "-1.5"}, {"+3", "3"}, {".5", "0.5"}, {"5.", "5"}, {"1,234", "1234"}, {"1,234,567.89", "1234567.89"},
		{"1e3", "1000"}, {"2.5E-3", "0.0025"}, {"50%", "0.5"}, {"$1,200.50", "1200.5"}, {"-$5", "-5"}, {"€ 5", "5"}, {"5 €", "5"}, {"$-5", "-5"},
		{"true", "TRUE"}, {"0.1", "0.1"}, {"0", "0"}, {"0.10", "0.1"}, {"2026-12-24", "2026-12-24"}, {"24.12.2026", "2026-12-24"}, {"1.2.2026", "2026-02-01"},
		{"2026-12-24 08:05", "2026-12-24 08:05"}, {"2026-12-24T08:05:09", "2026-12-24 08:05:09"}, {"8:05", "08:05"}, {"2:30 PM", "14:30"}, {"12:00am", "00:00"},
		{"31:15", "31:15"}, {"123456789012345", "123456789012345"},
	}) {
		value := calc.input_read(c[0])
		testing.expectf(t, value.kind != .Text && calc.value_text(&buffer, value) == c[1], "%q is %v", c[0], value)
	}
	for text in ([]string {
		"", "abc", "007", "+49 30 123", "1,23", "1,2345", "12,34,567", "1234567890123456", "1.2.3", "03/04/2026", "2026-02-30", "2026-1-2", "29.2.2025", "25:61",
		"13:00 PM", "1 2", "1e", "--5", "$", "5%%", "0x10", "1-2", "A1", "=1", "1,234,", "NaN", "inf", "1e999", "tru",
	}) {
		value := calc.input_read(text)
		testing.expectf(t, value.kind == .Text && value.text == text, "%q is a text, not %v", text, value)
	}
	testing.expect_value(t, calc.input_read("1.234,5", comma = true).number, 1234.5)
	testing.expect_value(t, calc.input_read("0,1", comma = true).number, 0.1)
}

@(test)
calc_dates_go_both_ways :: proc(t: ^testing.T) {
	day_before := [3]int{0, 12, 31}
	for number in calc.DATE_LEAST ..= calc.DATE_MOST {
		date, ok := calc.number_date(number)
		back, back_ok := calc.date_number(date[0], date[1], date[2])
		if !ok || !back_ok || back != number || date == day_before {
			testing.expectf(t, false, "%d is %v", number, date)
			return
		}
		day_before = date
	}
	_, ok := calc.number_date(calc.DATE_MOST + 1)
	testing.expect(t, !ok)
}

@(test)
calc_numbers_fit_their_room :: proc(t: ^testing.T) {
	buffer: [calc.FORMAT_BYTES]u8
	Case :: struct {
		number:  f64,
		columns: int,
		text:    string,
	}
	for c in ([]Case {
		{1.0 / 3, 6, "0.3333"}, {-1.0 / 3, 6, "-0.333"}, {123456.789, 8, "123456.8"}, {123456.789, 6, "123457"}, {1234567, 6, "1.23e6"}, {1234567, 4, "1e6"},
		{1234567, 2, ""}, {0.00001234, 7, "1.23e-5"}, {2, 1, "2"}, {99.99, 4, "100"},
	}) {
		testing.expectf(t, calc.number_fit(&buffer, c.number, c.columns) == c.text, "%v is %q", c.number, calc.number_fit(&buffer, c.number, c.columns))
	}
	Fixed :: struct {
		number:  f64,
		places:  int,
		grouped: bool,
		text:    string,
	}
	for c in ([]Fixed {
		{1234567.891, 2, true, "1,234,567.89"}, {0.5, 0, false, "1"}, {1.005, 2, false, "1.01"}, {-0.004, 2, false, "0.00"}, {-1234.5, 1, true, "-1,234.5"},
		{123456789012345678, 2, true, "123,456,789,012,346,000.00"}, {999.999, 2, true, "1,000.00"}, {0, 3, false, "0.000"}, {0.007, 2, false, "0.01"}, {100, 0, true, "100"},
	}) {
		testing.expectf(t, calc.number_fixed(&buffer, c.number, c.places, c.grouped) == c.text, "%v is %q", c.number, calc.number_fixed(&buffer, c.number, c.places, c.grouped))
	}
	// What is not finite is shown as an error, and ends.
	for number in ([]f64{math.INF_F64, -math.INF_F64, math.nan_f64()}) {
		testing.expect_value(t, calc.number_format(&buffer, number), "#NUM!")
		testing.expect_value(t, calc.number_fixed(&buffer, number, 2, true), "#NUM!")
		testing.expect_value(t, calc.exponent_format(&buffer, number, 3), "#NUM!")
		calc.number_fit(&buffer, number, 3)
		calc.number_round(number, 2, .Up)
	}
	testing.expect_value(t, calc.time_text(buffer[:], 14.5 / 24, hour_24 = false), "2:30 PM")
	testing.expect_value(t, calc.time_text(buffer[:], 0, hour_24 = false), "12:00 AM")
}

@(test)
calc_finds_the_references_in_a_formula :: proc(t: ^testing.T) {
	wanted := []string{"A1:$B$2", "D4", "E:$F", "#REF!", "ZZ262144", "#REF!", "G7"}
	at, found := 0, 0
	text := `SUM(a1:$B$2)+LOG10(3)+"C3"&D4*1e5+E:$F-#REF!+1e-5*ZZ262144+AAA1+TRUE+G7`
	for {
		r, start, ok := calc.reference_next(text, &at)
		if !ok {
			break
		}
		buffer: [calc.REFERENCE_BYTES]u8
		testing.expect_value(t, calc.reference_write(&buffer, r), wanted[found])
		testing.expect_value(t, start + r.count, at)
		found += 1
	}
	testing.expect_value(t, found, 7)

	// With the name of a sheet in front of it
	Case :: struct {
		text, prefix, name, cells: string,
	}
	for c in ([]Case {
		{"1+Costs!B2*2", "Costs!", "Costs", "B2"}, {"SUM('Year 2026'!$B$2:C9)", "'Year 2026'!", "Year 2026", "$B$2:C9"}, {"'It''s'!A:A", "'It''s'!", "It's", "A:A"},
		{"Sheet1!A1", "Sheet1!", "Sheet1", "A1"}, {"'B2'!A1", "'B2'!", "B2", "A1"}, {"Größe!A1", "Größe!", "Größe", "A1"}, {"-a.b_1!A1", "a.b_1!", "a.b_1", "A1"},
		{"\"'x'!A1\"&'!'!A1", "'!'!", "!", "A1"}, {"Jan!#REF!", "Jan!", "Jan", "#REF!"}, {"'true'!A1", "'true'!", "true", "A1"},
	}) {
		at = 0
		r, start, ok := calc.reference_next(c.text, &at)
		prefix := c.text[start:][:r.prefix]
		testing.expectf(t, ok && prefix == c.prefix && start + r.count == at, "%q has %v at %d", c.text, r, start)
		buffer: [calc.REFERENCE_BYTES]u8
		testing.expect_value(t, calc.reference_write(&buffer, r), c.cells)
		name: [32]u8
		count := 0
		for place := 0; count < len(name); count += 1 {
			name[count] = calc.prefix_byte(prefix, &place) or_break
		}
		testing.expect_value(t, string(name[:count]), c.name)
		into: [64]u8
		testing.expect_value(t, calc.prefix_write(into[:], c.name), c.prefix)
	}
}

// -- Anything --

@(private="file")
Dialect :: struct {
	d:      Dice,
	b:      strings.Builder,
	mode:   calc.Mode,
	width:  uint,
	signed: bool,
	error:  calc.Error, // the first one that the text comes to
}

// The number that the lower bits of x are
@(private="file")
wrapped :: proc(g: ^Dialect, x: i128) -> i128 {
	low := x & (1 << g.width - 1)
	return low - 1 << g.width if g.signed && low >> (g.width - 1) != 0 else low
}

// Writes an expression, with only the parentheses that it needs, and works it out as the compiler does the same.
@(private="file")
expression_write :: proc(g: ^Dialect, depth, least: int) -> (whole: i128, number: f64) {
	Known :: struct {
		text:  string,
		level: int,
	}
	@(static, rodata) STANDARD := []Known{{"+", 5}, {"-", 5}, {"*", 6}, {"/", 6}, {"%", 6}}
	@(static, rodata) PROGRAMMER := []Known{{"+", 5}, {"-", 5}, {"*", 6}, {"/", 6}, {"%", 6}, {"|", 1}, {"^", 2}, {"&", 3}, {"<<", 4}, {">>", 4}}
	gap :: proc(g: ^Dialect) {
		strings.write_string(&g.b, " " if roll(&g.d, 3) == 0 else "")
	}
	gap(g)
	defer gap(g)
	what := roll(&g.d, 8) if depth > 0 else 0
	switch {
	case what < 2:
		if g.mode == .Standard {
			digits := roll(&g.d, 1000)
			fmt.sbprintf(&g.b, "%d.%d", digits / 10, digits % 10)
			return 0, f64(digits) / 10
		}
		small := roll(&g.d, 3) > 0
		bits := u64(roll(&g.d, 12)) if small else u64(roll(&g.d, 1 << 31)) << 32 ~ u64(roll(&g.d, 1 << 31)) << uint(roll(&g.d, 34))
		formats := []string{"%d", "0x%x", "0b%b", "0o%o", "0X%X"}
		fmt.sbprintf(&g.b, formats[roll(&g.d, len(formats))], bits)
		return wrapped(g, i128(bits)), 0
	case what == 2:
		sign := roll(&g.d, 3 if g.mode == .Programmer else 2)
		signs := "-+~"
		strings.write_byte(&g.b, signs[sign])
		whole, number = expression_write(g, depth - 1, 7)
		switch sign {
		case 0: return wrapped(g, -whole), -number
		case 2: return wrapped(g, ~whole), 0
		}
		return
	}
	known := STANDARD if g.mode == .Standard else PROGRAMMER
	operator := known[roll(&g.d, len(known))]
	is_open := operator.level < least || roll(&g.d, 6) == 0
	strings.write_string(&g.b, "(" if is_open else "")
	defer strings.write_string(&g.b, ")" if is_open else "")
	a, x := expression_write(g, depth - 1, operator.level)
	strings.write_string(&g.b, operator.text)
	b, y := expression_write(g, depth - 1, operator.level + 1)
	if g.error != .None {
		return
	}
	if g.mode == .Standard {
		switch operator.text {
		case "+": number = x + y
		case "-": number = x - y
		case "*": number = x * y
		case "/": number = x / y
		case "%": number = math.mod(x, y)
		}
		g.error = .Zero_Division if y == 0 && operator.level == 6 && operator.text != "*" else .Too_Large if math.is_inf(number) else .None
		return
	}
	switch operator.text {
	case "+": whole = a + b
	case "-": whole = a - b
	case "*": whole = a * b
	case "|": whole = a | b
	case "^": whole = a ~ b
	case "&": whole = a & b
	case "/", "%":
		if b == 0 {
			g.error = .Zero_Division
			return
		}
		whole = a / b if operator.text == "/" else a % b
	case "<<", ">>":
		if b < 0 {
			g.error = .Negative_Shift
			return
		}
		if operator.text == "<<" {
			whole = a << uint(b) if b < i128(g.width) else 0
		} else {
			whole = a >> uint(min(b, 100))
		}
	}
	return wrapped(g, whole), 0
}

// The same as the numbers of the compiler give, for all operators, widths and signs
@(test)
calc_agrees_with_the_compiler :: proc(t: ^testing.T) {
	g: Dialect
	g.b = strings.builder_make(context.temp_allocator)
	for round in 0 ..< #config(CALC_ROUNDS, 6000) {
		strings.builder_reset(&g.b)
		g.mode, g.width, g.signed, g.error = .Programmer if round % 3 > 0 else .Standard, uint(8) << uint(roll(&g.d, 4)), roll(&g.d, 2) == 0, .None
		whole, number := expression_write(&g, 1 + roll(&g.d, 4), 0)
		text := strings.to_string(g.b)
		if len(text) > calc.TEXT_MOST {
			continue
		}
		value, error, at := calc.evaluate(text, {mode = g.mode, width = g.width, signed = g.signed})
		good := error == g.error && at <= len(text)
		if good && error == .None {
			good = value.number == number if g.mode == .Standard else value.bits == u64(whole & (1 << g.width - 1))
		}
		testing.expectf(t, good, "%q of %d bits, signed %v: %v %v, not %v %v %v", text, g.width, g.signed, error, value, g.error, whole, number)
		if g.mode == .Programmer && error == .None { // and what is shown is the same again
			buffer: [calc.FORMAT_BYTES]u8
			shown := calc.bits_format(&buffer, value.bits, g.width, g.signed, calc.Base(round % len(calc.Base)))
			again, wrong, _ := calc.evaluate(shown, {mode = g.mode, width = g.width, signed = g.signed})
			testing.expectf(t, wrong == .None && again.bits == value.bits, "%q is shown as %s", text, shown)
		}
	}
}

// The first 15 digits of any f64 are those that core has, and with them it is read again.
@(test)
calc_numbers_keep_their_digits :: proc(t: ^testing.T) {
	d: Dice
	buffer: [calc.FORMAT_BYTES]u8
	for round in 0 ..< #config(CALC_ROUNDS, 6000) {
		bits := u64(roll(&d, 1 << 31)) << 33 ~ u64(roll(&d, 1 << 31)) << 11 ~ u64(roll(&d, 1 << 11))
		number := transmute(f64)bits
		if round % 2 == 0 {
			number = f64(roll(&d, 1 << 31) - 1 << 30) / f64(1 + roll(&d, 1000))
		}
		if math.is_nan(number) || math.is_inf(number) || abs(number) > 1.797693134862314e308 || abs(number) < 1e-300 && number != 0 {
			continue
		}
		shown := calc.number_format(&buffer, number)
		value, error, _ := calc.evaluate(shown, {})
		wanted := fmt.tprintf("%.14e", number)
		again := fmt.tprintf("%.14e", value.number)
		testing.expectf(t, error == .None && again == wanted, "%v is shown as %s, which is %s and not %s", number, shown, again, wanted)
		free_all(context.temp_allocator)
	}
}

// Ranges of a sheet with numbers, texts and gaps, as a plain loop has them. Also if they are stopped again and again.
@(test)
calc_totals_of_any_range :: proc(t: ^testing.T) {
	d: Dice
	Stopping_Cells :: struct {
		using few: Few_Cells,
		plain:     proc "contextless" (cells: ^calc.Cells, r: calc.Area, walk: ^calc.Walk) -> (value: calc.Value, at: calc.Cell, ok: bool),
		left:      int, // cells until it stops
	}
	f := new(Stopping_Cells, context.temp_allocator)
	few_cells_make(f, {})
	f.plain = f.next
	f.next = proc "contextless" (cells: ^calc.Cells, r: calc.Area, walk: ^calc.Walk) -> (value: calc.Value, at: calc.Cell, ok: bool) {
		f := (^Stopping_Cells)(cells)
		f.left -= 1
		if cells.can_stop && f.left < 0 {
			cells.stopped = true
			return
		}
		return f.plain(cells, r, walk)
	}
	progress := new(calc.Progress, context.temp_allocator)
	names := []string{"SUM", "COUNT", "COUNTA", "MIN", "MAX", "AVERAGE", "MEDIAN", "STDEV", "COUNTIF", "SUMIF", "MATCH"}
	for round in 0 ..< #config(CALC_ROUNDS, 6000) / 3 {
		if round % 40 == 0 {
			for &row in f.values {
				for &value in row {
					switch roll(&d, 5) {
					case 0:  value = {sheet = {kind = .Blank}}
					case 1:  value = calc.input_read("a")
					case 2:  value = calc.boolean_value(roll(&d, 2) == 0)
					case:    value = {number = f64(roll(&d, 41) - 20) / 4}
					}
				}
			}
			calc.prefixes_clear(progress)
		}
		first := calc.Cell{i32(roll(&d, FEW_COLUMNS)), i32(roll(&d, 2))}
		last := calc.Cell{min(first.column + i32(roll(&d, 4)), FEW_COLUMNS - 1), i32(2 + roll(&d, FEW_ROWS - 2))}
		function, limit := names[roll(&d, len(names))], f64(roll(&d, 9) - 4) / 4
		if function == "MATCH" {
			last.column = first.column
		}
		numbers := make([dynamic]f64, context.temp_allocator)
		filled, found, place, above := 0, 0, 0, 0.0
		for row in first.row ..= last.row {
			for column in first.column ..= last.column {
				v := f.values[row][column]
				filled += 0 if v.kind == .Blank else 1
				if v.kind == .Number {
					append(&numbers, v.number)
					found += 1 if v.number > limit else 0
					above += v.number if v.number > limit else 0
					place = int(row - first.row) + 1 if place == 0 && v.number == limit else place
				}
			}
		}
		slice.sort(numbers[:])
		count := len(numbers)
		sum := math.sum(numbers[:])
		wanted, error := 0.0, calc.Error.None
		switch function {
		case "SUM":     wanted = sum
		case "COUNT":   wanted = f64(count)
		case "COUNTA":  wanted = f64(filled)
		case "MIN":     wanted = numbers[0] if count > 0 else 0
		case "MAX":     wanted = numbers[count - 1] if count > 0 else 0
		case "COUNTIF": wanted = f64(found)
		case "SUMIF":   wanted = above
		case "AVERAGE":
			wanted, error = sum / f64(max(count, 1)), .None if count > 0 else .Zero_Division
		case "MEDIAN":
			if count > 0 {
				wanted = (numbers[(count - 1) / 2] + numbers[count / 2]) / 2
			}
			error = .None if count > 0 else .Zero_Division
		case "STDEV":
			squares := 0.0
			for x in numbers {
				squares += (x - sum / f64(count)) * (x - sum / f64(count))
			}
			wanted, error = math.sqrt(squares / f64(max(count - 1, 1))), .None if count > 1 else .Zero_Division
		case "MATCH":
			wanted, error = f64(place), .None if place > 0 else .Not_Found
		}
		buffer: [calc.REFERENCE_BYTES]u8
		where_ := calc.range_write(&buffer, {first, last})
		text := fmt.tprintf("%s(%s)", function, where_)
		switch function {
		case "COUNTIF", "SUMIF": text = fmt.tprintf("%s(%s, \">%v\")", function, where_, limit)
		case "MATCH":            text = fmt.tprintf("MATCH(%v, %s, 0)", limit, where_)
		}
		f.progress = progress if round % 4 > 0 else nil
		calc.progress_clear(progress)
		value: calc.Value
		wrong := calc.Error.Stopped
		for tries := 0; wrong == .Stopped && tries < 5000; tries += 1 {
			f.used, f.stopped, f.left, progress.at = 0, false, 1 + roll(&d, 30), 0
			value, wrong, _ = calc.evaluate(text, {cells = f})
		}
		testing.expectf(t, wrong == error && (error != .None || abs(value.number - wanted) < 1e-12), "%s is %v %v, not %v %v", text, value.number, wrong, wanted, error)
	}
}

// Whatever is typed ends, with a finite number or with an error that has a place.
@(test)
calc_reads_anything :: proc(t: ^testing.T) {
	d: Dice
	f := new(Few_Cells, context.temp_allocator)
	few_cells_make(f, {"1|10|apple|2026-01-31|0.1|TRUE", "1e308|1.7e308|-1e308|1e-308|!|", "-1.7e308|x y||14:30|-0.6|0"})
	f.progress = new(calc.Progress, context.temp_allocator)
	parts := []string{
		"1", "0", "2.5", "1e308", "1.7e308", "1e-308", "-1", "9999999999", "A1", "B2", "C2", "A1:F6", "A2:B3", "$B$2", "C:C", "#REF!", "\"a\"", "\"é b\"", "\">0\"", "\"\"", "TRUE",
		"+", "-", "*", "/", "%", "^", "&", "=", "<>", "<", ">=", "(", ")", ")", ",", ",", ";", " ", "@", "e", "ans", "pi", "0x1f", "~", "<<", "|", "\x00", "\xff", "Costs!A1", "'Year 2026'!A1:B2", "!",
	}
	setups := []calc.Setup{{}, {mode = .Programmer, width = 32, signed = true}, {cells = f}, {cells = f}, {cells = f}}
	for round in 0 ..< #config(CALC_ROUNDS, 6000) * 3 {
		b := strings.builder_make(context.temp_allocator)
		if round % 2 == 0 { // a function with as many arguments as it may want
			name, _, there := calc.function_name(roll(&d, 60))
			name = name if there else "MEDIAN"
			strings.write_string(&b, name)
			strings.write_string(&b, "(")
			for i in 0 ..< roll(&d, 5) {
				strings.write_string(&b, "," if i > 0 else "")
				strings.write_string(&b, parts[roll(&d, 21)])
			}
			strings.write_string(&b, ")")
		} else {
			for _ in 0 ..= roll(&d, 12) {
				strings.write_string(&b, parts[roll(&d, len(parts))])
			}
		}
		text := strings.to_string(b)
		setup := setups[roll(&d, len(setups))]
		f.used = 0
		calc.progress_clear(f.progress)
		calc.prefixes_clear(f.progress)
		value, error, at := calc.evaluate(text, setup)
		testing.expectf(t, at >= 0 && at <= len(text) && !math.is_nan(value.number) && !math.is_inf(value.number), "%q is %v %v at %d", text, value, error, at)
		if setup.cells != nil && value.kind != .Text {
			buffer: [calc.FORMAT_BYTES]u8
			calc.value_text(&buffer, value)
			calc.number_fit(&buffer, value.number, roll(&d, 20))
		}
	}
}
