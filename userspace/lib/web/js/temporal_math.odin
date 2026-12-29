#+vet !unused-procedures
package js

import "base:intrinsics"
import "base:runtime"
import "lib:math"
import "lib:time"

// The arithmetic of Temporal, on plain numbers. Nothing here runs a script.

// https://tc39.es/proposal-temporal/#sec-temporal-instant-range
@(private) INSTANT_MOST :: i128(NS_PER_DAY) * 100_000_000

// https://tc39.es/proposal-temporal/#sec-temporal-internal-duration-records
@(private) SPAN_MOST :: i128(1 << 53) * 1_000_000_000 - 1

// -- Division --

// No i128 or u128 is divided with an operator in Temporal. LLVM makes a call of that and takes the result from XMM0, as on
// Windows, but for the target of our programs the procedures of Odin's runtime leave it in RAX and RDX. Called by name they
// are right, as Odin makes both sides then.

// How many of y are in it, toward 0, and what is left with the sign of ns
@(private)
ns_split :: proc "contextless" (ns, by: i128) -> (count, rest: i128) {
	count = runtime.divti3(ns, by)
	return count, ns - count * by
}

// Down, for y above 0
@(private)
ns_floor :: proc "contextless" (ns, by: i128) -> i128 {
	count, rest := ns_split(ns, by)
	return count - 1 if rest < 0 else count
}

// -- Rounding --

@(private)
Round_Mode :: enum u8 {
	Ceil,
	Floor,
	Expand,
	Trunc,
	Half_Ceil,
	Half_Floor,
	Half_Expand,
	Half_Trunc,
	Half_Even,
}

// https://tc39.es/proposal-temporal/#sec-temporal-negateroundingmode
@(private)
rounding_negate :: proc "contextless" (mode: Round_Mode) -> Round_Mode {
	#partial switch mode {
	case .Ceil:       return .Floor
	case .Floor:      return .Ceil
	case .Half_Ceil:  return .Half_Floor
	case .Half_Floor: return .Half_Ceil
	}
	return mode
}

// Whether something between two multiples goes to the one further from 0. `near` and `far` say how far it is from each, and
// `is_odd` is about the nearer one to 0.
// https://tc39.es/proposal-temporal/#sec-getunsignedroundingmode
// https://tc39.es/proposal-temporal/#sec-applyunsignedroundingmode
@(private="file")
rounds_out :: proc "contextless" (mode: Round_Mode, is_negative: bool, near, far: i128, is_odd: bool) -> bool {
	if near == 0 {
		return false
	}
	#partial switch mode {
	case .Ceil:   return !is_negative
	case .Floor:  return is_negative
	case .Expand: return true
	case .Trunc:  return false
	}
	if near != far {
		return near > far
	}
	#partial switch mode {
	case .Half_Ceil:   return !is_negative
	case .Half_Floor:  return is_negative
	case .Half_Expand: return true
	case .Half_Even:   return is_odd
	}
	return false
}

// To a multiple of `step`. With `as_positive`, a time before 1970 is rounded to the same side as one after it.
// https://tc39.es/proposal-temporal/#sec-temporal-roundnumbertoincrement
// https://tc39.es/proposal-temporal/#sec-temporal-roundnumbertoincrementasifpositive
@(private)
ns_round :: proc "contextless" (ns, step: i128, mode: Round_Mode, as_positive := false) -> i128 {
	is_negative := ns < 0 && !as_positive
	size := -ns if is_negative else ns
	count := ns_floor(size, step)
	near := size - count * step
	if rounds_out(mode, is_negative, near, step - near, count & 1 != 0) {
		count += 1
	}
	return -count * step if is_negative else count * step
}

// A time of day. What is rounded is only the part below the next larger unit, which matters to Half_Even. Up to a whole day.
// https://tc39.es/proposal-temporal/#sec-temporal-roundtime
@(private)
time_round :: proc "contextless" (time: i64, unit: Unit, increment: int, mode: Round_Mode) -> i64 {
	part := time % UNIT_NS[Unit(int(unit) - 1)] if unit > .Hour else time
	return time - part + i64(ns_round(i128(part), i128(UNIT_NS[unit]) * i128(increment), mode))
}

// https://tc39.es/proposal-temporal/#sec-temporal-roundtimedurationtoincrement
@(private)
span_round :: proc "contextless" (vm: ^VM, ns, step: i128, mode: Round_Mode) -> (rounded: i128, ok: bool) {
	rounded = ns_round(ns, step, mode)
	return rounded, span_check(vm, rounded)
}

