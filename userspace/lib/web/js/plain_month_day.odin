#+vet !unused-procedures
package js

// Temporal.PlainMonthDay: https://tc39.es/proposal-temporal/#sec-temporal-plainmonthday-objects

@(private="file", rodata)
METHODS := [?]Method {
	{"equals", equals, 1},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_locale_string, 0},
	{"toPlainDate", to_date, 1},
	{"toString", to_text, 0},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
}

@(private="file", rodata)
STATICS := [?]Method{{"from", from, 1}}

@(private)
plain_month_day_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	return plain_class(vm, temporal, .Plain_Month_Day, make_one, 2, METHODS[:], STATICS[:])
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.PlainMonthDay requires 'new'")
	}
	numbers: [2]int
	numbers_read(vm, args, 2, numbers[:]) or_return
	calendar := calendar_argument(vm, arg(args, 2)) or_return
	year := REFERENCE_YEAR
	if v := arg(args, 3); v != UNDEFINED {
		year = to_whole_finite(vm, v) or_return
	}
	date := date_regulate(vm, year, numbers[0], numbers[1], true) or_return
	return plain_make(vm, .Plain_Month_Day, {{date = date}, calendar}, new_target)
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporalmonthdaytostring
@(private="file")
text_of :: proc "contextless" (vm: ^VM, t: Dated, shown: Calendar_Shown) -> (text: Value, ok: bool) {
	b := builder(vm)
	if shown == .Always || shown == .Critical || t.calendar != .Iso8601 {
		put_iso_year(&b, t.date.year)
		put_unit(&b, '-')
	}
	put_whole(&b, u64(t.date.month), 2)
	put_unit(&b, '-')
	put_whole(&b, u64(t.date.day), 2)
	put_calendar(&b, t.calendar, shown)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_from(vm, args, .Plain_Month_Day)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_equals(vm, this, args, .Plain_Month_Day)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with(vm, this, args, .Plain_Month_Day)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.toplaindate
@(private="file")
to_date :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_complete(vm, this, args, .Plain_Month_Day, .Year)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Month_Day) or_return
	options_check(vm, arg(args, 0)) or_return
	shown := option_calendar(vm, arg(args, 0)) or_return
	return text_of(vm, t, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plainmonthday.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Month_Day) or_return
	return text_of(vm, t, .Auto)
}

// https://tc39.es/proposal-temporal/#sup-temporal.plainmonthday.prototype.tolocalestring
@(private="file")
to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_plain(vm, this, .Plain_Month_Day) or_return
	return temporal_locale_text(vm, this, args)
}
