#+vet !unused-procedures
package lib_formulas

import "lib:math"
import "lib:strings"

/*
What a formula of a spreadsheet has beyond a line of `calc`: cells, texts, true and false, comparisons and functions with
several arguments. The one who asks has the cells, and gives them through Cells.

A mistake in the text ends the reading with its place. What the values do not allow becomes a Value of the kind Error
that goes on through the formula and into others, so that IFERROR can catch it. The side of an IF that is not taken is
read, but nothing is computed there.

As in other spreadsheets a cell without anything is 0 or "", texts are equal whatever their case, and ranges leave out
texts where numbers are added up. Unlike in some, no text is ever taken for a number on its way.
*/

FORMULA_MOST  :: 8192 // characters. Our choice, as the next ones
ARGUMENTS_MOST :: 5 // of a function that is no total
TOTALS_MOST   :: 255 // arguments of one that is
MEDIAN_MOST   :: 32 // the same, as this one has to look at them again and again

Kind :: enum u8 {
	Number,
	Boolean, // a number that is 0 or 1
	Text,
	Blank, // a cell with nothing in it
	Range, // only on the way
	Error,
}

// How to show a number if nobody has said so
Look :: enum u8 {
	None,
	Date,
	Time, // a part of a day
	Moment, // both
}

Sheet_Value :: struct {
	kind:  Kind,
	look:  Look,
	error: Error, // for .Error
	text:  string, // for .Text, valid until the next evaluate
	range: Area, // for .Range
}

Walk :: struct {
	using at: Cell, // where to go on
	started:  bool,
}

Cells :: struct {
	user_ptr: rawptr,
	// The value of one cell
	read:     proc "contextless" (cells: ^Cells, at: Cell, tab: i32) -> Value,
	// The next cell of a range that is not blank, row by row
	next:     proc "contextless" (cells: ^Cells, area: Area, walk: ^Walk) -> (value: Value, at: Cell, ok: bool),
	here:     Cell, // the one with the formula
	tab:      i32, // the sheet that it is on
	// The sheet of a name as Reference.prefix has it, or -1. Without this there is only the one
	tab_find: proc "contextless" (cells: ^Cells, prefix: string) -> i32,
	now:      f64, // a Moment
	uses_now: bool, // comes back true if the result changes with the time
	texts:    []u8, // room for texts that are made
	used:     int, // of it
	// The rest can be left out. With `progress`, `next` may set `stopped` if `can_stop`, and say that there is no cell
	progress: ^Progress,
	can_stop: bool,
	stopped:  bool, // evaluate comes back with this error, and goes on if it is asked again
	work:     int, // that long texts were, in cells that could have been read meanwhile
	// The first cell in a range of one column that lookup_equal finds. `known` is false if it would rather be asked for
	// all of them
	find:     proc "contextless" (cells: ^Cells, area: Area, wanted: Value) -> (at: Cell, found, known: bool),
}

@(private)
Sheet_Function :: enum u8 {
	// Totals, which take any number of values and ranges
	Sum, Average, Min, Max, Count, Count_A, Median, Product, St_Dev, And, Or, Concat,
	// Those that take a range as their first argument
	Count_If, Sum_If, Average_If, Index, Match, Rows, Columns,
	V_Lookup,
	If, If_Error, Not, Is_Blank, Is_Number, Is_Text, Is_Error,
	Round, Round_Up, Round_Down, Int, Mod, Power, Log, Log_10, Pi, Sign, Pmt,
	Len, Left, Right, Mid, Upper, Lower, Trim, Find, Substitute, Fixed, Value,
	Today, Now, Date, Year, Month, Day, Weekday, E_Date, Hour, Minute, Time,
}

@(private="file")
Known :: struct {
	name:        string,
	least, most: int, // arguments
	about:       string, // for the user, who sees it while typing
}

@(private="file", rodata)
KNOWN := [Sheet_Function]Known {
	.Sum = {"SUM", 1, TOTALS_MOST, "(range, ...) adds up"},
	.Average = {"AVERAGE", 1, TOTALS_MOST, "(range, ...)"},
	.Min = {"MIN", 1, TOTALS_MOST, "(range, ...) the least"},
	.Max = {"MAX", 1, TOTALS_MOST, "(range, ...) the largest"},
	.Count = {"COUNT", 1, TOTALS_MOST, "(range, ...) how many numbers"},
	.Count_A = {"COUNTA", 1, TOTALS_MOST, "(range, ...) how many are not blank"},
	.Median = {"MEDIAN", 1, MEDIAN_MOST, "(range, ...) half are above it"},
	.Product = {"PRODUCT", 1, TOTALS_MOST, "(range, ...) multiplies"},
	.St_Dev = {"STDEV", 1, TOTALS_MOST, "(range, ...) standard deviation of a sample"},
	.And = {"AND", 1, TOTALS_MOST, "(a, b, ...) all are true"},
	.Or = {"OR", 1, TOTALS_MOST, "(a, b, ...) one is true"},
	.Concat = {"CONCAT", 1, TOTALS_MOST, "(a, b, ...) one text, as a & b"},
	.Count_If = {"COUNTIF", 2, 2, "(range, \">5\") how many are like that"},
	.Sum_If = {"SUMIF", 2, 3, "(range, \">5\", [range to add up])"},
	.Average_If = {"AVERAGEIF", 2, 3, "(range, \">5\", [range of the numbers])"},
	.Index = {"INDEX", 2, 3, "(range, row, [column]) the cell there"},
	.Match = {"MATCH", 3, 3, "(value, range, 0) the place in the range"},
	.Rows = {"ROWS", 1, 1, "(range) how many"},
	.Columns = {"COLUMNS", 1, 1, "(range) how many"},
	.V_Lookup = {"VLOOKUP", 4, 4, "(value, range, column, FALSE) from the row that begins with it"},
	.If = {"IF", 2, 3, "(test, then, [else])"},
	.If_Error = {"IFERROR", 2, 2, "(value, if that is an error)"},
	.Not = {"NOT", 1, 1, "(test)"},
	.Is_Blank = {"ISBLANK", 1, 1, "(cell)"},
	.Is_Number = {"ISNUMBER", 1, 1, "(value)"},
	.Is_Text = {"ISTEXT", 1, 1, "(value)"},
	.Is_Error = {"ISERROR", 1, 1, "(value)"},
	.Round = {"ROUND", 1, 2, "(number, [digits])"},
	.Round_Up = {"ROUNDUP", 1, 2, "(number, [digits]) away from 0"},
	.Round_Down = {"ROUNDDOWN", 1, 2, "(number, [digits]) toward 0"},
	.Int = {"INT", 1, 1, "(number) the next whole one below"},
	.Mod = {"MOD", 2, 2, "(number, by) what is left of a division"},
	.Power = {"POWER", 2, 2, "(number, exponent)"},
	.Log = {"LOG", 1, 2, "(number, [base]) of base 10"},
	.Log_10 = {"LOG10", 1, 1, "(number)"},
	.Pi = {"PI", 0, 0, "()"},
	.Sign = {"SIGN", 1, 1, "(number) -1, 0 or 1"},
	.Pmt = {"PMT", 3, 4, "(rate, payments, loan, [left at the end]) each payment"},
	.Len = {"LEN", 1, 1, "(text) characters"},
	.Left = {"LEFT", 1, 2, "(text, [characters])"},
	.Right = {"RIGHT", 1, 2, "(text, [characters])"},
	.Mid = {"MID", 3, 3, "(text, first, characters)"},
	.Upper = {"UPPER", 1, 1, "(text)"},
	.Lower = {"LOWER", 1, 1, "(text)"},
	.Trim = {"TRIM", 1, 1, "(text) with single spaces"},
	.Find = {"FIND", 2, 3, "(what, text, [first]) its place, from 1"},
	.Substitute = {"SUBSTITUTE", 3, 3, "(text, old, new)"},
	.Fixed = {"FIXED", 1, 2, "(number, [digits]) as text"},
	.Value = {"VALUE", 1, 1, "(text) as a number"},
	.Today = {"TODAY", 0, 0, "()"},
	.Now = {"NOW", 0, 0, "()"},
	.Date = {"DATE", 3, 3, "(year, month, day)"},
	.Year = {"YEAR", 1, 1, "(date)"},
	.Month = {"MONTH", 1, 1, "(date)"},
	.Day = {"DAY", 1, 1, "(date)"},
	.Weekday = {"WEEKDAY", 1, 2, "(date, [2]) 1 is Sunday, or Monday with 2"},
	.E_Date = {"EDATE", 2, 2, "(date, months) so many months later"},
	.Hour = {"HOUR", 1, 1, "(time)"},
	.Minute = {"MINUTE", 1, 1, "(time)"},
	.Time = {"TIME", 3, 3, "(hour, minute, second)"},
}

