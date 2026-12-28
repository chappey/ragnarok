#+vet !unused-procedures
package js

import "lib:math"

/*
Intl.NumberFormat: https://402.ecma-international.org/12.0/#numberformat-objects

A number is a row of decimal digits here, as a string or a BigInt may have more of them than a Number can tell apart. All that
is done to it is moving its point and rounding it once.
*/

@(private)
Style :: enum u8 {
	Decimal,
	Percent,
	Currency,
	Unit,
}

@(private="file")
Currency_Display :: enum u8 {
	Code,
	Symbol,
	Narrow,
	Name,
}

@(private)
Unit_Display :: enum u8 {
	Short,
	Narrow,
	Long,
}

@(private)
Notation :: enum u8 {
	Standard,
	Scientific,
	Engineering,
	Compact,
}

@(private="file")
Grouping :: enum u8 {
	None,
	Two, // only if there are two digits in front of the first comma
	Auto, // the same as the next one in English
	Always,
}

@(private)
Sign_Display :: enum u8 {
	Auto,
	Never,
	Always,
	Except_Zero,
	Negative,
}

@(private)
Rounding_Priority :: enum u8 {
	Auto,
	More,
	Less,
}

// The texts for a script, in the order of these
@(private="file", rodata) STYLES := [?]string{"decimal", "percent", "currency", "unit"}
@(private="file", rodata) CURRENCY_DISPLAYS := [?]string{"code", "symbol", "narrowSymbol", "name"}
@(private="file", rodata) CURRENCY_SIGNS := [?]string{"standard", "accounting"}
@(private="file", rodata) UNIT_DISPLAYS := [?]string{"short", "narrow", "long"}
@(private, rodata) NOTATIONS := [?]string{"standard", "scientific", "engineering", "compact"}
@(private, rodata) COMPACT_DISPLAYS := [?]string{"short", "long"}
@(private="file", rodata) GROUPINGS := [?]string{"false", "min2", "auto", "always", "true"}
@(private="file", rodata) SIGN_DISPLAYS := [?]string{"auto", "never", "always", "exceptZero", "negative"}
@(private="file", rodata) PRIORITIES := [?]string{"auto", "morePrecision", "lessPrecision"}
@(private="file", rodata) ZERO_DISPLAYS := [?]string{"auto", "stripIfInteger"}
@(private, rodata) ROUND_MODES := [Round_Mode]string {
	.Ceil = "ceil", .Floor = "floor", .Expand = "expand", .Trunc = "trunc", .Half_Ceil = "halfCeil", .Half_Floor = "halfFloor",
	.Half_Expand = "halfExpand", .Half_Trunc = "halfTrunc", .Half_Even = "halfEven",
}

// How many digits there are, which Intl.PluralRules has too
@(private)
Digit_Rules :: struct {
	integer_least:                        u8,
	fraction_least, fraction_most:        u8,
	significant_least, significant_most:  u8,
	has_fraction, has_significant:        bool, // Both are so if the priority says which counts.
	priority:                             Rounding_Priority,
	mode:                                 Round_Mode,
	strips_zeroes:                        bool,
	notation:                             Notation,
	is_long:                              bool, // of the compact notation
	increment:                            u16,
}

@(private="file") NO_UNIT :: 0xFF

@(private)
Number_Rules :: struct {
	using digits:     Digit_Rules,
	style:            Style,
	currency_display: Currency_Display,
	is_accounting:    bool,
	unit_display:     Unit_Display,
	grouping:         Grouping,
	sign:             Sign_Display,
	unit, per:        u8, // records of UNITS_OF_MEASURE, or NO_UNIT
	currency:         [3]u8,
	zero:             rune, // the digit
}

@(private="file")
Number_Format :: struct {
	using service: Intl_Service,
	using rules:   Number_Rules,
}

// What each number gets that is written without a wish
@(private, rodata)
RULES_USUAL := Number_Rules {
	digits = {integer_least = 1, fraction_most = 3, has_fraction = true, mode = .Half_Expand, increment = 1},
	grouping = .Auto, currency_display = .Symbol, unit = NO_UNIT, per = NO_UNIT, zero = '0',
}

// -- Reading the options --

@(private)
is_currency :: proc "contextless" (s: ^String) -> bool {
	for i in 0 ..< int(s.length) {
		if c := unit_at(s, i) | 32; c < 'a' || c > 'z' {
			return false
		}
	}
	return s.length == 3
}

@(private="file")
currency_digits :: proc "contextless" (currency: string) -> int {
	for c in CURRENCY_DIGITS {
		if _, found := record_of(c.codes, currency); found {
			return c.digits
		}
	}
	return 2
}

@(private)
unit_find :: proc "contextless" (name: string) -> u8 {
	at := u8(0)
	for rest := string(UNITS_OF_MEASURE); rest != ""; at += 1 {
		record := record_next(&rest)
		if record_next(&record, '|') == name {
			return at
		}
	}
	return NO_UNIT
}

@(private="file")
unit_record :: proc "contextless" (unit: u8) -> (record: string) {
	rest := string(UNITS_OF_MEASURE)
	for _ in 0 ..= unit {
		record = record_next(&rest)
	}
	return
}

// One of them, or one per another
// https://402.ecma-international.org/12.0/#sec-iswellformedunitidentifier
@(private="file")
unit_read :: proc "contextless" (s: ^String) -> (unit, per: u8, ok: bool) {
	buffer: [64]u8
	if int(s.length) > len(buffer) || .Wide in s.flags {
		return
	}
	text := string(narrow(s)[:s.length])
	unit, per = unit_find(text), NO_UNIT
	if unit != NO_UNIT {
		return unit, per, true
	}
	for i in 0 ..< len(text) {
		if i + 5 < len(text) && text[i:i + 5] == "-per-" {
			unit, per = unit_find(text[:i]), unit_find(text[i + 5:])
			return unit, per, unit != NO_UNIT && per != NO_UNIT
		}
	}
	return
}

