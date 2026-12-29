#+vet !unused-procedures
package js

// Temporal.PlainDateTime: https://tc39.es/proposal-temporal/#sec-temporal-plaindatetime-objects

@(private="file", rodata)
METHODS := [?]Method {
	{"add", add, 1},
	{"equals", equals, 1},
	{"round", round, 1},
	{"since", since, 1},
	{"subtract", subtract, 1},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_locale_string, 0},
	{"toPlainDate", to_date, 0},
	{"toPlainTime", to_time, 0},
	{"toString", to_text, 0},
	{"toZonedDateTime", to_zoned_one, 1},
	{"until", until, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
	{"withCalendar", with_calendar, 1},
	{"withPlainTime", with_time, 0},
}

@(private="file", rodata)
STATICS := [?]Method{{"compare", compare, 2}, {"from", from, 1}}

@(private)
plain_date_time_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	return plain_class(vm, temporal, .Plain_Date_Time, make_one, 3, METHODS[:], STATICS[:])
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.PlainDateTime requires 'new'")
	}
	numbers: [9]int
	numbers_read(vm, args, 3, numbers[:]) or_return
	calendar := calendar_argument(vm, arg(args, 9)) or_return
	date := date_regulate(vm, numbers[0], numbers[1], numbers[2], true) or_return
	time := numbers_time(vm, numbers[3:]) or_return
	return plain_make(vm, .Plain_Date_Time, {{date, time}, calendar}, new_target)
}

// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtodatetime
@(private="file")
move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	rejects := option_overflow(vm, arg(args, 1)) or_return
	s := parts_span_24(parts_negate(parts) if is_minus else parts)
	s.time += i128(t.time)
	days := ns_floor(s.time, i128(NS_PER_DAY))
	s.date.days = int(days)
	date_span_check(vm, s.date) or_return
	date := date_add(vm, t.calendar, t.date, s.date, rejects) or_return
	return plain_make(vm, .Plain_Date_Time, {{date, i64(s.time - days * NS_PER_DAY)}, t.calendar})
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalplaindatetime
@(private="file")
apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	other := to_plain(vm, arg(args, 0), .Plain_Date_Time) or_return
	calendars_check(vm, t.calendar, other.calendar) or_return
	d := difference_read(vm, arg(args, 1), is_since, DATE_UNITS + TIME_UNITS, .Nanosecond, .Day) or_return
	s := date_time_difference(vm, t.calendar, t, other, d) or_return
	return plain_apart(vm, s, d.largest, is_since)
}

// A time that was rounded up to midnight is on the next day.
// https://tc39.es/proposal-temporal/#sec-temporal-roundisodatetime
@(private)
time_carry :: proc "contextless" (d: Iso_Date, time: i64) -> Iso_Date_Time {
	return {d, time} if time < NS_PER_DAY else {date = days_date(date_days(d) + 1)}
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_from(vm, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.compare
@(private="file")
compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_order(vm, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.add
@(private="file")
add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.subtract
@(private="file")
subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.until
@(private="file")
until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.since
@(private="file")
since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.round
@(private="file")
round :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	unit, increment, mode := round_read(vm, arg(args, 0), TIME_UNITS + {.Day}) or_return
	return plain_make(vm, .Plain_Date_Time, {time_carry(t.date, time_round(t.time, unit, increment, mode)), t.calendar})
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_equals(vm, this, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with(vm, this, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.withplaintime
@(private="file")
with_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with_time(vm, this, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.withcalendar
@(private="file")
with_calendar :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with_calendar(vm, this, args, .Plain_Date_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.toplaindate
@(private="file")
to_date :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Plain_Date_Time, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.toplaintime
@(private="file")
to_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Plain_Date_Time, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	options := arg(args, 0)
	options_check(vm, options) or_return
	calendar := option_calendar(vm, options) or_return
	time, shown := shown_read(vm, options, t.time) or_return
	t.t = time_carry(t.date, time)
	date_time_check(vm, t) or_return
	b := builder(vm)
	put_date_time(&b, t, shown)
	put_calendar(&b, t.calendar, calendar)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	b := builder(vm)
	put_date_time(&b, t, DIGITS_AUTO)
	put_calendar(&b, t.calendar, .Auto)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindatetime.prototype.tozoneddatetime
@(private="file")
to_zoned_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date_Time) or_return
	zone := to_zone(vm, arg(args, 0)) or_return
	which := option_disambiguation(vm, arg(args, 1)) or_return
	ns := zone_ns(vm, zone, t, which) or_return
	return zoned_new(vm, ns, t.calendar, zone)
}

// https://tc39.es/proposal-temporal/#sup-temporal.plaindatetime.prototype.tolocalestring
@(private="file")
to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_plain(vm, this, .Plain_Date_Time) or_return
	return temporal_locale_text(vm, this, args)
}
