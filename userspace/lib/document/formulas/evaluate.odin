#+vet !unused-procedures
package lib_formulas

import "lib:encoding/hex"
import "lib:math"
import "lib:strconv"
import "lib:strings"

// What a line of text comes to. It knows nothing of a window, and any text is safe: its length and how deep it
// nests are bounded, and what has no result is an Error with its place. With cells it is a formula of a spreadsheet, of
// which cells.odin has the rest. Services 43

TEXT_MOST  :: 255 // characters, our choice
DEPTH_MOST :: 64 // our choice: parentheses, signs and powers inside of each other

Mode :: enum u8 {
	Standard, // f64
	Programmer, // whole numbers of 8 to 64 bits that wrap around
}

// Only the one of the mode counts.
Value :: struct {
	number:      f64, // always finite
	bits:        u64, // none are set above the width
	using sheet: Sheet_Value, // all 0 without cells
}

Setup :: struct {
	mode:   Mode,
	width:  uint, // bits, Programmer only: 8, 16, 32 or 64
	signed: bool, // the same
	ans:    Value,
	cells:  ^Cells, // of a spreadsheet, for Standard only. There is no `ans` then
}

Error :: enum u8 {
	None,
	Too_Long,
	Too_Deep,
	Unfinished, // a value has to follow
	Unexpected, // that cannot stand there
	Unclosed, // a parenthesis
	Unknown_Name,
	No_Argument, // a function without a parenthesis
	Fraction, // only Standard has them
	Too_Large,
	Zero_Division,
	Not_Real, // such as the root of -1
	Negative_Shift,
	// Only with cells
	Arguments, // too many of them, or too few
	Not_Number, // a text, where only a number makes sense
	Range_Here, // several cells, where only one makes sense
	Range_Missing, // the other way around
	No_Cell, // it was deleted, or is outside of the sheet
	No_Sheet, // of the name in front of a cell
	Not_Found,
	Not_Date,
	Exact, // a search for something close
	Circle, // said by whoever has the cells, as the next one: one needs its own result
	No_Memory,
	Stopped, // by whoever has the cells, and it can go on
}

Function :: enum u8 {
	Sin, Cos, Tan, Sqrt, Log, Ln, Exp, Abs, Floor, Ceil,
}

@(private="file", rodata)
FUNCTIONS := [Function]string {
	.Sin = "sin", .Cos = "cos", .Tan = "tan", .Sqrt = "sqrt", .Log = "log", .Ln = "ln", .Exp = "exp", .Abs = "abs",
	.Floor = "floor", .Ceil = "ceil",
}

Operator :: enum u8 {
	None, Add, Subtract, Multiply, Divide, Remainder, Or, Xor, And, Shift_Left, Shift_Right,
	Join, Equal, Unequal, Less, Less_Equal, Greater, Greater_Equal, // only with cells
}

LEVEL_LEAST :: 1 // of an operator: the higher ones are done first

@(private)
Parser :: struct {
	using setup: Setup,
	text:        string,
	at, depth:   int,
	error:       Error,
	error_at:    int,
	idle:        int, // above 0 it is only read, as nobody needs the result: the other side of an IF
}

// `at` is where the error is in the text, at most at its end.
evaluate :: proc "contextless" (text: string, setup: Setup) -> (value: Value, error: Error, at: int) {
	if most := TEXT_MOST if setup.cells == nil else FORMULA_MOST; len(text) > most {
		return {}, .Too_Long, most
	}
	p := Parser{setup = setup, text = text}
	ok: bool
	value, ok = binary_read(&p, LEVEL_LEAST)
	if ok && next(&p) != 0 {
		fail(&p, .Unexpected, p.at)
	}
	if p.error == .None && value.kind == .Range {
		value = error_value(.Range_Here)
	}
	if p.error == .None && value.kind == .Error {
		return value, value.error, 0
	}
	return value if p.error == .None else {}, p.error, p.error_at
}

@(private)
fail :: proc "contextless" (p: ^Parser, error: Error, at: int) -> bool {
	p.error, p.error_at = error, at
	return false
}

// For what the text allows and the numbers do not. A formula goes on, as there can be an IFERROR around this.
@(private)
refuse :: proc "contextless" (p: ^Parser, error: Error, at: int) -> (value: Value, ok: bool) {
	if p.cells == nil {
		return {}, fail(p, error, at)
	}
	return error_value(error), true
}