// A quotient, rounded only once. `below` is not 0, and less than 2^100 in size.
@(private)
ratio :: proc "contextless" (above, below: i128) -> f64 {
	if above == 0 {
		return 0
	}
	a, b := u128(abs(above)), u128(abs(below))
	shift := intrinsics.count_leading_zeros(a)
	a <<= shift
	rest: u128
	quotient := runtime.udivmod128(a, b, &rest) // of 28 bits at least, and then the ones below it follow
	extra: int
	for quotient >> 64 == 0 {
		// There is room for another 27 bits, as the rest is less than b.
		step := uint(min(intrinsics.count_leading_zeros(b), 27))
		rest <<= step
		quotient = quotient << step | runtime.udivmod128(rest, b, &rest)
		extra += int(step)
	}
	if rest != 0 {
		quotient |= 1 // far below the last bit of an f64, but enough to break a tie
	}
	result := math.ldexp(f64(quotient), -int(shift) - extra)
	return -result if (above < 0) != (below < 0) else result
}

// -- Dates --

// One that exists. Years go further than those of any date that a script gets.
@(private)
Iso_Date :: struct {
	year, month, day: int, // the last two from 1
}

@(private)
Iso_Date_Time :: struct {
	date: Iso_Date,
	time: i64, // nanoseconds since midnight
}

// With the calendar that an object shows it in
@(private)
Dated :: struct {
	using t:  Iso_Date_Time,
	calendar: Calendar,
}

@(private)
is_leap_year :: proc "contextless" (year: int) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

// https://tc39.es/proposal-temporal/#sec-temporal-isodaysinmonth
@(private)
month_days :: proc "contextless" (year, month: int) -> int {
	switch month {
	case 2:           return 29 if is_leap_year(year) else 28
	case 4, 6, 9, 11: return 30
	}
	return 31
}

@(private="file") ERA_DAYS  :: 146_097 // in 400 years, after which the calendar repeats
@(private="file") MARCH_ONE :: 719_468 // days from the 1st of March in year 0 to 1970

// Days since 1970. Years are counted from March here, so that the day that a leap year adds is the last one of its year.
// https://tc39.es/proposal-temporal/#sec-isodatetoepochdays
@(private)
date_days :: proc "contextless" (d: Iso_Date) -> int {
	year, month := d.year, d.month - 3
	if month < 0 {
		year, month = year - 1, month + 12
	}
	era := math.floor_div(year, 400)
	year -= era * 400
	return era * ERA_DAYS + year * 365 + year / 4 - year / 100 + (month * 153 + 2) / 5 + d.day - 1 - MARCH_ONE // five months in a row have 153 days
}

// The way back.
// https://tc39.es/proposal-temporal/#sec-date-equations
@(private)
days_date :: proc "contextless" (days: int) -> (d: Iso_Date) {
	day := days + MARCH_ONE
	era := math.floor_div(day, ERA_DAYS)
	day -= era * ERA_DAYS
	year := (day - day / 1460 + day / 36_524 - day / 146_096) / 365
	day -= year * 365 + year / 4 - year / 100
	month := (day * 5 + 2) / 153
	d.day = day - (month * 153 + 2) / 5 + 1
	d.month = month + 3 if month < 10 else month - 9
	d.year = era * 400 + year + (1 if month >= 10 else 0)
	return d
}

// https://tc39.es/proposal-temporal/#sec-getutcepochnanoseconds
@(private)
date_time_ns :: proc "contextless" (t: Iso_Date_Time) -> i128 {
	return i128(date_days(t.date)) * NS_PER_DAY + i128(t.time)
}

// https://tc39.es/proposal-temporal/#sec-temporal-getisopartsfromepoch
@(private)
ns_date_time :: proc "contextless" (ns: i128) -> Iso_Date_Time {
	days := ns_floor(ns, i128(NS_PER_DAY))
	return {days_date(int(days)), i64(ns - days * NS_PER_DAY)}
}

// 1 if the first is later, -1 if it is earlier, 0 if they are the same.
// https://tc39.es/proposal-temporal/#sec-temporal-compareisodate
@(private)
date_order :: proc "contextless" (a, b: Iso_Date) -> int {
	first, second := [3]int{a.year, a.month, a.day}, [3]int{b.year, b.month, b.day}
	for x, i in first {
		if x != second[i] {
			return 1 if x > second[i] else -1
		}
	}
	return 0
}

