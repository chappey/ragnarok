#+vet !unused-procedures
package js

/*
Intl.DurationFormat: https://402.ecma-international.org/12.0/#durationformat-objects

"1 hr, 30 min", "1h 30m" or "1:30:00". Hours, minutes and seconds can be written like a clock, and what is less than a second as
a fraction of the unit before it. All sums are of whole nanoseconds, so nothing is lost in them.
*/

@(private="file")
Duration_Format :: struct {
	using service: Intl_Service,
	using rules:   Duration_Rules,
}

@(private="file")
Duration_Rules :: struct {
	zero:      rune, // the digit
	style:     Base_Style,
	fractions: int, // how many digits a fraction has, or -1 for as many as it needs
	units:     [Unit]Unit_Rules,
}

@(private="file")
Base_Style :: enum u8 {
	Long,
	Short,
	Narrow,
	Digital,
}

@(private="file")
Unit_Rules :: struct {
	style:     Unit_Style,
	is_always: bool, // It is written if it is 0 too.
}

@(private="file")
Unit_Style :: enum u8 { // The first three are as in Base_Style.
	Long,
	Short,
	Narrow,
	Numeric,
	Two_Digits,
	Fractional, // of the unit before
}

@(private="file") CLOCK :: bit_set[Unit_Style]{.Numeric, .Two_Digits}

@(private="file", rodata) BASE_STYLES := [?]string{"long", "short", "narrow", "digital"}
@(private="file", rodata) UNIT_STYLES := [Unit_Style]string {
	.Long = "long", .Short = "short", .Narrow = "narrow", .Numeric = "numeric", .Two_Digits = "2-digit", .Fractional = "numeric",
}
@(private="file", rodata) WISHES := [?]string{"long", "short", "narrow", "numeric", "2-digit"}
@(private="file") DISPLAYS :: [2]string{"auto", "always"}

@(private="file", rodata)
METHODS := [?]Method{{"format", duration_format_text, 1}, {"formatToParts", duration_format_parts, 1}, {"resolvedOptions", duration_format_options, 0}}

@(private)
duration_format_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	_, ok := service_add(vm, intl, "DurationFormat", "Intl.DurationFormat", duration_format_make, .Duration_Format, METHODS[:])
	return ok
}

// https://402.ecma-international.org/12.0/#sec-Intl.DurationFormat
@(private="file")
duration_format_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .Duration_Format, "DurationFormat", arg(args, 0)) or_return
	rules, found, follows_tag := duration_rules_read(vm, list, arg(args, 1)) or_return
	d := service_new(vm, Duration_Format, .Duration_Format, proto) or_return
	d.rules = rules
	d.locale = locale_name_system(vm, found, rules.zero, follows_tag) or_return
	return object_value(d), true
}

@(private="file")
duration_rules_read :: proc "contextless" (vm: ^VM, list: ^Array, options: Value) -> (r: Duration_Rules, found: Found_Locale, follows_tag: bool, ok: bool) {
	options_check(vm, options) or_return
	is_lookup := option_matcher(vm, options) or_return
	wish := option_system(vm, options) or_return
	found, r.zero, follows_tag = locale_find_system(list, is_lookup, wish)
	r.style = Base_Style(option_text(vm, options, "style", BASE_STYLES[:], int(Base_Style.Short)) or_return)
	last := Unit_Style.Long
	for &rules, unit in r.units {
		rules = unit_rules_read(vm, options, unit, r.style, last) or_return
		if unit >= .Hour {
			last = rules.style
		}
	}
	digits := option_get(vm, options, "fractionalDigits") or_return
	r.fractions = option_number(vm, digits, "fractionalDigits", 0, 9, -1) or_return
	return r, found, follows_tag, true
}