// The next character that is no space, or 0 at the end. A 0 in the text is taken for a character that nobody knows.
@(private)
next :: proc "contextless" (p: ^Parser) -> u8 {
	for p.at < len(p.text) && p.text[p.at] == ' ' {
		p.at += 1
	}
	if p.at == len(p.text) {
		return 0
	}
	return p.text[p.at] if p.text[p.at] != 0 else 1
}

// The order is that of C, but for the ^ of Standard, which power_read has.
@(private="file")
operator_next :: proc "contextless" (p: ^Parser) -> (operator: Operator, level, length: int) {
	c := next(p)
	if p.cells != nil && c != '+' && c != '-' && c != '*' && c != '/' {
		return cells_operator_next(p, c)
	}
	switch c {
	case '+': return .Add, 5, 1
	case '-': return .Subtract, 5, 1
	case '*': return .Multiply, 6, 1
	case '/': return .Divide, 6, 1
	case '%': return .Remainder, 6, 1
	}
	if p.mode == .Programmer {
		switch c {
		case '|': return .Or, 1, 1
		case '^': return .Xor, 2, 1
		case '&': return .And, 3, 1
		case '<', '>':
			if p.at + 1 < len(p.text) && p.text[p.at + 1] == c {
				return .Shift_Left if c == '<' else .Shift_Right, 4, 2
			}
		}
	}
	return
}

// Precedence climbing: reads as long as the operators are of this level or a higher one.
@(private)
binary_read :: proc "contextless" (p: ^Parser, least: int) -> (left: Value, ok: bool) {
	left = unary_read(p) or_return
	for {
		operator, level, length := operator_next(p)
		if operator == .None || level < least {
			return left, true
		}
		at := p.at
		p.at += length
		right := binary_read(p, level + 1) or_return
		if p.cells != nil {
			left = cells_combine(p, operator, left, right, at) or_return
		} else if p.mode == .Standard {
			left = numbers_combine(p, operator, left.number, right.number, at) or_return
		} else {
			left = bits_combine(p, operator, left.bits, right.bits, at) or_return
		}
	}
}

// Whatever nests comes through here, so this bounds the stack.
@(private)
unary_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	c := next(p)
	if p.depth == DEPTH_MOST {
		return {}, fail(p, .Too_Deep, p.at)
	}
	p.depth += 1
	defer p.depth -= 1
	switch {
	case c == '+' || c == '-' || c == '~' && p.mode == .Programmer:
		p.at += 1
		value = unary_read(p) or_return
		if p.cells != nil {
			return cells_sign(value, c == '-'), true
		}
		switch c {
		case '-': value = {number = -value.number, bits = -value.bits & mask(p.width)}
		case '~': value.bits = ~value.bits & mask(p.width)
		}
		return value, true
	}
	return power_read(p)
}

// Binds tighter than a sign in front, but the exponent can have one, and is done first: -2^2 = -4, 2^3^2 = 2^9.
@(private="file")
power_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	value = value_read(p) or_return
	for p.cells != nil && next(p) == '%' {
		value = cells_combine(p, .Divide, value, {number = 100}, p.at) or_return
		p.at += 1
	}
	if p.mode != .Standard || next(p) != '^' {
		return value, true
	}
	at := p.at
	p.at += 1
	exponent := unary_read(p) or_return
	if p.cells != nil {
		if error := numbers_take(&value, &exponent); error != nil || p.idle > 0 {
			return error^ if p.idle == 0 else {}, true
		}
	}
	if value.number == 0 && exponent.number < 0 {
		return refuse(p, .Zero_Division, at)
	}
	return number_check(p, math.pow(value.number, exponent.number), at)
}

@(private="file")
value_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	c := next(p)
	if p.cells != nil && c != 0 && c != '(' && c != '.' && (c < '0' || c > '9') {
		return cells_value_read(p, c)
	}
	switch c {
	case 0: return {}, fail(p, .Unfinished, p.at)
	case '(': return parentheses_read(p)
	case '0' ..= '9', '.': return literal_read(p)
	case 'a' ..= 'z', 'A' ..= 'Z': return name_read(p)
	}
	return {}, fail(p, .Unexpected, p.at)
}

