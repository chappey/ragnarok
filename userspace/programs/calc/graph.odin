package calc

import "lib:calc"
import "lib:fmt"
import "lib:math"

/*
Functions of x: what is typed becomes a text for lib:calc, in which `ans` is the x, and that is worked out once for each
column of pixels. Columns are numbered from where x is 0, so those that are known stay as the picture moves. It knows
nothing of a window. Services 43
*/

FUNCTIONS_MOST :: 6 // our choice, as is the next one
COLUMNS_MOST   :: 4096 // that are kept of each: more than a window has
HALVINGS       :: 40 // our choice: of the space between two columns, to find what is there
STEEP          :: 2 // our choice, pixels: less from one column to the next is not looked at
FAR            :: 1e7 // our choice, pixels: further from the axis all is alike, so that even exp(exp(x)) is one line

// What is between a column and the one after it.
Link :: enum u8 {
	Unknown,
	Joined,
	Broken, // a pole or a step, or there is nothing on either side
	Begins, // it comes to an end in between: see Column.edge. Here it begins,
	Ends, // and here it ends
}

Column :: struct {
	y:       f64, // NaN: there is none
	edge:    [2]f64, // where it ends or begins between here and the next one
	number:  int,
	version: u32, // this and the next as in Function and Graph; 0 for none
	zoom:    u32,
	link:    Link,
}

Function :: struct {
	text:      [calc.TEXT_MOST]u8, // for calc.evaluate
	count:     int,
	places:    [calc.TEXT_MOST + 1]u8, // of each byte of that in what was typed
	error:     calc.Error, // that no x can help
	error_at:  int, // in what was typed
	version:   u32,
	is_hidden: bool,
	columns:   [COLUMNS_MOST]Column,
}

// What is in the window. A pixel is `scale` wide and high.
Graph :: struct {
	scale:   f64,
	x, y:    int, // the column and the row of pixels where both axes are, from the top left of the picture
	zoom:    u32, // another number for each scale
}

SCALE_LEAST :: 1e-9 // our choice, as are the others
SCALE_MOST  :: 1e9
ORIGIN_MOST :: 1 << 40 // pixels from the axes, so that columns stay exact

@(private = "file")
letter_is :: proc "contextless" (c: u8) -> bool {
	return fmt.lower(c) >= 'a' && fmt.lower(c) <= 'z'
}

@(private = "file")
digit_is :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c == '.'
}

// False if there is no room for the part.
@(private = "file")
part_add :: proc "contextless" (f: ^Function, text: string, at: int) -> bool {
	if f.count + len(text) > len(f.text) {
		f.count, f.error, f.error_at = 0, .Too_Long, at
		return false
	}
	for i in 0 ..< len(text) {
		f.places[f.count + i] = u8(at)
	}
	f.count += copy(f.text[f.count:], text)
	return true
}

