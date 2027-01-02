package css

import "lib:math"
import "lib:web/html"

/*
Calculations: calc() and its like, up to one length, number or angle. Services 62.2
https://www.w3.org/TR/css-values-4/#math
*/
// [doc:services/62#62]

@(private)
Math :: enum u8 {
	None,
	Calc, Min, Max, Clamp, // https://www.w3.org/TR/css-values-4/#comp-func
	Round, Mod, Rem, // https://www.w3.org/TR/css-values-4/#round-func
	Sin, Cos, Tan, Asin, Acos, Atan, Atan2, // https://www.w3.org/TR/css-values-4/#trig-funcs
	Pow, Sqrt, Hypot, Log, Exp, // https://www.w3.org/TR/css-values-4/#exponent-funcs
	Abs, Sign, // https://www.w3.org/TR/css-values-4/#sign-funcs
	Anchor, Anchor_Size, // see anchor.odin
}

@(private = "file", rodata)
math_names := [Math]string {
	.None = "", .Calc = "calc", .Min = "min", .Max = "max", .Clamp = "clamp", .Round = "round", .Mod = "mod", .Rem = "rem",
	.Sin = "sin", .Cos = "cos", .Tan = "tan", .Asin = "asin", .Acos = "acos", .Atan = "atan", .Atan2 = "atan2",
	.Pow = "pow", .Sqrt = "sqrt", .Hypot = "hypot", .Log = "log", .Exp = "exp", .Abs = "abs", .Sign = "sign",
	.Anchor = "anchor", .Anchor_Size = "anchor-size",
}

// How many arguments each can have. 0 is for any number of them
@(private = "file", rodata)
math_counts := [Math][2]int {
	.None = {0, 0}, .Calc = {1, 1}, .Min = {1, 0}, .Max = {1, 0}, .Clamp = {3, 3}, .Round = {1, 2}, .Mod = {2, 2}, .Rem = {2, 2},
	.Sin = {1, 1}, .Cos = {1, 1}, .Tan = {1, 1}, .Asin = {1, 1}, .Acos = {1, 1}, .Atan = {1, 1}, .Atan2 = {2, 2},
	.Pow = {2, 2}, .Sqrt = {1, 1}, .Hypot = {1, 0}, .Log = {1, 2}, .Exp = {1, 1}, .Abs = {1, 1}, .Sign = {1, 1},
	.Anchor = {0, 0}, .Anchor_Size = {0, 0},
}

@(private)
math_find :: proc "contextless" (name: string) -> Math {
	if len(name) < 3 || len(name) > len("anchor-size") {
		return .None
	}
	for known, function in math_names {
		if html.same(known, name) {
			return function
		}
	}
	return .None
}

@(private)
math_is :: proc "contextless" (name: string) -> bool {
	return math_find(name) != .None
}

// https://www.w3.org/TR/css-values-4/#calc-type-checking
@(private)
Sum_Type :: enum u8 {
	Length, // or a percentage
	Number,
	Angle, // in degrees
	Resolution, // in dots for each pixel
	Time, // in seconds
}

// Pixels and a percentage of something, or one of the other types, whose value is in `px` as well
@(private)
Sum :: struct {
	px, percent: f32,
	type:        Sum_Type,
	ok:          bool,
}

@(private)
MATH_DEPTH :: 16 // our choice

@(private = "file")
RESULT_MOST :: 1e9 // our choice, as for a number that a sheet has

// Radians in one unit of an angle, or 0 if it is no such unit. https://www.w3.org/TR/css-values-4/#angles
@(private)
angle_unit :: proc "contextless" (name: string) -> f32 {
	switch {
	case html.same(name, "deg"):  return math.PI / 180
	case html.same(name, "grad"): return math.PI / 200
	case html.same(name, "rad"):  return 1
	case html.same(name, "turn"): return math.TAU
	}
	return 0
}