// `last` is the style of the unit before, if that is one of a clock or a fraction.
// https://402.ecma-international.org/12.0/#sec-getdurationunitoptions
@(private="file")
unit_rules_read :: proc "contextless" (vm: ^VM, options: Value, unit: Unit, base: Base_Style, last: Unit_Style) -> (r: Unit_Rules, ok: bool) {
	name := UNIT_NAMES[unit]
	count := 3 if unit < .Hour else 5 if unit <= .Second else 4
	wish := option_among(vm, options, name, WISHES[:count]) or_return
	is_always := true
	is_clock := unit >= .Hour && unit <= .Second
	switch {
	case wish > 0:
		r.style = Unit_Style(wish - 1)
	case base == .Digital:
		r.style = .Short if unit < .Hour else .Numeric
		is_always = is_clock
	case last in CLOCK || last == .Fractional:
		r.style = .Numeric
		is_always = unit == .Minute || unit == .Second
	case:
		r.style = Unit_Style(base)
		is_always = false
	}
	if r.style == .Numeric && unit > .Second {
		r.style, is_always = .Fractional, false
	}

	buffer: [24]u8
	size := copy(buffer[:], name)
	size += copy(buffer[size:], "Display")
	displays := DISPLAYS
	r.is_always = (option_text(vm, options, string(buffer[:size]), displays[:], int(is_always)) or_return) == 1

	// https://402.ecma-international.org/12.0/#sec-validatedurationunitstyle
	if r.style == .Fractional ? r.is_always : last == .Fractional || last in CLOCK && r.style not_in CLOCK {
		return r, throw_range(vm, "The options for %s do not go together with the others", name)
	}
	if (unit == .Minute || unit == .Second) && last in CLOCK {
		r.style = .Two_Digits
	}
	return r, true
}

// What is being written
@(private="file")
Duration_Text :: struct {
	using text:  Part_Text,
	rules:       ^Duration_Rules,
	parts:       Duration_Parts,
	is_negative: bool, // and the sign is still to be written: only the first number has it, even if it is 0.
}

@(private="file", rodata)
PARTS_OF := [Unit]Part_Unit {
	.Year = .Year, .Month = .Month, .Week = .Week, .Day = .Day, .Hour = .Hour, .Minute = .Minute, .Second = .Second,
	.Millisecond = .Millisecond, .Microsecond = .Microsecond, .Nanosecond = .Nanosecond,
}

// Whether those after this unit are written as a fraction of it
// https://402.ecma-international.org/12.0/#sec-nextunitfractional
@(private="file")
is_fractional :: proc "contextless" (r: ^Duration_Rules, unit: Unit) -> bool {
	return unit >= .Second && unit < .Nanosecond && r.units[Unit(int(unit) + 1)].style == .Fractional
}

// How many there are of a unit, in the smallest one that counts, and by how many digits that is less
// https://402.ecma-international.org/12.0/#sec-computefractionaldigits
@(private="file")
unit_count :: proc "contextless" (d: ^Duration_Text, unit: Unit) -> (count: i128, places: int) {
	if !is_fractional(d.rules, unit) {
		return i128(d.parts[unit]), 0
	}
	for u in unit ..= Unit.Nanosecond { // All behind a fraction are fractions too.
		count += i128(d.parts[u]) * i128(UNIT_NS[u])
	}
	return count, (int(Unit.Nanosecond) - int(unit)) * 3
}

@(private="file")
unit_write :: proc "contextless" (d: ^Duration_Text, unit: Unit) -> bool {
	rules := RULES_USUAL
	rules.zero = d.rules.zero
	style := d.rules.units[unit].style
	if style in CLOCK {
		rules.grouping = .None
		rules.integer_least = 2 if style == .Two_Digits else 1
	} else {
		rules.style, rules.unit = .Unit, unit_find(PART_UNITS[PARTS_OF[unit]])
		rules.unit_display = .Long if style == .Long else .Short if style == .Short else .Narrow
	}
	if is_fractional(d.rules, unit) {
		rules.mode = .Trunc
		rules.fraction_least = u8(max(d.rules.fractions, 0))
		rules.fraction_most = u8(d.rules.fractions) if d.rules.fractions >= 0 else 9
	}
	w: Written
	w.exact = exact_from_whole(unit_count(d, unit))
	w.is_negative = d.is_negative
	d.is_negative = false
	d.unit = PARTS_OF[unit]
	number_add(d, &rules, &w) or_return
	d.unit = .None
	return true
}

