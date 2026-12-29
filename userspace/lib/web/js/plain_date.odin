#+vet !unused-procedures
package js

// Temporal.PlainDate: https://tc39.es/proposal-temporal/#sec-temporal-plaindate-objects

@(private="file", rodata)
METHODS := [?]Method {
	{"add", add, 1},
	{"equals", equals, 1},
	{"since", since, 1},
	{"subtract", subtract, 1},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_locale_string, 0},
	{"toPlainDateTime", to_date_time, 0},
	{"toPlainMonthDay", to_month_day, 0},
	{"toPlainYearMonth", to_year_month, 0},
	{"toString", to_text, 0},
	{"toZonedDateTime", to_zoned_one, 1},
	{"until", until, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
	{"withCalendar", with_calendar, 1},
}

@(private="file", rodata)
STATICS := [?]Method{{"compare", compare, 2}, {"from", from, 1}}

@(private)
plain_date_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	return plain_class(vm, temporal, .Plain_Date, make_one, 3, METHODS[:], STATICS[:])
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.PlainDate requires 'new'")
	}
	numbers: [3]int
	numbers_read(vm, args, 3, numbers[:]) or_return
	calendar := calendar_argument(vm, arg(args, 3)) or_return
	date := date_regulate(vm, numbers[0], numbers[1], numbers[2], true) or_return
	return plain_make(vm, .Plain_Date, {{date = date}, calendar}, new_target)
}

// Hours and what is below them only count as whole days.
// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtodate
@(private="file")
move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	rejects := option_overflow(vm, arg(args, 1)) or_return
	s := parts_span_24(parts_negate(parts) if is_minus else parts)
	days, _ := ns_split(s.time, NS_PER_DAY)
	s.date.days = int(days)
	date := date_add(vm, t.calendar, t.date, s.date, rejects) or_return
	return plain_make(vm, .Plain_Date, {{date = date}, t.calendar})
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalplaindate
@(private="file")
apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date) or_return
	other := to_plain(vm, arg(args, 0), .Plain_Date) or_return
	calendars_check(vm, t.calendar, other.calendar) or_return
	d := difference_read(vm, arg(args, 1), is_since, DATE_UNITS, .Day, .Day) or_return
	s := date_difference(vm, t.calendar, t.date, other.date, d, .Day) or_return
	return plain_apart(vm, s, .Day, is_since)
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporaldatetostring
@(private="file")
text_of :: proc "contextless" (vm: ^VM, d: Dated, shown: Calendar_Shown) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_date(&b, d.date)
	put_calendar(&b, d.calendar, shown)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_from(vm, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.compare
@(private="file")
compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_order(vm, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.add
@(private="file")
add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.subtract
@(private="file")
subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.until
@(private="file")
until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.since
@(private="file")
since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_equals(vm, this, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with(vm, this, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.withcalendar
@(private="file")
with_calendar :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with_calendar(vm, this, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.toplaindatetime
@(private="file")
to_date_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with_time(vm, this, args, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.toplainyearmonth
@(private="file")
to_year_month :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Plain_Date, .Plain_Year_Month)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.toplainmonthday
@(private="file")
to_month_day :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Plain_Date, .Plain_Month_Day)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date) or_return
	options_check(vm, arg(args, 0)) or_return
	shown := option_calendar(vm, arg(args, 0)) or_return
	return text_of(vm, t, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date) or_return
	return text_of(vm, t, .Auto)
}

// What it is given is the zone, or an object with that and a time.
// https://tc39.es/proposal-temporal/#sec-temporal.plaindate.prototype.tozoneddatetime
@(private="file")
to_zoned_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Date) or_return
	from, time := arg(args, 0), UNDEFINED
	has_both: bool
	if is_object(from) {
		if v := field_get(vm, from, "timeZone") or_return; v != UNDEFINED {
			from, has_both = v, true
		}
	}
	zone := to_zone(vm, from) or_return
	if has_both {
		time = field_get(vm, arg(args, 0), "plainTime") or_return
	}
	if time == UNDEFINED {
		ns := zone_day(vm, zone, t.date) or_return
		return zoned_new(vm, ns, t.calendar, zone)
	}
	other := to_plain(vm, time, .Plain_Time) or_return
	t.time = other.time
	date_time_check(vm, t) or_return
	ns := zone_ns(vm, zone, t) or_return
	return zoned_new(vm, ns, t.calendar, zone)
}

// https://tc39.es/proposal-temporal/#sup-temporal.plaindate.prototype.tolocalestring
@(private="file")
to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_plain(vm, this, .Plain_Date) or_return
	return temporal_locale_text(vm, this, args)
}
