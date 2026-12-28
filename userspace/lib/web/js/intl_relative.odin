#+vet !unused-procedures
package js

import "lib:math"

/*
Intl.RelativeTimeFormat: https://402.ecma-international.org/12.0/#relativetimeformat-objects

"in 3 days", "2 weeks ago", and "yesterday" if a script says that it may be a word.
*/

@(private="file")
Relative_Time_Format :: struct {
	using service: Intl_Service,
	zero:          rune, // the digit
	style:         List_Style,
	is_auto:       bool, // whether a word can stand for a number
}

// "dateFields" of cldr-dates-full/main/en/dateFields.json. With the word for one it says "last", "this" and "next".
@(private="file", rodata)
UNITS_RELATIVE := #partial [Part_Unit]struct {
	short, short_many, narrow: string,
} {
	.Second  = {"sec.", "sec.", "s"},
	.Minute  = {"min.", "min.", "m"},
	.Hour    = {"hr.", "hr.", "h"},
	.Day     = {"day", "days", "d"},
	.Week    = {"wk.", "wk.", "w"},
	.Month   = {"mo.", "mo.", "mo"},
	.Quarter = {"qtr.", "qtrs.", "q"},
	.Year    = {"yr.", "yr.", "y"},
}

@(private="file") NUMERIC :: [2]string{"always", "auto"}

@(private="file", rodata)
METHODS := [?]Method{{"format", relative_text, 2}, {"formatToParts", relative_parts, 2}, {"resolvedOptions", relative_options, 0}}

@(private)
relative_time_format_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	_, ok := service_add(vm, intl, "RelativeTimeFormat", "Intl.RelativeTimeFormat", relative_make, .Relative_Time_Format, METHODS[:])
	return ok
}

// https://402.ecma-international.org/12.0/#sec-Intl.RelativeTimeFormat
@(private="file")
relative_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .Relative_Time_Format, "RelativeTimeFormat", arg(args, 0)) or_return
	options := options_coerce(vm, arg(args, 1)) or_return
	is_lookup := option_matcher(vm, options) or_return
	wish := option_system(vm, options) or_return
	style := option_text(vm, options, "style", LIST_STYLES[:], 0) or_return
	is_auto := option_is(vm, options, "numeric", NUMERIC) or_return
	r := service_new(vm, Relative_Time_Format, .Relative_Time_Format, proto) or_return
	found, zero, follows_tag := locale_find_system(list, is_lookup, wish)
	r.zero, r.style, r.is_auto = zero, List_Style(style), is_auto
	r.locale = locale_name_system(vm, found, zero, follows_tag) or_return
	return object_value(r), true
}

// https://402.ecma-international.org/12.0/#sec-singularrelativetimeunit
@(private="file")
unit_read :: proc "contextless" (vm: ^VM, s: ^String) -> (unit: Part_Unit, ok: bool) {
	buffer: [16]u8
	if int(s.length) < len(buffer) {
		text := string_text(s, buffer[:])
		for name, which in PART_UNITS {
			if which >= .Second && which <= .Year && (text == name || text == NAMES_MANY[which]) {
				return which, true
			}
		}
	}
	return .None, throw_range(vm, "Invalid unit for Intl.RelativeTimeFormat")
}

@(private="file", rodata)
NAMES_MANY := #partial [Part_Unit]string {
	.Second = "seconds", .Minute = "minutes", .Hour = "hours", .Day = "days", .Week = "weeks", .Month = "months", .Quarter = "quarters",
	.Year = "years",
}

// https://402.ecma-international.org/12.0/#sec-PartitionRelativeTimePattern
@(private="file")
relative_write :: proc "contextless" (vm: ^VM, this: Value, args: []Value, wants_parts: bool) -> (result: Value, ok: bool) {
	r := service_this(vm, Relative_Time_Format, this, .Relative_Time_Format, "RelativeTimeFormat") or_return
	number := to_number(vm, arg(args, 0)) or_return
	name := to_string(vm, arg(args, 1)) or_return
	if !(abs(number) < math.INF) {
		return UNDEFINED, throw_range(vm, "The number of units is not finite")
	}
	unit := unit_read(vm, name) or_return
	names := UNITS_RELATIVE[unit]
	t := parts_begin(vm, wants_parts) or_return
	if r.is_auto && abs(number) <= 1 && number == math.floor(number) && (unit >= .Day || number == 0) {
		switch {
		case unit == .Second:
			put_text(&t, "now")
		case unit == .Day:
			put_text(&t, "yesterday" if number < 0 else "today" if number == 0 else "tomorrow")
		case:
			put_text(&t, "last " if number < 0 else "this " if number == 0 else "next ")
			put_text(&t, PART_UNITS[unit] if r.style == .Long || unit < .Day else names.short)
		}
		part_end(&t, .Literal) or_return
		return parts_done(&t)
	}

	is_past := transmute(u64)number >> 63 != 0 // -0 is so too.
	if !is_past {
		part_add(&t, .Literal, "in ") or_return
	}
	rules := RULES_USUAL
	rules.zero = r.zero
	w: Written
	w.exact = exact_from_number(abs(number))
	t.unit = unit
	number_add(&t, &rules, &w) or_return
	t.unit = .None
	switch r.style {
	case .Long:
		put_text(&t, " ")
		put_text(&t, PART_UNITS[unit] if is_one(&w) else NAMES_MANY[unit])
	case .Short:
		put_text(&t, " ")
		put_text(&t, names.short if is_one(&w) else names.short_many)
	case .Narrow:
		put_text(&t, names.narrow)
	}
	put_text(&t, " ago" if is_past else "")
	part_end(&t, .Literal) or_return
	return parts_done(&t)
}

// https://402.ecma-international.org/12.0/#sec-Intl.RelativeTimeFormat.prototype.format
@(private="file")
relative_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return relative_write(vm, this, args, false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.RelativeTimeFormat.prototype.formatToParts
@(private="file")
relative_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return relative_write(vm, this, args, true)
}

// https://402.ecma-international.org/12.0/#sec-intl.relativetimeformat.prototype.resolvedoptions
@(private="file")
relative_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := service_this(vm, Relative_Time_Format, this, .Relative_Time_Format, "RelativeTimeFormat") or_return
	o := plain_new(vm)
	(o != nil) or_return
	numeric := NUMERIC
	value_add(vm, o, "locale", r.locale, PLAIN) or_return
	option_put(vm, o, "style", LIST_STYLES[r.style]) or_return
	option_put(vm, o, "numeric", numeric[int(r.is_auto)]) or_return
	return object_value(o), option_put(vm, o, "numberingSystem", system_name(r.zero))
}
