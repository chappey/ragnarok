#+vet !unused-procedures
package js

import "lib:math"

/*
What the types of Temporal without a time zone share: PlainDate, PlainTime, PlainDateTime, PlainYearMonth and PlainMonthDay.
ZonedDateTime is read here as the date and time that its clock shows. The others are one struct, and their kind says which
parts of it count. A year and month is its first day, and a month and day is in 1972, a leap year, unless a script asks the
constructor for another. In other calendars than iso8601 these are the first day of their month and a date that stands for the
month and the day.
*/

@(private)
Plain :: struct {
	using object: Object,
	t:            Dated,
}

@(private="file") DATED :: bit_set[Kind; u64]{.Plain_Date, .Plain_Time, .Plain_Date_Time, .Plain_Year_Month, .Plain_Month_Day, .Zoned_Date_Time}

@(private) REFERENCE_YEAR :: 1972

// Of the kinds from Plain_Date on
@(private, rodata)
PLAIN_NAMES := #partial [Kind]string {
	.Plain_Date = "PlainDate", .Plain_Time = "PlainTime", .Plain_Date_Time = "PlainDateTime", .Plain_Year_Month = "PlainYearMonth",
	.Plain_Month_Day = "PlainMonthDay", .Zoned_Date_Time = "ZonedDateTime",
}

@(private="file", rodata)
PLAIN_TAGS := #partial [Kind]string {
	.Plain_Date = "Temporal.PlainDate", .Plain_Time = "Temporal.PlainTime", .Plain_Date_Time = "Temporal.PlainDateTime",
	.Plain_Year_Month = "Temporal.PlainYearMonth", .Plain_Month_Day = "Temporal.PlainMonthDay",
	.Zoned_Date_Time = "Temporal.ZonedDateTime",
}

// What each is read from
@(private="file", rodata)
PLAIN_FIELDS := #partial [Kind]Field_Set {
	.Plain_Date = DATE_FIELDS, .Plain_Time = TIME_FIELDS, .Plain_Date_Time = DATE_FIELDS + TIME_FIELDS,
	.Plain_Year_Month = DATE_FIELDS - {.Day}, .Plain_Month_Day = DATE_FIELDS, .Zoned_Date_Time = DATE_FIELDS + TIME_FIELDS + {.Offset},
}

@(private="file", rodata)
PLAIN_GOALS := #partial [Kind]Iso_Goal {
	.Plain_Date = .Date_Time, .Plain_Time = .Time, .Plain_Date_Time = .Date_Time, .Plain_Year_Month = .Year_Month,
	.Plain_Month_Day = .Month_Day,
}

// -- Getters --

@(private="file")
Part :: enum u8 {
	Calendar_Id,
	Era,
	Era_Year,
	Year,
	Month,
	Month_Code,
	Day,
	Day_Of_Week,
	Day_Of_Year,
	Week_Of_Year,
	Year_Of_Week,
	Days_In_Week,
	Days_In_Month,
	Days_In_Year,
	Months_In_Year,
	In_Leap_Year,
	Hour,
	Minute,
	Second,
	Millisecond,
	Microsecond,
	Nanosecond,
}

@(private="file") YEAR_PARTS :: bit_set[Part]{.Calendar_Id, .Era, .Era_Year, .Year, .Month, .Month_Code, .Days_In_Month, .Days_In_Year, .Months_In_Year, .In_Leap_Year}
@(private="file") DATE_PARTS :: YEAR_PARTS + {.Day, .Day_Of_Week, .Day_Of_Year, .Week_Of_Year, .Year_Of_Week, .Days_In_Week}
@(private="file") TIME_PARTS :: bit_set[Part]{.Hour, .Minute, .Second, .Millisecond, .Microsecond, .Nanosecond}

@(private="file", rodata)
PART_NAMES := [Part]string {
	.Calendar_Id = "calendarId", .Era = "era", .Era_Year = "eraYear", .Year = "year", .Month = "month", .Month_Code = "monthCode",
	.Day = "day", .Day_Of_Week = "dayOfWeek", .Day_Of_Year = "dayOfYear", .Week_Of_Year = "weekOfYear", .Year_Of_Week = "yearOfWeek",
	.Days_In_Week = "daysInWeek", .Days_In_Month = "daysInMonth", .Days_In_Year = "daysInYear", .Months_In_Year = "monthsInYear",
	.In_Leap_Year = "inLeapYear", .Hour = "hour", .Minute = "minute", .Second = "second", .Millisecond = "millisecond",
	.Microsecond = "microsecond", .Nanosecond = "nanosecond",
}