// What stands behind the name of a function, or nothing if there is none of that name
function_about :: proc "contextless" (name: string) -> string {
	for known in KNOWN {
		if strings.equal_fold(name, known.name) {
			return known.about
		}
	}
	return "(number)" if is_simple(name) else ""
}

// The names in the order that they are best shown in, for the user. False after the last one.
function_name :: proc "contextless" (index: int) -> (name, about: string, ok: bool) {
	if index < 0 || index >= len(KNOWN) {
		return
	}
	known := &KNOWN[Sheet_Function(index)]
	return known.name, known.about, true
}

@(private="file")
is_simple :: proc "contextless" (name: string) -> bool {
	_, ok := simple_find(name)
	return ok
}

// Those that `calc` has too, but for its log, which takes a base here
@(private="file")
simple_find :: proc "contextless" (name: string) -> (function: Function, ok: bool) {
	switch {
	case strings.equal_fold(name, "abs"):  return .Abs, true
	case strings.equal_fold(name, "sqrt"): return .Sqrt, true
	case strings.equal_fold(name, "exp"):  return .Exp, true
	case strings.equal_fold(name, "ln"):   return .Ln, true
	case strings.equal_fold(name, "sin"):  return .Sin, true
	case strings.equal_fold(name, "cos"):  return .Cos, true
	case strings.equal_fold(name, "tan"):  return .Tan, true
	}
	return
}

error_value :: proc "contextless" (error: Error) -> Value {
	return {sheet = {kind = .Error, error = error}}
}

boolean_value :: proc "contextless" (is_true: bool) -> Value {
	return {number = 1 if is_true else 0, sheet = {kind = .Boolean}}
}

@(private="file")
text_value :: proc "contextless" (text: string) -> Value {
	return {sheet = {kind = .Text, text = text}}
}

// What stands in a cell with that error. Those that other spreadsheets have are written as there.
error_code :: proc "contextless" (error: Error) -> string {
	#partial switch error {
	case .None:                                  return ""
	case .Zero_Division:                         return "#DIV/0!"
	case .Not_Number, .Range_Here, .Range_Missing: return "#VALUE!"
	case .No_Cell:                               return "#REF!"
	case .Unknown_Name, .No_Sheet:               return "#NAME?"
	case .Not_Found, .Exact:                     return "#N/A"
	case .Too_Large, .Not_Real, .Not_Date:       return "#NUM!"
	case .Circle:                                return "#CIRCLE!"
	}
	return "#ERROR!"
}

// The error whose code a text begins with, if a formula can have it as a value. [spec:ecma-376-1#18.17.2.1] and
// [spec:ecma-376-1#18.17.3]
error_read :: proc "contextless" (text: string) -> Error {
	for error in ([?]Error{.Zero_Division, .Not_Number, .No_Cell, .Unknown_Name, .Not_Found, .Too_Large}) {
		if code := error_code(error); len(text) >= len(code) && strings.equal_fold(text[:len(code)], code) {
			return error
		}
	}
	return .None
}

// Only whether a formula can be read, and where not. Nothing asks for a cell.
formula_check :: proc "contextless" (text: string) -> (error: Error, at: int) {
	if len(text) > FORMULA_MOST {
		return .Too_Long, FORMULA_MOST
	}
	none: Cells
	p := Parser{setup = {cells = &none}, text = text, idle = 1}
	if _, ok := binary_read(&p, LEVEL_LEAST); ok && next(&p) != 0 {
		fail(&p, .Unexpected, p.at)
	}
	return p.error, p.error_at
}

@(private)
cells_operator_next :: proc "contextless" (p: ^Parser, c: u8) -> (operator: Operator, level, length: int) {
	second := p.text[p.at + 1] if p.at + 1 < len(p.text) else 0
	switch c {
	case '&': return .Join, 4, 1
	case '=': return .Equal, 1, 1
	case '<':
		if second == '=' || second == '>' {
			return .Less_Equal if second == '=' else .Unequal, 1, 2
		}
		return .Less, 1, 1
	case '>':
		if second == '=' {
			return .Greater_Equal, 1, 2
		}
		return .Greater, 1, 1
	}
	return
}

// -- Values --

// Makes a number of it, and returns it if it is an error.
@(private="file")
number_take :: proc "contextless" (v: ^Value) -> ^Value {
	switch v.kind {
	case .Number:
	case .Boolean, .Blank: v^ = {number = v.number}
	case .Text:            v^ = error_value(.Not_Number)
	case .Range:           v^ = error_value(.Range_Here)
	case .Error:
	}
	return v if v.kind == .Error else nil
}