// Takes in what was typed, which may begin with "y =" or "f(x) =". Products need no sign here: 2x (x+1).
function_set :: proc "contextless" (f: ^Function, typed: string) {
	f.version += 1
	f.count, f.error, f.error_at = 0, .None, 0
	start := 0
	for i in 0 ..< len(typed) {
		if typed[i] == '=' {
			start = i + 1
			break
		}
	}
	was_value, was_digit := false, false // the part before: a value, of which another one behind it is a factor
	for at := start; at < len(typed); {
		c := typed[at]
		if c == ' ' {
			at += 1
			continue
		}
		end := at + 1
		begins, ends := false, false // a value begins or ends with this part
		is_digit := digit_is(c)
		replaced := ""
		switch {
		case letter_is(c):
			for end < len(typed) && letter_is(typed[end]) {
				end += 1
			}
			begins = true
			name := typed[at:end]
			switch {
			case fmt.equal_fold(name, "x"):                               replaced, ends = "ans", true
			case fmt.equal_fold(name, "e") || fmt.equal_fold(name, "pi"): ends = true
			case fmt.equal_fold(name, "ans"): // there is none here
				f.error, f.error_at = .Unknown_Name, at
				return
			}
		case is_digit:
			for end < len(typed) && digit_is(typed[end]) {
				end += 1
			}
			// An exponent, but 2e is 2 * e
			if power := end + 1; end < len(typed) && fmt.lower(typed[end]) == 'e' {
				if power < len(typed) && (typed[power] == '-' || typed[power] == '+') {
					power += 1
				}
				for power < len(typed) && typed[power] >= '0' && typed[power] <= '9' {
					power += 1
					end = power
				}
			}
			begins, ends = true, true
		case c == '(': begins = true
		case c == ')': ends = true
		}
		// Two numbers stay apart, which is an error.
		if was_value && begins && !part_add(f, " " if was_digit && is_digit else "*", at) {
			return
		}
		if !part_add(f, replaced if replaced != "" else typed[at:end], at) {
			return
		}
		was_value, was_digit = ends, is_digit
		at = end
	}
	f.places[f.count] = u8(len(typed))
	// Errors that only some x have, such as a division by 0, are gaps.
	_, error, place := calc.evaluate(string(f.text[:f.count]), {ans = {number = 0.7390851}})
	switch error {
	case .None, .Too_Large, .Zero_Division, .Not_Real, .Negative_Shift:
	case .Too_Long, .Too_Deep, .Unfinished, .Unexpected, .Unclosed, .Unknown_Name, .No_Argument, .Fraction:
		f.error, f.error_at = error, int(f.places[clamp(place, 0, f.count)])
	}
}

function_at :: proc "contextless" (f: ^Function, x: f64) -> f64 {
	value, error, _ := calc.evaluate(string(f.text[:f.count]), {ans = {number = x}})
	return value.number if error == .None else math.NAN
}

function_shows :: proc "contextless" (f: ^Function) -> bool {
	return f.count > 0 && f.error == .None && !f.is_hidden
}

// The x in the middle of a column, so that it is hardly ever a round number where a function has a hole.
column_x :: proc "contextless" (g: ^Graph, number: int) -> f64 {
	return (f64(number) + 0.5) * g.scale
}

// The column of that number if it is known, or nil.
column_get :: proc "contextless" (g: ^Graph, f: ^Function, number: int) -> ^Column {
	c := &f.columns[number & (COLUMNS_MOST - 1)]
	return c if c.version == f.version && c.zoom == g.zoom && c.number == number else nil
}

column_make :: proc "contextless" (g: ^Graph, f: ^Function, number: int) -> ^Column {
	c := &f.columns[number & (COLUMNS_MOST - 1)]
	c^ = {y = function_at(f, column_x(g, number)), number = number, version = f.version, zoom = g.zoom}
	return c
}

/*
Finds out what is between a column and the next one. Halving the space again and again, always on the side where more
happens, makes any difference go away in the end if the function is continuous. If it does not, there is a pole or a
step, and no line belongs there.
*/
link_make :: proc "contextless" (g: ^Graph, f: ^Function, c, next: ^Column) {
	a, b := column_x(g, c.number), column_x(g, next.number)
	ya, yb := c.y, next.y
	if math.is_nan(ya) && math.is_nan(yb) {
		c.link = .Broken
		return
	}
	if math.is_nan(ya) || math.is_nan(yb) {
		begins := math.is_nan(ya)
		in_x, out_x, in_y := b if begins else a, a if begins else b, yb if begins else ya
		for _ in 0 ..< HALVINGS {
			middle := (in_x + out_x) / 2
			if middle == in_x || middle == out_x {
				break
			}
			if y := function_at(f, middle); math.is_nan(y) {
				out_x = middle
			} else {
				in_x, in_y = middle, y
			}
		}
		c.link, c.edge = .Begins if begins else .Ends, {in_x, in_y}
		return
	}
	most, far := STEEP * g.scale, FAR * g.scale
	ya, yb = clamp(ya, -far, far), clamp(yb, -far, far)
	first := abs(yb - ya)
	c.link = .Joined
	if first <= most {
		return
	}
	for _ in 0 ..< HALVINGS {
		middle := (a + b) / 2
		if middle == a || middle == b {
			break
		}
		y := function_at(f, middle)
		if math.is_nan(y) {
			c.link = .Broken
			return
		}
		y = clamp(y, -far, far)
		if abs(y - ya) > abs(yb - y) {
			b, yb = middle, y
		} else {
			a, ya = middle, y
		}
		if abs(yb - ya) <= most {
			return
		}
	}
	c.link = .Broken
}

