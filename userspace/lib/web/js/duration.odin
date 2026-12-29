#+vet !unused-procedures
package js

// Temporal.Duration: https://tc39.es/proposal-temporal/#sec-temporal-duration-objects

// Whole numbers, none of them -0, and all with the same sign
@(private)
Duration_Parts :: [Unit]f64

@(private)
Duration :: struct {
	using object: Object,
	parts:        Duration_Parts,
}

@(private="file", rodata)
DURATION_METHODS := [?]Method {
	{"abs", duration_abs, 0},
	{"add", duration_add, 1},
	{"negated", duration_negated, 0},
	{"round", duration_round, 1},
	{"subtract", duration_subtract, 1},
	{"toJSON", duration_to_json, 0},
	{"toLocaleString", duration_to_locale_text, 0},
	{"toString", duration_to_string, 0},
	{"total", duration_total, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", duration_with, 1},
}

@(private="file", rodata)
DURATION_STATICS := [?]Method{{"compare", duration_compare, 2}, {"from", duration_from, 1}}

@(private)
duration_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	f := class_make(vm, "Duration", duration_make, 0, .Duration, DURATION_METHODS[:], DURATION_STATICS[:]) or_return
	proto := vm.protos[.Duration]
	for name, u in UNIT_NAMES {
		getter_add(vm, proto, name, duration_get, data = int(u)) or_return
	}
	getter_add(vm, proto, "sign", duration_sign) or_return
	getter_add(vm, proto, "blank", duration_blank) or_return
	tag_add(vm, proto, "Temporal.Duration") or_return
	return value_add(vm, temporal, "Duration", object_value(f), HIDDEN)
}

// -- Its parts --

// https://tc39.es/proposal-temporal/#sec-durationsign
@(private)
parts_sign :: proc "contextless" (parts: Duration_Parts) -> int {
	for part in parts {
		if part != 0 {
			return sign_of(part)
		}
	}
	return 0
}

@(private)
parts_negate :: proc "contextless" (parts: Duration_Parts) -> (negated: Duration_Parts) {
	for part, u in parts {
		negated[u] = 0 - part // never -0
	}
	return negated
}

// https://tc39.es/proposal-temporal/#sec-isvalidduration
@(private="file")
parts_check :: proc "contextless" (vm: ^VM, parts: Duration_Parts) -> bool {
	sign := f64(parts_sign(parts))
	time: i128
	for part, u in parts {
		size := part * sign
		length := UNIT_NS[u]
		if size < 0 || size * f64(length) > 1e25 || length == 0 && size >= 1 << 32 {
			return throw_range(vm, "The duration is out of range or its parts differ in sign")
		}
		time += i128(size) * i128(length)
	}
	return span_check(vm, time)
}

// https://tc39.es/proposal-temporal/#sec-temporal-timedurationfromcomponents
@(private)
parts_time :: proc "contextless" (parts: Duration_Parts) -> (time: i128) {
	for u in Unit.Hour ..= Unit.Nanosecond {
		time += i128(parts[u]) * i128(UNIT_NS[u])
	}
	return time
}

// https://tc39.es/proposal-temporal/#sec-temporal-tointernaldurationrecord
@(private)
parts_span :: proc "contextless" (parts: Duration_Parts) -> Span {
	return {{int(parts[.Year]), int(parts[.Month]), int(parts[.Week]), int(parts[.Day])}, parts_time(parts)}
}

// Days are 24 hours here, and part of the time.
// https://tc39.es/proposal-temporal/#sec-temporal-tointernaldurationrecordwith24hourdays
@(private)
parts_span_24 :: proc "contextless" (parts: Duration_Parts) -> (s: Span) {
	s = parts_span(parts)
	s.time += i128(s.date.days) * NS_PER_DAY
	s.date.days = 0
	return s
}

// The largest unit that is not 0.
// https://tc39.es/proposal-temporal/#sec-temporal-defaulttemporallargestunit
@(private)
parts_largest :: proc "contextless" (parts: Duration_Parts) -> Unit {
	for part, u in parts {
		if part != 0 {
			return u
		}
	}
	return .Nanosecond
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporaldurationfrominternal
@(private)
span_parts :: proc "contextless" (s: Span, largest: Unit) -> (parts: Duration_Parts) {
	parts[.Year], parts[.Month], parts[.Week] = f64(s.date.years), f64(s.date.months), f64(s.date.weeks)
	count, rest := i128(0), s.time
	for u in max(largest, .Day) ..= Unit.Nanosecond {
		count, rest = ns_split(rest, i128(UNIT_NS[u]))
		parts[u] = f64(count)
	}
	parts[.Day] += f64(s.date.days)
	return parts
}

// -- Making one --

// https://tc39.es/proposal-temporal/#sec-temporal-createtemporalduration
@(private)
duration_new :: proc "contextless" (vm: ^VM, parts: Duration_Parts, new_target := UNDEFINED) -> (v: Value, ok: bool) {
	parts_check(vm, parts) or_return
	proto := proto_for(vm, new_target, .Duration) or_return
	d := object_new(vm, Duration, .Duration, proto)
	(d != nil) or_return
	d.parts = parts
	return object_value(d), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration
@(private="file")
duration_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.Duration requires 'new'")
	}
	parts: Duration_Parts
	for &part, u in parts {
		if v := arg(args, int(u)); v != UNDEFINED {
			part = to_whole_exact(vm, v) or_return
		}
	}
	return duration_new(vm, parts, new_target)
}