// Where the digit 0 of a numbering system is, or 0 if we do not have it
@(private)
system_zero :: proc "contextless" (name: string) -> rune {
	for rest := string(NUMBER_SYSTEMS); rest != ""; {
		record := record_next(&rest)
		if record_next(&record, ' ') == name {
			zero := rune(0)
			for c in transmute([]u8)record {
				zero = zero << 4 | rune(c - '0' if c <= '9' else c - 'A' + 10)
			}
			return zero
		}
	}
	return 0
}

@(private)
system_name :: proc "contextless" (zero: rune) -> (name: string) {
	for rest := string(NUMBER_SYSTEMS); rest != ""; {
		record := record_next(&rest)
		name = record_next(&record, ' ')
		if system_zero(name) == zero {
			return
		}
	}
	return "latn"
}

@(private)
put_digit :: proc "contextless" (b: ^Builder, zero: rune, digit: u8) { // of '0' to '9'
	if zero == HANIDEC_ZERO {
		put_rune(b, HANIDEC[digit - '0'])
	} else {
		put_rune(b, zero + rune(digit - '0'))
	}
}

// Which numbering system it is, from the option or else from the tag
@(private)
option_system :: proc "contextless" (vm: ^VM, options: Value) -> (zero: rune, ok: bool) {
	buffer: [16]u8
	name := option_type(vm, options, "numberingSystem", buffer[:]) or_return
	return system_zero(name) if name != "" else 0, true
}

// The locale for a service whose tag can only say which numbering system it is. `wish` is what option_system gave.
@(private)
locale_find_system :: proc "contextless" (list: ^Array, is_lookup: bool, wish: rune) -> (found: Found_Locale, zero: rune, follows_tag: bool) {
	extension: string
	found, extension = locale_find(list, is_lookup)
	name, _ := extension_value(extension, "nu")
	of_tag := system_zero(name)
	follows_tag = of_tag != 0 && (wish == 0 || wish == of_tag)
	zero = wish if wish != 0 else of_tag if of_tag != 0 else '0'
	return
}

// The name of that
@(private)
locale_name_system :: proc "contextless" (vm: ^VM, found: Found_Locale, zero: rune, follows_tag: bool) -> (v: Value, ok: bool) {
	buffer: [16]u8
	size := 0
	if follows_tag {
		size = copy(buffer[:], "-nu-") + copy(buffer[4:], system_name(zero))
	}
	return locale_name(vm, found, string(buffer[:size]))
}