// Hours, minutes and seconds like a clock, from that unit on. Between hours and seconds the minutes cannot be left out.
// https://402.ecma-international.org/12.0/#sec-formatnumericunits
@(private="file")
clock_write :: proc "contextless" (d: ^Duration_Text, first: Unit, between: string) -> (has_any: bool, ok: bool) {
	shown: bit_set[Unit]
	for unit in first ..= Unit.Second {
		if count, _ := unit_count(d, unit); count != 0 || d.rules.units[unit].is_always {
			shown += {unit}
		}
	}
	if .Hour in shown && .Second in shown {
		shown += {.Minute}
	}
	for unit in first ..= Unit.Second {
		if unit not_in shown {
			continue
		}
		// Without minutes there is nothing between hours and seconds: then only one of them is here.
		if has_any || between != "" {
			part_add(d, .Literal, ":" if has_any else between) or_return
		}
		unit_write(d, unit) or_return
		has_any = true
	}
	return has_any, true
}

// https://402.ecma-international.org/12.0/#sec-partitiondurationformatpattern
@(private="file")
duration_write :: proc "contextless" (vm: ^VM, r: ^Duration_Rules, parts: Duration_Parts, wants_parts: bool) -> (result: Value, ok: bool) {
	d := Duration_Text {
		text = parts_begin(vm, wants_parts) or_return, rules = r, parts = parts, is_negative = parts_sign(parts) < 0,
	}
	list_style := List_Style(r.style) if r.style != .Digital else .Short
	between := "" // In English it is the same between all of them.
	for rules, unit in r.units {
		if rules.style in CLOCK {
			clock_write(&d, unit, between) or_return
			break
		}
		if count, _ := unit_count(&d, unit); count != 0 || rules.is_always {
			if between != "" {
				part_add(&d, .Literal, between) or_return
			}
			unit_write(&d, unit) or_return
			between = list_between(.Unit, list_style, 2, true)
		}
		if is_fractional(r, unit) {
			break
		}
	}
	return parts_done(&d)
}

@(private="file")
duration_format_write :: proc "contextless" (vm: ^VM, this, v: Value, wants_parts: bool) -> (result: Value, ok: bool) {
	d := service_this(vm, Duration_Format, this, .Duration_Format, "DurationFormat") or_return
	rules := d.rules // Reading the duration runs the script.
	parts := to_duration(vm, v) or_return
	return duration_write(vm, &rules, parts, wants_parts)
}

// https://402.ecma-international.org/12.0/#sec-Intl.DurationFormat.prototype.format
@(private="file")
duration_format_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return duration_format_write(vm, this, arg(args, 0), false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.DurationFormat.prototype.formatToParts
@(private="file")
duration_format_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return duration_format_write(vm, this, arg(args, 0), true)
}

// For Temporal.Duration
@(private)
duration_locale_text :: proc "contextless" (vm: ^VM, parts: Duration_Parts, locales, options: Value) -> (result: Value, ok: bool) {
	list := locales_read(vm, locales) or_return
	rules, _, _ := duration_rules_read(vm, list, options) or_return
	return duration_write(vm, &rules, parts, false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.DurationFormat.prototype.resolvedOptions
@(private="file")
duration_format_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := service_this(vm, Duration_Format, this, .Duration_Format, "DurationFormat") or_return
	keep(vm, object_value(d))
	o := plain_new(vm)
	(o != nil) or_return
	keep(vm, object_value(o))
	value_add(vm, o, "locale", d.locale, PLAIN) or_return
	option_put(vm, o, "numberingSystem", system_name(d.zero)) or_return
	option_put(vm, o, "style", BASE_STYLES[d.rules.style]) or_return
	displays := DISPLAYS
	for rules, unit in d.units {
		option_put(vm, o, UNIT_NAMES[unit], UNIT_STYLES[rules.style]) or_return
		buffer: [24]u8
		size := copy(buffer[:], UNIT_NAMES[unit])
		size += copy(buffer[size:], "Display")
		option_put(vm, o, string(buffer[:size]), displays[int(rules.is_always)]) or_return
	}
	if d.fractions >= 0 {
		value_add(vm, o, "fractionalDigits", int_value(i32(d.fractions)), PLAIN) or_return
	}
	return object_value(o), true
}
