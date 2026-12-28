package calc

import "base:intrinsics"
import "lib:strings"

/*
Units: "5 km to mi". A unit is a fraction of whole numbers, as all of these are exact by definition:
the inch of 2.54 cm, the pound of 0.45359237 kg, the nautical mile of 1852 m, the standard atmosphere, the calorie of
4.184 J and the Btu of the International Table in NIST SP 811 (2008), appendix B.8 with its footnotes 9 and 22
(https://www.nist.gov/pml/special-publication-811), the gallon of 231 cubic inches in NIST Handbook 44, appendix C,
the imperial one of 4.54609 l in SP 811 too, and KiB and so on as powers of 1024. A pound-force is that of the standard
gravity, 9.80665 m/s2, and a horsepower 550 foot-pounds of it a second.
*/

Quantity :: enum u8 {
	Length, // in m
	Area, // m2
	Volume, // l
	Mass, // kg
	Time, // s
	Speed, // m/s
	Data, // B
	Energy, // J
	Power, // W
	Pressure, // Pa
	Temperature, // see temperature_convert
}

Unit :: struct {
	names:     string, // with a blank between them. The first one is shown
	quantity:  Quantity,
	size, per: u64, // it is size / per of the unit in Quantity
}

INCH3    :: 254 * 254 * 254 // cubic inches in 10^-9 l
GALLON   :: 231 * INCH3 // US
#assert(GALLON == 3_785_411_784)
GALLON_UK :: 4_546_090 // in 10^-6 l
POUND    :: 45_359_237 // in 10^-8 kg
FOOT2    :: 3048 * 3048 // square feet in 10^-8 m2

