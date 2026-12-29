#+vet !unused-procedures
package js

import "lib:math"

/*
Temporal: https://tc39.es/proposal-temporal/

What the parts of it share: units, options, fields of dates, and the point that a duration is relative to. The arithmetic is
in temporal_math.odin, what is read and written as text in temporal_text.odin, and each type has its own file.

A type is read into plain numbers before anything else happens, so a script that runs in between, such as a getter among the
options, can change nothing that is still needed. An exact time and a length of time are whole nanoseconds in an i128.

A date is always one of iso8601, and an object notes which calendar shows it (calendar.odin). A time zone is UTC, a fixed
offset, or a name that lib:time has.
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

// What to do with a time that the clocks show twice, or leave out
// https://tc39.es/proposal-temporal/#sec-temporal-gettemporaldisambiguationoption
@(private)
option_disambiguation :: proc "contextless" (vm: ^VM, options: Value) -> (which: Which_Time, ok: bool) {
	options_check(vm, options) or_return
	index := option_text(vm, options, "disambiguation", {"compatible", "earlier", "later", "reject"}, 0) or_return // as in Which_Time
	return Which_Time(index), true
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
	Auto, // if it is not iso8601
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
	Era,
	Era_Year,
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
@(private) ERA_FIELDS  :: Field_Set{.Era, .Era_Year} // read with the year if the calendar has eras
@(private) TIME_FIELDS :: Field_Set{.Hour, .Minute, .Second, .Millisecond, .Microsecond, .Nanosecond}

@(private="file", rodata)
FIELD_NAMES := [Field]string {
	.Day = "day", .Era = "era", .Era_Year = "eraYear", .Hour = "hour", .Microsecond = "microsecond", .Millisecond = "millisecond",
	.Minute = "minute", .Month = "month", .Month_Code = "monthCode", .Nanosecond = "nanosecond", .Offset = "offset",
	.Second = "second", .Time_Zone = "timeZone", .Year = "year",
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendar-fields-records
@(private)
Fields :: struct {
	has:      Field_Set,
	calendar: Calendar,
	is_leap:  bool, // the month code ends with L, which no month of iso8601 does
	zone:     Zone,
	numbers:  [Field]int, // that of the month code too, nanoseconds for the offset, and for the era what era_find says
}

// https://tc39.es/proposal-temporal/#sec-temporal-preparecalendarfields
@(private)
fields_read :: proc "contextless" (vm: ^VM, from: Value, calendar: Calendar, wanted: Field_Set, required := Field_Set{}) -> (f: Fields, ok: bool) {
	f.calendar = calendar
	wanted := wanted
	if .Year in wanted && calendar_has_eras(calendar) {
		wanted += ERA_FIELDS
	}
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
		case .Era:        f.numbers[field] = era_find(calendar, string_value(to_string(vm, v) or_return))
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

// The number of the month, once it is known that both ways to say it agree. In other calendars than iso8601 also the year, if
// it is said by its era. The month stays unknown if there is only a code and no year.
// https://tc39.es/proposal-temporal/#sec-temporal-calendarresolvefields
// https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisoresolvefields
@(private)
fields_resolve :: proc "contextless" (vm: ^VM, f: ^Fields, required: Field_Set) -> bool {
	required := required
	has := f.has
	if f.calendar != .Iso8601 {
		if .Month in has || .Month_Code not_in has {
			required += {.Year}
		}
		if ERA_FIELDS <= has {
			has += {.Year}
		} else if has & ERA_FIELDS != {} {
			return throw_type(vm, "The date has only one of era and eraYear")
		}
	}
	if required - has != {} || has & {.Month, .Month_Code} == {} {
		return throw_type(vm, "The date needs a year, a month and a day")
	}
	if .Era in f.has {
		if f.numbers[.Era] < 0 {
			return throw_range(vm, "There is no such era in the calendar %s", CALENDAR_IDS[f.calendar])
		}
		year := era_year(f.numbers[.Era], f.numbers[.Era_Year])
		if .Year in f.has && f.numbers[.Year] != year {
			return throw_range(vm, "year and eraYear are not the same year")
		}
		f.numbers[.Year] = year
	}
	f.has = has - ERA_FIELDS
	if .Month_Code in f.has {
		code := Month_Code{f.numbers[.Month_Code], f.is_leap}
		month_code_check(vm, f.calendar, code) or_return
		month := code.number
		if f.calendar != .Iso8601 {
			if .Year not_in f.has {
				return true
			}
			calendar_year_check(vm, f.numbers[.Year]) or_return
			y := year_make(f.calendar, f.numbers[.Year])
			month, _ = month_find(f.calendar, &y, code)
		}
		if .Month in f.has && f.numbers[.Month] != month {
			return throw_range(vm, "month and monthCode are not the same month")
		}
		f.numbers[.Month] = month
	}
	return true
}

// The day that resolved fields name, in a year that is there
// https://tc39.es/proposal-temporal/#sec-temporal-calendardatetoiso
// https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisocalendardatetoiso
@(private)
fields_day :: proc "contextless" (vm: ^VM, f: ^Fields, day: int, rejects: bool) -> (date: Iso_Date, ok: bool) {
	if f.calendar == .Iso8601 {
		return date_regulate(vm, f.numbers[.Year], f.numbers[.Month], day, rejects)
	}
	y, month, fits := fields_place(vm, f, day, rejects) or_return
	return days_date(year_day_at(&y, month, fits)), true
}

// The year, the month and the day in the calendar itself
@(private)
fields_place :: proc "contextless" (vm: ^VM, f: ^Fields, day: int, rejects: bool) -> (y: Calendar_Year, month, fits: int, ok: bool) {
	calendar_year_check(vm, f.numbers[.Year]) or_return
	y = year_make(f.calendar, f.numbers[.Year])
	if .Month_Code in f.has {
		month_find_checked(vm, f.calendar, &y, {f.numbers[.Month_Code], f.is_leap}, rejects) or_return
	}
	month, fits = calendar_regulate(vm, &y, f.numbers[.Month], day, rejects) or_return
	return y, month, fits, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendardatefromfields
@(private)
fields_date :: proc "contextless" (vm: ^VM, f: ^Fields, rejects: bool) -> (date: Iso_Date, ok: bool) {
	fields_resolve(vm, f, {.Year, .Day}) or_return
	date = fields_day(vm, f, f.numbers[.Day], rejects) or_return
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

// The calendar of a text, which is iso8601 if it names none.
// https://tc39.es/proposal-temporal/#sec-temporal-canonicalizecalendar
@(private)
calendar_named :: proc "contextless" (vm: ^VM, id: string) -> (calendar: Calendar, ok: bool) {
	if id == "" {
		return .Iso8601, true
	}
	calendar, ok = calendar_find(id)
	return calendar, ok || throw_range(vm, "There is no such calendar")
}

// That of an object of Temporal that has one, which is not asked for it.
@(private)
calendar_of :: proc "contextless" (v: Value) -> (calendar: Calendar, has_one: bool) {
	if !is_object(v) {
		return
	}
	#partial switch as_object(v).kind {
	case .Plain_Date, .Plain_Date_Time, .Plain_Year_Month, .Plain_Month_Day: return (^Plain)(as_object(v)).t.calendar, true
	case .Zoned_Date_Time:                                                   return (^Zoned)(as_object(v)).calendar, true
	}
	return
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporalcalendaridentifier
@(private)
to_calendar :: proc "contextless" (vm: ^VM, v: Value) -> (calendar: Calendar, ok: bool) {
	if calendar, ok = calendar_of(v); ok {
		return
	}
	if !is_string(v) {
		return .Iso8601, throw_type(vm, "The calendar is not a string")
	}
	text := ascii_text(vm, as_string(v)) or_return
	if calendar, ok = calendar_find(text); ok {
		return
	}
	p, is_date := iso_parse(text, ISO_ANY)
	if !is_date {
		return .Iso8601, throw_range(vm, "There is no such calendar")
	}
	return calendar_named(vm, p.calendar)
}

// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalcalendarslotvaluewithisodefault
@(private)
calendar_read :: proc "contextless" (vm: ^VM, from: Value) -> (calendar: Calendar, ok: bool) {
	if calendar, ok = calendar_of(from); ok {
		return
	}
	v := field_get(vm, from, "calendar") or_return
	if v == UNDEFINED {
		return .Iso8601, true
	}
	return to_calendar(vm, v)
}

// Two dates of different calendars have no difference in years or months.
// https://tc39.es/proposal-temporal/#sec-temporal-calendarequals
@(private)
calendars_check :: proc "contextless" (vm: ^VM, one, two: Calendar) -> bool {
	return one == two || throw_range(vm, "The calendars %s and %s are not the same", CALENDAR_IDS[one], CALENDAR_IDS[two])
}
// -- What a duration is relative to --

@(private)
Relative :: struct {
	is_there: bool,
	calendar: Calendar,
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
		r.calendar, r.zone, r.ns = z.calendar, z.zone, z.ns
		r.date = zone_date_time(z.zone, z.ns).date
		return r, true
	}
	if t, is_date := plain_as(v, .Plain_Date); is_date {
		r.calendar, r.date = t.calendar, t.date
		return r, true
	}
	time, offset: i64
	how: Offset_Use
	has_time := true
	if is_object(v) {
		r.calendar = calendar_read(vm, v) or_return
		f := fields_read(vm, v, r.calendar, DATE_FIELDS + TIME_FIELDS + {.Offset, .Time_Zone}) or_return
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
		r.calendar = calendar_named(vm, p.calendar) or_return
		r.date, time, has_time, offset = p.date, p.time, p.has_time, p.offset
		how = .Use if p.is_utc else .Ignore if !p.has_offset else .Check if p.offset_has_seconds else .Check_Minutes
	}
	if r.zone == .None {
		return r, date_check(vm, r.date)
	}
	r.ns = zoned_ns(vm, {r.date, time}, has_time, how, offset, r.zone) or_return
	return r, true
}