@(private="file", rodata)
PLAIN_PARTS := #partial [Kind]bit_set[Part] {
	.Plain_Date = DATE_PARTS, .Plain_Time = TIME_PARTS, .Plain_Date_Time = DATE_PARTS + TIME_PARTS, .Plain_Year_Month = YEAR_PARTS,
	.Plain_Month_Day = {.Calendar_Id, .Month_Code, .Day}, .Zoned_Date_Time = DATE_PARTS + TIME_PARTS,
}

// The class of a kind, with its getters
@(private)
plain_class :: proc "contextless" (vm: ^VM, temporal: ^Object, kind: Kind, native: Native_Proc, arity: int, methods, statics: []Method) -> bool {
	which := plain_proto(kind)
	f := class_make(vm, PLAIN_NAMES[kind], native, arity, which, methods, statics) or_return
	for part in PLAIN_PARTS[kind] {
		getter_add(vm, vm.protos[which], PART_NAMES[part], plain_get, data = int(kind) << 8 | int(part)) or_return
	}
	tag_add(vm, vm.protos[which], PLAIN_TAGS[kind]) or_return
	return value_add(vm, temporal, PLAIN_NAMES[kind], object_value(f), HIDDEN)
}

@(private="file")
plain_proto :: proc "contextless" (kind: Kind) -> Proto {
	return Proto(int(Proto.Plain_Date) + int(kind) - int(Kind.Plain_Date))
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.plaindate.prototype.calendarid and those after it, and the same of the
// other types. What a year is made of is in https://tc39.es/proposal-temporal/#sec-temporal-calendarisotodate
@(private="file")
plain_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	data := as_int(vm.callee.data[0])
	t := this_plain(vm, this, Kind(data >> 8)) or_return
	part := Part(data & 0xFF)
	c: Calendar_Date
	if part < .Hour && part != .Calendar_Id {
		c = calendar_date(t.calendar, t.date)
	}
	number: int
	switch part {
	case .Calendar_Id:
		s := string_static(vm, CALENDAR_IDS[t.calendar])
		return string_value(s) if s != nil else UNDEFINED, s != nil
	case .Era, .Era_Year:
		name: string
		name, number = era_of(t.calendar, t.date, c.year)
		if name == "" {
			return UNDEFINED, true
		}
		if part == .Era {
			s := string_static(vm, name)
			return string_value(s) if s != nil else UNDEFINED, s != nil
		}
	case .Month_Code:
		b := builder(vm)
		put_unit(&b, 'M')
		put_whole(&b, u64(c.code.number), 2)
		if c.code.is_leap {
			put_unit(&b, 'L')
		}
		return builder_done(&b)
	case .Week_Of_Year, .Year_Of_Week:
		if t.calendar != .Iso8601 {
			return UNDEFINED, true // None of the others says how its weeks are counted.
		}
		week, year := week_of_year(t.date)
		number = week if part == .Week_Of_Year else year
	case .In_Leap_Year:   return bool_value(c.is_leap), true
	case .Year:           number = c.year
	case .Month:          number = c.month
	case .Day:            number = c.day
	case .Day_Of_Week:    number = week_day(t.date)
	case .Day_Of_Year:    number = date_days(t.date) - c.start + 1
	case .Days_In_Week:   number = 7
	case .Days_In_Month:  number = c.lengths[c.month - 1]
	case .Days_In_Year:   number = c.days
	case .Months_In_Year: number = c.months
	case .Hour:           number = int(t.time / UNIT_NS[.Hour])
	case .Minute:         number = int(t.time / UNIT_NS[.Minute] % 60)
	case .Second:         number = int(t.time / UNIT_NS[.Second] % 60)
	case .Millisecond:    number = int(t.time / UNIT_NS[.Millisecond] % 1000)
	case .Microsecond:    number = int(t.time / UNIT_NS[.Microsecond] % 1000)
	case .Nanosecond:     number = int(t.time % 1000)
	}
	return int_value(i32(number)), true
}