// Where two only differ by case, the one that is meant more often is first.
@(rodata)
UNITS := [?]Unit {
	{"m meter meters metre metres", .Length, 1, 1},
	{"km kilometer kilometers kilometre kilometres", .Length, 1000, 1},
	{"dm", .Length, 1, 10},
	{"cm centimeter centimeters centimetre centimetres", .Length, 1, 100},
	{"mm millimeter millimeters millimetre millimetres", .Length, 1, 1000},
	{"um micrometer micrometers micron microns", .Length, 1, 1_000_000},
	{"nm nanometer nanometers", .Length, 1, 1_000_000_000},
	{"in inch inches", .Length, 254, 10_000},
	{"ft foot feet", .Length, 3048, 10_000},
	{"yd yard yards", .Length, 9144, 10_000},
	{"mi mile miles", .Length, 1_609_344, 1000},
	{"nmi", .Length, 1852, 1},

	{"m2 sqm", .Area, 1, 1},
	{"km2 sqkm", .Area, 1_000_000, 1},
	{"cm2 sqcm", .Area, 1, 10_000},
	{"mm2 sqmm", .Area, 1, 1_000_000},
	{"ha hectare hectares", .Area, 10_000, 1},
	{"in2 sqin", .Area, 254 * 254, 100_000_000},
	{"ft2 sqft", .Area, FOOT2, 100_000_000},
	{"yd2 sqyd", .Area, 9 * FOOT2, 100_000_000},
	{"mi2 sqmi", .Area, 5280 * 5280 * FOOT2, 100_000_000},
	{"acre acres", .Area, 43_560 * FOOT2, 100_000_000}, // the international one

	{"l liter liters litre litres dm3", .Volume, 1, 1},
	{"ml milliliter milliliters cm3 cc", .Volume, 1, 1000},
	{"cl", .Volume, 1, 100},
	{"dl", .Volume, 1, 10},
	{"m3", .Volume, 1000, 1},
	{"in3", .Volume, INCH3, 1_000_000_000},
	{"ft3", .Volume, 1728 * INCH3, 1_000_000_000},
	{"gal gallon gallons", .Volume, GALLON, 1_000_000_000},
	{"qt quart quarts", .Volume, GALLON, 4_000_000_000},
	{"pt pint pints", .Volume, GALLON, 8_000_000_000},
	{"cup cups", .Volume, GALLON, 16_000_000_000},
	{"floz", .Volume, GALLON, 128_000_000_000},
	{"tbsp tablespoon tablespoons", .Volume, GALLON, 256_000_000_000},
	{"tsp teaspoon teaspoons", .Volume, GALLON, 768_000_000_000},
	{"ukgal", .Volume, GALLON_UK, 1_000_000},
	{"ukpt", .Volume, GALLON_UK, 8_000_000},
	{"ukfloz", .Volume, GALLON_UK, 160_000_000},

	{"kg kilogram kilograms", .Mass, 1, 1},
	{"g gram grams", .Mass, 1, 1000},
	{"mg milligram milligrams", .Mass, 1, 1_000_000},
	{"ug microgram micrograms", .Mass, 1, 1_000_000_000},
	{"t ton tons tonne tonnes", .Mass, 1000, 1}, // the metric one
	{"lb lbs pound pounds", .Mass, POUND, 100_000_000},
	{"oz ounce ounces", .Mass, POUND, 1_600_000_000},
	{"st stone stones", .Mass, 14 * POUND, 100_000_000},

	{"s sec second seconds", .Time, 1, 1},
	{"ms millisecond milliseconds", .Time, 1, 1000},
	{"us microsecond microseconds", .Time, 1, 1_000_000},
	{"ns nanosecond nanoseconds", .Time, 1, 1_000_000_000},
	{"min minute minutes", .Time, 60, 1},
	{"h hr hour hours", .Time, 3600, 1},
	{"d day days", .Time, 86_400, 1},
	{"wk week weeks", .Time, 604_800, 1},
	{"yr year years", .Time, 31_557_600, 1}, // of 365.25 days

	{"m/s mps", .Speed, 1, 1},
	{"km/h kmh kph", .Speed, 10, 36},
	{"mph mi/h", .Speed, 1_609_344, 3_600_000},
	{"kn kt knot knots", .Speed, 1852, 3600},
	{"ft/s fps", .Speed, 3048, 10_000},

	{"B byte bytes", .Data, 1, 1},
	{"kB", .Data, 1000, 1},
	{"MB", .Data, 1_000_000, 1},
	{"GB", .Data, 1_000_000_000, 1},
	{"TB", .Data, 1_000_000_000_000, 1},
	{"PB", .Data, 1_000_000_000_000_000, 1},
	{"KiB", .Data, 1 << 10, 1},
	{"MiB", .Data, 1 << 20, 1},
	{"GiB", .Data, 1 << 30, 1},
	{"TiB", .Data, 1 << 40, 1},
	{"PiB", .Data, 1 << 50, 1},
	{"bit bits b", .Data, 1, 8},
	{"kbit kb", .Data, 1000, 8},
	{"Mbit Mb", .Data, 1_000_000, 8},
	{"Gbit Gb", .Data, 1_000_000_000, 8},

	{"J joule joules", .Energy, 1, 1},
	{"kJ", .Energy, 1000, 1},
	{"Wh", .Energy, 3600, 1},
	{"kWh", .Energy, 3_600_000, 1},
	{"cal calorie calories", .Energy, 4184, 1000},
	{"kcal", .Energy, 4184, 1},
	{"Btu", .Energy, 105_505_585_262, 100_000_000},

	{"W watt watts", .Power, 1, 1},
	{"kW", .Power, 1000, 1},
	{"MW", .Power, 1_000_000, 1},
	{"hp horsepower", .Power, 74_569_987_158_227_022, 100_000_000_000_000},

	{"Pa pascal pascals", .Pressure, 1, 1},
	{"hPa mbar", .Pressure, 100, 1},
	{"kPa", .Pressure, 1000, 1},
	{"MPa", .Pressure, 1_000_000, 1},
	{"bar", .Pressure, 100_000, 1},
	{"atm", .Pressure, 101_325, 1},
	{"psi", .Pressure, 44_482_216_152_605, 6_451_600_000}, // 4.4482216152605 N on 0.00064516 m2

	{"C celsius", .Temperature, 0, 0},
	{"F fahrenheit", .Temperature, 0, 1},
	{"K kelvin", .Temperature, 0, 2},
}

