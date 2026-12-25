#+vet !unused-procedures
package js

import "lib:math"

// Temporal.ZonedDateTime: https://tc39.es/proposal-temporal/#sec-temporal-zoneddatetime-objects

// A time, and the clock that shows it. What the clock shows is not kept.
@(private)
Zoned :: struct {
	using object: Object,
	zone:         Zone,
	ns:           i128, // since 1970, in UTC
}

@(private="file", rodata)
METHODS := [?]Method {
	{"add", add, 1},
	{"equals", equals, 1},
	{"getTimeZoneTransition", transition, 1},
	{"round", round, 1},
	{"since", since, 1},
	{"startOfDay", start_of_day, 0},
	{"subtract", subtract, 1},
	{"toInstant", to_instant_one, 0},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_json, 0},
	{"toPlainDate", to_date, 0},
	{"toPlainDateTime", to_date_time, 0},
	{"toPlainTime", to_time, 0},
	{"toString", to_text, 0},
	{"until", until, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
	{"withCalendar", with_calendar, 1},
	{"withPlainTime", with_time, 0},
	{"withTimeZone", with_zone, 1},
}

@(private="file", rodata)
STATICS := [?]Method{{"compare", compare, 2}, {"from", from, 1}}

@(private)
zoned_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	plain_class(vm, temporal, .Zoned_Date_Time, make_one, 2, METHODS[:], STATICS[:]) or_return
	proto := vm.protos[.Zoned_Date_Time]
	getter_add(vm, proto, "timeZoneId", get_zone) or_return
	getter_add(vm, proto, "epochMilliseconds", get_milliseconds) or_return
	getter_add(vm, proto, "epochNanoseconds", get_nanoseconds) or_return
	getter_add(vm, proto, "hoursInDay", get_hours_in_day) or_return
	getter_add(vm, proto, "offsetNanoseconds", get_offset_nanoseconds) or_return
	return getter_add(vm, proto, "offset", get_offset)
}

// -- Making one --

// https://tc39.es/proposal-temporal/#sec-temporal-createtemporalzoneddatetime
@(private)
zoned_new :: proc "contextless" (vm: ^VM, ns: i128, zone: Zone, new_target := UNDEFINED) -> (v: Value, ok: bool) {
	instant_check(vm, ns) or_return
	proto := proto_for(vm, new_target, .Zoned_Date_Time) or_return
	z := object_new(vm, Zoned, .Zoned_Date_Time, proto)
	(z != nil) or_return
	z.ns, z.zone = ns, zone
	return object_value(z), true
}

// Here the zone is only its name, and not a text that has one in it.
// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.ZonedDateTime requires 'new'")
	}
	ns := to_ns(vm, arg(args, 0)) or_return
	if !is_string(arg(args, 1)) {
		return UNDEFINED, throw_type(vm, "The time zone is not a string")
	}
	text := ascii_text(vm, as_string(args[1])) or_return
	zone := zone_named(vm, text) or_return
	calendar_argument(vm, arg(args, 2)) or_return
	return zoned_new(vm, ns, zone, new_target)
}

