package launcher

import "lib:document/formulas"
import "lib:math"
import "lib:strings"

// What stands behind =: a sum as `calc` does it, one unit in another, or a whole number in other bases.

ANSWERS_MOST :: 4

Answer :: struct {
	about: string,
	bytes: [formulas.FORMAT_BYTES]u8, // what is copied
	count: int,
	unit:  string, // which is not
}

g_answers: [ANSWERS_MOST]Answer
g_sum_wrong: string // why there are none

@(private = "file")
Quantity :: enum u8 {
	Length, Area, Volume, Mass, Time, Speed, Data, Energy, Power, Pressure, Temperature,
}

@(private = "file")
Unit :: struct {
	names:    string, // with a blank between them. The first one is shown
	quantity: Quantity,
	size:     f64, // in the first unit of its quantity
	zero:     f64, // of a temperature: where it is on that scale
}

// Each as it is defined, so the inch is 2.54 cm, and gallons and what they are made of are those of the US. Two that only
// differ by case are told apart by it.
@(private = "file", rodata)
g_units := [?]Unit {
	{"m meter meters metre metres", .Length, 1, 0},
	{"km kilometer kilometers kilometre kilometres", .Length, 1000, 0},
	{"cm centimeter centimeters", .Length, 0.01, 0},
	{"mm millimeter millimeters", .Length, 0.001, 0},
	{"um micrometer micrometers", .Length, 1e-6, 0},
	{"in inch inches", .Length, 0.0254, 0},
	{"ft foot feet", .Length, 0.3048, 0},
	{"yd yard yards", .Length, 0.9144, 0},
	{"mi mile miles", .Length, 1609.344, 0},
	{"nmi", .Length, 1852, 0},

	{"m2 sqm", .Area, 1, 0},
	{"km2 sqkm", .Area, 1e6, 0},
	{"ha hectare hectares", .Area, 1e4, 0},
	{"ft2 sqft", .Area, 0.09290304, 0},
	{"mi2 sqmi", .Area, 2_589_988.110336, 0},
	{"acre acres", .Area, 4046.8564224, 0},

	{"l liter liters litre litres", .Volume, 1, 0},
	{"ml milliliter milliliters", .Volume, 0.001, 0},
	{"m3", .Volume, 1000, 0},
	{"gal gallon gallons", .Volume, 3.785411784, 0},
	{"pt pint pints", .Volume, 0.473176473, 0},
	{"cup cups", .Volume, 0.2365882365, 0},
	{"floz", .Volume, 0.0295735295625, 0},
	{"tbsp", .Volume, 0.01478676478125, 0},
	{"tsp", .Volume, 0.00492892159375, 0},

	{"kg kilogram kilograms", .Mass, 1, 0},
	{"g gram grams", .Mass, 0.001, 0},
	{"mg", .Mass, 1e-6, 0},
	{"t ton tons tonne tonnes", .Mass, 1000, 0}, // the metric one
	{"lb lbs pound pounds", .Mass, 0.45359237, 0},
	{"oz ounce ounces", .Mass, 0.028349523125, 0},
	{"st stone", .Mass, 6.35029318, 0},

	{"s sec second seconds", .Time, 1, 0},
	{"ms", .Time, 0.001, 0},
	{"us", .Time, 1e-6, 0},
	{"min minute minutes", .Time, 60, 0},
	{"h hr hour hours", .Time, 3600, 0},
	{"d day days", .Time, 86_400, 0},
	{"wk week weeks", .Time, 604_800, 0},
	{"yr year years", .Time, 31_557_600, 0}, // of 365.25 days

	{"m/s mps", .Speed, 1, 0},
	{"km/h kmh kph", .Speed, 1 / 3.6, 0},
	{"mph", .Speed, 0.44704, 0},
	{"kn knot knots", .Speed, 1852.0 / 3600, 0},

	{"B byte bytes", .Data, 1, 0},
	{"kB", .Data, 1e3, 0},
	{"MB", .Data, 1e6, 0},
	{"GB", .Data, 1e9, 0},
	{"TB", .Data, 1e12, 0},
	{"KiB", .Data, 1 << 10, 0},
	{"MiB", .Data, 1 << 20, 0},
	{"GiB", .Data, 1 << 30, 0},
	{"TiB", .Data, 1 << 40, 0},
	{"b bit bits", .Data, 0.125, 0},
	{"kb kbit", .Data, 125, 0},
	{"Mb Mbit", .Data, 125_000, 0},
	{"Gb Gbit", .Data, 125_000_000, 0},

	{"J joule joules", .Energy, 1, 0},
	{"kJ", .Energy, 1000, 0},
	{"kWh", .Energy, 3.6e6, 0},
	{"cal", .Energy, 4.184, 0},
	{"kcal", .Energy, 4184, 0},

	{"W watt watts", .Power, 1, 0},
	{"kW", .Power, 1000, 0},
	{"hp", .Power, 745.69987158227022, 0},

	{"Pa", .Pressure, 1, 0},
	{"hPa mbar", .Pressure, 100, 0},
	{"kPa", .Pressure, 1000, 0},
	{"bar", .Pressure, 1e5, 0},
	{"atm", .Pressure, 101_325, 0},
	{"psi", .Pressure, 6894.757293168361, 0},

	{"C celsius", .Temperature, 1, 0},
	{"F fahrenheit", .Temperature, 5.0 / 9, 32},
	{"K kelvin", .Temperature, 1, 273.15},
}

@(private = "file")
unit_name :: proc "contextless" (u: ^Unit) -> string {
	for i in 0 ..< len(u.names) {
		if u.names[i] == ' ' {
			return u.names[:i]
		}
	}
	return u.names
}