// Those parts of a duration that an object names.
// https://tc39.es/proposal-temporal/#sec-temporal-totemporalpartialdurationrecord
@(private="file")
parts_read :: proc "contextless" (vm: ^VM, from: Value, parts: ^Duration_Parts) -> bool {
	if !is_object(from) {
		return throw_type(vm, "The duration is not an object")
	}
	mark := vm.temps_count
	has_any: bool
	for u in UNITS_BY_NAME {
		vm.temps_count = mark
		if v := field_get(vm, from, UNIT_NAMES[u]) or_return; v != UNDEFINED {
			parts[u] = to_whole_exact(vm, v) or_return
			has_any = true
		}
	}
	vm.temps_count = mark
	return has_any || throw_type(vm, "The object has no part of a duration")
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporalduration
@(private)
to_duration :: proc "contextless" (vm: ^VM, v: Value) -> (parts: Duration_Parts, ok: bool) {
	if is_object(v) {
		if as_object(v).kind == .Duration {
			return (^Duration)(as_object(v)).parts, true
		}
		parts_read(vm, v, &parts) or_return
	} else {
		if !is_string(v) {
			return parts, throw_type(vm, "The duration is neither an object nor a string")
		}
		text := ascii_text(vm, as_string(v)) or_return
		is_duration: bool
		parts, is_duration = duration_parse(text)
		if !is_duration {
			return parts, throw_range(vm, "The string is not a duration")
		}
	}
	return parts, parts_check(vm, parts)
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.from
@(private="file")
duration_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	parts := to_duration(vm, arg(args, 0)) or_return
	return duration_new(vm, parts)
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.compare
@(private="file")
duration_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	both: [2]Duration_Parts
	both[0] = to_duration(vm, arg(args, 0)) or_return
	both[1] = to_duration(vm, arg(args, 1)) or_return
	options := arg(args, 2)
	options_check(vm, options) or_return
	r := option_relative(vm, options) or_return
	if both[0] == both[1] {
		return int_value(0), true
	}
	largest := min(parts_largest(both[0]), parts_largest(both[1]))
	times: [2]i128
	for parts, i in both {
		s := parts_span(parts)
		if r.zone != .None && largest <= .Day {
			times[i] = zoned_add(vm, r.ns, r.calendar, r.zone, s) or_return
			continue
		}
		if largest in CALENDAR_UNITS {
			if !r.is_there {
				return UNDEFINED, throw_range(vm, "Years, months and weeks need relativeTo")
			}
			s.date.days = date_span_days(vm, r.calendar, s.date, r.date) or_return
		}
		times[i] = s.time + i128(s.date.days) * NS_PER_DAY
		span_check(vm, times[i]) or_return
	}
	return int_value(i32(sign_of(times[0] - times[1]))), true
}

// -- Its methods --

@(private="file")
this_duration :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Duration, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Duration {
		return nil, throw_type(vm, "Receiver is not a Temporal.Duration")
	}
	return (^Duration)(as_object(this)), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.duration.prototype.years and those after it
@(private="file")
duration_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return number_value(d.parts[Unit(as_int(vm.callee.data[0]))]), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.duration.prototype.sign
@(private="file")
duration_sign :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return int_value(i32(parts_sign(d.parts))), true
}

// https://tc39.es/proposal-temporal/#sec-get-temporal.duration.prototype.blank
@(private="file")
duration_blank :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return bool_value(parts_sign(d.parts) == 0), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.with
@(private="file")
duration_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	parts := d.parts
	parts_read(vm, arg(args, 0), &parts) or_return
	return duration_new(vm, parts)
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.negated
@(private="file")
duration_negated :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return duration_new(vm, parts_negate(d.parts))
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.abs
@(private="file")
duration_abs :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return duration_new(vm, parts_negate(d.parts) if parts_sign(d.parts) < 0 else d.parts)
}

// https://tc39.es/proposal-temporal/#sec-temporal-adddurations
@(private="file")
durations_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	other := to_duration(vm, arg(args, 0)) or_return
	largest := min(parts_largest(d.parts), parts_largest(other))
	if largest in CALENDAR_UNITS {
		return UNDEFINED, throw_range(vm, "Years, months and weeks cannot be added without a date")
	}
	a, b := parts_span_24(d.parts).time, parts_span_24(other).time
	time := a - b if is_minus else a + b
	span_check(vm, time) or_return
	return duration_new(vm, span_parts({time = time}, largest))
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.add
@(private="file")
duration_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return durations_add(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.subtract
@(private="file")
duration_subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return durations_add(vm, this, args, true)
}