// The same for both, and the first error of them.
@(private)
numbers_take :: proc "contextless" (a, b: ^Value) -> ^Value {
	first, second := number_take(a), number_take(b)
	return first if first != nil else second
}

// Room for a text that is made, or nil if there is not enough.
@(private="file")
text_room :: proc "contextless" (p: ^Parser, count: int) -> []u8 {
	if p.cells.used + count > len(p.cells.texts) {
		return nil
	}
	defer p.cells.used += count
	return p.cells.texts[p.cells.used:][:count]
}

@(private="file")
text_copy :: proc "contextless" (p: ^Parser, text: string) -> Value {
	room := text_room(p, len(text))
	if len(room) < len(text) {
		return error_value(.Too_Long)
	}
	copy(room, text)
	return text_value(string(room))
}

// Makes a text of it, and returns it if it is an error.
@(private="file")
text_take :: proc "contextless" (p: ^Parser, v: ^Value) -> ^Value {
	#partial switch v.kind {
	case .Text:
	case .Range: v^ = error_value(.Range_Here)
	case .Error:
	case:
		buffer: [FORMAT_BYTES]u8
		v^ = text_copy(p, value_text(&buffer, v^))
	}
	return v if v.kind == .Error else nil
}

// Numbers are taken for equal if they are in all digits that anybody gets to see, so 0.1 + 0.2 = 0.3.
numbers_equal :: proc "contextless" (a, b: f64) -> bool {
	return a == b || abs(a - b) < max(abs(a), abs(b)) * 1e-15
}

// Below 0 if a comes first. Numbers come before texts, and those before true and false, as in other spreadsheets.
values_compare :: proc "contextless" (a, b: Value) -> int {
	a, b := a, b
	if a.kind == .Blank {
		a = text_value("") if b.kind == .Text else {sheet = {kind = b.kind if b.kind == .Boolean else .Number}}
	}
	if b.kind == .Blank {
		b = text_value("") if a.kind == .Text else {sheet = {kind = a.kind if a.kind == .Boolean else .Number}}
	}
	rank :: proc "contextless" (kind: Kind) -> int {
		#partial switch kind {
		case .Number: return 0
		case .Text:   return 1
		}
		return 2
	}
	switch {
	case rank(a.kind) != rank(b.kind): return rank(a.kind) - rank(b.kind)
	case a.kind == .Text:              return texts_compare(a.text, b.text)
	case numbers_equal(a.number, b.number): return 0
	}
	return -1 if a.number < b.number else 1
}

@(private="file")
texts_compare :: proc "contextless" (a, b: string) -> int {
	for i in 0 ..< min(len(a), len(b)) {
		if x, y := folded(a, i), folded(b, i); x != y {
			return int(x) - int(y)
		}
	}
	return len(a) - len(b)
}

// A byte of UTF-8 in lower case, for the letters of ASCII and of Latin-1
@(private)
folded :: proc "contextless" (text: string, at: int) -> u8 {
	c := text[at]
	if c >= 0x80 && c <= 0x9E && c != 0x97 && at > 0 && text[at - 1] == 0xC3 {
		return c + 0x20
	}
	return strings.lower(c)
}

@(private)
cells_sign :: proc "contextless" (value: Value, minus: bool) -> Value {
	value := value
	look := value.look if value.kind == .Number && !minus else .None
	if error := number_take(&value); error != nil {
		return error^
	}
	return {number = -value.number if minus else value.number, sheet = {look = look}}
}

// What is left of two numbers that should have been equal is noise of the last digits, and becomes 0.
noise_drop :: proc "contextless" (sum, largest: f64) -> f64 {
	return 0 if abs(sum) < largest * 1e-15 && math.trunc(sum) != sum else sum
}

@(private)
cells_combine :: proc "contextless" (p: ^Parser, operator: Operator, a, b: Value, at: int) -> (value: Value, ok: bool) {
	if p.idle > 0 {
		return {}, true
	}
	a, b := a, b
	switch {
	case a.kind == .Error: return a, true
	case b.kind == .Error: return b, true
	case a.kind == .Range || b.kind == .Range: return refuse(p, .Range_Here, at)
	}
	#partial switch operator {
	case .Join:
		if error := text_take(p, &a); error != nil {
			return error^, true
		}
		if error := text_take(p, &b); error != nil {
			return error^, true
		}
		room := text_room(p, len(a.text) + len(b.text))
		if len(room) < len(a.text) + len(b.text) {
			return refuse(p, .Too_Long, at)
		}
		copy(room[copy(room, a.text):], b.text)
		return text_value(string(room)), true
	case .Equal:         return boolean_value(values_compare(a, b) == 0), true
	case .Unequal:       return boolean_value(values_compare(a, b) != 0), true
	case .Less:          return boolean_value(values_compare(a, b) < 0), true
	case .Less_Equal:    return boolean_value(values_compare(a, b) <= 0), true
	case .Greater:       return boolean_value(values_compare(a, b) > 0), true
	case .Greater_Equal: return boolean_value(values_compare(a, b) >= 0), true
	}
	look := Look.None
	if operator == .Add || operator == .Subtract {
		look = looks_combine(a.look, b.look, operator == .Subtract)
	}
	if error := numbers_take(&a, &b); error != nil {
		return error^, true
	}
	value, ok = numbers_combine(p, operator, a.number, b.number, at)
	if value.kind == .Number && (operator == .Add || operator == .Subtract) {
		value.number = noise_drop(value.number, max(abs(a.number), abs(b.number)))
		value.look = .Moment if look == .Date && math.trunc(value.number) != value.number else look
	}
	return
}

// A day and a number of days is a day, two days have only a number of days between them, and a day with a time is both.
@(private="file")
looks_combine :: proc "contextless" (a, b: Look, minus: bool) -> Look {
	a_day, b_day := a == .Date || a == .Moment, b == .Date || b == .Moment
	switch {
	case a_day && b_day: return .None
	case a_day:          return .Moment if a == .Moment || b == .Time else .Date
	case b_day:          return .None if minus else .Moment if b == .Moment || a == .Time else .Date
	case a == .Time || b == .Time: return .Time
	}
	return .None
}

// -- Reading --