// One that is written just so comes before one that only differs by case.
@(private = "file")
unit_find :: proc "contextless" (name: string) -> (found: ^Unit) {
	for &u in g_units {
		rest := u.names
		for rest != "" {
			one: string
			one, rest = word_first(rest)
			if one == name {
				return &u
			}
			if found == nil && strings.equal_fold(one, name) {
				found = &u
			}
		}
	}
	return
}

@(private = "file")
word_first :: proc "contextless" (text: string) -> (word, rest: string) {
	for i in 0 ..< len(text) {
		if text[i] == ' ' {
			return text[:i], strings.trim_controls(text[i:])
		}
	}
	return text, ""
}

@(private = "file")
word_last :: proc "contextless" (text: string) -> (rest, word: string) {
	whole := strings.trim_controls(text)
	for i := len(whole) - 1; i >= 0; i -= 1 {
		if whole[i] == ' ' {
			return strings.trim_controls(whole[:i]), whole[i + 1:]
		}
	}
	return "", whole
}

@(private = "file")
answer_add :: proc "contextless" (about: string, text, unit: string) {
	a := &g_answers[g_list.count]
	a.about, a.unit = about, unit
	a.count = copy(a.bytes[:], text)
	g_list.count += 1
}

answer_text :: proc "contextless" (a: ^Answer) -> string {
	return string(a.bytes[:a.count])
}

sum_find :: proc "contextless" () {
	g_sum_wrong = ""
	text := search_text()
	if text == "" {
		return
	}
	only := formulas.Base.Dec
	is_only := false
	if rest, last := word_last(text); rest != "" {
		if before, between := word_last(rest); before != "" && is_between(between) {
			switch {
			case strings.equal_fold(last, "hex"): only, is_only, text = .Hex, true, before
			case strings.equal_fold(last, "bin"): only, is_only, text = .Bin, true, before
			case strings.equal_fold(last, "oct"): only, is_only, text = .Oct, true, before
			case strings.equal_fold(last, "dec"): only, is_only, text = .Dec, true, before
			case:
				units_convert(before, last)
				return
			}
		}
	}
	buffer: [formulas.FORMAT_BYTES]u8
	value, error, _ := formulas.evaluate(text, {})
	WHOLE_MOST :: 1 << 53 // each whole number up to there is one of f64
	is_whole := error == .None && value.number >= 0 && value.number < WHOLE_MOST && math.floor(value.number) == value.number
	bits := u64(value.number) if is_whole else 0
	if has_base(text) && (error != .None || !is_whole && value.number >= WHOLE_MOST) {
		// Whole numbers of 64 bits, with the signs for their bits
		wide, wide_error, _ := formulas.evaluate(text, {mode = .Programmer, width = 64})
		if wide_error == .None {
			error, is_whole, bits = .None, true, wide.bits
		}
	}
	if error != .None {
		g_sum_wrong = formulas.error_text(error)
		return
	}
	if !is_whole {
		if is_only && only != .Dec {
			g_sum_wrong = "Only whole numbers from 0 on"
			return
		}
		answer_add("Result", formulas.number_format(&buffer, value.number), "")
		return
	}
	@(static, rodata) ABOUT := [formulas.Base]string{.Dec = "Decimal", .Hex = "Hexadecimal", .Oct = "Octal", .Bin = "Binary"}
	for base in formulas.Base {
		if is_only && base != only || !is_only && base == .Oct {
			continue
		}
		answer_add(ABOUT[base], formulas.bits_format(&buffer, bits, 64, false, base), "")
	}
}

@(private = "file")
is_between :: proc "contextless" (word: string) -> bool {
	return strings.equal_fold(word, "to") || strings.equal_fold(word, "in") || strings.equal_fold(word, "as") || word == "->"
}

@(private = "file")
has_base :: proc "contextless" (text: string) -> bool {
	return strings.find_fold(text, "0x") >= 0 || strings.find_fold(text, "0b") >= 0 || strings.find_fold(text, "0o") >= 0
}

// `from` is "72 F", "72F" or "(2 + 3) km".
@(private = "file")
units_convert :: proc "contextless" (from, name: string) {
	to := unit_find(name)
	if to == nil {
		g_sum_wrong = "Unknown unit behind it"
		return
	}
	// The longest unit at the end counts: km/h, and not h.
	number := ""
	unit: ^Unit
	for i in 0 ..< len(from) {
		is_letter := strings.lower(from[i]) >= 'a' && strings.lower(from[i]) <= 'z'
		if !is_letter || i > 0 && strings.lower(from[i - 1]) >= 'a' && strings.lower(from[i - 1]) <= 'z' {
			continue
		}
		if unit = unit_find(from[i:]); unit != nil {
			number = strings.trim_controls(from[:i])
			break
		}
	}
	switch {
	case unit == nil:
		g_sum_wrong = "Unknown unit"
		return
	case unit.quantity != to.quantity:
		g_sum_wrong = "Those two are not of one kind"
		return
	}
	value := formulas.Value{number = 1}
	if number != "" {
		error: formulas.Error
		value, error, _ = formulas.evaluate(number, {})
		if error != .None {
			g_sum_wrong = formulas.error_text(error)
			return
		}
	}
	result := value.number
	if unit != to {
		result = (value.number - unit.zero) * unit.size / to.size + to.zero
	}
	if math.is_inf(result) || math.is_nan(result) {
		g_sum_wrong = formulas.error_text(.Too_Large)
		return
	}
	buffer: [formulas.FORMAT_BYTES]u8
	answer_add("Converted", formulas.number_format(&buffer, result), unit_name(to))
}