// https://402.ecma-international.org/12.0/#sec-setnfdigitoptions
@(private)
digit_rules_read :: proc "contextless" (vm: ^VM, options: Value, d: ^Digit_Rules, least, most: int) -> bool {
	v := option_get(vm, options, "minimumIntegerDigits") or_return
	d.integer_least = u8(option_number(vm, v, "minimumIntegerDigits", 1, 21, 1) or_return)
	fraction_least := option_get(vm, options, "minimumFractionDigits") or_return
	fraction_most := option_get(vm, options, "maximumFractionDigits") or_return
	significant_least := option_get(vm, options, "minimumSignificantDigits") or_return
	significant_most := option_get(vm, options, "maximumSignificantDigits") or_return
	v = option_get(vm, options, "roundingIncrement") or_return
	d.increment = u16(option_number(vm, v, "roundingIncrement", 1, 5000, 1) or_return)
	switch d.increment {
	case 1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 2500, 5000:
	case: return throw_range(vm, "Invalid value for the option roundingIncrement")
	}
	d.mode = option_rounding(vm, options, .Half_Expand) or_return
	d.priority = Rounding_Priority(option_text(vm, options, "roundingPriority", PRIORITIES[:], 0) or_return)
	d.strips_zeroes = option_is(vm, options, "trailingZeroDisplay", ZERO_DISPLAYS) or_return

	most := least if d.increment != 1 else most
	asks_significant := significant_least != UNDEFINED || significant_most != UNDEFINED
	asks_fraction := fraction_least != UNDEFINED || fraction_most != UNDEFINED
	d.has_significant, d.has_fraction = true, true
	if d.priority == .Auto {
		d.has_significant = asks_significant
		d.has_fraction = !asks_significant && (asks_fraction || d.notation != .Compact)
	}
	if d.has_significant {
		low, high := 1, 21
		if asks_significant {
			low = option_number(vm, significant_least, "minimumSignificantDigits", 1, 21, 1) or_return
			high = option_number(vm, significant_most, "maximumSignificantDigits", low, 21, 21) or_return
		}
		d.significant_least, d.significant_most = u8(low), u8(high)
	}
	if d.has_fraction {
		low, high := least, most
		if asks_fraction {
			low = option_number(vm, fraction_least, "minimumFractionDigits", 0, 100, -1) or_return
			high = option_number(vm, fraction_most, "maximumFractionDigits", 0, 100, -1) or_return
			if low < 0 {
				low = min(least, high)
			} else if high < 0 {
				high = max(most, low)
			} else if low > high {
				return throw_range(vm, "maximumFractionDigits value is out of range")
			}
		}
		d.fraction_least, d.fraction_most = u8(low), u8(high)
	}
	if !d.has_significant && !d.has_fraction { // compact without a wish: two digits, or all of an integer
		d.has_significant, d.has_fraction, d.priority = true, true, .More
		d.fraction_least, d.fraction_most, d.significant_least, d.significant_most = 0, 0, 1, 2
	}
	if d.increment != 1 {
		if d.has_significant {
			return throw_type(vm, "roundingIncrement is only for digits behind the point")
		}
		if d.fraction_least != d.fraction_most {
			return throw_range(vm, "roundingIncrement needs as many digits at most as at least")
		}
	}
	return true
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat from its third step on
@(private="file")
number_rules_read :: proc "contextless" (vm: ^VM, locales, wishes: Value) -> (r: Number_Rules, found: Found_Locale, follows_tag: bool, ok: bool) {
	r = RULES_USUAL
	list := locales_read(vm, locales) or_return
	options := options_coerce(vm, wishes) or_return
	is_lookup := option_matcher(vm, options) or_return
	zero := option_system(vm, options) or_return
	found, r.zero, follows_tag = locale_find_system(list, is_lookup, zero)

	r.style = Style(option_text(vm, options, "style", STYLES[:], 0) or_return)
	v := option_get(vm, options, "currency") or_return
	if v == UNDEFINED {
		if r.style == .Currency {
			return r, found, follows_tag, throw_type(vm, "Currency code is required with currency style.")
		}
	} else {
		s := to_string(vm, v) or_return
		if !is_currency(s) {
			return r, found, follows_tag, throw_range(vm, "Invalid currency code")
		}
		for &c, i in r.currency {
			c = u8(unit_at(s, i)) & 0xDF
		}
	}
	r.currency_display = Currency_Display(option_text(vm, options, "currencyDisplay", CURRENCY_DISPLAYS[:], 1) or_return)
	r.is_accounting = option_is(vm, options, "currencySign", CURRENCY_SIGNS) or_return
	v = option_get(vm, options, "unit") or_return
	if v == UNDEFINED {
		if r.style == .Unit {
			return r, found, follows_tag, throw_type(vm, "Unit is required with unit style.")
		}
	} else {
		s := to_string(vm, v) or_return
		is_known: bool
		if r.unit, r.per, is_known = unit_read(s); !is_known {
			return r, found, follows_tag, throw_range(vm, "Invalid unit")
		}
	}
	r.unit_display = Unit_Display(option_text(vm, options, "unitDisplay", UNIT_DISPLAYS[:], 0) or_return)
	r.notation = Notation(option_text(vm, options, "notation", NOTATIONS[:], 0) or_return)

	least, most := 0, 3
	if r.style == .Currency && r.notation == .Standard {
		least = currency_digits(string(r.currency[:]))
		most = least
	} else if r.style == .Percent {
		most = 0
	}
	digit_rules_read(vm, options, &r.digits, least, most) or_return
	r.is_long = option_is(vm, options, "compactDisplay", COMPACT_DISPLAYS) or_return

	usual := Grouping.Two if r.notation == .Compact else .Auto
	v = option_get(vm, options, "useGrouping") or_return
	switch {
	case v == UNDEFINED: r.grouping = usual
	case v == TRUE:      r.grouping = .Always
	case !to_boolean(v): r.grouping = .None
	case:
		s := to_string(vm, v) or_return
		switch which := text_index(string_value(s), GROUPINGS[:]); which {
		case -1:   return r, found, follows_tag, throw_range(vm, "Invalid value for the option useGrouping")
		case 0, 4: r.grouping = usual // for historical reasons
		case:      r.grouping = Grouping(which)
		}
	}
	r.sign = Sign_Display(option_text(vm, options, "signDisplay", SIGN_DISPLAYS[:], 0) or_return)
	return r, found, follows_tag, true
}

// -- A number of digits --

@(private="file")
Exact_Kind :: enum u8 {
	Finite,
	Infinity,
	Nan,
}

@(private="file") SPARE :: 8 // digits of room at both ends, for rounding

/*
0.digits times ten to the power of `point`, so 12.5 has a point of 2 and 0.05 one of -1. The first digit is not 0, and there
are none for zero itself.
*/
@(private)
Exact :: struct {
	kind:        Exact_Kind,
	is_negative: bool,
	far:         [^]u8, // where they are if there are many, or nil
	from, count: int, // The digits are characters.
	point:       int,
	near:        [32 + 2 * SPARE]u8,
}

@(private)
exact_digits :: proc "contextless" (e: ^Exact) -> [^]u8 {
	return e.far if e.far != nil else raw_data(e.near[:])
}

@(private="file")
exact_room :: proc "contextless" (vm: ^VM, e: ^Exact, count: int) -> bool {
	e.from, e.count, e.far = SPARE, 0, nil
	if count > len(e.near) - 2 * SPARE {
		burn(vm, count >> 4) or_return
		e.far = raw_new(vm, u8, count + 2 * SPARE)
		return e.far != nil
	}
	return true
}

@(private="file")
exact_trim :: proc "contextless" (e: ^Exact) {
	digits := exact_digits(e)
	for e.count > 0 && digits[e.from] == '0' {
		e.from += 1
		e.count -= 1
		e.point -= 1
	}
	for e.count > 0 && digits[e.from + e.count - 1] == '0' {
		e.count -= 1
	}
	if e.count == 0 {
		e.point = 1 // as if it was written as 0
	}
}

// A sign, digits with a point among them, and an exponent: it is known to be a number.
@(private="file")
exact_read :: proc "contextless" (vm: ^VM, e: ^Exact, s: ^String, from, to: int) -> bool {
	exact_room(vm, e, to - from) or_return
	digits := exact_digits(e)
	at := from
	is_behind := false
	number: for ; at < to; at += 1 {
		switch c := u8(unit_at(s, at)); c {
		case '-': e.is_negative = true
		case '+':
		case '.': is_behind = true
		case 'e', 'E': break number
		case:
			if e.count == 0 && c == '0' { // in front of the first one that counts
				e.point -= int(is_behind)
				continue
			}
			digits[e.from + e.count] = c
			e.count += 1
			e.point += int(!is_behind)
		}
	}
	if at < to {
		power, is_below := 0, false
		for i in at + 1 ..< to {
			switch c := u8(unit_at(s, i)); c {
			case '-': is_below = true
			case '+':
			case: power = min(power * 10 + int(c - '0'), 1 << 40)
			}
		}
		e.point += -power if is_below else power
	}
	exact_trim(e)
	return true
}

@(private)
exact_from_number :: proc "contextless" (number: f64) -> (e: Exact) {
	if number != number {
		e.kind = .Nan
		return
	}
	e.is_negative = transmute(u64)number >> 63 != 0
	if abs(number) == math.INF {
		e.kind = .Infinity
		return
	}
	buffer: [NUMBER_TEXT]u8
	e.from = SPARE
	power, is_below, is_behind, has_power := 0, false, false, false
	for c in transmute([]u8)number_text(buffer[:], abs(number)) {
		switch {
		case c == '.': is_behind = true
		case c == 'e': has_power = true
		case c == '-': is_below = true
		case c == '+':
		case has_power: power = power * 10 + int(c - '0')
		case e.count == 0 && c == '0': e.point -= int(is_behind)
		case:
			e.near[e.from + e.count] = c // They are 21 at most.
			e.count += 1
			e.point += int(!is_behind)
		}
	}
	e.point += -power if is_below else power
	exact_trim(&e)
	return
}

// A whole number with its point moved to the left. It can have 28 digits.
@(private)
exact_from_whole :: proc "contextless" (number: i128, places: int) -> (e: Exact) {
	e.is_negative = number < 0
	e.from, e.count, e.point = SPARE, 28, 28 - places
	rest, digit := abs(number), i128(0)
	#reverse for &c in e.near[SPARE:][:28] {
		rest, digit = ns_split(rest, 10)
		c = '0' + u8(digit)
	}
	exact_trim(&e)
	return
}