// The same in degrees, so that those stay as exact as they were written
@(private)
degrees_unit :: proc "contextless" (name: string) -> f32 {
	switch {
	case html.same(name, "deg"):  return 1
	case html.same(name, "grad"): return 0.9
	case html.same(name, "rad"):  return 180 / math.PI
	case html.same(name, "turn"): return 360
	}
	return 0
}

// Dots for each pixel in one unit of a resolution, or 0 if it is no such unit. https://www.w3.org/TR/css-values-4/#resolution
@(private)
dots_unit :: proc "contextless" (name: string) -> f32 {
	switch {
	case html.same(name, "x"), html.same(name, "dppx"): return 1
	case html.same(name, "dpi"):  return 1.0 / 96
	case html.same(name, "dpcm"): return 2.54 / 96
	}
	return 0
}

// Behind the ( of a function for which `math_is`, up to and with its ). With a depth of 0 it is a whole calculation, out
// of which no infinity comes. https://www.w3.org/TR/css-values-4/#calc-ieee
@(private)
function_read :: proc "contextless" (r: ^Reader, s: ^Sizes, name: string, depth: int) -> (all: Sum) {
	all = arguments_read(r, s, math_find(name), depth)
	if depth == 0 {
		all.px = 0 if math.is_nan(all.px) else clamp(all.px, -RESULT_MOST, RESULT_MOST)
		all.percent = 0 if math.is_nan(all.percent) else clamp(all.percent, -RESULT_MOST, RESULT_MOST)
	}
	return
}

@(private = "file")
Rounding :: enum u8 {
	Nearest,
	Up,
	Down,
	To_Zero,
}

// Which of two is less when percentages are in them is only known later. The width of the window stands in for theirs.
@(private = "file")
estimate :: proc "contextless" (c: ^Sheets, x: Sum) -> f32 {
	return x.px + x.percent * c.width / 100
}

@(private)
arguments_read :: proc "contextless" (r: ^Reader, s: ^Sizes, function: Math, depth: int) -> (all: Sum) {
	if depth > MATH_DEPTH || function == .None {
		return
	}
	if function == .Anchor || function == .Anchor_Size {
		return anchor_read(r, s, .Side if function == .Anchor else .Size, depth)
	}
	c := r.c
	rounding := Rounding.Nearest
	if function == .Round {
		before := r^
		t := next_solid(r)
		word := text_of(c, t.text) if t.kind == .Ident else ""
		known := true
		switch {
		case html.same(word, "nearest"):
		case html.same(word, "up"):      rounding = .Up
		case html.same(word, "down"):    rounding = .Down
		case html.same(word, "to-zero"): rounding = .To_Zero
		case: known = false
		}
		if !known {
			r^ = before
		} else if next_solid(r).kind != .Comma {
			return
		}
	}
	list: [3]Sum
	count := 0
	for {
		one: Sum
		end: Token
		before := r^
		if t := next_solid(r); function == .Clamp && count != 1 && t.kind == .Ident && html.same(text_of(c, t.text), "none") {
			one = {px = f32(-math.INF) if count == 0 else f32(math.INF), type = list[1].type, ok = true} // no limit there
			end = next_solid(r)
		} else {
			r^ = before
			one, end = sum_read(r, s, depth)
		}
		if !one.ok {
			return {}
		}
		if count == 1 && function == .Clamp && math.is_inf(list[0].px) && list[0].percent == 0 {
			list[0].type = one.type
		}
		if count > 0 && one.type != list[0].type {
			return {}
		}
		if count < len(list) {
			list[count] = one
		}
		#partial switch function {
		case .Min, .Max: // one without a value makes a result without one
			less := estimate(c, one) < estimate(c, all)
			if count == 0 || math.is_nan(estimate(c, one)) || !math.is_nan(estimate(c, all)) && less == (function == .Min) {
				all = one
			}
		case .Hypot:
			all = {px = math.hypot(all.px, estimate(c, one)), type = one.type, ok = true}
		}
		count += 1
		if end.kind != .Comma {
			if end.kind != .Close && end.kind != .End {
				return {}
			}
			break
		}
	}
	if most := math_counts[function]; count < most[0] || most[1] != 0 && count > most[1] {
		return {}
	}
	#partial switch function {
	case .Min, .Max, .Hypot: return
	case .Calc: return list[0]
	case .Clamp: // the lower limit is stronger
		all = list[1]
		if estimate(c, all) > estimate(c, list[2]) {
			all = list[2]
		}
		if estimate(c, all) < estimate(c, list[0]) {
			all = list[0]
		}
		return
	}
	return function_work(c, function, rounding, list[:count])
}