@(private)
cells_value_read :: proc "contextless" (p: ^Parser, c: u8) -> (value: Value, ok: bool) {
	if c == '"' {
		return string_read(p)
	}
	if !is_word(c) && c != '#' && c != '\'' && c < 0x80 {
		return {}, fail(p, .Unexpected, p.at)
	}
	at := p.at
	if reference, is_reference := reference_read(p.text[at:]); is_reference {
		p.at += reference.count
		return reference_value(p, reference, at, whole = reference.is_range), true
	}
	if !is_word(c) && c != '#' {
		return {}, fail(p, .Unexpected, at)
	}
	if c == '#' {
		error := error_read(p.text[at:]) // as it stands in a cell
		if error == .None {
			return {}, fail(p, .Unexpected, at)
		}
		p.at += len(error_code(error))
		return error_value(error) if p.idle == 0 else {}, true
	}
	for p.at < len(p.text) && is_word(p.text[p.at]) {
		p.at += 1
	}
	name := p.text[at:p.at]
	has_arguments := next(p) == '('
	if !has_arguments {
		if is_true := strings.equal_fold(name, "true"); is_true || strings.equal_fold(name, "false") {
			return boolean_value(is_true), true
		}
	}
	if function, is_known := simple_find(name); is_known {
		if !has_arguments {
			return {}, fail(p, .No_Argument, p.at)
		}
		value = parentheses_read(p) or_return
		if error := number_take(&value); error != nil || p.idle > 0 {
			return error^ if error != nil else {}, true
		}
		return number_check(p, function_apply(function, value.number), at)
	}
	for known, function in KNOWN {
		if strings.equal_fold(name, known.name) {
			if !has_arguments {
				return {}, fail(p, .No_Argument, p.at)
			}
			p.at += 1
			if next(p) == ')' {
				if known.least > 0 {
					return {}, fail(p, .Arguments, at)
				}
				p.at += 1
				value = function_result(p, function, nil) if p.idle == 0 else {}
				return value, true
			}
			switch {
			case known.most == 0:     return {}, fail(p, .Arguments, at)
			case function == .Concat: return concat_read(p, at)
			case function < .Concat:  return total_read(p, function, at)
			}
			return function_read(p, function, at)
		}
	}
	return {}, fail(p, .Unknown_Name, at)
}

// "a text", in which "" is one "
@(private="file")
string_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	at := p.at
	first, doubled := at + 1, false
	for p.at = first; ; p.at += 1 {
		if p.at >= len(p.text) {
			return {}, fail(p, .Unclosed, at)
		}
		if p.text[p.at] == '"' {
			if p.at + 1 == len(p.text) || p.text[p.at + 1] != '"' {
				break
			}
			doubled = true
			p.at += 1
		}
	}
	text := p.text[first:p.at]
	p.at += 1
	if !doubled || p.idle > 0 {
		return text_value(text) if p.idle == 0 else {}, true
	}
	room := text_room(p, len(text))
	if len(room) < len(text) {
		return refuse(p, .Too_Long, at)
	}
	count := 0
	for i := 0; i < len(text); i += 1 {
		room[count] = text[i]
		count += 1
		i += 1 if text[i] == '"' else 0
	}
	return text_value(string(room[:count])), true
}

@(private="file")
reference_value :: proc "contextless" (p: ^Parser, r: Reference, at: int, whole: bool) -> Value {
	switch {
	case p.idle > 0:  return {}
	case r.is_broken: return error_value(.No_Cell)
	}
	tab := p.cells.tab
	if r.prefix > 0 {
		tab = p.cells->tab_find(p.text[at:][:r.prefix]) if p.cells.tab_find != nil else -1
		if tab < 0 {
			return error_value(.No_Sheet)
		}
	}
	if whole {
		return {sheet = {kind = .Range, range = {range_make(r.first, r.last), tab}}}
	}
	return p.cells->read(r.first, tab)
}

// One argument, and whether another one follows it. A single cell stays a range if one is `wanted`.
@(private="file")
argument_read :: proc "contextless" (p: ^Parser, wanted: bool) -> (value: Value, more, ok: bool) {
	at := p.at
	next(p)
	if r, is_reference := reference_read(p.text[p.at:]); is_reference && wanted {
		first := p.at
		p.at += r.count
		if c := next(p); c == ',' || c == ';' || c == ')' {
			value = reference_value(p, r, first, whole = true)
		} else {
			p.at = at
			value = binary_read(p, LEVEL_LEAST) or_return
		}
	} else {
		value = binary_read(p, LEVEL_LEAST) or_return
	}
	switch next(p) {
	case ',', ';': more = true
	case ')':
	case 0: return {}, false, fail(p, .Unclosed, len(p.text))
	case: return {}, false, fail(p, .Unexpected, p.at)
	}
	p.at += 1
	return value, more, true
}

// -- Totals --

@(private)
Totals :: struct {
	upper, lower:      f64, // the sum, and what did not fit into it, so that a thousand times 0.1 is 100
	largest, product:  f64,
	least, most:       Value,
	mean, squares:     f64, // for the deviation
	numbers, filled:   int,
	look:              Look, // of all of them
	look_mixed:        bool,
	all_true, any_true: bool,
	error:             Error,
}

@(private)
total_add :: proc "contextless" (t: ^Totals, v: Value, in_range: bool) {
	switch v.kind {
	case .Error:
		t.filled += 1
		t.error = v.error if t.error == .None else t.error
	case .Blank, .Range: return
	case .Text:
		if in_range {
			t.filled += 1
			return
		}
		t.filled += 1
		t.error = .Not_Number if t.error == .None else t.error
	case .Boolean, .Number:
		t.filled += 1
		if v.number != 0 {
			t.any_true = true
		} else {
			t.all_true = false
		}
		if v.kind == .Boolean && in_range {
			return
		}
		t.numbers += 1
		upper := t.upper + v.number
		t.lower += (t.upper - upper) + v.number if abs(t.upper) >= abs(v.number) else (v.number - upper) + t.upper
		t.upper = upper
		t.largest = max(t.largest, abs(v.number))
		t.product *= v.number
		if t.numbers == 1 || v.number < t.least.number {
			t.least = v
		}
		if t.numbers == 1 || v.number > t.most.number {
			t.most = v
		}
		away := v.number - t.mean // step by step, as the difference of two large sums would lose digits
		t.mean += away / f64(t.numbers)
		t.squares += away * (v.number - t.mean)
		if t.numbers > 1 && v.look != t.look {
			t.look_mixed = true
		}
		t.look = v.look
	}
}