// https://402.ecma-international.org/12.0/#sec-tointlmathematicalvalue
@(private)
exact_from_value :: proc "contextless" (vm: ^VM, v: Value, e: ^Exact) -> bool {
	e^ = {}
	primitive := v if is_number(v) else to_primitive(vm, v, .Number) or_return
	keep(vm, primitive)
	if is_string(primitive) {
		s := as_string(primitive)
		number := string_number(vm, s)
		burn(vm, 0) or_return
		if number != number || abs(number) == math.INF || number == 0 {
			e^ = exact_from_number(number)
			return true
		}
		from, to := trimmed(vm, s)
		if to - from > 2 && unit_at(s, from) == '0' && unit_at(s, from + 1) > '9' { // 0x and so on, without a point
			primitive = keep(vm, string_big(vm, s) or_return)
		} else {
			return exact_read(vm, e, s, from, to)
		}
	}
	if is_big(primitive) {
		s := big_text(vm, as_big(primitive)) or_return
		keep(vm, string_value(s))
		return exact_read(vm, e, s, 0, int(s.length))
	}
	e^ = exact_from_number(to_number(vm, primitive) or_return)
	return true
}

@(private="file")
exact_copy :: proc "contextless" (vm: ^VM, e: ^Exact) -> (made: Exact, ok: bool) {
	made = e^
	if e.far != nil {
		exact_room(vm, &made, e.count) or_return
		made.count = e.count
		copy(exact_digits(&made)[made.from:made.from + made.count], e.far[e.from:e.from + e.count])
	}
	return made, true
}

/*
Rounds to a multiple of `increment` in the last of `places` digits behind the point, or in front of it if that is negative. Each
increment that there may be divides 100,000, so only five digits decide.
https://402.ecma-international.org/12.0/#sec-torawfixed
https://402.ecma-international.org/12.0/#sec-applyunsignedroundingmode
*/
@(private="file")
exact_round :: proc "contextless" (e: ^Exact, places, increment: int, mode: Round_Mode) {
	WINDOW :: 5
	digits := exact_digits(e)
	kept := e.point + places
	if e.count == 0 || kept >= e.count + WINDOW || kept >= e.count && increment == 1 {
		return
	}
	for i in e.count ..< kept {
		digits[e.from + i] = '0'
	}
	// What is behind the last kept digit, in halves of that: 0 for nothing, 1 for less than one half, 2 and 3
	behind := 0
	if kept < 0 {
		behind = 1
	} else if kept < e.count {
		first := digits[e.from + kept]
		has_more := e.count > kept + 1
		behind = 3 if first > '5' || first == '5' && has_more else 2 if first == '5' else 1 if first > '0' || has_more else 0
	}
	for i in 1 ..= WINDOW + 1 {
		digits[e.from - i] = '0'
	}
	end := e.from + max(kept, 0)
	number := 0
	for c in digits[end - WINDOW:end] {
		number = number * 10 + int(c - '0')
	}
	rest := number % increment
	number -= rest
	if rest > 0 || behind > 0 {
		order := 4 * rest + behind - 2 * increment // to the half of an increment, in quarters
		is_up: bool
		switch mode {
		case .Ceil:        is_up = !e.is_negative
		case .Floor:       is_up = e.is_negative
		case .Expand:      is_up = true
		case .Trunc:       is_up = false
		case .Half_Ceil:   is_up = order > 0 || order == 0 && !e.is_negative
		case .Half_Floor:  is_up = order > 0 || order == 0 && e.is_negative
		case .Half_Expand: is_up = order >= 0
		case .Half_Trunc:  is_up = order > 0
		case .Half_Even:   is_up = order > 0 || order == 0 && number / increment % 2 != 0
		}
		number += increment if is_up else 0
	}
	for i in 1 ..= WINDOW {
		digits[end - i] = u8('0' + number % 10)
		number /= 10
	}
	if number > 0 {
		at := end - WINDOW - 1
		for digits[at] == '9' {
			digits[at] = '0'
			at -= 1
		}
		digits[at] += 1
	}
	e.from -= WINDOW + 1
	e.count = end - e.from
	e.point = e.count - places
	exact_trim(e)
}