// From 1 for a Monday to 7
@(private)
week_day :: proc "contextless" (d: Iso_Date) -> int {
	days := date_days(d) + 3 // 1970 began with a Thursday
	return days - math.floor_div(days, 7) * 7 + 1
}

// From 1
@(private="file")
year_day :: proc "contextless" (d: Iso_Date) -> int {
	return date_days(d) - date_days({d.year, 1, 1}) + 1
}

// A week is in the year in which its Thursday is.
// https://tc39.es/proposal-temporal/#sec-temporal-isoweekofyear
@(private="file")
week_of_year :: proc "contextless" (d: Iso_Date) -> (week, year: int) {
	thursday := days_date(date_days(d) + 4 - week_day(d))
	return (year_day(thursday) - 1) / 7 + 1, thursday.year
}

// -- Making one --

// https://tc39.es/proposal-temporal/#sec-temporal-isoyearmonthwithinlimits
@(private="file")
year_month_check :: proc "contextless" (vm: ^VM, d: Iso_Date) -> bool {
	months := d.year * 12 + d.month
	return months >= -271_821 * 12 + 4 && months <= 275_760 * 12 + 9 || throw_range(vm, "The month is out of range")
}

@(private)
plain_check :: proc "contextless" (vm: ^VM, kind: Kind, t: Iso_Date_Time) -> bool {
	#partial switch kind {
	case .Plain_Time:       return true
	case .Plain_Date_Time:  return date_time_check(vm, t)
	case .Plain_Year_Month: return year_month_check(vm, t.date)
	}
	return date_check(vm, t.date)
}

// https://tc39.es/proposal-temporal/#sec-temporal-createtemporaldate and the same of the other types
@(private)
plain_make :: proc "contextless" (vm: ^VM, kind: Kind, t: Dated, new_target := UNDEFINED) -> (v: Value, ok: bool) {
	plain_check(vm, kind, t) or_return
	proto := proto_for(vm, new_target, plain_proto(kind)) or_return
	plain := object_new(vm, Plain, kind, proto)
	(plain != nil) or_return
	plain.t = t
	return object_value(plain), true
}

// The numbers that a constructor was given. Those from `needed` on may be left out.
@(private)
numbers_read :: proc "contextless" (vm: ^VM, args: []Value, needed: int, numbers: []int) -> bool {
	for &number, i in numbers {
		if v := arg(args, i); i < needed || v != UNDEFINED {
			number = to_whole_finite(vm, v) or_return
		}
	}
	return true
}

// A constructor takes only the name itself, and not a text with a calendar in it.
@(private)
calendar_argument :: proc "contextless" (vm: ^VM, v: Value) -> (calendar: Calendar, ok: bool) {
	if v == UNDEFINED {
		return .Iso8601, true
	}
	if !is_string(v) {
		return .Iso8601, throw_type(vm, "The calendar is not a string")
	}
	text := ascii_text(vm, as_string(v)) or_return
	calendar, ok = calendar_find(text)
	return calendar, ok || throw_range(vm, "There is no such calendar")
}
// Hours and what is below them
@(private)
numbers_time :: proc "contextless" (vm: ^VM, numbers: []int) -> (time: i64, ok: bool) {
	f: Fields
	fields_time_set(&f, numbers)
	return fields_time(vm, &f, true)
}

@(private="file")
fields_time_set :: proc "contextless" (f: ^Fields, numbers: []int) {
	@(static, rodata)
	ORDER := [?]Field{.Hour, .Minute, .Second, .Millisecond, .Microsecond, .Nanosecond}
	for field, i in ORDER {
		f.numbers[field] = numbers[i]
	}
}

// -- Reading one --

// The date and time of an object that is known to have them
@(private="file")
clock_of :: proc "contextless" (o: ^Object) -> Dated {
	if o.kind == .Zoned_Date_Time {
		z := (^Zoned)(o)
		return {zone_date_time(z.zone, z.ns), z.calendar}
	}
	return (^Plain)(o).t
}

@(private)
this_plain :: proc "contextless" (vm: ^VM, this: Value, kind: Kind) -> (t: Dated, ok: bool) {
	if !is_object(this) || as_object(this).kind != kind {
		return t, throw_type(vm, "Receiver is not a %s", PLAIN_TAGS[kind])
	}
	return clock_of(as_object(this)), true
}

