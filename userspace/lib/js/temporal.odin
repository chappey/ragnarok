#+vet !unused-procedures
package js

import "lib:math"

/*
Temporal: https://tc39.es/proposal-temporal/

What the parts of it share: units, options, fields of dates, and the point that a duration is relative to. The arithmetic is
in temporal_math.odin, what is read and written as text in temporal_text.odin, and each type has its own file.

A type is read into plain numbers before anything else happens, so a script that runs in between, such as a getter among the
options, can change nothing that is still needed. An exact time and a length of time are whole nanoseconds in an i128.

There is one calendar, iso8601, so no object notes which one it has. A time zone is UTC or a fixed offset. Others have a
name, and need a table of what their clocks have shown. There is none yet, so a name is a RangeError: a wrong time would be
worse.
*/

@(private)
Unit :: enum u8 {
	Year,
	Month,
	Week,
	Day,
	Hour,
	Minute,
	Second,
	Millisecond,
	Microsecond,
	Nanosecond,
}

@(private) DATE_UNITS     :: bit_set[Unit; u16]{.Year, .Month, .Week, .Day}
@(private) CALENDAR_UNITS :: bit_set[Unit; u16]{.Year, .Month, .Week} // whose length depends on where they begin
@(private) TIME_UNITS     :: bit_set[Unit; u16]{.Hour, .Minute, .Second, .Millisecond, .Microsecond, .Nanosecond}

// Without the last letter it is the other name that an option can have.
// https://tc39.es/proposal-temporal/#sec-temporal-units
@(private, rodata)
UNIT_NAMES := [Unit]string {
	.Year = "years", .Month = "months", .Week = "weeks", .Day = "days", .Hour = "hours", .Minute = "minutes", .Second = "seconds",
	.Millisecond = "milliseconds", .Microsecond = "microseconds", .Nanosecond = "nanoseconds",
}

// The order in which they are read from an object
@(private, rodata)
UNITS_BY_NAME := [?]Unit{.Day, .Hour, .Microsecond, .Millisecond, .Minute, .Month, .Nanosecond, .Second, .Week, .Year}

@(private) NS_PER_DAY :: 86_400_000_000_000

// Nanoseconds, or 0 if that depends on the calendar
@(private, rodata)
UNIT_NS := [Unit]i64 {
	.Year = 0, .Month = 0, .Week = 0, .Day = NS_PER_DAY, .Hour = 3_600_000_000_000, .Minute = 60_000_000_000, .Second = 1_000_000_000,
	.Millisecond = 1_000_000, .Microsecond = 1000, .Nanosecond = 1,
}

// So many of a unit make the next larger one, or 0 where that does not limit an increment.
// https://tc39.es/proposal-temporal/#sec-temporal-maximumtemporaldurationroundingincrement
@(private, rodata)
UNIT_MOST := [Unit]int {
	.Year = 0, .Month = 0, .Week = 0, .Day = 0, .Hour = 24, .Minute = 60, .Second = 60, .Millisecond = 1000, .Microsecond = 1000,
	.Nanosecond = 1000,
}

// Makes all of it at the first use. A Date can lead here before a script has touched the name.
@(private)
temporal_make :: proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
	if vm.names[.Temporal] != UNDEFINED {
		return vm.names[.Temporal], true
	}
	o := plain_new(vm)
	(o != nil) or_return
	for which in Proto.Duration ..= Proto.Zoned_Date_Time {
		vm.protos[which] = plain_new(vm)
		(vm.protos[which] != nil) or_return
	}
	tag_add(vm, o, "Temporal") or_return
	instant_setup(vm, o) or_return
	duration_setup(vm, o) or_return
	plain_date_setup(vm, o) or_return
	plain_time_setup(vm, o) or_return
	plain_date_time_setup(vm, o) or_return
	plain_year_month_setup(vm, o) or_return
	plain_month_day_setup(vm, o) or_return
	zoned_setup(vm, o) or_return
	now_setup(vm, o) or_return
	vm.names[.Temporal] = object_value(o)
	return object_value(o), true
}