// Gives how many digits are behind the point at least.
// https://402.ecma-international.org/12.0/#sec-formatnumberstring
@(private)
digits_round :: proc "contextless" (vm: ^VM, d: ^Digit_Rules, e: ^Exact) -> (least: int, ok: bool) {
	other: Exact
	if d.has_significant && d.has_fraction {
		other = exact_copy(vm, e) or_return
	}
	if d.has_significant {
		most := int(d.significant_most)
		exact_round(e, most - e.point, 1, d.mode)
		least = max(int(d.significant_least) - e.point, 0)
		if d.has_fraction && (int(d.fraction_most) > most - e.point) == (d.priority == .More) {
			e^ = other
			exact_round(e, int(d.fraction_most), 1, d.mode)
			least = int(d.fraction_least)
		}
	} else {
		exact_round(e, int(d.fraction_most), int(d.increment), d.mode)
		least = int(d.fraction_least)
	}
	if d.strips_zeroes && e.count <= max(e.point, 0) {
		least = 0
	}
	return least, true
}

// https://402.ecma-international.org/12.0/#sec-computeexponentformagnitude
@(private="file")
exponent_for :: proc "contextless" (notation: Notation, magnitude: int) -> int {
	switch notation {
	case .Standard:
	case .Scientific:  return magnitude
	case .Engineering: return math.floor_div(magnitude, 3) * 3
	case .Compact:     return clamp(magnitude / 3 * 3, 0, 12) // up to a trillion
	}
	return 0
}

// Rounds it as it will be seen, and gives the exponent that is written behind it.
// https://402.ecma-international.org/12.0/#sec-computeexponent
@(private)
number_round :: proc "contextless" (vm: ^VM, d: ^Digit_Rules, e: ^Exact) -> (least, exponent: int, ok: bool) {
	if d.notation == .Standard || e.count == 0 {
		least = digits_round(vm, d, e) or_return
		return least, 0, true
	}
	magnitude := e.point - 1
	exponent = exponent_for(d.notation, magnitude)
	trial := exact_copy(vm, e) or_return
	trial.point -= exponent
	least = digits_round(vm, d, &trial) or_return
	if trial.count > 0 && trial.point - 1 != magnitude - exponent { // 999.9 has become 1000.
		if next := exponent_for(d.notation, magnitude + 1); next != exponent {
			exponent = next
			trial = e^
			trial.point -= exponent
			least = digits_round(vm, d, &trial) or_return
		}
	}
	e^ = trial
	return least, exponent, true
}

// -- Writing --

// A number that is ready to be written with these rules
@(private)
Written :: struct {
	using exact: Exact,
	least:       int, // digits behind the point
	exponent:    int,
	sign:        rune, // or 0
}

@(private="file")
number_ready :: proc "contextless" (vm: ^VM, r: ^Number_Rules, w: ^Written) -> bool {
	if w.kind == .Finite {
		if r.style == .Percent && w.count > 0 {
			w.point += 2
		}
		w.least, w.exponent = number_round(vm, &r.digits, &w.exact) or_return
	}
	// https://402.ecma-international.org/12.0/#sec-getnumberformatpattern
	is_zero := w.kind == .Nan || w.kind == .Finite && w.count == 0
	switch r.sign {
	case .Auto:        w.sign = '-' if w.is_negative else 0
	case .Never:
	case .Always:      w.sign = '-' if w.is_negative else '+'
	case .Except_Zero: w.sign = 0 if is_zero else '-' if w.is_negative else '+'
	case .Negative:    w.sign = '-' if w.is_negative && !is_zero else 0
	}
	return true
}

@(private="file")
number_put :: proc "contextless" (t: ^Part_Text, r: ^Number_Rules, w: ^Written) -> bool {
	switch w.kind {
	case .Nan:      return part_add(t, .Nan, "NaN")
	case .Infinity: return part_add(t, .Infinity, "∞")
	case .Finite:
	}
	digits := exact_digits(&w.exact)[w.from:w.from + w.count]
	whole := max(w.point, 1)
	size := max(whole, int(r.integer_least))
	fraction := max(w.count - w.point, w.least) if w.count > 0 else w.least
	burn(t.vm, (size + fraction) >> 3) or_return
	is_grouped := r.grouping != .None && size > (4 if r.grouping == .Two else 3)
	for i in 0 ..< size {
		if is_grouped && i > 0 && (size - i) % 3 == 0 {
			part_end(t, .Integer) or_return
			part_add(t, .Group, ",") or_return
		}
		at := i - (size - w.point)
		put_digit(t, r.zero, digits[at] if at >= 0 && at < len(digits) else '0')
	}
	part_end(t, .Integer) or_return
	if fraction > 0 {
		part_add(t, .Decimal, ".") or_return
		for i in 0 ..< fraction {
			at := w.point + i
			put_digit(t, r.zero, digits[at] if at >= 0 && at < len(digits) else '0')
		}
		part_end(t, .Fraction) or_return
	}
	if r.notation == .Scientific || r.notation == .Engineering {
		part_add(t, .Exponent_Separator, "E") or_return
		if w.exponent < 0 {
			part_add(t, .Exponent_Minus_Sign, "-") or_return
		}
		buffer: [NUMBER_TEXT]u8
		for c in transmute([]u8)number_text(buffer[:], f64(abs(w.exponent))) {
			put_digit(t, r.zero, c)
		}
		part_end(t, .Exponent_Integer) or_return
	}
	return true
}

@(private="file") NO_BREAK_SPACE :: '\u00A0'

// What stands in front of a number for a currency, or "" if it is behind it as a name
@(private="file")
currency_symbol :: proc "contextless" (r: ^Number_Rules) -> string {
	code := string(r.currency[:])
	if r.style != .Currency || r.currency_display == .Name {
		return ""
	}
	if r.currency_display == .Narrow {
		if symbol, found := record_of(CURRENCY_NARROW, code); found {
			return symbol
		}
	}
	if r.currency_display != .Code {
		if symbol, found := record_of(CURRENCY_SYMBOLS, code); found {
			return symbol
		}
	}
	return code
}