// What an object of Temporal is as another kind, if it has all that this needs
@(private)
plain_as :: proc "contextless" (v: Value, kind: Kind) -> (t: Dated, ok: bool) {
	if !is_object(v) {
		return
	}
	from := as_object(v).kind
	#partial switch kind {
	case .Plain_Date:      ok = from == .Plain_Date || from == .Plain_Date_Time || from == .Zoned_Date_Time
	case .Plain_Time:      ok = from == .Plain_Time || from == .Plain_Date_Time || from == .Zoned_Date_Time
	case .Plain_Date_Time: ok = from == .Plain_Date_Time || from == .Plain_Date || from == .Zoned_Date_Time
	case:                  ok = from == kind
	}
	if ok {
		t = clock_of(as_object(v))
		#partial switch kind {
		case .Plain_Date: t.time = 0
		case .Plain_Time: t.date, t.calendar = {}, .Iso8601
		}
	}
	return t, ok
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporaldate
// https://tc39.es/proposal-temporal/#sec-temporal-totemporaltime
// https://tc39.es/proposal-temporal/#sec-temporal-totemporaldatetime
// https://tc39.es/proposal-temporal/#sec-temporal-totemporalyearmonth
// https://tc39.es/proposal-temporal/#sec-temporal-totemporalmonthday
@(private)
to_plain :: proc "contextless" (vm: ^VM, v: Value, kind: Kind, options := UNDEFINED) -> (t: Dated, ok: bool) {
	if is_object(v) {
		is_plain: bool
		if t, is_plain = plain_as(v, kind); is_plain {
			option_overflow(vm, options) or_return
			return t, plain_check(vm, kind, t) // midnight of the first date there is is out of range
		}
		calendar: Calendar
		if kind != .Plain_Time {
			calendar = calendar_read(vm, v) or_return
		}
		f := fields_read(vm, v, calendar, PLAIN_FIELDS[kind]) or_return
		if kind == .Plain_Time && f.has == {} {
			return t, throw_type(vm, "The object has no part of a time")
		}
		rejects := option_overflow(vm, options) or_return
		return fields_plain(vm, kind, &f, rejects)
	}
	if !is_string(v) {
		return t, throw_type(vm, "What should be a %s is neither an object nor a string", PLAIN_TAGS[kind])
	}
	text := ascii_text(vm, as_string(v)) or_return
	p, is_right := iso_parse(text, {PLAIN_GOALS[kind]})
	if !is_right {
		return t, throw_range(vm, "The string is not a %s", PLAIN_TAGS[kind])
	}
	if kind != .Plain_Time {
		t.calendar = calendar_named(vm, p.calendar) or_return
	}
	option_overflow(vm, options) or_return
	#partial switch kind {
	case .Plain_Date:       t.date = p.date
	case .Plain_Time:       t.time = p.time
	case .Plain_Date_Time:  t.t = {p.date, p.time}
	case .Plain_Year_Month, .Plain_Month_Day:
		t.date = p.date
		return plain_part(vm, t, kind)
	}
	return t, plain_check(vm, kind, t)
}