@(private)
sign_of :: proc "contextless" (x: $T) -> int {
	return 1 if x > 0 else -1 if x < 0 else 0
}

// https://tc39.es/proposal-temporal/#sec-temporal-isvalidepochnanoseconds
@(private)
instant_check :: proc "contextless" (vm: ^VM, ns: i128) -> bool {
	return abs(ns) <= INSTANT_MOST || throw_range(vm, "The time is out of range")
}

// https://tc39.es/proposal-temporal/#sec-temporal-isodatetimewithinlimits
@(private)
date_time_check :: proc "contextless" (vm: ^VM, t: Iso_Date_Time) -> bool {
	return abs(date_time_ns(t)) < INSTANT_MOST + NS_PER_DAY || throw_range(vm, "The date is out of range")
}

// https://tc39.es/proposal-temporal/#sec-temporal-isodatewithinlimits
@(private)
date_check :: proc "contextless" (vm: ^VM, d: Iso_Date) -> bool {
	return date_time_check(vm, {d, NS_PER_DAY / 2})
}

// https://tc39.es/proposal-temporal/#sec-temporal-regulateisodate
@(private)
date_regulate :: proc "contextless" (vm: ^VM, year, month, day: int, rejects := false) -> (d: Iso_Date, ok: bool) {
	d.year, d.month = year, clamp(month, 1, 12)
	d.day = clamp(day, 1, month_days(year, d.month))
	return d, !rejects || d.month == month && d.day == day || throw_range(vm, "There is no such date")
}

// https://tc39.es/proposal-temporal/#sec-temporal-balanceisoyearmonth
@(private)
month_balance :: proc "contextless" (year, month: int) -> (y, m: int) {
	over := math.floor_div(month - 1, 12)
	return year + over, month - over * 12
}

// -- Spans --

// The part of a duration whose length depends on where it begins.
// https://tc39.es/proposal-temporal/#sec-temporal-date-duration-records
@(private)
Date_Span :: struct {
	years, months, weeks, days: int,
}

// https://tc39.es/proposal-temporal/#sec-temporal-internal-duration-records
@(private)
Span :: struct {
	date: Date_Span,
	time: i128,
}

@(private)
date_span_sign :: proc "contextless" (s: Date_Span) -> int {
	for x in ([4]int{s.years, s.months, s.weeks, s.days}) {
		if x != 0 {
			return sign_of(x)
		}
	}
	return 0
}

// With another count of a unit, and nothing of those below it
@(private="file")
date_span_with :: proc "contextless" (s: Date_Span, unit: Unit, count: int) -> Date_Span {
	#partial switch unit {
	case .Year:  return {years = count}
	case .Month: return {years = s.years, months = count}
	case .Week:  return {years = s.years, months = s.months, weeks = count}
	}
	return {s.years, s.months, s.weeks, count}
}

// https://tc39.es/proposal-temporal/#sec-temporal-internaldurationsign
@(private)
span_sign :: proc "contextless" (s: Span) -> int {
	sign := date_span_sign(s.date)
	return sign if sign != 0 else sign_of(s.time)
}

// https://tc39.es/proposal-temporal/#sec-temporal-addtimeduration
@(private)
span_check :: proc "contextless" (vm: ^VM, ns: i128) -> bool {
	return abs(ns) <= SPAN_MOST || throw_range(vm, "The duration is out of range")
}