@(private="file")
total_read :: proc "contextless" (p: ^Parser, function: Sheet_Function, at: int) -> (value: Value, ok: bool) {
	parts: [MEDIAN_MOST]Area // for the median. A single number is its bits in `first`, with a column below 0 in `last`
	count := 0
	t := Totals{product = 1, all_true = true}
	for more := true; more; count += 1 {
		v: Value
		v, more = argument_read(p, wanted = true) or_return
		if count == KNOWN[function].most {
			return {}, fail(p, .Arguments, at)
		}
		if p.idle > 0 {
			continue
		}
		if v.kind == .Range {
			if !range_add(p, &t, v.range, is_first = count == 0) {
				return {}, fail(p, .Stopped, at)
			}
		} else {
			total_add(&t, v, in_range = false)
		}
		if function == .Median {
			parts[count] = v.range if v.kind == .Range else {range = {transmute(Cell)v.number, {-1, 1 if v.kind == .Number || v.kind == .Boolean else 0}}}
		}
	}
	if p.idle > 0 {
		return {}, true
	}
	if function == .Count {
		return {number = f64(t.numbers)}, true
	}
	if function == .Count_A {
		return {number = f64(t.filled)}, true
	}
	if t.error != .None {
		return refuse(p, t.error, at)
	}
	sum := noise_drop(t.upper + t.lower, t.largest)
	look := t.look if !t.look_mixed else .None
	#partial switch function {
	case .Sum:
		value = number_check(p, sum, at) or_return
		value.look = .Time if look == .Time && value.kind == .Number else .None
	case .Average:
		if t.numbers == 0 {
			return refuse(p, .Zero_Division, at)
		}
		value = number_check(p, sum / f64(t.numbers), at) or_return
		value.look = look if value.kind == .Number else .None
	case .Min: value = t.least
	case .Max: value = t.most
	case .Product: return number_check(p, t.product if t.numbers > 0 else 0, at)
	case .St_Dev:
		if t.numbers < 2 {
			return refuse(p, .Zero_Division, at)
		}
		return number_check(p, math.sqrt(t.squares / f64(t.numbers - 1)), at)
	case .And: value = boolean_value(t.all_true)
	case .Or:  value = boolean_value(t.any_true)
	case .Median:
		if t.numbers == 0 {
			return refuse(p, .Zero_Division, at)
		}
		median, is_done := median_find(p, parts[:count], &t)
		if !is_done {
			return {}, fail(p, .Stopped, at)
		}
		value = {number = median, sheet = {look = look}}
	}
	return value, true
}

// The text grows at the end of the room, as what it is made of may need the front.
@(private="file")
concat_read :: proc "contextless" (p: ^Parser, at: int) -> (value: Value, ok: bool) {
	whole := p.cells.texts
	defer p.cells.texts = whole
	count, first := 0, len(whole)
	error: Error
	add :: proc "contextless" (p: ^Parser, v: Value, whole: []u8, first: ^int, error: ^Error) {
		part, used := v, p.cells.used
		if wrong := text_take(p, &part); wrong != nil {
			error^ = wrong.error if error^ == .None else error^
			return
		}
		if len(part.text) > first^ - p.cells.used {
			error^ = .Too_Long if error^ == .None else error^
			return
		}
		copy(whole[first^ - len(part.text):], whole[first^:])
		first^ -= len(part.text)
		copy(whole[len(whole) - len(part.text):], part.text)
		p.cells.texts, p.cells.used = whole[:first^], used
	}
	for more := true; more; count += 1 {
		v: Value
		v, more = argument_read(p, wanted = true) or_return
		if count == TOTALS_MOST {
			return {}, fail(p, .Arguments, at)
		}
		if p.idle > 0 {
			continue
		}
		if v.kind != .Range {
			add(p, v, whole, &first, &error)
			continue
		}
		step := step_take(p, v.range)
		if step == nil {
			walk: Walk
			for cell in step_next(p, v.range, &walk, nil) {
				add(p, cell, whole, &first, &error)
			}
			continue
		}
		if !range_join(p, v.range, step, first - p.cells.used) {
			return {}, fail(p, .Stopped, at)
		}
		if wrong := step.totals.error; wrong != .None {
			error = wrong if error == .None else error
		} else {
			add(p, text_value(string(p.cells.progress.made[step.text_first:][:step.text_count])), whole, &first, &error)
		}
	}
	if error != .None {
		return refuse(p, error, at)
	}
	p.cells.texts = whole
	return text_copy(p, string(whole[first:])), true
}

// The texts of a range one behind the other, of at most `room` bytes. The first error ends it, as it is the result then.
// False if it was stopped.
@(private="file")
range_join :: proc "contextless" (p: ^Parser, r: Area, step: ^Range_Step, room: int) -> bool {
	g := p.cells.progress
	if step.is_done {
		return true
	}
	if !step.is_begun {
		step.is_begun, step.text_first = true, g.made_count
	}
	for cell in step_next(p, r, &step.walk, step) {
		buffer: [FORMAT_BYTES]u8
		text := cell.text if cell.kind == .Text else value_text(&buffer, cell)
		end := step.text_first + step.text_count
		switch {
		case cell.kind == .Error:              step.totals.error = cell.error
		case step.text_count + len(text) > room: step.totals.error = .Too_Long
		case end + len(text) > len(g.made):    step.totals.error = .No_Memory
		}
		if step.totals.error != .None {
			break
		}
		step.text_count += copy(g.made[end:], text)
	}
	if p.cells.stopped {
		return false
	}
	step.is_done = true
	g.made_count = step.text_first + step.text_count
	return true
}

// By halving the numbers that an f64 can be, as there is no room to sort them: each of 64 steps counts those below. False
// if it was stopped.
@(private="file")
median_find :: proc "contextless" (p: ^Parser, parts: []Area, t: ^Totals) -> (median: f64, ok: bool) {
	// The order of these is that of the numbers
	key :: proc "contextless" (x: f64) -> u64 {
		bits := transmute(u64)(x + 0) // no -0
		return ~bits if bits >> 63 != 0 else bits | 1 << 63
	}
	number :: proc "contextless" (key: u64) -> f64 {
		return transmute(f64)(key & ~u64(1 << 63) if key >> 63 != 0 else ~key)
	}
	local: Range_Step
	step := step_take(p, {}, always = true)
	s := step if step != nil else &local
	if s.is_done {
		return s.upper, true
	}
	if !s.is_begun {
		s.is_begun, s.low, s.high = true, key(t.least.number), key(t.most.number)
	}
	for {
		place := t.numbers / 2 - (1 if s.has_upper else 0)
		for s.low < s.high {
			middle := s.low + (s.high - s.low) / 2
			for ; s.part < len(parts); s.part += 1 {
				part := parts[s.part]
				if part.last.column < 0 {
					s.below += int(part.last.row) if key(transmute(f64)part.first) <= middle else 0
					continue
				}
				for cell in step_next(p, part, &s.walk, step) {
					s.below += 1 if cell.kind == .Number && key(cell.number) <= middle else 0
				}
				if p.cells.stopped {
					return 0, false
				}
				s.walk = {}
			}
			if s.below > place {
				s.high = middle
			} else {
				s.low = middle + 1
			}
			s.part, s.below = 0, 0
		}
		if s.has_upper {
			low, high := number(s.low), s.upper
			s.upper = (low + high) / 2 if abs(low) < 1e300 else low / 2 + high / 2 // the sum of two such has no number
			break
		}
		s.upper = number(s.low)
		if t.numbers % 2 != 0 {
			break
		}
		s.has_upper, s.low, s.high = true, key(t.least.number), key(t.most.number) // the one before it, too
	}
	s.is_done = true
	return s.upper, true
}

