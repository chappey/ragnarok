#+vet !unused-procedures
package js

import "lib:math"

// Temporal.Instant: https://tc39.es/proposal-temporal/#sec-temporal-instant-objects

@(private)
Instant :: struct {
	using object: Object,
	ns:           i128, // since 1970, in UTC
}

@(private="file", rodata)
INSTANT_METHODS := [?]Method {
	{"add", instant_add, 1},
	{"equals", instant_equals, 1},
	{"round", instant_round, 1},
	{"since", instant_since, 1},
	{"subtract", instant_subtract, 1},
	{"toJSON", instant_to_json, 0},
	{"toLocaleString", instant_to_locale_string, 0},
	{"toString", instant_to_string, 0},
	{"toZonedDateTimeISO", instant_to_zoned, 1},
	{"until", instant_until, 1},
	{"valueOf", temporal_value_of, 0},
}

@(private="file", rodata)
INSTANT_STATICS := [?]Method {
	{"compare", instant_compare, 2},
	{"from", instant_from, 1},
	{"fromEpochMilliseconds", instant_from_milliseconds, 1},
	{"fromEpochNanoseconds", instant_from_nanoseconds, 1},
}

@(private)
instant_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	f := class_make(vm, "Instant", instant_make, 1, .Instant, INSTANT_METHODS[:], INSTANT_STATICS[:]) or_return
	proto := vm.protos[.Instant]
	getter_add(vm, proto, "epochMilliseconds", instant_milliseconds) or_return
	getter_add(vm, proto, "epochNanoseconds", instant_nanoseconds) or_return
	tag_add(vm, proto, "Temporal.Instant") or_return
	return value_add(vm, temporal, "Instant", object_value(f), HIDDEN)
}

// -- Making one --

// https://tc39.es/proposal-temporal/#sec-temporal-createtemporalinstant
@(private)
instant_new :: proc "contextless" (vm: ^VM, ns: i128, new_target := UNDEFINED) -> (v: Value, ok: bool) {
	instant_check(vm, ns) or_return
	proto := proto_for(vm, new_target, .Instant) or_return
	instant := object_new(vm, Instant, .Instant, proto)
	(instant != nil) or_return
	instant.ns = ns
	return object_value(instant), true
}

// From a BigInt, or what a script gives for one
@(private)
to_ns :: proc "contextless" (vm: ^VM, v: Value) -> (ns: i128, ok: bool) {
	big := to_big(vm, v) or_return
	ns, ok = big_i128(as_big(big))
	return ns, ok && instant_check(vm, ns) || vm.error == .None && throw_range(vm, "The time is out of range")
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant
@(private="file")
instant_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.Instant requires 'new'")
	}
	ns := to_ns(vm, arg(args, 0)) or_return
	return instant_new(vm, ns, new_target)
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporalinstant
@(private="file")
to_instant :: proc "contextless" (vm: ^VM, v: Value) -> (ns: i128, ok: bool) {
	if is_object(v) && as_object(v).kind == .Instant {
		return (^Instant)(as_object(v)).ns, true
	}
	if is_object(v) && as_object(v).kind == .Zoned_Date_Time {
		return (^Zoned)(as_object(v)).ns, true
	}
	primitive := to_primitive(vm, v, .String) or_return
	if !is_string(primitive) {
		return 0, throw_type(vm, "The time is neither an object nor a string")
	}
	text := ascii_text(vm, as_string(primitive)) or_return
	p, is_instant := iso_parse(text, {.Instant})
	if !is_instant {
		return 0, throw_range(vm, "The string is not a time with an offset from UTC")
	}
	ns = date_time_ns({p.date, p.time}) - i128(p.offset)
	return ns, instant_check(vm, ns)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.from
@(private="file")
instant_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := to_instant(vm, arg(args, 0)) or_return
	return instant_new(vm, ns)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.fromepochmilliseconds
@(private="file")
instant_from_milliseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ms := to_number(vm, arg(args, 0)) or_return
	if math.trunc(ms) != ms || !(abs(ms) <= 8.64e15) {
		return UNDEFINED, throw_range(vm, "The time is not whole, or out of range")
	}
	return instant_new(vm, i128(ms) * 1_000_000)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.fromepochnanoseconds
@(private="file")
instant_from_nanoseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := to_ns(vm, arg(args, 0)) or_return
	return instant_new(vm, ns)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.compare
@(private="file")
instant_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	one := to_instant(vm, arg(args, 0)) or_return
	two := to_instant(vm, arg(args, 1)) or_return
	return int_value(i32(sign_of(one - two))), true
}