// The unit of that name, or nil. One with the same case comes before all others.
unit_find :: proc "contextless" (name: string) -> ^Unit {
	name := name
	if len(name) > 2 && name[:2] == "\u00B0" { // a degree sign
		name = name[2:]
	}
	found: ^Unit
	for &unit in UNITS {
		for at := 0; at < len(unit.names); {
			end := at
			for end < len(unit.names) && unit.names[end] != ' ' {
				end += 1
			}
			if one := unit.names[at:end]; one == name {
				return &unit
			} else if found == nil && strings.equal_fold(one, name) {
				found = &unit
			}
			at = end + 1
		}
	}
	return found
}

unit_name :: proc "contextless" (unit: ^Unit) -> string {
	for i in 0 ..< len(unit.names) {
		if unit.names[i] == ' ' {
			return unit.names[:i]
		}
	}
	return unit.names
}

@(private = "file")
common_divisor :: proc "contextless" (a, b: u64) -> u64 {
	a, b := a, b
	for b != 0 {
		a, b = b, a % b
	}
	return max(a, 1)
}

/*
Both have to be of one quantity. The two fractions become one of the smallest numbers first, so nearly always only two
steps are rounded, and the result has more right digits than are shown.
*/
unit_convert :: proc "contextless" (value: f64, from, to: ^Unit) -> f64 {
	if from == to {
		return value
	}
	if from.quantity == .Temperature {
		return temperature_convert(value, from.per, to.per)
	}
	// value * (from.size * to.per) / (from.per * to.size)
	a, b, c, d := from.size, to.per, from.per, to.size
	for x in ([2]^u64{&a, &b}) {
		for y in ([2]^u64{&c, &d}) {
			divisor := common_divisor(x^, y^)
			x^ /= divisor
			y^ /= divisor
		}
	}
	up, up_wide := intrinsics.overflow_mul(a, b)
	down, down_wide := intrinsics.overflow_mul(c, d)
	if up_wide || down_wide || up > 1 << 53 || down > 1 << 53 {
		return value * f64(a) / f64(c) * f64(b) / f64(d)
	}
	return value * f64(up) / f64(down)
}

// `from` and `to` are 0 for Celsius, 1 for Fahrenheit and 2 for Kelvin.
@(private = "file")
temperature_convert :: proc "contextless" (value: f64, from, to: u64) -> f64 {
	switch from * 3 + to {
	case 1: return value * 9 / 5 + 32
	case 2: return value + 273.15
	case 3: return (value - 32) * 5 / 9
	case 5: return (value + 459.67) * 5 / 9
	case 6: return value - 273.15
	case 7: return value * 9 / 5 - 459.67
	}
	return value
}

Conversion :: struct {
	number:   string, // what is in front of the first unit: an expression, or nothing for 1
	from, to: ^Unit,
	unknown:  string, // a unit that nobody knows
}

@(private = "file")
is_letter :: proc "contextless" (c: u8) -> bool {
	return (strings.lower(c) >= 'a' && strings.lower(c) <= 'z') || c >= 0x80
}

@(private = "file")
word_last :: proc "contextless" (text: string) -> (rest, word: string) {
	end := len(text)
	for end > 0 && text[end - 1] == ' ' {
		end -= 1
	}
	start := end
	for start > 0 && text[start - 1] != ' ' {
		start -= 1
	}
	return text[:start], text[start:end]
}

// Takes "<number> <unit> to <unit>" apart, also with "in", "as" or "->". Not ok if it is something else.
conversion_read :: proc "contextless" (text: string) -> (c: Conversion, ok: bool) {
	rest, to, between, from: string
	rest, to = word_last(text)
	rest, between = word_last(rest)
	if !strings.equal_fold(between, "to") && !strings.equal_fold(between, "in") && !strings.equal_fold(between, "as") && between != "->" {
		return
	}
	if rest, from = word_last(rest); from == "" {
		return
	}
	c.to = unit_find(to)
	if c.to == nil {
		c.unknown = to
	}
	// The number can stand right in front of its unit: 5km, or (2+3)km.
	first := -1
	for i in 0 ..< len(from) {
		if i > 0 && is_letter(from[i - 1]) || !is_letter(from[i]) {
			continue
		}
		if first < 0 {
			first = i
		}
		if c.from = unit_find(from[i:]); c.from != nil {
			c.number = text[:len(rest) + i]
			return c, true
		}
	}
	c.unknown = from[max(first, 0):]
	return c, true
}