// -- The other functions --

@(private="file")
function_read :: proc "contextless" (p: ^Parser, function: Sheet_Function, at: int) -> (value: Value, ok: bool) {
	known := &KNOWN[function]
	v: [ARGUMENTS_MOST]Value
	count, idle := 0, p.idle
	for more := true; more; count += 1 {
		if count == known.most {
			return {}, fail(p, .Arguments, at)
		}
		wanted := false // a range, or a cell that is taken for one
		#partial switch function {
		case .Count_If, .Index, .Rows, .Columns: wanted = count == 0
		case .Sum_If, .Average_If:               wanted = count != 1
		case .Match, .V_Lookup:                  wanted = count == 1
		}
		if idle == 0 && count > 0 {
			is_needed := true
			#partial switch function {
			case .If:       is_needed = v[0].kind <= .Boolean && (v[0].number != 0) == (count == 1) || v[0].kind == .Blank && count == 2
			case .If_Error: is_needed = v[0].kind == .Error
			}
			p.idle = 0 if is_needed else 1
		}
		v[count], more = argument_read(p, wanted) or_return
	}
	p.idle = idle
	if count < known.least {
		return {}, fail(p, .Arguments, at)
	}
	if p.idle > 0 {
		return {}, true
	}
	value = function_result(p, function, v[:count])
	if p.cells.stopped {
		return {}, fail(p, .Stopped, at)
	}
	if value.kind == .Number {
		look := value.look
		value = number_check(p, value.number, at) or_return
		value.look = look if value.kind == .Number else .None
	}
	return value, true
}

@(private="file")
function_result :: proc "contextless" (p: ^Parser, function: Sheet_Function, v: []Value) -> Value {
	#partial switch function {
	case .If:
		if v[0].kind == .Text || v[0].kind == .Range {
			return error_value(.Not_Number if v[0].kind == .Text else .Range_Here)
		}
		if v[0].kind == .Error {
			return v[0]
		}
		if v[0].number == 0 {
			return v[2] if len(v) > 2 else boolean_value(false)
		}
		return v[1]
	case .If_Error:  return v[1] if v[0].kind == .Error else v[0]
	case .Is_Blank:  return boolean_value(v[0].kind == .Blank)
	case .Is_Number: return boolean_value(v[0].kind == .Number)
	case .Is_Text:   return boolean_value(v[0].kind == .Text)
	case .Is_Error:  return boolean_value(v[0].kind == .Error)
	}
	for &argument in v { // the first error counts
		if argument.kind == .Error {
			return argument
		}
	}
	switch {
	case function <= .V_Lookup: return range_function(p, function, v)
	case function >= .Len && function <= .Value: return text_function(p, function, v)
	}
	n: [ARGUMENTS_MOST]f64
	for &argument, i in v {
		if error := number_take(&argument); error != nil {
			return error^
		}
		n[i] = argument.number
	}
	#partial switch function {
	case .Not:        return boolean_value(n[0] == 0)
	case .Round:      return {number = number_round(n[0], places_of(n[1]), .Near)}
	case .Round_Up:   return {number = number_round(n[0], places_of(n[1]), .Up)}
	case .Round_Down: return {number = number_round(n[0], places_of(n[1]), .Down)}
	case .Int:
		near := math.round(n[0])
		return {number = near if numbers_equal(near, n[0]) else math.floor(n[0])}
	case .Mod: // with the sign of what it is divided by
		if n[1] == 0 {
			return error_value(.Zero_Division)
		}
		return {number = math.wrap(n[0], n[1])}
	case .Power:
		if n[0] == 0 && n[1] < 0 {
			return error_value(.Zero_Division)
		}
		return {number = math.pow(n[0], n[1])}
	case .Log, .Log_10:
		if n[0] <= 0 || len(v) > 1 && n[1] <= 0 {
			return error_value(.Not_Real)
		}
		if len(v) < 2 || n[1] == 10 {
			return {number = math.log10(n[0])}
		}
		if n[1] == 1 {
			return error_value(.Zero_Division)
		}
		return {number = math.log(n[0]) / math.log(n[1])}
	case .Pi:   return {number = math.PI}
	case .Sign: return {number = 0 if n[0] == 0 else -1 if n[0] < 0 else 1}
	case .Pmt:
		rate, payments, loan, left := n[0], n[1], n[2], n[3]
		if payments == 0 {
			return error_value(.Zero_Division)
		}
		if rate == 0 {
			return {number = -(loan + left) / payments}
		}
		grown := math.pow(1 + rate, payments)
		return {number = -rate * (loan * grown + left) / (grown - 1)}
	case .Today, .Now:
		p.cells.uses_now = true
		return {number = math.floor(p.cells.now) if function == .Today else p.cells.now, sheet = {look = .Date if function == .Today else .Moment}}
	case .Date: return date_make(n[0], n[1], n[2])
	case .Time:
		seconds := math.trunc(n[0]) * 3600 + math.trunc(n[1]) * 60 + math.trunc(n[2])
		if seconds < 0 {
			return error_value(.Not_Date)
		}
		return {number = seconds / 86400, sheet = {look = .Time}}
	case .Hour, .Minute:
		if n[0] < 0 || n[0] > DATE_MOST + 1 {
			return error_value(.Not_Date)
		}
		seconds := int(math.round((n[0] - math.floor(n[0])) * 86400)) % 86400
		return {number = f64(seconds / 3600 if function == .Hour else seconds / 60 % 60)}
	}
	day := int(clamp(math.floor(n[0]), DATE_LEAST - 1, DATE_MOST + 1))
	date, is_date := number_date(day)
	if !is_date {
		return error_value(.Not_Date)
	}
	#partial switch function {
	case .Year:  return {number = f64(date[0])}
	case .Month: return {number = f64(date[1])}
	case .Day:   return {number = f64(date[2])}
	case .Weekday:
		from_sunday := ((day - 1) % 7 + 7) % 7 // the day 1 was a Sunday
		if len(v) > 1 && n[1] == 2 {
			return {number = f64((from_sunday + 6) % 7 + 1)}
		}
		if len(v) > 1 && n[1] != 1 {
			return error_value(.Not_Found)
		}
		return {number = f64(from_sunday + 1)}
	case .E_Date: // the 31st of a month becomes the last of a shorter one
		months := f64(date[0] * 12 + date[1] - 1) + math.trunc(n[1])
		if months < 12 || months >= 10000 * 12 {
			return error_value(.Not_Date)
		}
		year, month := int(months) / 12, int(months) % 12 + 1
		for last := date[2]; last > 0; last -= 1 {
			if found, ok := date_number(year, month, last); ok {
				return {number = f64(found), sheet = {look = .Date}}
			}
		}
	}
	return error_value(.Not_Date)
}