// If a space goes between it and the number, which is so between a letter or a point and a digit: "currencySpacing" of
// cldr-numbers-full/main/en/numbers.json. The digits of hanidec are letters.
@(private="file")
is_symbol_spaced :: proc "contextless" (r: ^Number_Rules, w: ^Written, symbol: string) -> bool {
	if w.kind != .Finite || r.zero == HANIDEC_ZERO {
		return false
	}
	last := rune(0)
	for rest := symbol; rest != ""; {
		last = rune_next(&rest)
	}
	return last == '.' || last | 32 >= 'a' && last | 32 <= 'z' || last >= 0xC0 && last < 0x250
}

@(private="file")
compact_name :: proc "contextless" (r: ^Number_Rules, w: ^Written) -> string { // decimalFormats of the same file
	@(static, rodata)
	SHORT := [?]string{"", "K", "M", "B", "T"}
	@(static, rodata)
	LONG := [?]string{"", "thousand", "million", "billion", "trillion"}
	if r.notation != .Compact {
		return ""
	}
	return LONG[w.exponent / 3] if is_compact_long(r) else SHORT[w.exponent / 3]
}

// There is no "1.2 million" with the symbol of a currency.
@(private="file")
is_compact_long :: proc "contextless" (r: ^Number_Rules) -> bool {
	return r.is_long && (r.style != .Currency || r.currency_display == .Name)
}

// CLDR has parentheses for the numbers of accounting, but no pattern with them for what ends in a K or M.
@(private="file")
is_in_parentheses :: proc "contextless" (r: ^Number_Rules, w: ^Written) -> bool {
	return r.style == .Currency && r.is_accounting && r.currency_display != .Name && w.sign == '-' && compact_name(r, w) == ""
}

// What is around a number, but for the name of a unit. In a range it is only written once if it is the same for both.
@(private="file")
affix_front :: proc "contextless" (t: ^Part_Text, r: ^Number_Rules, w: ^Written) -> bool {
	if is_in_parentheses(r, w) {
		part_add(t, .Literal, "(") or_return
	} else if w.sign != 0 {
		put_rune(t, w.sign)
		part_end(t, .Minus_Sign if w.sign == '-' else .Plus_Sign) or_return
	}
	if symbol := currency_symbol(r); symbol != "" {
		part_add(t, .Currency, symbol) or_return
		if is_symbol_spaced(r, w, symbol) {
			put_rune(t, NO_BREAK_SPACE)
			part_end(t, .Literal) or_return
		}
	}
	return true
}

@(private="file")
affix_back :: proc "contextless" (t: ^Part_Text, r: ^Number_Rules, w: ^Written) -> bool {
	if name := compact_name(r, w); name != "" {
		if is_compact_long(r) {
			part_add(t, .Literal, " ") or_return
		}
		part_add(t, .Compact, name) or_return
	}
	if r.style == .Percent {
		part_add(t, .Percent_Sign, "%") or_return
	}
	if is_in_parentheses(r, w) {
		return part_add(t, .Literal, ")")
	}
	return true
}

// If one is not written once for both: what is only one character stays, as others do it too.
@(private="file")
affix_is_repeated :: proc "contextless" (r: ^Number_Rules, a, b: ^Written) -> (is_repeated, has_any: bool) {
	count :: proc "contextless" (r: ^Number_Rules, w: ^Written) -> (size: int) {
		symbol := currency_symbol(r)
		size = 2 if is_in_parentheses(r, w) else int(w.sign != 0)
		size += int(r.style == .Percent) + int(is_symbol_spaced(r, w, symbol))
		for rest := symbol; rest != ""; size += 1 {
			rune_next(&rest)
		}
		name := compact_name(r, w)
		return size + len(name) + int(name != "" && is_compact_long(r))
	}
	is_same := a.sign == b.sign && compact_name(r, a) == compact_name(r, b)
	size := count(r, a)
	return !is_same || size <= 1, size > 0
}

// The name of a unit or of a currency behind the number. In English it is the one for others in each range.
@(private="file")
unit_put :: proc "contextless" (t: ^Part_Text, r: ^Number_Rules, is_one: bool) -> bool {
	if r.style == .Currency && r.currency_display == .Name {
		part_add(t, .Literal, " ") or_return
		record, found := record_of(CURRENCY_NAMES, string(r.currency[:]))
		if !found {
			return part_add(t, .Currency, string(r.currency[:]))
		}
		is_plural := false
		if last := record[len(record) - 1]; last == '+' {
			record, is_plural = record[:len(record) - 1], !is_one
		}
		name := record_next(&record, '|')
		if record != "" && !is_one {
			name = record
		}
		put_text(t, name)
		put_text(t, "s" if is_plural else "")
		return part_end(t, .Currency)
	}
	if r.style != .Unit {
		return true
	}
	forms, per_forms: [8]string // as in UNITS_OF_MEASURE
	record := unit_record(r.unit)
	for &f in forms {
		f = record_next(&record, '|')
	}
	if r.unit_display == .Long {
		part_add(t, .Literal, " ") or_return
		put_text(t, forms[1] if is_one else forms[2])
	} else {
		name := forms[5] if r.unit_display == .Narrow else forms[3] if is_one else forms[4]
		if r.per != NO_UNIT {
			for j in UNITS_JOINED {
				if j.unit == forms[0] && j.per == unit_name(r.per) {
					if r.unit_display == .Short {
						part_add(t, .Literal, " ") or_return
					}
					return part_add(t, .Unit, j.text)
				}
			}
		}
		if name[0] == ' ' {
			part_add(t, .Literal, " ") or_return
			name = name[1:]
		}
		put_text(t, name)
	}
	if r.per != NO_UNIT {
		record = unit_record(r.per)
		for &f in per_forms {
			f = record_next(&record, '|')
		}
		if r.unit_display == .Long {
			put_text(t, " per ")
			put_text(t, per_forms[1])
		} else {
			short := per_forms[5] if r.unit_display == .Narrow else per_forms[3]
			if per_forms[6] != "" {
				short = per_forms[7] if r.unit_display == .Narrow && per_forms[7] != "" else per_forms[6]
			}
			put_text(t, "/")
			put_text(t, short[int(short[0] == ' '):])
		}
	}
	return part_end(t, .Unit)
}