@(private)
parentheses_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	at := p.at
	p.at += 1
	value = binary_read(p, LEVEL_LEAST) or_return
	switch next(p) {
	case ')':
		p.at += 1
		return value, true
	case 0: return {}, fail(p, .Unclosed, at)
	}
	return {}, fail(p, .Unexpected, p.at)
}

@(private="file")
name_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	at := p.at
	for p.at < len(p.text) && strings.lower(p.text[p.at]) >= 'a' && strings.lower(p.text[p.at]) <= 'z' {
		p.at += 1
	}
	name := p.text[at:p.at]
	if strings.equal_fold(name, "ans") {
		return {number = p.ans.number, bits = p.ans.bits & mask(p.width)}, true
	}
	if p.mode == .Standard {
		switch {
		case strings.equal_fold(name, "pi"): return {number = math.PI}, true
		case strings.equal_fold(name, "e"):  return {number = math.E}, true
		}
		for known, function in FUNCTIONS {
			if strings.equal_fold(name, known) {
				if next(p) != '(' {
					return {}, fail(p, .No_Argument, p.at)
				}
				value = parentheses_read(p) or_return
				return number_check(p, function_apply(function, value.number), at)
			}
		}
	}
	return {}, fail(p, .Unknown_Name, at)
}

// What has no result comes back as NaN.
@(private)
function_apply :: proc "contextless" (function: Function, x: f64) -> f64 {
	switch function {
	case .Sin:   return math.sin(x)
	case .Cos:   return math.cos(x)
	case .Tan:   return math.tan(x)
	case .Sqrt:  return math.sqrt(x)
	case .Log:   return math.log10(x) if x > 0 else math.NAN
	case .Ln:    return math.log(x) if x > 0 else math.NAN
	case .Exp:   return math.exp(x)
	case .Abs:   return abs(x)
	case .Floor: return math.floor(x)
	case .Ceil:  return math.ceil(x)
	}
	return math.NAN
}

@(private)
number_check :: proc "contextless" (p: ^Parser, number: f64, at: int) -> (value: Value, ok: bool) {
	switch {
	case math.is_nan(number): return refuse(p, .Not_Real, at)
	case math.is_inf(number): return refuse(p, .Too_Large, at)
	}
	return {number = number}, true
}

@(private)
numbers_combine :: proc "contextless" (p: ^Parser, operator: Operator, a, b: f64, at: int) -> (value: Value, ok: bool) {
	result: f64
	#partial switch operator {
	case .Add:      result = a + b
	case .Subtract: result = a - b
	case .Multiply: result = a * b
	case .Divide, .Remainder:
		if b == 0 {
			return refuse(p, .Zero_Division, at)
		}
		result = a / b if operator == .Divide else math.mod(a, b)
	}
	return number_check(p, result, at)
}

// -- Whole numbers of some width --

mask :: proc "contextless" (width: uint) -> u64 {
	return max(u64) >> (64 - clamp(width, 1, 64))
}

is_negative :: proc "contextless" (bits: u64, width: uint, signed: bool) -> bool {
	return signed && bits >> (width - 1) & 1 != 0
}

// The same number in 64 bits
bits_extend :: proc "contextless" (bits: u64, width: uint, signed: bool) -> u64 {
	return bits | ~mask(width) if is_negative(bits, width, signed) else bits & mask(width)
}

// Works with sizes and signs, as the processor would fault at the lowest number divided by -1.
@(private="file")
bits_combine :: proc "contextless" (p: ^Parser, operator: Operator, a, b: u64, at: int) -> (value: Value, ok: bool) {
	a_negative, b_negative := is_negative(a, p.width, p.signed), is_negative(b, p.width, p.signed)
	result: u64
	#partial switch operator {
	case .Add:      result = a + b
	case .Subtract: result = a - b
	case .Multiply: result = a * b
	case .Or:       result = a | b
	case .Xor:      result = a ~ b
	case .And:      result = a & b
	case .Divide, .Remainder:
		if b == 0 {
			return {}, fail(p, .Zero_Division, at)
		}
		x, y := -a & mask(p.width) if a_negative else a, -b & mask(p.width) if b_negative else b
		if operator == .Divide {
			result = -(x / y) if a_negative != b_negative else x / y
		} else {
			result = -(x % y) if a_negative else x % y
		}
	case .Shift_Left, .Shift_Right:
		if b_negative {
			return {}, fail(p, .Negative_Shift, at)
		}
		wide := bits_extend(a, p.width, p.signed)
		switch {
		case b < u64(p.width): result = a << b if operator == .Shift_Left else u64(i64(wide) >> b) if a_negative else a >> b
		case:                  result = max(u64) if operator == .Shift_Right && a_negative else 0 // all are shifted out
		}
	}
	return {bits = result & mask(p.width)}, true
}