@(private="file")
places_of :: proc "contextless" (n: f64) -> int {
	return int(clamp(math.trunc(n), -400, 400))
}

// A month or day that is too large goes on in the next year or month: DATE(2026, 14, 1) is in February of 2027.
@(private="file")
date_make :: proc "contextless" (year, month, day: f64) -> Value {
	months := math.trunc(year) * 12 + math.trunc(month) - 1
	if months < 12 || months >= 10000 * 12 || abs(day) > 1e7 {
		return error_value(.Not_Date)
	}
	first, _ := date_number(int(months) / 12, int(months) % 12 + 1, 1)
	number := first + int(day) - 1
	if number < DATE_LEAST || number > DATE_MOST {
		return error_value(.Not_Date)
	}
	return {number = f64(number), sheet = {look = .Date}}
}

// Such as ">5", "<>done" or only "food"
@(private)
Condition :: struct {
	operator: Operator,
	value:    Value,
}

@(private="file")
condition_read :: proc "contextless" (v: Value) -> Condition {
	if v.kind != .Text {
		return {.Equal, v if v.kind != .Blank else {}}
	}
	text, operator := v.text, Operator.Equal
	starts :: proc "contextless" (text: ^string, start: string) -> bool {
		if len(text) >= len(start) && text[:len(start)] == start {
			text^ = text[len(start):]
			return true
		}
		return false
	}
	switch {
	case starts(&text, "<="): operator = .Less_Equal
	case starts(&text, ">="): operator = .Greater_Equal
	case starts(&text, "<>"): operator = .Unequal
	case starts(&text, "<"):  operator = .Less
	case starts(&text, ">"):  operator = .Greater
	case starts(&text, "="):
	}
	return {operator, input_read(text)}
}

@(private)
condition_test :: proc "contextless" (c: Condition, v: Value) -> bool {
	if v.kind == .Error {
		return false
	}
	same := (v.kind == .Text) == (c.value.kind == .Text) && (v.kind == .Boolean) == (c.value.kind == .Boolean)
	order := values_compare(v, c.value) if same else 1
	#partial switch c.operator {
	case .Equal:         return same && order == 0
	case .Unequal:       return !same || order != 0
	case .Less:          return same && order < 0
	case .Less_Equal:    return same && order <= 0
	case .Greater:       return same && order > 0
	case .Greater_Equal: return same && order >= 0
	}
	return false
}

@(private="file")
range_function :: proc "contextless" (p: ^Parser, function: Sheet_Function, v: []Value) -> Value {
	for &argument, i in v { // a cell where a number has to stand
		if argument.kind == .Range && i != (1 if function == .Match || function == .V_Lookup else 0) && !(i == 2 && (function == .Sum_If || function == .Average_If)) {
			return error_value(.Range_Here)
		}
	}
	first := v[1] if function == .Match || function == .V_Lookup else v[0]
	if first.kind != .Range {
		return error_value(.Range_Missing)
	}
	r := first.range
	columns, rows := range_size(r)
	#partial switch function {
	case .Rows:    return {number = f64(rows)}
	case .Columns: return {number = f64(columns)}
	case .Count_If, .Sum_If, .Average_If:
		condition := condition_read(v[1])
		by: Cell // from the tested cell to the one that is added up, which is on `tab`
		tab := r.tab
		if len(v) > 2 {
			if v[2].kind != .Range {
				return error_value(.Range_Missing)
			}
			by, tab = {v[2].range.first.column - r.first.column, v[2].range.first.row - r.first.row}, v[2].range.tab
		}
		local: Range_Step
		step := step_take(p, r)
		s := step if step != nil else &local
		if !s.is_done {
			for cell, at in step_next(p, r, &s.walk, step) {
				s.blanks -= 1
				if !condition_test(condition, cell) {
					continue
				}
				s.found += 1
				if function != .Count_If {
					from := Cell{at.column + by.column, at.row + by.row}
					if from.column < COLUMNS_MOST && from.row < ROWS_MOST {
						total_add(&s.totals, cell if by == {} && tab == r.tab else p.cells->read(from, tab), in_range = true)
					}
				}
			}
			if p.cells.stopped {
				return {}
			}
			s.is_done = true
		}
		t := &s.totals
		found, blanks := s.found, rows * columns + s.blanks
		if function == .Count_If {
			if is_empty := condition.value.kind == .Text && condition.value.text == ""; is_empty != (condition.operator == .Unequal) && (condition.operator == .Equal || condition.operator == .Unequal) {
				found += blanks // which nothing else is equal to
			}
			return {number = f64(found)}
		}
		if t.error != .None {
			return error_value(t.error)
		}
		sum := noise_drop(t.upper + t.lower, t.largest)
		look := t.look if !t.look_mixed else .None
		if function == .Sum_If {
			return {number = sum, sheet = {look = .Time if look == .Time else .None}}
		}
		if t.numbers == 0 {
			return error_value(.Zero_Division)
		}
		return {number = sum / f64(t.numbers), sheet = {look = look}}
	case .Index:
		row, column := v[1], v[2] if len(v) > 2 else Value{number = 1}
		if len(v) == 2 && rows == 1 { // the place in a single row
			row, column = {number = 1}, v[1]
		}
		if error := numbers_take(&row, &column); error != nil {
			return error^
		}
		if row.number < 1 || column.number < 1 || row.number >= f64(rows + 1) || column.number >= f64(columns + 1) {
			return error_value(.No_Cell)
		}
		return p.cells->read({r.first.column + i32(column.number) - 1, r.first.row + i32(row.number) - 1}, r.tab)
	case .Match, .V_Lookup:
		exact := v[2] if function == .Match else v[3]
		if error := number_take(&exact); error != nil {
			return error^
		}
		if exact.number != 0 {
			return error_value(.Exact)
		}
		wide := function == .Match && rows == 1
		if function == .Match && rows > 1 && columns > 1 {
			return error_value(.Range_Here)
		}
		where_from := r
		if function == .V_Lookup {
			if error := number_take(&v[2]); error != nil {
				return error^
			}
			if v[2].number < 1 || v[2].number >= f64(columns + 1) {
				return error_value(.No_Cell)
			}
			where_from.last.column = r.first.column
		}
		local: Range_Step
		step := step_take(p, where_from)
		s := step if step != nil else &local
		if !s.is_done {
			known, found := false, false
			if step != nil && p.cells.find != nil && where_from.first.column == where_from.last.column {
				s.at, found, known = p.cells->find(where_from, v[0])
			}
			if !known && !p.cells.stopped {
				for cell, at in step_next(p, where_from, &s.walk, step) {
					if lookup_equal(v[0], cell) {
						s.at, found = at, true
						break
					}
				}
			}
			if p.cells.stopped {
				return {}
			}
			s.found, s.is_done = 1 if found else 0, true
		}
		switch {
		case s.found == 0:       return error_value(.Not_Found)
		case function == .Match: return {number = f64(s.at.column - r.first.column if wide else s.at.row - r.first.row) + 1}
		}
		return p.cells->read({r.first.column + i32(v[2].number) - 1, s.at.row}, r.tab)
	}
	return error_value(.Not_Found)
}

