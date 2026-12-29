#+vet !unused-procedures
package js

// Temporal.PlainYearMonth: https://tc39.es/proposal-temporal/#sec-temporal-plainyearmonth-objects

@(private="file", rodata)
METHODS := [?]Method {
	{"add", add, 1},
	{"equals", equals, 1},
	{"since", since, 1},
	{"subtract", subtract, 1},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_locale_string, 0},
	{"toPlainDate", to_date, 1},
	{"toString", to_text, 0},
	{"until", until, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
}

@(private="file", rodata)
STATICS := [?]Method{{"compare", compare, 2}, {"from", from, 1}}

@(private)
plain_year_month_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	return plain_class(vm, temporal, .Plain_Year_Month, make_one, 2, METHODS[:], STATICS[:])
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.PlainYearMonth requires 'new'")
	}
	numbers: [2]int
	numbers_read(vm, args, 2, numbers[:]) or_return
	calendar := calendar_argument(vm, arg(args, 2)) or_return
	day := 1
	if v := arg(args, 3); v != UNDEFINED {
		day = to_whole_finite(vm, v) or_return
	}
	date := date_regulate(vm, numbers[0], numbers[1], day, true) or_return
	return plain_make(vm, .Plain_Year_Month, {{date = date}, calendar}, new_target)
}

// Its first day, which has to be in range to count from there. That of the first month is not.
@(private="file")
first_day :: proc "contextless" (vm: ^VM, t: Dated) -> (d: Iso_Date, ok: bool) {
	d = month_first(t.calendar, t.date)
	return d, date_check(vm, d)
}

// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtoyearmonth
@(private="file")
move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Year_Month) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	rejects := option_overflow(vm, arg(args, 1)) or_return
	s := parts_span(parts_negate(parts) if is_minus else parts)
	if s.date.weeks != 0 || s.date.days != 0 || s.time != 0 {
		return UNDEFINED, throw_range(vm, "Only years and months can be added to a month")
	}
	date := first_day(vm, t) or_return
	date = date_add(vm, t.calendar, date, s.date, rejects) or_return
	return plain_make(vm, .Plain_Year_Month, {{date = date}, t.calendar})
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalplainyearmonth
@(private="file")
apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Year_Month) or_return
	other := to_plain(vm, arg(args, 0), .Plain_Year_Month) or_return
	calendars_check(vm, t.calendar, other.calendar) or_return
	d := difference_read(vm, arg(args, 1), is_since, {.Year, .Month}, .Month, .Year) or_return
	s: Span
	if t != other {
		one := first_day(vm, t) or_return
		two := first_day(vm, other) or_return
		s = date_difference(vm, t.calendar, one, two, d, .Month) or_return
	}
	return plain_apart(vm, s, .Day, is_since)
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporalyearmonthtostring
@(private="file")
text_of :: proc "contextless" (vm: ^VM, t: Dated, shown: Calendar_Shown) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_iso_year(&b, t.date.year)
	put_unit(&b, '-')
	put_whole(&b, u64(t.date.month), 2)
	if shown == .Always || shown == .Critical || t.calendar != .Iso8601 {
		put_unit(&b, '-')
		put_whole(&b, u64(t.date.day), 2)
	}
	put_calendar(&b, t.calendar, shown)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_from(vm, args, .Plain_Year_Month)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.compare
@(private="file")
compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_order(vm, args, .Plain_Year_Month)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.add
@(private="file")
add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.subtract
@(private="file")
subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.until
@(private="file")
until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.since
@(private="file")
since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_equals(vm, this, args, .Plain_Year_Month)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with(vm, this, args, .Plain_Year_Month)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.toplaindate
@(private="file")
to_date :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_complete(vm, this, args, .Plain_Year_Month, .Day)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Year_Month) or_return
	options_check(vm, arg(args, 0)) or_return
	shown := option_calendar(vm, arg(args, 0)) or_return
	return text_of(vm, t, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainyearmonth.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Year_Month) or_return
	return text_of(vm, t, .Auto)
}

// https://tc39.es/proposal-temporal/#sup-temporal.plainyearmonth.prototype.tolocalestring
@(private="file")
to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_plain(vm, this, .Plain_Year_Month) or_return
	return temporal_locale_text(vm, this, args)
}