// The month that a date is in, or its month and day
// https://tc39.es/proposal-temporal/#sec-temporal-isodatetofields
@(private="file")
plain_part :: proc "contextless" (vm: ^VM, t: Dated, kind: Kind) -> (part: Dated, ok: bool) {
	part.calendar = t.calendar
	if t.calendar != .Iso8601 {
		date_check(vm, t.date) or_return
	}
	switch {
	case kind == .Plain_Year_Month: part.date = month_first(t.calendar, t.date)
	case t.calendar == .Iso8601:    part.date = {REFERENCE_YEAR, t.date.month, t.date.day}
	case:
		c := calendar_date(t.calendar, t.date)
		part.date = calendar_reference(vm, t.calendar, c.code, c.day, false) or_return
	}
	return part, plain_check(vm, kind, part)
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendaryearmonthfromfields
// https://tc39.es/proposal-temporal/#sec-temporal-calendarmonthdayfromfields
@(private="file")
fields_plain :: proc "contextless" (vm: ^VM, kind: Kind, f: ^Fields, rejects: bool) -> (t: Dated, ok: bool) {
	t.calendar = f.calendar
	#partial switch kind {
	case .Plain_Date, .Plain_Date_Time: t.date = fields_date(vm, f, rejects) or_return
	case .Plain_Year_Month:
		fields_resolve(vm, f, {.Year}) or_return
		t.date = fields_day(vm, f, 1, rejects) or_return
	case .Plain_Month_Day: // The year only says whether there is a 29th of February.
		fields_resolve(vm, f, {.Day}) or_return
		if f.calendar != .Iso8601 {
			t.date = fields_month_day(vm, f, rejects) or_return
			break
		}
		year := f.numbers[.Year] if .Year in f.has else REFERENCE_YEAR
		t.date = date_regulate(vm, year, f.numbers[.Month], f.numbers[.Day], rejects) or_return
		t.date.year = REFERENCE_YEAR
	}
	if kind == .Plain_Time || kind == .Plain_Date_Time {
		t.time = fields_time(vm, f, rejects) or_return
	}
	return t, plain_check(vm, kind, t)
}

// The year only says what the month and the day are. That a date in it is out of range is still an error.
// https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisomonthdaytoisoreferencedate
@(private="file")
fields_month_day :: proc "contextless" (vm: ^VM, f: ^Fields, rejects: bool) -> (d: Iso_Date, ok: bool) {
	if .Year not_in f.has {
		return calendar_reference(vm, f.calendar, {f.numbers[.Month_Code], f.is_leap}, f.numbers[.Day], rejects)
	}
	y, month, day := fields_place(vm, f, f.numbers[.Day], rejects) or_return
	if date_days({-271_821, 4, 19}) >= y.start + y.days || date_days({275_760, 9, 13}) < y.start {
		return d, throw_range(vm, "The date is out of range")
	}
	return calendar_reference(vm, f.calendar, month_code(&y, month), day, rejects)
}

// The fields that one has, with those of `others` in place of its own.
// https://tc39.es/proposal-temporal/#sec-temporal-isodatetofields
// https://tc39.es/proposal-temporal/#sec-temporal-calendarmergefields
@(private)
fields_merge :: proc "contextless" (kind: Kind, t: Dated, others: Fields) -> (f: Fields) {
	c := calendar_date(t.calendar, t.date)
	f.calendar, f.is_leap = t.calendar, c.code.is_leap
	f.has = PLAIN_FIELDS[kind] - {.Month}
	if kind == .Plain_Month_Day {
		f.has -= {.Year}
	}
	f.numbers[.Year], f.numbers[.Month_Code], f.numbers[.Day] = c.year, c.code.number, c.day
	rest := t.time
	numbers: [6]int
	for &number, i in numbers {
		length := UNIT_NS[Unit(int(Unit.Hour) + i)]
		number = int(rest / length)
		rest %= length
	}
	fields_time_set(&f, numbers[:])
	if others.has & {.Month, .Month_Code} != {} {
		f.has -= {.Month_Code}
		f.is_leap = others.is_leap
	}
	if others.has & ERA_FIELDS != {} {
		f.has -= {.Year} // Either says which year it is.
	}
	for field in others.has {
		f.numbers[field] = others.numbers[field]
	}
	f.has += others.has
	return f
}

// https://tc39.es/proposal-temporal/#sec-temporal-ispartialtemporalobject
@(private)
partial_check :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if !is_object(v) || as_object(v).kind in DATED {
		return throw_type(vm, "What to change is not a plain object")
	}
	for name in ([?]string{"calendar", "timeZone"}) {
		if other := field_get(vm, v, name) or_return; other != UNDEFINED {
			return throw_type(vm, "The property %s cannot be changed", name)
		}
	}
	return true
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.with and the same of the other types
@(private)
plain_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, kind) or_return
	partial_check(vm, arg(args, 0)) or_return
	others := fields_read(vm, arg(args, 0), t.calendar, PLAIN_FIELDS[kind]) or_return
	if others.has == {} {
		return UNDEFINED, throw_type(vm, "The object has nothing to change")
	}
	rejects := option_overflow(vm, arg(args, 1)) or_return
	f := fields_merge(kind, t, others)
	t = fields_plain(vm, kind, &f, rejects) or_return
	return plain_make(vm, kind, t)
}

