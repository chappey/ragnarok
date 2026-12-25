#+vet !unused-procedures
package js

// Temporal.PlainTime: https://tc39.es/proposal-temporal/#sec-temporal-plaintime-objects

@(private="file", rodata)
METHODS := [?]Method {
	{"add", add, 1},
	{"equals", equals, 1},
	{"round", round, 1},
	{"since", since, 1},
	{"subtract", subtract, 1},
	{"toJSON", to_json, 0},
	{"toLocaleString", to_locale_string, 0},
	{"toString", to_text, 0},
	{"until", until, 1},
	{"valueOf", temporal_value_of, 0},
	{"with", with, 1},
}

@(private="file", rodata)
STATICS := [?]Method{{"compare", compare, 2}, {"from", from, 1}}

@(private)
plain_time_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	return plain_class(vm, temporal, .Plain_Time, make_one, 0, METHODS[:], STATICS[:])
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime
@(private="file")
make_one :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Temporal.PlainTime requires 'new'")
	}
	numbers: [6]int
	numbers_read(vm, args, 0, numbers[:]) or_return
	time := numbers_time(vm, numbers[:]) or_return
	return plain_make(vm, .Plain_Time, {time = time}, new_target)
}

// Goes around at midnight.
// https://tc39.es/proposal-temporal/#sec-temporal-adddurationtotime
@(private="file")
move :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_minus: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Time) or_return
	parts := to_duration(vm, arg(args, 0)) or_return
	time := parts_time(parts_negate(parts) if is_minus else parts) + i128(t.time)
	return plain_make(vm, .Plain_Time, {time = i64(time - ns_floor(time, i128(NS_PER_DAY)) * NS_PER_DAY)})
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalplaintime
@(private="file")
apart :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_since: bool) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Time) or_return
	other := to_plain(vm, arg(args, 0), .Plain_Time) or_return
	d := difference_read(vm, arg(args, 1), is_since, TIME_UNITS, .Nanosecond, .Hour) or_return
	return plain_apart(vm, instant_difference(i128(t.time), i128(other.time), d), d.largest, is_since)
}

// https://tc39.es/proposal-temporal/#sec-temporal-timerecordtostring
@(private="file")
text_of :: proc "contextless" (vm: ^VM, time: i64, shown: int) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_time(&b, time % NS_PER_DAY, shown)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.from
@(private="file")
from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_from(vm, args, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.compare
@(private="file")
compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_order(vm, args, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.add
@(private="file")
add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.subtract
@(private="file")
subtract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return move(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.until
@(private="file")
until :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, false)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.since
@(private="file")
since :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return apart(vm, this, args, true)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.round
@(private="file")
round :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Time) or_return
	unit, increment, mode := round_read(vm, arg(args, 0), TIME_UNITS) or_return
	return plain_make(vm, .Plain_Time, {time = time_round(t.time, unit, increment, mode) % NS_PER_DAY})
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.equals
@(private="file")
equals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_equals(vm, this, args, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.with
@(private="file")
with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return plain_with(vm, this, args, .Plain_Time)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.tostring
@(private="file")
to_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Time) or_return
	options_check(vm, arg(args, 0)) or_return
	time, shown := shown_read(vm, arg(args, 0), t.time) or_return
	return text_of(vm, time, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal.plaintime.prototype.tojson
@(private="file")
to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := this_plain(vm, this, .Plain_Time) or_return
	return text_of(vm, t.time, DIGITS_AUTO)
}

// https://tc39.es/proposal-temporal/#sup-temporal.plaintime.prototype.tolocalestring
@(private="file")
to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_plain(vm, this, .Plain_Time) or_return
	return temporal_locale_text(vm, this, args)
}