// What the three options say that all ways to make one have, in the order in which they are read
@(private="file")
options_read :: proc "contextless" (vm: ^VM, options: Value, usual: Offset_Use) -> (how: Offset_Use, rejects: bool, ok: bool) {
	option_disambiguation(vm, options) or_return
	how = option_offset(vm, options, usual) or_return
	rejects = option_overflow(vm, options) or_return
	return how, rejects, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporalzoneddatetime
@(private="file")
to_zoned :: proc "contextless" (vm: ^VM, v: Value, options := UNDEFINED) -> (ns: i128, zone: Zone, ok: bool) {
	if is_object(v) {
		if as_object(v).kind == .Zoned_Date_Time {
			z := (^Zoned)(as_object(v))
			ns, zone = z.ns, z.zone
			options_read(vm, options, .Check) or_return
			return ns, zone, true
		}
		calendar_read(vm, v) or_return
		f := fields_read(vm, v, DATE_FIELDS + TIME_FIELDS + {.Offset, .Time_Zone}, {.Time_Zone}) or_return
		how, rejects := options_read(vm, options, .Check) or_return
		t: Iso_Date_Time
		t.date = fields_date(vm, &f, rejects) or_return
		t.time = fields_time(vm, &f, rejects) or_return
		ns = zoned_ns(vm, t, true, how if .Offset in f.has else .Ignore, i64(f.numbers[.Offset]), f.zone) or_return
		return ns, f.zone, true
	}
	if !is_string(v) {
		return 0, .None, throw_type(vm, "What should be a Temporal.ZonedDateTime is neither an object nor a string")
	}
	text := ascii_text(vm, as_string(v)) or_return
	p, is_zoned := iso_parse(text, {.Zoned})
	if !is_zoned {
		return 0, .None, throw_range(vm, "The string is not a time with a time zone in brackets")
	}
	zone = zone_named(vm, p.zone) or_return
	calendar_check(vm, p.calendar) or_return
	how, _ := options_read(vm, options, .Check) or_return
	switch {
	case p.is_utc:                               how = .Use
	case !p.has_offset:                          how = .Ignore
	case how == .Check && !p.offset_has_seconds: how = .Check_Minutes
	}
	ns = zoned_ns(vm, {p.date, p.time}, p.has_time, how, p.offset, zone) or_return
	return ns, zone, true
}

// -- Its methods --

@(private="file")
this_zoned :: proc "contextless" (vm: ^VM, this: Value) -> (z: ^Zoned, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Zoned_Date_Time {
		return nil, throw_type(vm, "Receiver is not a Temporal.ZonedDateTime")
	}
	return (^Zoned)(as_object(this)), true
}

// The first and the last moment of a day, which has to be in range as a whole.
// https://tc39.es/proposal-temporal/#sec-temporal-getstartofday
@(private="file")
day_bounds :: proc "contextless" (vm: ^VM, zone: Zone, d: Iso_Date) -> (from, to: i128, ok: bool) {
	from = zone_ns(vm, zone, {date = d}) or_return
	to = zone_ns(vm, zone, {date = days_date(date_days(d) + 1)}) or_return
	return from, to, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtozoneddatetime
@(private="file")
move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	rejects := option_overflow(vm, arg(args, 1)) or_return
	ns := zoned_add(vm, z.ns, z.zone, parts_span(parts_negate(parts) if is_minus else parts), rejects) or_return
	return zoned_new(vm, ns, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalzoneddatetime
@(private="file")
apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	ns, zone := to_zoned(vm, arg(args, 0)) or_return
	d := difference_read(vm, arg(args, 1), is_since, DATE_UNITS + TIME_UNITS, .Nanosecond, .Hour) or_return
	if d.largest <= .Day && zone != z.zone {
		return UNDEFINED, throw_range(vm, "Days and longer units need the same time zone")
	}
	s: Span
	if z.ns != ns {
		s = zoned_difference(vm, z.ns, ns, z.zone, d) or_return
	}
	return plain_apart(vm, s, max(d.largest, .Hour), is_since)
}

@(private="file")
Zone_Shown :: enum u8 {
	Auto,
	Never,
	Critical,
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporalzoneddatetimetostring
@(private="file")
text_of :: proc "contextless" (vm: ^VM, ns: i128, zone: Zone, shown: int, calendar := Calendar_Shown.Auto, zone_shown := Zone_Shown.Auto, has_offset := true) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_date_time(&b, zone_date_time(zone, ns), shown)
	if has_offset {
		put_offset(&b, zone_offset(zone))
	}
	if zone_shown != .Never {
		put_text(&b, "[!" if zone_shown == .Critical else "[")
		put_zone(&b, zone)
		put_unit(&b, ']')
	}
	put_calendar(&b, calendar)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.timezoneid
@(private="file")
get_zone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return zone_text(vm, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.epochmilliseconds
@(private="file")
get_milliseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return number_value(f64(math.floor_div(z.ns, 1_000_000))), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.epochnanoseconds
@(private="file")
get_nanoseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return big_from_i128(vm, z.ns)
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.hoursinday
@(private="file")
get_hours_in_day :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	from, to := day_bounds(vm, z.zone, zone_date_time(z.zone, z.ns).date) or_return
	return number_value(ratio(to - from, i128(UNIT_NS[.Hour]))), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.offsetnanoseconds
@(private="file")
get_offset_nanoseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return number_value(f64(zone_offset(z.zone))), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.zoneddatetime.prototype.offset
@(private="file")
get_offset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	b := builder(vm)
	put_offset(&b, zone_offset(z.zone))
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns, zone := to_zoned(vm, arg(args, 0), arg(args, 1)) or_return
	return zoned_new(vm, ns, zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.compare
@(private="file")
compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	one, _ := to_zoned(vm, arg(args, 0)) or_return
	two, _ := to_zoned(vm, arg(args, 1)) or_return
	return int_value(i32(sign_of(one - two))), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.add
@(private="file")
add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.subtract
@(private="file")
subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.until
@(private="file")
until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.since
@(private="file")
since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	ns, zone := to_zoned(vm, arg(args, 0)) or_return
	return bool_value(z.ns == ns && z.zone == zone), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	t := this_plain(vm, this, .Zoned_Date_Time) or_return
	partial_check(vm, arg(args, 0)) or_return
	others := fields_read(vm, arg(args, 0), DATE_FIELDS + TIME_FIELDS + {.Offset}) or_return
	if others.has == {} {
		return UNDEFINED, throw_type(vm, "The object has nothing to change")
	}
	how, rejects := options_read(vm, arg(args, 1), .Prefer) or_return
	f := fields_merge(.Zoned_Date_Time, t, others)
	offset := i64(others.numbers[.Offset]) if .Offset in others.has else zone_offset(z.zone)
	t.date = fields_date(vm, &f, rejects) or_return
	t.time = fields_time(vm, &f, rejects) or_return
	ns := zoned_ns(vm, t, true, how, offset, z.zone) or_return
	return zoned_new(vm, ns, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.withplaintime
@(private="file")
with_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	t := this_plain(vm, this, .Zoned_Date_Time) or_return
	t.time = 0
	if v := arg(args, 0); v != UNDEFINED {
		other := to_plain(vm, v, .Plain_Time) or_return
		t.time = other.time
	}
	ns := zone_ns(vm, z.zone, t) or_return
	return zoned_new(vm, ns, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.withtimezone
@(private="file")
with_zone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	zone := to_zone(vm, arg(args, 0)) or_return
	return zoned_new(vm, z.ns, zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.withcalendar
@(private="file")
with_calendar :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	to_calendar(vm, arg(args, 0)) or_return
	return zoned_new(vm, z.ns, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.round
@(private="file")
round :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	unit, increment, mode := round_read(vm, arg(args, 0), TIME_UNITS + {.Day}) or_return
	t := zone_date_time(z.zone, z.ns)
	ns := z.ns
	switch {
	case unit == .Day:
		from, to := day_bounds(vm, z.zone, t.date) or_return
		ns = from + ns_round(ns - from, to - from, mode)
	case unit != .Nanosecond || increment != 1:
		t = time_carry(t.date, time_round(t.time, unit, increment, mode))
		ns = zoned_ns(vm, t, true, .Prefer, zone_offset(z.zone), z.zone) or_return
	}
	return zoned_new(vm, ns, z.zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.startofday
@(private="file")
start_of_day :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	ns := zone_ns(vm, z.zone, {date = zone_date_time(z.zone, z.ns).date}) or_return
	return zoned_new(vm, ns, z.zone)
}

// None of the zones here has a change to find.
// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.gettimezonetransition
@(private="file")
transition :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_zoned(vm, this) or_return
	options := arg(args, 0)
	options_check_short(vm, options) or_return
	@(static, rodata)
	WAYS := [?]string{"next", "previous"}
	if is_string(options) {
		if text_index(options, WAYS[:]) < 0 {
			return UNDEFINED, throw_range(vm, "Invalid direction")
		}
	} else {
		option_text(vm, options, "direction", WAYS[:], -1) or_return
	}
	return NULL, true
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.toinstant
@(private="file")
to_instant_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return instant_new(vm, z.ns)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.toplaindate
@(private="file")
to_date :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Zoned_Date_Time, .Plain_Date)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.toplaintime
@(private="file")
to_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Zoned_Date_Time, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.toplaindatetime
@(private="file")
to_date_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_convert(vm, this, .Zoned_Date_Time, .Plain_Date_Time)
}

// The options are read in the order of their names, but checked against each other only then.
// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	options := arg(args, 0)
	options_check(vm, options) or_return
	calendar := option_calendar(vm, options) or_return
	digits := option_digits(vm, options) or_return
	// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalshowoffsetoption
	offset := option_text(vm, options, "offset", {"auto", "never"}, 0) or_return
	mode := option_rounding(vm, options, .Trunc) or_return
	unit, choice := option_unit(vm, options, "smallestUnit") or_return
	// https://tc39.es/proposal-temporal/#sec-temporal-gettemporalshowtimezonenameoption
	zone_shown := option_text(vm, options, "timeZoneName", {"auto", "never", "critical"}, 0) or_return
	unit_check(vm, unit, choice, TIME_UNITS - {.Hour}) or_return
	shown, step := digits_of_second(unit, choice, digits)
	ns := ns_round(z.ns, i128(step), mode, true)
	return text_of(vm, ns, z.zone, shown, calendar, Zone_Shown(zone_shown), offset == 0)
}

// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.tolocalestring
// https://tc39.es/proposal-temporal/#sec-temporal.zoneddatetime.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	z := this_zoned(vm, this) or_return
	return text_of(vm, z.ns, z.zone, DIGITS_AUTO)
}