// A date from a part of one and the field that it lacks.
// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.toplaindate
// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.toplaindate
@(private)
plain_complete :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: Kind, lacks: Field) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, kind) or_return
	if !is_object(arg(args, 0)) {
		return UNDEFINED, throw_type(vm, "The rest of the date is not an object")
	}
	others := fields_read(vm, arg(args, 0), t.calendar, {lacks}) or_return
	f := fields_merge(kind, t, others)
	date := fields_date(vm, &f, false) or_return
	return plain_make(vm, .Plain_Date, {{date = date}, t.calendar})
}

// -- Methods that are the same for all --

@(private)
plain_from :: proc "contextless" (vm: ^VM, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	t := to_plain(vm, arg(args, 0), kind, arg(args, 1)) or_return
	return plain_make(vm, kind, t)
}

// https://tc39.es/proposal-temporal/#sec-temporal-compareisodatetime
@(private)
plain_order :: proc "contextless" (vm: ^VM, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	one := to_plain(vm, arg(args, 0), kind) or_return
	two := to_plain(vm, arg(args, 1), kind) or_return
	order := date_order(one.date, two.date)
	return int_value(i32(order if order != 0 else sign_of(one.time - two.time))), true
}

@(private)
plain_equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, kind) or_return
	other := to_plain(vm, arg(args, 0), kind) or_return
	return bool_value(t == other), true
}

// To another kind that needs nothing more
@(private)
plain_convert :: proc "contextless" (vm: ^VM, this: Value, from, to: Kind) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, from) or_return
	#partial switch to {
	case .Plain_Date:       t.time = 0
	case .Plain_Time:       t.date, t.calendar = {}, .Iso8601
	case .Plain_Year_Month, .Plain_Month_Day:
		t = plain_part(vm, t, to) or_return
	}
	return plain_make(vm, to, t)
}

// The same day in another calendar.
// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.withcalendar
// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.withcalendar
@(private)
plain_with_calendar :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, kind) or_return
	t.calendar = to_calendar(vm, arg(args, 0)) or_return
	return plain_make(vm, kind, t)
}

// With another time, or midnight if there is none.
// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.toplaindatetime
// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.withplaintime
@(private)
plain_with_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: Kind) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, kind) or_return
	t.time = 0
	if v := arg(args, 0); v != UNDEFINED {
		other := to_plain(vm, v, .Plain_Time) or_return
		t.time = other.time
	}
	return plain_make(vm, .Plain_Date_Time, t)
}

// The result of until and since
@(private)
plain_apart :: proc "contextless" (vm: ^VM, s: Span, largest: Unit, is_since: bool) -> (result: Value, ok: bool) {
	parts := span_parts(s, largest)
	return duration_new(vm, parts_negate(parts) if is_since else parts)
}

// What round was asked for
@(private)
round_read :: proc "contextless" (vm: ^VM, options: Value, allowed: bit_set[Unit; u16]) -> (unit: Unit, increment: int, mode: Round_Mode, ok: bool) {
	options_check_short(vm, options) or_return
	increment = option_increment(vm, options) or_return
	mode = option_rounding(vm, options, .Half_Expand) or_return
	choice: Choice
	unit, choice = option_unit(vm, options, "smallestUnit", true) or_return
	unit_check(vm, unit, choice, allowed) or_return
	if unit == .Day {
		increment_check(vm, increment, 1, true) or_return
	} else {
		increment_check(vm, increment, UNIT_MOST[unit]) or_return
	}
	return unit, increment, mode, true
}

// The rounding that toString was asked for, of a time of day: up to a whole day
@(private)
shown_read :: proc "contextless" (vm: ^VM, options: Value, time: i64) -> (rounded: i64, shown: int, ok: bool) {
	digits := option_digits(vm, options) or_return
	mode := option_rounding(vm, options, .Trunc) or_return
	unit, choice := option_unit(vm, options, "smallestUnit") or_return
	unit_check(vm, unit, choice, TIME_UNITS - {.Hour}) or_return
	step: i64
	shown, step = digits_of_second(unit, choice, digits)
	return i64(ns_round(i128(time), i128(step), mode)), shown, true
}