@(private="file")
unit_name :: proc "contextless" (unit: u8) -> string {
	record := unit_record(unit)
	return record_next(&record, '|')
}

// If English has the form for one, such as "1 meter"
// https://www.unicode.org/reports/tr35/tr35-numbers.html#Language_Plural_Rules, and "en" of cldr-core/supplemental/plurals.json
@(private)
is_one :: proc "contextless" (w: ^Written) -> bool {
	return w.kind == .Finite && w.count == 1 && w.point == 1 && exact_digits(&w.exact)[w.from] == '1' && w.least == 0 && w.exponent == 0
}

// If both look the same but for their signs
@(private)
has_same_digits :: proc "contextless" (a, b: ^Written) -> bool {
	if a.kind != b.kind || a.exponent != b.exponent || a.count != b.count || a.point != b.point {
		return false
	}
	return string(exact_digits(&a.exact)[a.from:][:a.count]) == string(exact_digits(&b.exact)[b.from:][:b.count])
}

// https://402.ecma-international.org/12.0/#sec-partitionnumberpattern
@(private="file")
number_write :: proc "contextless" (vm: ^VM, r: ^Number_Rules, w: ^Written, wants_parts: bool) -> (result: Value, ok: bool) {
	t := parts_begin(vm, wants_parts) or_return
	number_add(&t, r, w) or_return
	return parts_done(&t)
}

// The same into a text that has other parts too
@(private)
number_add :: proc "contextless" (t: ^Part_Text, r: ^Number_Rules, w: ^Written) -> bool {
	number_ready(t.vm, r, w) or_return
	affix_front(t, r, w) or_return
	number_put(t, r, w) or_return
	affix_back(t, r, w) or_return
	return unit_put(t, r, is_one(w))
}

/*
Two numbers with a dash between them. It has spaces around it if there is more to the first than its digits, and what is the same
for both is written once if it is longer than one character. Others do both like this.
https://402.ecma-international.org/12.0/#sec-partitionnumberrangepattern
https://402.ecma-international.org/12.0/#sec-collapsenumberrange
*/
@(private="file")
range_write :: proc "contextless" (vm: ^VM, r: ^Number_Rules, a, b: ^Written, wants_parts: bool) -> (result: Value, ok: bool) {
	if a.kind == .Nan || b.kind == .Nan {
		return UNDEFINED, throw_range(vm, "A range cannot begin or end with NaN")
	}
	number_ready(vm, r, a) or_return
	number_ready(vm, r, b) or_return
	is_same := a.sign == b.sign && has_same_digits(a, b)
	t := parts_begin(vm, wants_parts) or_return
	t.source = .Shared
	if is_same {
		part_add(&t, .Approximately_Sign, "~") or_return
		affix_front(&t, r, a) or_return
		number_put(&t, r, a) or_return
		affix_back(&t, r, a) or_return
		unit_put(&t, r, is_one(a)) or_return
		return parts_done(&t)
	}
	is_repeated, has_any := affix_is_repeated(r, a, b)
	has_space := is_repeated && has_any || a.kind == .Finite && (r.notation == .Scientific || r.notation == .Engineering)
	if !is_repeated {
		affix_front(&t, r, a) or_return
	}
	for w, i in ([2]^Written{a, b}) {
		t.source = .Start if i == 0 else .End
		if is_repeated {
			affix_front(&t, r, w) or_return
		}
		number_put(&t, r, w) or_return
		if is_repeated {
			affix_back(&t, r, w) or_return
		}
		t.source = .Shared
		if i == 0 {
			part_add(&t, .Literal, " – " if has_space else "–") or_return
		}
	}
	if !is_repeated {
		affix_back(&t, r, a) or_return
	}
	unit_put(&t, r, false) or_return
	return parts_done(&t)
}

// Number.prototype.toLocaleString, and that of a BigInt. Without arguments there is nothing to read.
// https://402.ecma-international.org/12.0/#sup-number.prototype.tolocalestring
// https://402.ecma-international.org/12.0/#sup-bigint.prototype.tolocalestring
@(private)
number_locale_text :: proc "contextless" (vm: ^VM, v: Value, args: []Value) -> (result: Value, ok: bool) {
	r := RULES_USUAL
	if arg(args, 0) != UNDEFINED || arg(args, 1) != UNDEFINED {
		r, _, _ = number_rules_read(vm, arg(args, 0), arg(args, 1)) or_return
	}
	w: Written
	exact_from_value(vm, v, &w.exact) or_return
	return number_write(vm, &r, &w, false)
}

// -- The class --

@(private="file", rodata)
METHODS := [?]Method {
	{"formatRange", number_format_range, 2},
	{"formatRangeToParts", number_format_range_parts, 2},
	{"formatToParts", number_format_parts, 1},
	{"resolvedOptions", number_format_options, 0},
}

@(private)
number_format_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	f := service_add(vm, intl, "NumberFormat", "Intl.NumberFormat", number_format_make, .Number_Format, METHODS[:]) or_return
	vm.names[.Number_Format_Class] = object_value(f)
	return getter_add(vm, vm.protos[.Number_Format], "format", number_format_getter)
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat
@(private="file")
number_format_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	proto := proto_for(vm, new_target, .Number_Format) or_return
	keep(vm, object_value(proto)) // Reading the options may take it from what it was found in.
	r, found, follows_tag := number_rules_read(vm, arg(args, 0), arg(args, 1)) or_return
	n := object_new(vm, Number_Format, .Number_Format, proto)
	(n != nil) or_return
	n.rules = r
	n.bound = UNDEFINED
	n.locale = locale_name_system(vm, found, r.zero, follows_tag) or_return
	return service_chain(vm, n, new_target, this, .Number_Format_Class)
}