// Of a Date: https://tc39.es/proposal-temporal/#sec-date.prototype.totemporalinstant
@(private)
date_to_instant :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Date {
		return UNDEFINED, throw_type(vm, "this is not a Date object")
	}
	ms := as_number((^Wrapper)(as_object(this)).primitive)
	if ms != ms {
		return UNDEFINED, throw_range(vm, "Invalid time value")
	}
	temporal_make(vm) or_return
	return instant_new(vm, i128(ms) * 1_000_000)
}

// -- Its methods --

@(private="file")
this_instant :: proc "contextless" (vm: ^VM, this: Value) -> (ns: i128, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Instant {
		return 0, throw_type(vm, "Receiver is not a Temporal.Instant")
	}
	return (^Instant)(as_object(this)).ns, true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.instant.prototype.epochmilliseconds
@(private="file")
instant_milliseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	return number_value(f64(ns_floor(ns, 1_000_000))), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.instant.prototype.epochnanoseconds
@(private="file")
instant_nanoseconds :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	return big_from_i128(vm, ns)
}

// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtoinstant
@(private="file")
instant_move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	if parts_largest(parts) in DATE_UNITS {
		return UNDEFINED, throw_range(vm, "Days and longer units cannot be added without a time zone")
	}
	time := parts_time(parts)
	return instant_new(vm, ns - time if is_minus else ns + time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.add
@(private="file")
instant_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return instant_move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.subtract
@(private="file")
instant_subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return instant_move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalinstant
@(private="file")
instant_apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	other := to_instant(vm, arg(args, 0)) or_return
	d := difference_read(vm, arg(args, 1), is_since, TIME_UNITS, .Nanosecond, .Second) or_return
	parts := span_parts(instant_difference(ns, other, d), d.largest)
	return duration_new(vm, parts_negate(parts) if is_since else parts)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.until
@(private="file")
instant_until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return instant_apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.since
@(private="file")
instant_since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return instant_apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.round
@(private="file")
instant_round :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	options := arg(args, 0)
	options_check_short(vm, options) or_return
	increment := option_increment(vm, options) or_return
	mode := option_rounding(vm, options, .Half_Expand) or_return
	unit, choice := option_unit(vm, options, "smallestUnit", true) or_return
	unit_check(vm, unit, choice, TIME_UNITS) or_return
	increment_check(vm, increment, int(NS_PER_DAY / UNIT_NS[unit]), true) or_return
	return instant_new(vm, ns_round(ns, i128(UNIT_NS[unit]) * i128(increment), mode, true))
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.equals
@(private="file")
instant_equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	other := to_instant(vm, arg(args, 0)) or_return
	return bool_value(ns == other), true
}

// Without a zone it is in UTC, with a Z.
// https://tc39.es/proposal-temporal/#sec-temporal-temporalinstanttostring
@(private="file")
instant_text :: proc "contextless" (vm: ^VM, ns: i128, zone: Zone, shown: int) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_date_time(&b, zone_date_time(zone, ns), shown)
	if zone == .None {
		put_unit(&b, 'Z')
	} else {
		put_offset(&b, zone_offset(zone, ns))
	}
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.tostring
@(private="file")
instant_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	options := arg(args, 0)
	options_check(vm, options) or_return
	digits := option_digits(vm, options) or_return
	mode := option_rounding(vm, options, .Trunc) or_return
	unit, choice := option_unit(vm, options, "smallestUnit") or_return
	v := option_get(vm, options, "timeZone") or_return
	unit_check(vm, unit, choice, TIME_UNITS - {.Hour}) or_return
	zone: Zone
	if v != UNDEFINED {
		zone = to_zone(vm, v) or_return
	}
	shown, step := digits_of_second(unit, choice, digits)
	ns = ns_round(ns, i128(step), mode, true)
	instant_check(vm, ns) or_return
	return instant_text(vm, ns, zone, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.tojson
@(private="file")
instant_to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	return instant_text(vm, ns, .None, DIGITS_AUTO)
}

// https://tc39.es/proposal-temporal/#sec-temporal.instant.prototype.tozoneddatetimeiso
@(private="file")
instant_to_zoned :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ns := this_instant(vm, this) or_return
	zone := to_zone(vm, arg(args, 0)) or_return
	return zoned_new(vm, ns, .Iso8601, zone)
}

// https://tc39.es/proposal-temporal/#sup-temporal.instant.prototype.tolocalestring
@(private="file")
instant_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_instant(vm, this) or_return
	return temporal_locale_text(vm, this, args)
}