// https://tc39.es/proposal-temporal/#sec-temporal-createdatedurationrecord
@(private)
date_span_check :: proc "contextless" (vm: ^VM, s: Date_Span) -> bool {
	return max(abs(s.years), abs(s.months), abs(s.weeks)) < 1 << 32 && span_check(vm, i128(s.days) * NS_PER_DAY) ||
		vm.error == .None && throw_range(vm, "The duration is out of range")
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendardateadd
@(private)
date_add :: proc "contextless" (vm: ^VM, calendar: Calendar, d: Iso_Date, s: Date_Span, rejects := false) -> (sum: Iso_Date, ok: bool) {
	if calendar != .Iso8601 {
		days := calendar_add(vm, calendar, d, s, rejects) or_return
		sum = days_date(days)
		return sum, date_check(vm, sum)
	}
	year, month := month_balance(d.year + s.years, d.month + s.months)
	sum = date_regulate(vm, year, month, d.day, rejects) or_return
	sum = days_date(date_days(sum) + s.days + s.weeks * 7)
	return sum, date_check(vm, sum)
}

// The specification counts up until it is past the second date. Here the count is known but for one, as a day of a month that
// is later in it than that of the second date takes one away.
// https://tc39.es/proposal-temporal/#sec-temporal-calendardateuntil
@(private)
date_until :: proc "contextless" (calendar: Calendar, one, two: Iso_Date, largest: Unit) -> (s: Date_Span) {
	sign := date_order(two, one)
	if sign == 0 {
		return
	}
	if calendar != .Iso8601 && largest <= .Month { // Days and weeks are the same in all of them.
		return calendar_until(calendar, one, two, largest)
	}
	from := one
	if largest == .Year {
		s.years = two.year - one.year
		if date_order({two.year, one.month, one.day}, two) == sign {
			s.years -= sign
		}
	}
	if largest <= .Month {
		s.months = (two.year - one.year - s.years) * 12 + two.month - one.month
		if date_order({two.year, two.month, one.day}, two) == sign {
			s.months -= sign
		}
		from.year, from.month = month_balance(one.year + s.years, one.month + s.months)
		from.day = min(one.day, month_days(from.year, from.month))
	}
	s.days = date_days(two) - date_days(from)
	if largest == .Week {
		s.weeks = s.days / 7
		s.days %= 7
	}
	return s
}

// https://tc39.es/proposal-temporal/#sec-temporal-datedurationdays
@(private)
date_span_days :: proc "contextless" (vm: ^VM, calendar: Calendar, s: Date_Span, from: Iso_Date) -> (days: int, ok: bool) {
	longer := s
	longer.days = 0
	if longer == {} {
		return s.days, true
	}
	later := date_add(vm, calendar, from, longer) or_return
	return s.days + date_days(later) - date_days(from), true
}

// -- Time zones --

// One of these, or an offset, or a name
@(private)
Zone :: enum i16 {
	None  = 0, // the zero value, which is not a time zone
	Utc   = 1,
	Zero  = 5000, // +00:00. Others are this and their offset in minutes.
	Named = 10000, // and from here on those of lib:time
}

// Nanoseconds that the clocks there are ahead of UTC at a time
@(private)
zone_offset :: proc "contextless" (zone: Zone, ns: i128) -> i64 {
	switch {
	case zone >= .Named: return time.zone_offset(int(zone - .Named), i64(ns_floor(ns, i128(UNIT_NS[.Second])))) * UNIT_NS[.Second]
	case zone <= .Utc:   return 0
	}
	return i64(zone - .Zero) * UNIT_NS[.Minute]
}

@(private)
zone_from_minutes :: proc "contextless" (minutes: int) -> Zone {
	return .Zero + Zone(minutes)
}

// Whether a script has to take two zones for the same one. UTC has several names, but +00:00 is none of them.
// https://tc39.es/proposal-temporal/#sec-temporal-timezoneequals
@(private)
zone_same :: proc "contextless" (one, two: Zone) -> bool {
	primary :: proc "contextless" (zone: Zone) -> Zone {
		if zone < .Named {
			return zone
		}
		index := time.zone_primary(int(zone - .Named))
		return .Utc if time.zone_name(index) == "UTC" else .Named + Zone(index)
	}
	return primary(one) == primary(two)
}

/*
The zone of the system. A host that knows its name has given it with `zone_set`. One that only says how far local time is
ahead of UTC knows neither where the user is nor when the clocks there change. Then this is the offset itself, which the
proposal allows, and not the name of some place that has it now: a script would take that for its rules, and get other times
than from Date. Without an offset, UTC is the honest name. One of 24 hours or more is none that a script could give back.
https://tc39.es/proposal-temporal/#sec-systemtimezoneidentifier
*/
@(private)
zone_system :: proc "contextless" (vm: ^VM) -> Zone {
	if vm.zone != .None {
		return vm.zone
	}
	return .Utc if vm.utc_offset == 0 || abs(vm.utc_offset) >= 24 * 60 else zone_from_minutes(vm.utc_offset)
}

// For the host: the zone of the user, by its name in the tz database, for Date as well as for Temporal. It counts instead of
// `utc_offset`, also for scripts that run already. An empty name takes it back. False if there is none of that name.
zone_set :: proc "contextless" (vm: ^VM, name: string) -> bool {
	if name == "" {
		vm.zone = .None
		return true
	}
	index := time.zone_find(name) or_return
	vm.zone = .Utc if time.zone_name(index) == "UTC" else .Named + Zone(index)
	return true
}

// https://tc39.es/proposal-temporal/#sec-temporal-getisodatetimefor
@(private)
zone_date_time :: proc "contextless" (zone: Zone, ns: i128) -> Iso_Date_Time {
	return ns_date_time(ns + i128(zone_offset(zone, ns)))
}

// When the clocks of a zone show a time, in seconds. In one whose offset never changes that is once.
// https://tc39.es/proposal-temporal/#sec-temporal-getpossibleepochnanoseconds
@(private)
zone_when :: proc "contextless" (zone: Zone, local: i64) -> time.Zone_Times {
	if zone >= .Named {
		return time.zone_when(int(zone - .Named), local)
	}
	at := local - zone_offset(zone, 0) / UNIT_NS[.Second]
	return {count = 1, first = at, last = at}
}

// Which time is meant if the clocks show it twice or not at all
@(private)
Which_Time :: enum u8 {
	Compatible, // the first of two, and by the offset before the change if it is left out
	Earlier,
	Later,
	Reject,
}

// Without a zone it is as in UTC, and not checked.
// https://tc39.es/proposal-temporal/#sec-temporal-getepochnanosecondsfor
@(private)
zone_ns :: proc "contextless" (vm: ^VM, zone: Zone, t: Iso_Date_Time, which := Which_Time.Compatible) -> (ns: i128, ok: bool) {
	local := date_time_ns(t)
	if zone == .None {
		return local, true
	}
	second := ns_floor(local, i128(UNIT_NS[.Second]))
	w := zone_when(zone, i64(second))
	if w.count != 1 && which == .Reject {
		return 0, throw_range(vm, "The clocks of the time zone show that time twice or not at all")
	}
	is_last := which == .Later || which == .Compatible && w.count == 0
	ns = local + (i128(w.last if is_last else w.first) - second) * i128(UNIT_NS[.Second])
	return ns, instant_check(vm, ns)
}

// The first moment of a day, which is not midnight if the clocks go forward then.
// https://tc39.es/proposal-temporal/#sec-temporal-getstartofday
@(private)
zone_day :: proc "contextless" (vm: ^VM, zone: Zone, date: Iso_Date) -> (ns: i128, ok: bool) {
	w := zone_when(zone, i64(date_days(date)) * 24 * 60 * 60)
	ns = i128(w.first if w.count > 0 else w.change) * i128(UNIT_NS[.Second])
	return ns, instant_check(vm, ns)
}

// What an offset that is given with a time zone is for
@(private)
Offset_Use :: enum u8 {
	Ignore,
	Use,
	Prefer, // if it is one that the zone has then
	Check, // it has to be one, which is called reject
	Check_Minutes, // the same, but one that is rounded to minutes fits too
}

// https://tc39.es/proposal-temporal/#sec-temporal-interpretisodatetimeoffset
@(private)
zoned_ns :: proc "contextless" (vm: ^VM, t: Iso_Date_Time, has_time: bool, how: Offset_Use, offset: i64, zone: Zone, which := Which_Time.Compatible) -> (ns: i128, ok: bool) {
	if !has_time {
		return zone_day(vm, zone, t.date)
	}
	local := date_time_ns(t)
	switch how {
	case .Ignore: return zone_ns(vm, zone, t, which)
	case .Use:
		ns = local - i128(offset)
		return ns, instant_check(vm, ns)
	case .Prefer, .Check, .Check_Minutes:
	}
	instant_check(vm, i128(date_days(t.date)) * NS_PER_DAY) or_return
	second := i64(ns_floor(local, i128(UNIT_NS[.Second])))
	w := zone_when(zone, second)
	for at, i in ([2]i64{w.first, w.last}) {
		if i >= w.count {
			break
		}
		theirs := (second - at) * UNIT_NS[.Second]
		if how == .Check_Minutes && theirs != offset {
			theirs = i64(ns_round(i128(theirs), i128(UNIT_NS[.Minute]), .Half_Expand))
		}
		if theirs == offset {
			ns = local - i128(second - at) * i128(UNIT_NS[.Second])
			return ns, instant_check(vm, ns)
		}
	}
	if how != .Prefer {
		return 0, throw_range(vm, "The offset does not fit the time zone")
	}
	return zone_ns(vm, zone, t, which)
}

// -- Differences --

// https://tc39.es/proposal-temporal/#sec-temporal-differenceisodatetime
@(private="file")
date_time_until :: proc "contextless" (calendar: Calendar, one, two: Iso_Date_Time, largest: Unit) -> (s: Span) {
	s.time = i128(two.time - one.time)
	sign := sign_of(s.time)
	until := two.date
	if sign == date_order(one.date, two.date) {
		until = days_date(date_days(until) + sign)
		s.time -= i128(sign) * NS_PER_DAY
	}
	s.date = date_until(calendar, one.date, until, min(largest, .Day))
	if largest > .Day {
		s.time += i128(s.date.days) * NS_PER_DAY
		s.date.days = 0
	}
	return s
}

// https://tc39.es/proposal-temporal/#sec-temporal-differenceplaindatetimewithrounding
@(private)
date_time_difference :: proc "contextless" (vm: ^VM, calendar: Calendar, one, two: Iso_Date_Time, d: Difference) -> (s: Span, ok: bool) {
	if one == two {
		return s, true
	}
	date_time_check(vm, one) or_return
	date_time_check(vm, two) or_return
	s = date_time_until(calendar, one, two, d.largest)
	if d.smallest == .Nanosecond && d.increment == 1 {
		return s, true
	}
	return span_round_from(vm, s, date_time_ns(one), date_time_ns(two), one, calendar, .None, d)
}

// Between two dates, or two months by their first days. Midnight of the first date that there is is out of range, so this
// does not ask for that.
// https://tc39.es/proposal-temporal/#sec-temporal-differencetemporalplaindate
@(private)
date_difference :: proc "contextless" (vm: ^VM, calendar: Calendar, one, two: Iso_Date, d: Difference, exact: Unit) -> (s: Span, ok: bool) {
	if one == two {
		return s, true
	}
	s.date = date_until(calendar, one, two, d.largest)
	if d.smallest == exact && d.increment == 1 {
		return s, true
	}
	return span_round_from(vm, s, date_time_ns({date = one}), date_time_ns({date = two}), {date = one}, calendar, .None, d)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differenceplaindatetimewithtotal
@(private)
date_time_total :: proc "contextless" (vm: ^VM, calendar: Calendar, one, two: Iso_Date_Time, unit: Unit) -> (total: f64, ok: bool) {
	if one == two {
		return 0, true
	}
	date_time_check(vm, one) or_return
	date_time_check(vm, two) or_return
	return span_total_from(vm, date_time_until(calendar, one, two, unit), date_time_ns(one), date_time_ns(two), one, calendar, .None, unit)
}

// https://tc39.es/proposal-temporal/#sec-temporal-addzoneddatetime
@(private)
zoned_add :: proc "contextless" (vm: ^VM, ns: i128, calendar: Calendar, zone: Zone, s: Span, rejects := false) -> (sum: i128, ok: bool) {
	sum = ns
	if date_span_sign(s.date) != 0 {
		t := zone_date_time(zone, ns)
		t.date = date_add(vm, calendar, t.date, s.date, rejects) or_return
		date_time_check(vm, t) or_return
		sum = zone_ns(vm, zone, t) or_return
	}
	sum += s.time
	return sum, instant_check(vm, sum)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencezoneddatetime
@(private="file")
zoned_until :: proc "contextless" (vm: ^VM, one, two: i128, calendar: Calendar, zone: Zone, largest: Unit) -> (s: Span, ok: bool) {
	first, last := zone_date_time(zone, one), zone_date_time(zone, two)
	if date_order(first.date, last.date) == 0 {
		return {time = two - one}, true
	}
	sign := 1 if two > one else -1
	until := last.date
	if sign_of(last.time - first.time) == -sign {
		until = days_date(date_days(until) - sign)
	}
	between := zone_ns(vm, zone, {until, first.time}) or_return
	if sign_of(two - between) == -sign { // as the clocks were changed on that day
		until = days_date(date_days(until) - sign)
		between = zone_ns(vm, zone, {until, first.time}) or_return
	}
	return {date_until(calendar, first.date, until, min(largest, .Day)), two - between}, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencezoneddatetimewithrounding
@(private)
zoned_difference :: proc "contextless" (vm: ^VM, one, two: i128, calendar: Calendar, zone: Zone, d: Difference) -> (s: Span, ok: bool) {
	if d.largest > .Day {
		return instant_difference(one, two, d), true
	}
	s = zoned_until(vm, one, two, calendar, zone, d.largest) or_return
	if d.smallest == .Nanosecond && d.increment == 1 {
		return s, true
	}
	return span_round_from(vm, s, one, two, zone_date_time(zone, one), calendar, zone, d)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differencezoneddatetimewithtotal
@(private)
zoned_total :: proc "contextless" (vm: ^VM, one, two: i128, calendar: Calendar, zone: Zone, unit: Unit) -> (total: f64, ok: bool) {
	if unit > .Day {
		return ratio(two - one, i128(UNIT_NS[unit])), true
	}
	s := zoned_until(vm, one, two, calendar, zone, unit) or_return
	return span_total_from(vm, s, one, two, zone_date_time(zone, one), calendar, zone, unit)
}

// https://tc39.es/proposal-temporal/#sec-temporal-differenceinstant
@(private)
instant_difference :: proc "contextless" (one, two: i128, d: Difference) -> Span {
	return {time = ns_round(two - one, i128(UNIT_NS[d.smallest]) * i128(d.increment), d.mode)}
}

// -- Rounding a span that begins at a known time --

@(private="file")
Nudged :: struct {
	span:     Span,
	ns:       i128, // where it ends now
	expanded: bool, // so that a larger unit may be full
}

// https://tc39.es/proposal-temporal/#sec-temporal-duration-nudge-result-records
@(private="file")
Window :: struct {
	count:       int, // of units, at the end that is nearer to the start
	from, to:    i128,
	first, last: Date_Span,
}

// The two multiples of a unit that the end of the span may be between. The proposal takes the origin for the first one if that
// is 0 units, even if whole months lie before it. test262 does not (exact-multiple-of-larger-unit.js), and neither does this.
// https://tc39.es/proposal-temporal/#sec-temporal-computenudgewindow
@(private="file")
window_make :: proc "contextless" (vm: ^VM, sign: int, s: Span, origin: i128, start: Iso_Date_Time, calendar: Calendar, zone: Zone, increment: int, unit: Unit, shifts: bool) -> (w: Window, ok: bool) {
	#partial switch unit {
	case .Year:  w.count = s.date.years
	case .Month: w.count = s.date.months
	case .Week:
		from := date_add(vm, calendar, start.date, {years = s.date.years, months = s.date.months}) or_return
		w.count = s.date.weeks + date_until(calendar, from, days_date(date_days(from) + s.date.days), .Week).weeks
	case: w.count = s.date.days
	}
	w.count = w.count / increment * increment
	if shifts && unit <= .Month {
		w.count += increment * sign
	}
	w.first, w.last = date_span_with(s.date, unit, w.count), date_span_with(s.date, unit, w.count + increment * sign)
	w.from = origin
	for span, i in ([2]Date_Span{w.first, w.last}) {
		date_span_check(vm, span) or_return
		if span == {} {
			continue
		}
		date := date_add(vm, calendar, start.date, span) or_return
		ns := zone_ns(vm, zone, {date, start.time}) or_return
		if i == 0 {
			w.from = ns
		} else {
			w.to = ns
		}
	}
	return w, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-nudgetocalendarunit
@(private="file")
nudge_calendar :: proc "contextless" (vm: ^VM, sign: int, s: Span, origin, end: i128, start: Iso_Date_Time, calendar: Calendar, zone: Zone, d: Difference) -> (n: Nudged, total: f64, ok: bool) {
	w := window_make(vm, sign, s, origin, start, calendar, zone, d.increment, d.smallest, false) or_return
	if end < min(w.from, w.to) || end > max(w.from, w.to) {
		w = window_make(vm, sign, s, origin, start, calendar, zone, d.increment, d.smallest, true) or_return
		n.expanded = true
	}
	length := w.to - w.from
	if length == 0 {
		return n, 0, throw_range(vm, "The duration is out of range")
	}
	total = ratio(i128(w.count) * length + (end - w.from) * i128(d.increment * sign), length)
	n.span.date, n.ns = w.first, w.from
	if end == w.to || rounds_out(d.mode, sign < 0, abs(end - w.from), abs(w.to - end), abs(w.count) / d.increment % 2 == 1) {
		n = {{date = w.last}, w.to, true}
	}
	return n, total, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-nudgetozonedtime
@(private="file")
nudge_zoned :: proc "contextless" (vm: ^VM, sign: int, s: Span, start: Iso_Date_Time, calendar: Calendar, zone: Zone, d: Difference) -> (n: Nudged, ok: bool) {
	date := date_add(vm, calendar, start.date, s.date) or_return
	from := zone_ns(vm, zone, {date, start.time}) or_return
	to := zone_ns(vm, zone, {days_date(date_days(date) + sign), start.time}) or_return
	step := i128(UNIT_NS[d.smallest]) * i128(d.increment)
	n.span = s
	n.span.time = span_round(vm, s.time, step, d.mode) or_return
	beyond := n.span.time - (to - from)
	if sign_of(beyond) != -sign {
		n.expanded = true
		n.span.date.days += sign
		n.span.time = span_round(vm, beyond, step, d.mode) or_return
		from = to
	}
	n.ns = from + n.span.time
	return n, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-nudgetodayortime
@(private="file")
nudge_time :: proc "contextless" (vm: ^VM, s: Span, end: i128, d: Difference) -> (n: Nudged, ok: bool) {
	time := s.time + i128(s.date.days) * NS_PER_DAY
	rounded := span_round(vm, time, i128(UNIT_NS[d.smallest]) * i128(d.increment), d.mode) or_return
	days, _ := ns_split(rounded, NS_PER_DAY)
	before, _ := ns_split(time, NS_PER_DAY)
	n.expanded = sign_of(days - before) == sign_of(time)
	n.ns = end + rounded - time
	n.span = {s.date, rounded}
	n.span.date.days = 0
	if d.largest <= .Day {
		n.span.date.days = int(days)
		n.span.time -= days * NS_PER_DAY
	}
	return n, true
}

// Makes larger units of smaller ones that are full now.
// https://tc39.es/proposal-temporal/#sec-temporal-bubblerelativeduration
@(private="file")
span_bubble :: proc "contextless" (vm: ^VM, sign: int, n: Nudged, start: Iso_Date_Time, calendar: Calendar, zone: Zone, largest, smallest: Unit) -> (s: Span, ok: bool) {
	s = n.span
	for unit := int(smallest) - 1; unit >= int(largest); unit -= 1 {
		if Unit(unit) == .Week && largest != .Week {
			continue
		}
		count := s.date.years if Unit(unit) == .Year else s.date.months if Unit(unit) == .Month else s.date.weeks
		fuller := date_span_with(s.date, Unit(unit), count + sign)
		date_span_check(vm, fuller) or_return
		date := date_add(vm, calendar, start.date, fuller) or_return
		ns := zone_ns(vm, zone, {date, start.time}) or_return
		if sign_of(n.ns - ns) == -sign {
			break
		}
		s = {date = fuller}
	}
	return s, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-roundrelativeduration
@(private="file")
span_round_from :: proc "contextless" (vm: ^VM, s: Span, origin, end: i128, start: Iso_Date_Time, calendar: Calendar, zone: Zone, d: Difference) -> (rounded: Span, ok: bool) {
	sign := -1 if span_sign(s) < 0 else 1
	n: Nudged
	switch {
	case d.smallest < .Day || d.smallest == .Day && zone != .None:
		n, _ = nudge_calendar(vm, sign, s, origin, end, start, calendar, zone, d) or_return
	case zone != .None: n = nudge_zoned(vm, sign, s, start, calendar, zone, d) or_return
	case:               n = nudge_time(vm, s, end, d) or_return
	}
	if n.expanded && d.smallest != .Week {
		return span_bubble(vm, sign, n, start, calendar, zone, d.largest, min(d.smallest, .Day))
	}
	return n.span, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-totalrelativeduration
@(private="file")
span_total_from :: proc "contextless" (vm: ^VM, s: Span, origin, end: i128, start: Iso_Date_Time, calendar: Calendar, zone: Zone, unit: Unit) -> (total: f64, ok: bool) {
	if unit < .Day || unit == .Day && zone != .None {
		sign := -1 if span_sign(s) < 0 else 1
		_, total = nudge_calendar(vm, sign, s, origin, end, start, calendar, zone, {unit, unit, .Trunc, 1}) or_return
		return total, true
	}
	return ratio(s.time + i128(s.date.days) * NS_PER_DAY, i128(UNIT_NS[unit])), true
}