// Works out what is missing in columns from..<to, with every sixteenth first, so that there is something to see soon.
// False if `is_late` said that there was no more time.
columns_fill :: proc "contextless" (g: ^Graph, f: ^Function, from, to: int, is_late: proc "contextless" () -> bool) -> bool {
	for stride := 16; stride > 0; stride /= 4 {
		for number := from & ~(stride - 1); number < to; number += stride {
			if number < from || column_get(g, f, number) != nil {
				continue
			}
			if is_late() {
				return false
			}
			column_make(g, f, number)
		}
	}
	for number in from ..< to - 1 {
		c, next := column_get(g, f, number), column_get(g, f, number + 1)
		if c.link == .Unknown {
			if is_late() {
				return false
			}
			link_make(g, f, c, next)
		}
	}
	return true
}

// -- The view --

// Another scale, where what is at (x, y) stays there.
graph_zoom :: proc "contextless" (g: ^Graph, factor: f64, x, y: int) {
	scale := clamp(g.scale * factor, SCALE_LEAST, SCALE_MOST)
	if scale == g.scale {
		return
	}
	ratio := g.scale / scale
	g.x = origin_clamp(f64(x) - f64(x - g.x) * ratio)
	g.y = origin_clamp(f64(y) - f64(y - g.y) * ratio)
	g.scale = scale
	g.zoom += 1
}

graph_move :: proc "contextless" (g: ^Graph, x, y: int) {
	g.x, g.y = clamp(g.x + x, -ORIGIN_MOST, ORIGIN_MOST), clamp(g.y + y, -ORIGIN_MOST, ORIGIN_MOST)
}

@(private = "file")
origin_clamp :: proc "contextless" (at: f64) -> int {
	return int(math.round(clamp(at, -ORIGIN_MOST, ORIGIN_MOST)))
}

// The distance of lines in the grid: 1, 2 or 5 times a power of ten, and at least that long.
Step :: struct {
	digit, exponent: int,
	size:            f64,
}

step_find :: proc "contextless" (least: f64) -> Step {
	exponent := int(math.floor(math.log10(least))) - 1
	for {
		for digit in ([3]int{1, 2, 5}) {
			if size := calc.number_from_decimal(u64(digit), exponent); size >= least {
				return {digit, exponent, size}
			}
		}
		exponent += 1
	}
}

// The number at a line of the grid, without what adding up steps would lose.
step_text :: proc "contextless" (buffer: ^[calc.FORMAT_BYTES]u8, s: Step, line: int) -> string {
	number := calc.number_from_decimal(u64(abs(line) * s.digit), s.exponent)
	return calc.number_format(buffer, -number if line < 0 else number)
}

// A number as short as one looks at it: 6 digits.
number_short :: proc "contextless" (buffer: ^[calc.FORMAT_BYTES]u8, number: f64) -> string {
	if number == 0 || math.is_nan(number) || math.is_inf(number) {
		return "0" if number == 0 else "-"
	}
	size := abs(number)
	exponent := int(math.floor(math.log10(size))) - 5
	digits := size * calc.number_from_decimal(1, -exponent) if exponent < 0 else size / calc.number_from_decimal(1, exponent)
	rounded := calc.number_from_decimal(u64(math.round(min(digits, 1e15))), exponent)
	return calc.number_format(buffer, -rounded if number < 0 else rounded)
}
