#+vet !unused-procedures
package js

// Temporal.Now: https://tc39.es/proposal-temporal/#sec-temporal-now-object

@(private="file", rodata)
METHODS := [?]Method {
	{"instant", instant, 0},
	{"plainDateISO", date, 0},
	{"plainDateTimeISO", date_time, 0},
	{"plainTimeISO", time, 0},
	{"timeZoneId", zone_id, 0},
	{"zonedDateTimeISO", zoned, 0},
}

@(private)
now_setup :: proc "contextless" (vm: ^VM, temporal: ^Object) -> bool {
	o := plain_new(vm)
	(o != nil) or_return
	tag_add(vm, o, "Temporal.Now") or_return
	methods_add(vm, o, METHODS[:]) or_return
	return value_add(vm, temporal, "Now", object_value(o), HIDDEN)
}

// The clock is that of Date, so a host that makes it less exact for a page does so for both, and nothing here says more: what
// is below a millisecond is 0.
// https://tc39.es/proposal-temporal/#sec-hostsystemutcepochnanoseconds
@(private="file")
ns_now :: proc "contextless" (vm: ^VM) -> i128 {
	return clamp(i128(clock_read(vm)) * 1_000_000, -INSTANT_MOST, INSTANT_MOST)
}

// The zone that was asked for, or that of the system
@(private="file")
zone_wanted :: proc "contextless" (vm: ^VM, v: Value) -> (zone: Zone, ok: bool) {
	if v == UNDEFINED {
		return zone_system(vm), true
	}
	return to_zone(vm, v)
}

// https://tc39.es/proposal-temporal/#sec-temporal-systemdatetime
@(private="file")
read :: proc "contextless" (vm: ^VM, args: []Value) -> (t: Iso_Date_Time, ok: bool) {
	zone := zone_wanted(vm, arg(args, 0)) or_return
	return zone_date_time(zone, ns_now(vm)), true
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.instant
@(private="file")
instant :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return instant_new(vm, ns_now(vm))
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.timezoneid
@(private="file")
zone_id :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return zone_text(vm, zone_system(vm))
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.zoneddatetimeiso
@(private="file")
zoned :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	zone := zone_wanted(vm, arg(args, 0)) or_return
	return zoned_new(vm, ns_now(vm), .Iso8601, zone)
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.plaindatetimeiso
@(private="file")
date_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := read(vm, args) or_return
	return plain_make(vm, .Plain_Date_Time, {t = t})
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.plaindateiso
@(private="file")
date :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := read(vm, args) or_return
	return plain_make(vm, .Plain_Date, {t = {date = t.date}})
}

// https://tc39.es/proposal-temporal/#sec-temporal.now.plaintimeiso
@(private="file")
time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	t := read(vm, args) or_return
	return plain_make(vm, .Plain_Time, {t = {time = t.time}})
}