@(private = "file")
function_work :: proc "contextless" (c: ^Sheets, function: Math, rounding: Rounding, list: []Sum) -> (all: Sum) {
	type := list[0].type
	// Percentages alone stay what they are.
	is_percent := true
	for one in list {
		is_percent &&= one.px == 0 && one.percent != 0
	}
	n: [3]f64
	for one, i in list {
		n[i] = f64(one.percent if is_percent else estimate(c, one))
	}
	a, b := n[0], n[1]
	value := f64(0)
	switch function {
	case .None, .Calc, .Min, .Max, .Clamp, .Hypot, .Anchor, .Anchor_Size: return
	case .Round:
		if len(list) == 1 {
			if type != .Number {
				return
			}
			b = 1
		}
		value = rounded(a, b, rounding)
	case .Mod, .Rem:
		switch {
		case b == 0 || math.is_nan(a) || math.is_nan(b) || math.is_inf(a): value = math.NAN
		case math.is_inf(b): value = math.NAN if function == .Mod && a != 0 && (a < 0) != (b < 0) else a
		case: value = a - b * (math.floor(a / b) if function == .Mod else math.trunc(a / b))
		}
	case .Abs: value = abs(a)
	case .Sign:
		return {px = f32(math.NAN) if math.is_nan(a) else f32(int(a > 0) - int(a < 0)), type = .Number, ok = true}
	case .Sin, .Cos, .Tan:
		if type != .Number && type != .Angle {
			return
		}
		x := a * math.PI / 180 if type == .Angle else a
		type = .Number
		#partial switch function {
		case .Sin: value = math.sin(x)
		case .Cos: value = math.cos(x)
		case:      value = math.tan(x)
		}
	case .Atan2: value, type = math.atan2(a, b) * 180 / math.PI, .Angle
	case .Asin, .Acos, .Atan, .Pow, .Sqrt, .Log, .Exp:
		if type != .Number {
			return
		}
		#partial switch function {
		case .Asin: value, type = math.asin(a) * 180 / math.PI, .Angle
		case .Acos: value, type = math.acos(a) * 180 / math.PI, .Angle
		case .Atan: value, type = math.atan(a) * 180 / math.PI, .Angle
		case .Pow:  value = math.pow(a, b)
		case .Sqrt: value = math.sqrt(a)
		case .Log:  value = math.log(a) if len(list) == 1 else math.log(a) / math.log(b)
		case .Exp:  value = math.exp(a)
		}
	}
	return {px = 0 if is_percent else f32(value), percent = f32(value) if is_percent else 0, type = type, ok = true}
}

// A multiple of `b` near `a`. https://www.w3.org/TR/css-values-4/#round-infinities
@(private = "file")
rounded :: proc "contextless" (a, b: f64, rounding: Rounding) -> f64 {
	if b == 0 || math.is_nan(a) || math.is_nan(b) || math.is_inf(a) && math.is_inf(b) {
		return math.NAN
	}
	if math.is_inf(a) {
		return a
	}
	step := abs(b)
	if math.is_inf(step) {
		return math.INF if rounding == .Up && a > 0 else -math.INF if rounding == .Down && a < 0 else 0
	}
	switch rounding {
	case .Nearest: return math.floor(a / step + 0.5) * step
	case .Up:      return math.ceil(a / step) * step
	case .Down:    return math.floor(a / step) * step
	case .To_Zero: return math.trunc(a / step) * step
	}
	return a
}