// Bytes of so many characters of UTF-8 from the start
@(private="file")
characters_bytes :: proc "contextless" (text: string, count: f64) -> int {
	left := count
	for i in 0 ..< len(text) {
		if text[i] & 0xC0 != 0x80 {
			if left < 1 {
				return i
			}
			left -= 1
		}
	}
	return len(text)
}

@(private="file")
characters_count :: proc "contextless" (text: string) -> (count: int) {
	for i in 0 ..< len(text) {
		count += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}

// Where the part is in the text, or -1. A long one is only compared where a sum over its bytes is the same, or a text of
// 32767 times the same letter would take a square of steps. Karp and Rabin found this.
@(private="file")
text_find :: proc "contextless" (text, part: string, from: int) -> int {
	BASE  :: 1000003
	PRIME :: 4294967291 // the largest below 2^32
	LONG  :: 32 // our choice
	if from + len(part) > len(text) {
		return -1
	}
	wanted, sum, first := u64(0), u64(0), u64(1) // the last is what the first byte counts
	if len(part) > LONG {
		for i in 0 ..< len(part) {
			wanted = (wanted * BASE + u64(part[i])) % PRIME
			sum = (sum * BASE + u64(text[from + i])) % PRIME
			first = first * BASE % PRIME if i > 0 else 1
		}
	}
	for at := from; ; at += 1 {
		if wanted == sum && text[at:][:len(part)] == part {
			return at
		}
		if at + len(part) == len(text) {
			return -1
		}
		if len(part) > LONG {
			sum = (sum + PRIME - u64(text[at]) * first % PRIME) % PRIME
			sum = (sum * BASE + u64(text[at + len(part)])) % PRIME
		}
	}
}

TEXT_UNIT  :: 64 // bytes that take about as long as a cell
TEXTS_MOST :: 4 << 20 // bytes that the functions of one formula go through. Our choice, as the one above

@(private="file")
text_function :: proc "contextless" (p: ^Parser, function: Sheet_Function, v: []Value) -> Value {
	if function == .Fixed {
		n, places := v[0], v[1] if len(v) > 1 else Value{number = 2}
		if error := numbers_take(&n, &places); error != nil {
			return error^
		}
		buffer: [FORMAT_BYTES]u8
		return text_copy(p, number_fixed(&buffer, n.number, clamp(places_of(places.number), 0, PLACES_MOST), grouped = true))
	}
	if function == .Value {
		if v[0].kind != .Text {
			number_take(&v[0])
			return v[0]
		}
		value := input_read(v[0].text)
		return value if value.kind != .Text else error_value(.Not_Number)
	}
	numbers: [ARGUMENTS_MOST]f64
	for &argument, i in v {
		is_number := i >= 1 && function <= .Mid || i == 2 && function == .Find
		error := number_take(&argument) if is_number else text_take(p, &argument)
		if error != nil {
			return error^
		}
		numbers[i] = math.trunc(argument.number)
		p.cells.work += len(argument.text) / TEXT_UNIT
	}
	if p.cells.work > TEXTS_MOST / TEXT_UNIT { // nothing can stop it between two texts
		return error_value(.Too_Long)
	}
	text := v[0].text
	#partial switch function {
	case .Len: return {number = f64(characters_count(text))}
	case .Left, .Right:
		count := numbers[1] if len(v) > 1 else 1
		if count < 0 {
			return error_value(.Not_Found)
		}
		if function == .Left {
			return text_value(text[:characters_bytes(text, count)])
		}
		return text_value(text[characters_bytes(text, f64(characters_count(text)) - count):])
	case .Mid:
		if numbers[1] < 1 || numbers[2] < 0 {
			return error_value(.Not_Found)
		}
		rest := text[characters_bytes(text, numbers[1] - 1):]
		return text_value(rest[:characters_bytes(rest, numbers[2])])
	case .Upper, .Lower:
		made := text_copy(p, text)
		bytes := transmute([]u8)made.text
		for &c, i in bytes {
			if function == .Lower {
				c = folded(made.text, i)
			} else if c >= 'a' && c <= 'z' || c >= 0xA0 && c <= 0xBE && c != 0xB7 && i > 0 && bytes[i - 1] == 0xC3 {
				c -= 0x20
			}
		}
		return made
	case .Trim:
		made := text_copy(p, trim(text))
		bytes, count := transmute([]u8)made.text, 0
		for c, i in bytes {
			if c != ' ' || i == 0 || bytes[count - 1] != ' ' {
				bytes[count] = c
				count += 1
			}
		}
		made.text = made.text[:count]
		return made
	case .Find:
		where_in := v[1].text
		from := characters_bytes(where_in, max(numbers[2] - 1, 0))
		found := text_find(where_in, text, from)
		if found < 0 {
			return error_value(.Not_Found)
		}
		return {number = f64(characters_count(where_in[:found]) + 1)}
	case .Substitute:
		old, new := v[1].text, v[2].text
		if old == "" {
			return v[0]
		}
		total, at := 0, 0
		for found := text_find(text, old, 0); found >= 0; found = text_find(text, old, at) {
			total += found - at + len(new)
			at = found + len(old)
		}
		total += len(text) - at
		room := text_room(p, total)
		if len(room) < total {
			return error_value(.Too_Long)
		}
		count := 0
		at = 0
		for found := text_find(text, old, 0); found >= 0; found = text_find(text, old, at) {
			count += copy(room[count:], text[at:found])
			count += copy(room[count:], new)
			at = found + len(old)
		}
		copy(room[count:], text[at:])
		return text_value(string(room))
	}
	return error_value(.Not_Found)
}