// Those of Temporal have no valueOf that gives a number, so that a < b does not compare their texts.
@(private)
temporal_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return UNDEFINED, throw_type(vm, "Use compare() or equals() instead of comparing objects of Temporal")
}

// -- Options --

// A property that is needed longer than until the next one is read
@(private)
field_get :: proc "contextless" (vm: ^VM, from: Value, name: string) -> (value: Value, ok: bool) {
	mark := vm.temps_count
	key := key_of(vm, name) or_return
	value = get(vm, from, key) or_return
	vm.temps_count = mark
	return keep(vm, value), true
}

// What a method was given: an object, or undefined for none.
// https://tc39.es/ecma262/#sec-getoptionsobject
@(private)
options_check :: proc "contextless" (vm: ^VM, options: Value) -> bool {
	return options == UNDEFINED || is_object(options) || throw_type(vm, "The options are not an object")
}

// The same where one of the options can stand for all of them, as a string
@(private)
options_check_short :: proc "contextless" (vm: ^VM, options: Value) -> bool {
	return is_string(options) || is_object(options) || throw_type(vm, "The options are neither an object nor a string")
}

@(private)
option_get :: proc "contextless" (vm: ^VM, options: Value, name: string, is_short := false) -> (value: Value, ok: bool) {
	if is_object(options) {
		return field_get(vm, options, name)
	}
	return options if is_short else UNDEFINED, true
}

// Which of the texts it is. `usual` is for one that is not there, or -1 if it has to be.
// https://tc39.es/proposal-temporal/#sec-getoption
@(private)
option_text :: proc "contextless" (vm: ^VM, options: Value, name: string, texts: []string, usual: int) -> (which: int, ok: bool) {
	v := option_get(vm, options, name) or_return
	if v == UNDEFINED {
		return usual, usual >= 0 || throw_range(vm, "The option %s is missing", name)
	}
	s := to_string(vm, v) or_return
	which = text_index(string_value(s), texts)
	return which, which >= 0 || throw_range(vm, "Invalid value for the option %s", name)
}

// Whether a date that does not exist is an error, and not the closest one that does.
// https://tc39.es/proposal-temporal/#sec-temporal-gettemporaloverflowoption
@(private)
option_overflow :: proc "contextless" (vm: ^VM, options: Value) -> (rejects: bool, ok: bool) {
	options_check(vm, options) or_return
	which := option_text(vm, options, "overflow", {"constrain", "reject"}, 0) or_return
	return which == 1, true
}

