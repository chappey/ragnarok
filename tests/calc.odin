package tests

import "core:fmt"
import "core:math"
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
	f.read = proc "contextless" (cells: ^calc.Cells, at: calc.Cell) -> calc.Value {
		f := (^Few_Cells)(cells)
		if at.column >= FEW_COLUMNS || at.row >= FEW_ROWS {
			return {sheet = {kind = .Blank}}
		}
		return f.values[at.row][at.column]
	}
	f.next = proc "contextless" (cells: ^calc.Cells, r: calc.Range, walk: ^calc.Walk) -> (value: calc.Value, at: calc.Cell, ok: bool) {
		if !walk.started {
			walk.at, walk.started = r.first, true
		}
		for walk.row <= min(r.last.row, FEW_ROWS - 1) {
			at = walk.at
			walk.column += 1
			if walk.column > r.last.column {
				walk.at = {r.first.column, walk.row + 1}
			}
			if value = cells->read(at); value.kind != .Blank {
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
		{"IF(FALSE, foo, 2)", .Unknown_Name, 10},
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
}