@(private="file")
number_format_this :: proc "contextless" (vm: ^VM, this: Value) -> (n: ^Number_Format, ok: bool) {
	if is_object(this) && as_object(this).kind == .Number_Format {
		return (^Number_Format)(as_object(this)), true
	}
	return nil, throw_type(vm, "This is not an Intl.NumberFormat")
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat.prototype.format
@(private="file")
number_format_getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n := number_format_this(vm, service_unwrap(vm, this, .Number_Format, .Number_Format_Class) or_return) or_return
	if n.bound == UNDEFINED {
		keep(vm, object_value(n))
		n.bound = native_with(vm, number_format_bound, 1, object_value(n)) or_return
	}
	return n.bound, true
}

// https://402.ecma-international.org/12.0/#sec-number-format-functions
@(private="file")
number_format_bound :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n := number_format_this(vm, vm.callee.data[0]) or_return
	w: Written
	exact_from_value(vm, arg(args, 0), &w.exact) or_return
	return number_write(vm, &n.rules, &w, false)
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat.prototype.formattoparts
@(private="file")
number_format_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n := number_format_this(vm, this) or_return
	w: Written
	exact_from_value(vm, arg(args, 0), &w.exact) or_return
	return number_write(vm, &n.rules, &w, true)
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat.prototype.formatrange
@(private="file")
number_format_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return number_range(vm, this, args, false)
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat.prototype.formatrangetoparts
@(private="file")
number_format_range_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return number_range(vm, this, args, true)
}

@(private="file")
number_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value, wants_parts: bool) -> (result: Value, ok: bool) {
	n := number_format_this(vm, this) or_return
	if arg(args, 0) == UNDEFINED || arg(args, 1) == UNDEFINED {
		return UNDEFINED, throw_type(vm, "A range needs a start and an end")
	}
	a, b: Written
	exact_from_value(vm, args[0], &a.exact) or_return
	exact_from_value(vm, args[1], &b.exact) or_return
	return range_write(vm, &n.rules, &a, &b, wants_parts)
}

// The properties that say how many digits there are, up to the ones for grouping
@(private)
digit_rules_put :: proc "contextless" (vm: ^VM, o: ^Object, d: ^Digit_Rules) -> bool {
	value_add(vm, o, "minimumIntegerDigits", int_value(i32(d.integer_least)), PLAIN) or_return
	if d.has_fraction {
		value_add(vm, o, "minimumFractionDigits", int_value(i32(d.fraction_least)), PLAIN) or_return
		value_add(vm, o, "maximumFractionDigits", int_value(i32(d.fraction_most)), PLAIN) or_return
	}
	if d.has_significant {
		value_add(vm, o, "minimumSignificantDigits", int_value(i32(d.significant_least)), PLAIN) or_return
		value_add(vm, o, "maximumSignificantDigits", int_value(i32(d.significant_most)), PLAIN) or_return
	}
	return true
}

// The ones that say how it is rounded, which come last
@(private)
rounding_put :: proc "contextless" (vm: ^VM, o: ^Object, d: ^Digit_Rules) -> bool {
	value_add(vm, o, "roundingIncrement", int_value(i32(d.increment)), PLAIN) or_return
	option_put(vm, o, "roundingMode", ROUND_MODES[d.mode]) or_return
	option_put(vm, o, "roundingPriority", PRIORITIES[d.priority]) or_return
	return option_put(vm, o, "trailingZeroDisplay", ZERO_DISPLAYS[int(d.strips_zeroes)])
}

// https://402.ecma-international.org/12.0/#sec-intl.numberformat.prototype.resolvedoptions
@(private="file")
number_format_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n := number_format_this(vm, service_unwrap(vm, this, .Number_Format, .Number_Format_Class) or_return) or_return
	keep(vm, object_value(n))
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "locale", n.locale, PLAIN) or_return
	option_put(vm, o, "numberingSystem", system_name(n.zero)) or_return
	option_put(vm, o, "style", STYLES[n.style]) or_return
	if n.style == .Currency {
		option_put(vm, o, "currency", string(n.currency[:])) or_return
		option_put(vm, o, "currencyDisplay", CURRENCY_DISPLAYS[n.currency_display]) or_return
		option_put(vm, o, "currencySign", CURRENCY_SIGNS[int(n.is_accounting)]) or_return
	}
	if n.style == .Unit {
		buffer: [64]u8
		size := copy(buffer[:], unit_name(n.unit))
		if n.per != NO_UNIT {
			size += copy(buffer[size:], "-per-")
			size += copy(buffer[size:], unit_name(n.per))
		}
		option_put(vm, o, "unit", string(buffer[:size])) or_return
		option_put(vm, o, "unitDisplay", UNIT_DISPLAYS[n.unit_display]) or_return
	}
	digit_rules_put(vm, o, &n.digits) or_return
	if n.grouping == .None {
		value_add(vm, o, "useGrouping", FALSE, PLAIN) or_return
	} else {
		option_put(vm, o, "useGrouping", GROUPINGS[n.grouping]) or_return
	}
	option_put(vm, o, "notation", NOTATIONS[n.notation]) or_return
	if n.notation == .Compact {
		option_put(vm, o, "compactDisplay", COMPACT_DISPLAYS[int(n.is_long)]) or_return
	}
	option_put(vm, o, "signDisplay", SIGN_DISPLAYS[n.sign]) or_return
	return object_value(o), rounding_put(vm, o, &n.digits)
}