// Which of two times is meant when the clocks go back, or none when they go forward. Here they never do, so it is only read.
// https://tc39.es/proposal-temporal/#sec-temporal-gettemporaldisambiguationoption
@(private)
option_disambiguation :: proc "contextless" (vm: ^VM, options: Value) -> bool {
	options_check(vm, options) or_return
	option_text(vm, options, "disambiguation", {"compatible", "earlier", "later", "reject"}, 0) or_return
	return true
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporaloffsetoption
@(private)
option_offset :: proc "contextless" (vm: ^VM, options: Value, usual: Offset_Use) -> (how: Offset_Use, ok: bool) {
	@(static, rodata)
	NAMES := [?]string{"ignore", "use", "prefer", "reject"} // as in Offset_Use
	which := option_text(vm, options, "offset", NAMES[:], int(usual)) or_return
	return Offset_Use(which), true
}

@(private)
Calendar_Shown :: enum u8 {
	Auto, // which is never, as iso8601 is the usual one
	Always,
	Never,
	Critical,
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalshowcalendarnameoption
@(private)
option_calendar :: proc "contextless" (vm: ^VM, options: Value) -> (shown: Calendar_Shown, ok: bool) {
	which := option_text(vm, options, "calendarName", {"auto", "always", "never", "critical"}, 0) or_return
	return Calendar_Shown(which), true
}

@(private)
Choice :: enum u8 {
	Missing,
	Auto,
	Given,
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalunitvaluedoption
@(private)
option_unit :: proc "contextless" (vm: ^VM, options: Value, name: string, is_required := false) -> (unit: Unit, choice: Choice, ok: bool) {
	v := option_get(vm, options, name, is_required || name == "smallestUnit") or_return
	if v == UNDEFINED {
		return .Nanosecond, .Missing, !is_required || throw_range(vm, "The option %s is missing", name)
	}
	s := to_string(vm, v) or_return
	buffer: [32]u8 // more than any of the names has
	text := string_text(s, buffer[:])
	if text == "auto" {
		return .Nanosecond, .Auto, true
	}
	for plural, u in UNIT_NAMES {
		if text == plural || text == plural[:len(plural) - 1] {
			return u, .Given, true
		}
	}
	return .Nanosecond, .Missing, throw_range(vm, "Invalid value for the option %s", name)
}

// https://tc39.es/proposal-temporal/#sec-temporal-validatetemporalunitvaluedoption
@(private)
unit_check :: proc "contextless" (vm: ^VM, unit: Unit, choice: Choice, allowed: bit_set[Unit; u16], allows_auto := false) -> bool {
	switch choice {
	case .Missing: return true
	case .Auto:    return allows_auto || throw_range(vm, "The unit cannot be auto")
	case .Given:
	}
	return unit in allowed || throw_range(vm, "The unit %s does not fit here", UNIT_NAMES[unit])
}

// https://tc39.es/proposal-temporal/#sec-temporal-getroundingmodeoption
@(private)
option_rounding :: proc "contextless" (vm: ^VM, options: Value, usual: Round_Mode) -> (mode: Round_Mode, ok: bool) {
	@(static, rodata)
	NAMES := [?]string{"ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven"} // as in Round_Mode
	which := option_text(vm, options, "roundingMode", NAMES[:], int(usual)) or_return
	return Round_Mode(which), true
}

// https://tc39.es/proposal-temporal/#sec-temporal-getroundingincrementoption
@(private)
option_increment :: proc "contextless" (vm: ^VM, options: Value) -> (increment: int, ok: bool) {
	v := option_get(vm, options, "roundingIncrement") or_return
	if v == UNDEFINED {
		return 1, true
	}
	increment = to_whole_finite(vm, v) or_return
	return increment, increment >= 1 && increment <= 1_000_000_000 || throw_range(vm, "Invalid roundingIncrement")
}

// https://tc39.es/proposal-temporal/#sec-validatetemporalroundingincrement
@(private)
increment_check :: proc "contextless" (vm: ^VM, increment, most: int, inclusive := false) -> bool {
	return increment <= (most if inclusive else most - 1) && most % increment == 0 || throw_range(vm, "roundingIncrement does not divide the next larger unit")
}

@(private) DIGITS_AUTO   :: -1 // as many as there are
@(private) DIGITS_MINUTE :: -2 // not even the seconds

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalfractionalseconddigitsoption
@(private)
option_digits :: proc "contextless" (vm: ^VM, options: Value) -> (digits: int, ok: bool) {
	v := option_get(vm, options, "fractionalSecondDigits") or_return
	if v == UNDEFINED {
		return DIGITS_AUTO, true
	}
	if !is_number(v) {
		s := to_string(vm, v) or_return
		return DIGITS_AUTO, text_index(string_value(s), {"auto"}) == 0 || throw_range(vm, "Invalid fractionalSecondDigits")
	}
	f := math.floor(as_number(v))
	if !(f >= 0 && f <= 9) {
		return 0, throw_range(vm, "Invalid fractionalSecondDigits")
	}
	return int(f), true
}

// How many digits are written, and what is rounded to for them.
// https://tc39.es/proposal-temporal/#sec-temporal-tosecondsstringprecisionrecord
@(private)
digits_of_second :: proc "contextless" (unit: Unit, choice: Choice, digits: int) -> (shown: int, step: i64) {
	if choice == .Given {
		#partial switch unit {
		case .Minute:      shown = DIGITS_MINUTE
		case .Second:      shown = 0
		case .Millisecond: shown = 3
		case .Microsecond: shown = 6
		case:              shown = 9
		}
		return shown, UNIT_NS[unit]
	}
	step = 1
	if digits != DIGITS_AUTO {
		for _ in digits ..< 9 {
			step *= 10
		}
	}
	return digits, step
}

// What until and since round to
@(private)
Difference :: struct {
	smallest, largest: Unit,
	mode:              Round_Mode,
	increment:         int,
}

// https://tc39.es/proposal-temporal/#sec-temporal-getdifferencesettings
@(private)
difference_read :: proc "contextless" (vm: ^VM, options: Value, is_since: bool, allowed: bit_set[Unit; u16], smallest_usual, largest_usual: Unit) -> (d: Difference, ok: bool) {
	options_check(vm, options) or_return
	largest, largest_choice := option_unit(vm, options, "largestUnit") or_return
	d.increment = option_increment(vm, options) or_return
	d.mode = option_rounding(vm, options, .Trunc) or_return
	smallest, smallest_choice := option_unit(vm, options, "smallestUnit") or_return
	unit_check(vm, largest, largest_choice, allowed, true) or_return
	unit_check(vm, smallest, smallest_choice, allowed) or_return
	d.smallest = smallest if smallest_choice == .Given else smallest_usual
	d.largest = largest if largest_choice == .Given else min(largest_usual, d.smallest)
	if d.largest > d.smallest {
		return d, throw_range(vm, "smallestUnit is larger than largestUnit")
	}
	if most := UNIT_MOST[d.smallest]; most != 0 {
		increment_check(vm, d.increment, most) or_return
	}
	if is_since {
		d.mode = rounding_negate(d.mode)
	}
	return d, true
}

// -- Numbers --

// Of a size that no date or time has, a larger one is as good as this.
@(private="file") WHOLE_MOST :: 1 << 53

// https://tc39.es/proposal-temporal/#sec-tointegerwithtruncation
@(private)
to_whole_finite :: proc "contextless" (vm: ^VM, v: Value) -> (whole: int, ok: bool) {
	f := to_number(vm, v) or_return
	if !(abs(f) < math.INF) {
		return 0, throw_range(vm, "The number is not finite")
	}
	return int(clamp(math.trunc(f), -WHOLE_MOST, WHOLE_MOST)), true
}

// Never -0.
// https://tc39.es/proposal-temporal/#sec-tointegerifintegral
@(private)
to_whole_exact :: proc "contextless" (vm: ^VM, v: Value) -> (whole: f64, ok: bool) {
	whole = to_number(vm, v) or_return
	return whole + 0, abs(whole) < math.INF && math.trunc(whole) == whole || throw_range(vm, "The number is not whole")
}

// -- Fields of a date --

// In the order in which they are read
@(private)
Field :: enum u8 {
	Day,
	Hour,
	Microsecond,
	Millisecond,
	Minute,
	Month,
	Month_Code,
	Nanosecond,
	Offset,
	Second,
	Time_Zone,
	Year,
}

@(private)
Field_Set :: bit_set[Field; u16]

@(private) DATE_FIELDS :: Field_Set{.Day, .Month, .Month_Code, .Year}
@(private) TIME_FIELDS :: Field_Set{.Hour, .Minute, .Second, .Millisecond, .Microsecond, .Nanosecond}

@(private="file", rodata)
FIELD_NAMES := [Field]string {
	.Day = "day", .Hour = "hour", .Microsecond = "microsecond", .Millisecond = "millisecond", .Minute = "minute", .Month = "month",
	.Month_Code = "monthCode", .Nanosecond = "nanosecond", .Offset = "offset", .Second = "second", .Time_Zone = "timeZone", .Year = "year",
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendar-fields-records
@(private)
Fields :: struct {
	has:     Field_Set,
	is_leap: bool, // the month code ends with L, which no month of iso8601 does
	zone:    Zone,
	numbers: [Field]int, // that of the month code too, and nanoseconds for the offset
}

// https://tc39.es/proposal-temporal/#sec-temporal-preparecalendarfields
@(private)
fields_read :: proc "contextless" (vm: ^VM, from: Value, wanted: Field_Set, required := Field_Set{}) -> (f: Fields, ok: bool) {
	mark := vm.temps_count
	for name, field in FIELD_NAMES {
		if field not_in wanted {
			continue
		}
		vm.temps_count = mark
		v := field_get(vm, from, name) or_return
		if v == UNDEFINED {
			if field in required {
				return f, throw_type(vm, "The property %s is missing", name)
			}
			continue
		}
		f.has += {field}
		#partial switch field {
		case .Month_Code: f.numbers[field], f.is_leap = to_month_code(vm, v) or_return
		case .Offset:     f.numbers[field] = to_offset(vm, v) or_return
		case .Time_Zone:  f.zone = to_zone(vm, v) or_return
		case:
			f.numbers[field] = to_whole_finite(vm, v) or_return
			if (field == .Day || field == .Month) && f.numbers[field] <= 0 {
				return f, throw_range(vm, "The property %s is not above 0", name)
			}
		}
	}
	vm.temps_count = mark
	return f, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-parsemonthcode
@(private="file")
to_month_code :: proc "contextless" (vm: ^VM, v: Value) -> (month: int, is_leap: bool, ok: bool) {
	primitive := to_primitive(vm, v, .String) or_return
	if !is_string(primitive) {
		return 0, false, throw_type(vm, "The month code is not a string")
	}
	buffer: [8]u8
	text := string_text(as_string(primitive), buffer[:])
	if len(text) == 4 && text[3] == 'L' {
		is_leap, text = true, text[:3]
	}
	if len(text) != 3 || text[0] != 'M' || text[1] < '0' || text[1] > '9' || text[2] < '0' || text[2] > '9' {
		return 0, false, throw_range(vm, "Invalid month code")
	}
	month = int(text[1] - '0') * 10 + int(text[2] - '0')
	return month, is_leap, month > 0 || is_leap || throw_range(vm, "Invalid month code")
}

// https://tc39.es/proposal-temporal/#sec-temporal-tooffsetstring
@(private="file")
to_offset :: proc "contextless" (vm: ^VM, v: Value) -> (ns: int, ok: bool) {
	primitive := to_primitive(vm, v, .String) or_return
	if !is_string(primitive) {
		return 0, throw_type(vm, "The offset is not a string")
	}
	text := ascii_text(vm, as_string(primitive)) or_return
	offset, is_offset := offset_parse(text)
	return int(offset), is_offset || throw_range(vm, "Invalid offset from UTC")
}

// The number of the month, once it is known that both ways to say it agree.
// https://tc39.es/proposal-temporal/#sec-temporal-calendarresolvefields
@(private)
fields_resolve :: proc "contextless" (vm: ^VM, f: ^Fields, required: Field_Set) -> bool {
	if missing := required - f.has; missing != {} || f.has & {.Month, .Month_Code} == {} {
		return throw_type(vm, "The date needs a year, a month and a day")
	}
	if .Month_Code in f.has {
		month := f.numbers[.Month_Code]
		if f.is_leap || month > 12 {
			return throw_range(vm, "There is no such month in the calendar iso8601")
		}
		if .Month in f.has && f.numbers[.Month] != month {
			return throw_range(vm, "month and monthCode are not the same month")
		}
		f.numbers[.Month] = month
	}
	return true
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendardatefromfields
@(private)
fields_date :: proc "contextless" (vm: ^VM, f: ^Fields, rejects: bool) -> (date: Iso_Date, ok: bool) {
	fields_resolve(vm, f, {.Year, .Day}) or_return
	date = date_regulate(vm, f.numbers[.Year], f.numbers[.Month], f.numbers[.Day], rejects) or_return
	return date, date_check(vm, date)
}

// https://tc39.es/proposal-temporal/#sec-temporal-regulatetime
@(private)
fields_time :: proc "contextless" (vm: ^VM, f: ^Fields, rejects: bool) -> (time: i64, ok: bool) {
	@(static, rodata)
	MOST := #partial [Field]int{.Hour = 23, .Minute = 59, .Second = 59, .Millisecond = 999, .Microsecond = 999, .Nanosecond = 999}
	@(static, rodata)
	UNITS := #partial [Field]Unit {
		.Hour = .Hour, .Minute = .Minute, .Second = .Second, .Millisecond = .Millisecond, .Microsecond = .Microsecond, .Nanosecond = .Nanosecond,
	}
	for field in TIME_FIELDS {
		number := f.numbers[field]
		fits := clamp(number, 0, MOST[field])
		if rejects && fits != number {
			return 0, throw_range(vm, "There is no such time")
		}
		time += i64(fits) * UNIT_NS[UNITS[field]]
	}
	return time, true
}

// The one calendar that there is.
// https://tc39.es/proposal-temporal/#sec-temporal-canonicalizecalendar
@(private)
calendar_check :: proc "contextless" (vm: ^VM, id: string) -> bool {
	return id == "" || calendar_is_iso(id) || throw_range(vm, "The only calendar is iso8601")
}

// An object of Temporal that has one, which is not asked for it.
@(private="file")
has_calendar :: proc "contextless" (v: Value) -> bool {
	if !is_object(v) {
		return false
	}
	#partial switch as_object(v).kind {
	case .Plain_Date, .Plain_Date_Time, .Plain_Year_Month, .Plain_Month_Day, .Zoned_Date_Time: return true
	}
	return false
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporalcalendaridentifier
@(private)
to_calendar :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if has_calendar(v) {
		return true
	}
	if !is_string(v) {
		return throw_type(vm, "The calendar is not a string")
	}
	text := ascii_text(vm, as_string(v)) or_return
	if calendar_is_iso(text) {
		return true
	}
	p, is_date := iso_parse(text, ISO_ANY)
	return is_date && calendar_check(vm, p.calendar) || vm.error == .None && throw_range(vm, "The only calendar is iso8601")
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalcalendarslotvaluewithisodefault
@(private)
calendar_read :: proc "contextless" (vm: ^VM, from: Value) -> bool {
	if has_calendar(from) {
		return true
	}
	v := field_get(vm, from, "calendar") or_return
	return v == UNDEFINED || to_calendar(vm, v)
}

// -- What a duration is relative to --

@(private)
Relative :: struct {
	is_there: bool,
	zone:     Zone, // or .None: then it is only the date
	date:     Iso_Date,
	ns:       i128,
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalrelativetooption
@(private)
option_relative :: proc "contextless" (vm: ^VM, options: Value) -> (r: Relative, ok: bool) {
	v := option_get(vm, options, "relativeTo") or_return
	if v == UNDEFINED {
		return r, true
	}
	r.is_there = true
	if is_object(v) && as_object(v).kind == .Zoned_Date_Time {
		z := (^Zoned)(as_object(v))
		r.zone, r.ns = z.zone, z.ns
		r.date = zone_date_time(z.zone, z.ns).date
		return r, true
	}
	if t, is_date := plain_as(v, .Plain_Date); is_date {
		r.date = t.date
		return r, true
	}
	time, offset: i64
	how: Offset_Use
	has_time := true
	if is_object(v) {
		calendar_read(vm, v) or_return
		f := fields_read(vm, v, DATE_FIELDS + TIME_FIELDS + {.Offset, .Time_Zone}) or_return
		r.date = fields_date(vm, &f, false) or_return
		time = fields_time(vm, &f, false) or_return
		r.zone = f.zone
		offset = i64(f.numbers[.Offset])
		how = .Check if .Offset in f.has else .Ignore
	} else {
		if !is_string(v) {
			return r, throw_type(vm, "relativeTo is neither an object nor a string")
		}
		text := ascii_text(vm, as_string(v)) or_return
		p, is_date := iso_parse(text, {.Zoned, .Date_Time})
		if !is_date {
			return r, throw_range(vm, "Invalid relativeTo")
		}
		if p.zone != "" {
			r.zone = zone_named(vm, p.zone) or_return
		}
		calendar_check(vm, p.calendar) or_return
		r.date, time, has_time, offset = p.date, p.time, p.has_time, p.offset
		how = .Use if p.is_utc else .Ignore if !p.has_offset else .Check if p.offset_has_seconds else .Check_Minutes
	}
	if r.zone == .None {
		return r, date_check(vm, r.date)
	}
	r.ns = zoned_ns(vm, {r.date, time}, has_time, how, offset, r.zone) or_return
	return r, true
}