// -- Numbers in the text --

@(private="file")
literal_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	at := p.at
	base := u64(10)
	if p.text[at] == '0' && at + 1 < len(p.text) {
		switch strings.lower(p.text[at + 1]) {
		case 'x': base = 16
		case 'b': base = 2
		case 'o': base = 8
		}
	}
	if base == 10 && p.mode == .Standard {
		return decimal_read(p)
	}
	p.at += 2 if base != 10 else 0
	first, bits := p.at, u64(0)
	for ; p.at < len(p.text); p.at += 1 {
		digit := u64(hex.digit_value(p.text[p.at]))
		if digit >= base {
			break
		}
		if bits > (max(u64) - digit) / base {
			return {}, fail(p, .Too_Large, at)
		}
		bits = bits * base + digit
	}
	if p.at < len(p.text) && p.text[p.at] == '.' {
		return {}, fail(p, .Fraction, p.at)
	}
	if p.at == first {
		return {}, fail(p, .Unfinished if p.at == len(p.text) else .Unexpected, p.at)
	}
	return {number = f64(bits), bits = bits & mask(p.width)}, true
}

// Digits, of which some may be behind a point, and an e with an exponent if digits follow it
@(private="file")
decimal_read :: proc "contextless" (p: ^Parser) -> (value: Value, ok: bool) {
	at := p.at
	digits, exponent := u64(0), 0
	any, behind := false, false
	for ; p.at < len(p.text); p.at += 1 {
		c := p.text[p.at]
		if c == '.' && !behind {
			behind = true
			continue
		}
		if c < '0' || c > '9' {
			break
		}
		any = true
		if digits < 1e18 {
			digits = digits * 10 + u64(c - '0')
			exponent -= 1 if behind else 0
		} else { // more than a number can hold
			exponent += 0 if behind else 1
		}
	}
	if !any {
		return {}, fail(p, .Unfinished if p.at == len(p.text) else .Unexpected, p.at)
	}
	if p.at < len(p.text) && strings.lower(p.text[p.at]) == 'e' {
		start := p.at + 1
		minus := start < len(p.text) && p.text[start] == '-'
		start += 1 if minus || start < len(p.text) && p.text[start] == '+' else 0
		if size, count := strconv.read_u64(p.text[start:]); count > 0 {
			exponent += int(min(size, 9999)) * (-1 if minus else 1)
			p.at = start + count
		}
	}
	return number_check(p, math.from_decimal(digits, exponent), at)
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:           return ""
	case .Too_Long:       return "Too long"
	case .Too_Deep:       return "Too many inside of each other"
	case .Unfinished:     return "Something is missing here"
	case .Unexpected:     return "This cannot stand here"
	case .Unclosed:       return "This is never closed"
	case .Unknown_Name:   return "Unknown name"
	case .No_Argument:    return "A ( has to follow"
	case .Fraction:       return "Only whole numbers here"
	case .Too_Large:      return "Too large"
	case .Zero_Division:  return "Division by zero"
	case .Not_Real:       return "No real number"
	case .Negative_Shift: return "Shift by less than 0"
	case .Arguments:      return "Too many arguments, or too few"
	case .Not_Number:     return "Text is not a number"
	case .Range_Here:     return "Several cells cannot stand here"
	case .Range_Missing:  return "A range such as A1:A9 has to stand here"
	case .No_Cell:        return "The cell no longer exists"
	case .No_Sheet:       return "There is no sheet of that name"
	case .Not_Found:      return "Nothing there is equal to it"
	case .Not_Date:       return "No such date"
	case .Exact:          return "It only finds what is equal: FALSE or 0 has to stand here"
	case .Circle:         return "It needs its own result"
	case .No_Memory:      return "There is not enough memory to compute it"
	case .Stopped:        return "It is not computed yet"
	}
	return ""
}