@(private)
sum_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum, end: Token) {
	sum, end = product_read(r, s, depth)
	for sum.ok && end.kind == .Delim && (end.char == '+' || end.char == '-') {
		sign := f32(-1 if end.char == '-' else 1)
		more: Sum
		more, end = product_read(r, s, depth)
		sum = {sum.px + sign * more.px, sum.percent + sign * more.percent, sum.type, more.ok && sum.type == more.type}
	}
	return
}

@(private = "file")
product_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum, end: Token) {
	// Without a percentage there is none after it either, not even if it is multiplied with infinity.
	scaled :: proc "contextless" (x: Sum, by: f32) -> Sum {
		return {x.px * by if x.px != 0 || x.percent == 0 else 0, x.percent * by if x.percent != 0 else 0, x.type, true}
	}
	sum = term_read(r, s, depth)
	end = next_solid(r)
	for sum.ok && end.kind == .Delim && (end.char == '*' || end.char == '/') {
		more := term_read(r, s, depth)
		switch {
		case !more.ok: return {}, end
		case end.char == '*':
			if sum.type == .Number {
				sum, more = more, sum
			}
			if more.type != .Number {
				return {}, end
			}
			sum = scaled(sum, more.px)
		case more.type == .Number:
			sum = {sum.px / more.px if sum.px != 0 || sum.percent == 0 else 0, sum.percent / more.px if sum.percent != 0 else 0, sum.type, true}
		case more.type == sum.type && sum.percent == 0 && more.percent == 0: // how many of one are in the other
			sum = {sum.px / more.px, 0, .Number, true}
		case: return {}, end
		}
		end = next_solid(r)
	}
	return
}

@(private)
term_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum) {
	t := next_solid(r)
	#partial switch t.kind {
	case .Number:  return {t.number, 0, .Number, true}
	case .Percent:
		if s.has_whole {
			return {t.number * s.whole / 100, 0, .Length, true}
		}
		return {0, t.number, .Length, !s.bare}
	case .Dimension:
		name := text_of(r.c, t.text)
		if unit, ok := unit_find(name); ok {
			return {in_pixels(r.c, t.number, unit, s), 0, .Length, true}
		}
		if turn := angle_unit(name); turn != 0 {
			if s.turns {
				return {0, t.number * turn * 100 / math.TAU, .Length, true}
			}
			return {t.number * turn * 180 / math.PI, 0, .Angle, true}
		}
		if dots := dots_unit(name); dots != 0 {
			return {t.number * dots, 0, .Resolution, true}
		}
		if is_ms := html.same(name, "ms"); is_ms || html.same(name, "s") {
			return {t.number / (1000 if is_ms else 1), 0, .Time, true}
		}
	case .Ident: // https://www.w3.org/TR/css-values-4/#calc-constants
		word := text_of(r.c, t.text)
		if s.origin != nil {
			if part := origin_part(s.origin, word); part >= 0 {
				return {s.origin.parts[part], 0, .Number, true}
			}
		}
		if s.size != nil && html.same(word, "size") {
			return s.size^
		}
		switch {
		case html.same(word, "e"):         return {math.E, 0, .Number, true}
		case html.same(word, "pi"):        return {math.PI, 0, .Number, true}
		case html.same(word, "infinity"):  return {f32(math.INF), 0, .Number, true}
		case html.same(word, "-infinity"): return {f32(-math.INF), 0, .Number, true}
		case html.same(word, "nan"):       return {f32(math.NAN), 0, .Number, true}
		}
	case .Open:
		if t.char == '(' {
			return arguments_read(r, s, .Calc, depth + 1)
		}
	case .Function: return arguments_read(r, s, math_find(text_of(r.c, t.text)), depth + 1)
	}
	return
}