// Where a duration that begins at midnight of a date ends
@(private="file")
date_time_after :: proc "contextless" (vm: ^VM, calendar: Calendar, from: Iso_Date, parts: Duration_Parts) -> (end: Iso_Date_Time, ok: bool) {
	s := parts_span_24(parts)
	days := ns_floor(s.time, i128(NS_PER_DAY))
	s.date.days = int(days)
	date_span_check(vm, s.date) or_return
	end.date = date_add(vm, calendar, from, s.date) or_return
	end.time = i64(s.time - days * NS_PER_DAY)
	return end, true
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.round
@(private="file")
duration_round :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	duration := this_duration(vm, this) or_return
	parts := duration.parts
	options := arg(args, 0)
	options_check_short(vm, options) or_return
	d: Difference
	largest_choice, smallest_choice: Choice
	d.largest, largest_choice = option_unit(vm, options, "largestUnit") or_return
	r := option_relative(vm, options) or_return
	d.increment = option_increment(vm, options) or_return
	d.mode = option_rounding(vm, options, .Half_Expand) or_return
	d.smallest, smallest_choice = option_unit(vm, options, "smallestUnit") or_return
	unit_check(vm, d.smallest, smallest_choice, DATE_UNITS + TIME_UNITS) or_return
	existing := parts_largest(parts)
	if largest_choice != .Given {
		d.largest = min(existing, d.smallest)
	}
	if smallest_choice == .Missing && largest_choice == .Missing {
		return UNDEFINED, throw_range(vm, "Neither smallestUnit nor largestUnit is there")
	}
	if d.largest > d.smallest {
		return UNDEFINED, throw_range(vm, "smallestUnit is larger than largestUnit")
	}
	if most := UNIT_MOST[d.smallest]; most != 0 {
		increment_check(vm, d.increment, most) or_return
	}
	if d.increment > 1 && d.largest != d.smallest && d.smallest in DATE_UNITS {
		return UNDEFINED, throw_range(vm, "roundingIncrement needs the same smallestUnit and largestUnit here")
	}
	s: Span
	switch {
	case r.zone != .None:
		end := zoned_add(vm, r.ns, r.calendar, r.zone, parts_span(parts)) or_return
		s = zoned_difference(vm, r.ns, end, r.calendar, r.zone, d) or_return
		d.largest = max(d.largest, .Hour)
	case r.is_there:
		end := date_time_after(vm, r.calendar, r.date, parts) or_return
		s = date_time_difference(vm, r.calendar, {date = r.date}, end, d) or_return
	case existing in CALENDAR_UNITS || d.largest in CALENDAR_UNITS:
		return UNDEFINED, throw_range(vm, "Years, months and weeks need relativeTo")
	case:
		s.time = span_round(vm, parts_span_24(parts).time, i128(UNIT_NS[d.smallest]) * i128(d.increment), d.mode) or_return
	}
	return duration_new(vm, span_parts(s, d.largest))
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.total
@(private="file")
duration_total :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	duration := this_duration(vm, this) or_return
	parts := duration.parts
	options := arg(args, 0)
	options_check_short(vm, options) or_return
	r := option_relative(vm, options) or_return
	unit, choice := option_unit(vm, options, "unit", true) or_return
	unit_check(vm, unit, choice, DATE_UNITS + TIME_UNITS) or_return
	total: f64
	switch {
	case r.zone != .None:
		end := zoned_add(vm, r.ns, r.calendar, r.zone, parts_span(parts)) or_return
		total = zoned_total(vm, r.ns, end, r.calendar, r.zone, unit) or_return
	case r.is_there:
		end := date_time_after(vm, r.calendar, r.date, parts) or_return
		total = date_time_total(vm, r.calendar, {date = r.date}, end, unit) or_return
	case min(parts_largest(parts), unit) in CALENDAR_UNITS:
		return UNDEFINED, throw_range(vm, "Years, months and weeks need relativeTo")
	case:
		total = ratio(parts_span_24(parts).time, i128(UNIT_NS[unit]))
	}
	return number_value(total), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.tostring
@(private="file")
duration_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	duration := this_duration(vm, this) or_return
	parts := duration.parts
	options := arg(args, 0)
	options_check(vm, options) or_return
	digits := option_digits(vm, options) or_return
	mode := option_rounding(vm, options, .Trunc) or_return
	unit, choice := option_unit(vm, options, "smallestUnit") or_return
	unit_check(vm, unit, choice, TIME_UNITS - {.Hour, .Minute}) or_return
	shown, step := digits_of_second(unit, choice, digits)
	if step > 1 {
		s := parts_span(parts)
		s.time = span_round(vm, s.time, i128(step), mode) or_return
		parts = span_parts(s, min(parts_largest(parts), .Second))
		parts_check(vm, parts) or_return
	}
	return duration_text(vm, parts, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.duration.prototype.tojson
@(private="file")
duration_to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return duration_text(vm, d.parts, DIGITS_AUTO)
}

// https://tc39.es/proposal-temporal/#sup-temporal.duration.prototype.tolocalestring
@(private="file")
duration_to_locale_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_duration(vm, this) or_return
	return duration_locale_text(vm, d.parts, arg(args, 0), arg(args, 1))
}
