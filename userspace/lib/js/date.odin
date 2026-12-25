#+vet !unused-procedures
package js

import "lib:fmt"
import "lib:math"

/*
Date: https://262.ecma-international.org/11.0/#sec-date-objects

A date is a time value: milliseconds since 1970 in UTC, or NaN. What time it is and how far local time is from UTC, the
host says: in `VM.clock`, and by `zone_set` or in `VM.utc_offset`. With a zone, each date has the offset that was right then;
the other one is the same for all dates. The toLocale methods always write as in the United States, and ignore their arguments.
*/

@(private="file") MS_PER_DAY :: 86_400_000
@(private="file") TIME_MOST  :: 8.64e15 // https://262.ecma-international.org/11.0/#sec-timeclip

// The parts of a date, in the order in which the constructor and the setters take them
@(private="file")
Part :: enum u8 {
	Year,
	Month, // from 0
	Day,
	Hours,
	Minutes,
	Seconds,
	Ms,
	Weekday, // from 0, a Sunday
}

@(private="file")
Parts :: [Part]f64

@(private="file", rodata)
WEEKDAYS := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}

@(private="file", rodata)
MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

@(private="file", rodata)
DATE_METHODS := [?]Method {
	{"getTime", date_value_of, 0},
	{"getTimezoneOffset", date_get_timezone_offset, 0},
	{"getYear", date_get_year, 0},
	{"setTime", date_set_time, 1},
	{"setYear", date_set_year, 1},
	{"toISOString", date_to_iso_string, 0},
	{"toJSON", date_to_json, 1},
	{"toTemporalInstant", date_to_instant, 0}, // instant.odin

	{"valueOf", date_value_of, 0},
}

@(private="file", rodata)
DATE_STATICS := [?]Method{{"now", date_now, 0}, {"parse", date_parse, 1}, {"UTC", date_utc, 7}}

// A getter and a setter for local time, and as many for UTC. A setter takes several parts, from this one on.
@(private="file", rodata)
DATE_PARTS := [Part][4]Method {
	.Year    = {{"getFullYear", date_get, 0}, {"getUTCFullYear", date_get, 0}, {"setFullYear", date_set, 3}, {"setUTCFullYear", date_set, 3}},
	.Month   = {{"getMonth", date_get, 0}, {"getUTCMonth", date_get, 0}, {"setMonth", date_set, 2}, {"setUTCMonth", date_set, 2}},
	.Day     = {{"getDate", date_get, 0}, {"getUTCDate", date_get, 0}, {"setDate", date_set, 1}, {"setUTCDate", date_set, 1}},
	.Hours   = {{"getHours", date_get, 0}, {"getUTCHours", date_get, 0}, {"setHours", date_set, 4}, {"setUTCHours", date_set, 4}},
	.Minutes = {{"getMinutes", date_get, 0}, {"getUTCMinutes", date_get, 0}, {"setMinutes", date_set, 3}, {"setUTCMinutes", date_set, 3}},
	.Seconds = {{"getSeconds", date_get, 0}, {"getUTCSeconds", date_get, 0}, {"setSeconds", date_set, 2}, {"setUTCSeconds", date_set, 2}},
	.Ms      = {
		{"getMilliseconds", date_get, 0}, {"getUTCMilliseconds", date_get, 0}, {"setMilliseconds", date_set, 1}, {"setUTCMilliseconds", date_set, 1},
	},
	.Weekday = {{"getDay", date_get, 0}, {"getUTCDay", date_get, 0}, {}, {}},
}

@(private="file")
IS_UTC :: 1 << 4 // with the Part in the data of such a function
@(private)
date_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "Date", date_make, 7, .Date, DATE_METHODS[:], DATE_STATICS[:]) or_return
	p := vm.protos[.Date]
	for part in Part {
		for i in 0 ..< (2 if part == .Weekday else 4) {
			methods_add(vm, p, DATE_PARTS[part][i:i + 1], int(part) | (IS_UTC if i % 2 == 1 else 0)) or_return
		}
	}
	for form in Date_Form {
		methods_add(vm, p, ([^]Method)(&DATE_FORMS[form])[:1], int(form)) or_return
	}
	// https://262.ecma-international.org/11.0/#sec-date.prototype.togmtstring
	method_share(vm, p, "toUTCString", p, key_of(vm, "toGMTString") or_return) or_return
	f := native_new(vm, vm.names[.To_Primitive], date_to_primitive, 1)

	(f != nil) or_return
	return entry_add(vm, p, vm.names[.To_Primitive], object_value(f), {.Configurable}) != nil
}

// -- From time values to dates and back --

// https://262.ecma-international.org/11.0/#sec-day-number-and-time-within-day
@(private="file")
split :: proc "contextless" (t: f64) -> (day: int, ms: int) {
	day = math.floor_div(int(t), MS_PER_DAY)
	return day, int(t) - day * MS_PER_DAY
}

/*
https://262.ecma-international.org/11.0/#sec-year-number and the sections after it. Of a finite time value.

The calendar repeats every 400 years, which have 146097 days. Years are counted from March here, so that the day that
a leap year adds is the last one of its year.
*/
@(private="file")
parts_of :: proc "contextless" (t: f64) -> (p: Parts) {
	day, ms := split(t)
	p[.Weekday] = f64((day % 7 + 11) % 7) // 1970 began on a Thursday
	p[.Hours], p[.Minutes] = f64(ms / 3_600_000), f64(ms / 60_000 % 60)
	p[.Seconds], p[.Ms] = f64(ms / 1000 % 60), f64(ms % 1000)
	day += MARCH_0
	era := math.floor_div(day, 146097)
	day -= era * 146097
	year := (day - day / 1460 + day / 36524 - day / 146096) / 365
	day -= year * 365 + year / 4 - year / 100
	month := (day * 5 + 2) / 153 // from March: five months in a row have 153 days
	p[.Day] = f64(day - (month * 153 + 2) / 5 + 1)
	month += 2
	if month >= 12 {
		month -= 12
		year += 1
	}
	p[.Month], p[.Year] = f64(month), f64(year + era * 400)
	return p
}

@(private="file") MARCH_0 :: 719468 // days from the 1st of March in year 0 to 1970

// https://262.ecma-international.org/11.0/#sec-makeday, maketime and makedate
@(private="file")
time_of :: proc "contextless" (p: Parts) -> f64 {
	YEARS_MOST :: 1_000_000 // our choice. Much more than any date has, so that months or days can still lead back to one
	whole_month := math.trunc(p[.Month])
	months := math.floor(whole_month / 12)
	of_year := math.trunc(p[.Year]) + months
	if !(abs(of_year) <= YEARS_MOST) {
		return math.NAN
	}
	month := int(whole_month - months * 12) - 2 // from March
	year := int(of_year)
	if month < 0 {
		month += 12
		year -= 1
	}
	era := math.floor_div(year, 400)
	year -= era * 400
	day := era * 146097 + year * 365 + year / 4 - year / 100 + (month * 153 + 2) / 5 - MARCH_0
	hours, minutes := math.trunc(p[.Hours]), math.trunc(p[.Minutes])
	ms := hours * 3_600_000 + minutes * 60_000 + math.trunc(p[.Seconds]) * 1000 + math.trunc(p[.Ms])
	return (f64(day) + math.trunc(p[.Day]) - 1) * MS_PER_DAY + ms
}

// https://262.ecma-international.org/11.0/#sec-timeclip
@(private="file")
time_clip :: proc "contextless" (t: f64) -> f64 {
	return math.trunc(t) + 0 if abs(t) <= TIME_MOST else math.NAN
}

// What the clocks of the user show at a time, which is not NaN
// https://262.ecma-international.org/17.0/#sec-localtime
@(private="file")
local_time :: proc "contextless" (vm: ^VM, t: f64) -> f64 {
	if vm.zone == .None {
		return t + f64(vm.utc_offset) * 60_000
	}
	return t + f64(zone_offset(vm.zone, i128(t) * 1_000_000) / 1_000_000)
}

// When they show it. If that is twice it is the first time, and if they go over it, it is by the offset before that.
// https://262.ecma-international.org/17.0/#sec-utc-t
@(private="file")
utc_time :: proc "contextless" (vm: ^VM, local: f64) -> f64 {
	if vm.zone == .None {
		return local - f64(vm.utc_offset) * 60_000
	}
	if !(abs(local) <= TIME_MOST + MS_PER_DAY) { // NaN, or not in range in any zone
		return math.NAN
	}
	second := math.floor(local / 1000)
	w := zone_when(vm.zone, i64(second))
	return local + (f64(w.last if w.count == 0 else w.first) - second) * 1000
}

@(private="file")
now :: proc "contextless" (vm: ^VM) -> f64 {
	return time_clip(f64(clock_read(vm)))
}

// Milliseconds since 1970, for Date and for Temporal.Now. How exact they are is up to the host.
@(private)
clock_read :: proc "contextless" (vm: ^VM) -> i64 {
	return vm.clock(vm.clock_user_ptr) if vm.clock != nil else 0
}

// -- The constructor --

// The parts that arguments give, up to `most`, of which the first is `first`. The rest stays as it is.
@(private="file")
parts_read :: proc "contextless" (vm: ^VM, args: []Value, first: Part, most: int, p: ^Parts) -> bool {
	for v, i in args[:min(len(args), most)] {
		p[Part(int(first) + i)] = to_number(vm, v) or_return
	}
	return true
}

// A year of two digits is one of the 20th century.
@(private="file")
year_full :: proc "contextless" (year: f64) -> f64 {
	whole := math.trunc(year)
	return 1900 + whole if whole >= 0 && whole <= 99 else year
}

// https://262.ecma-international.org/11.0/#sec-date-constructor
@(private="file")
date_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return date_text(vm, now(vm), .Full)
	}
	new_target := vm.new_target
	t: f64
	switch len(args) {
	case 0: t = now(vm)
	case 1:
		if is_object(args[0]) && as_object(args[0]).kind == .Date {
			t = as_number((^Wrapper)(as_object(args[0])).primitive)
			break
		}
		v := to_primitive(vm, args[0], .Default) or_return
		t = text_time(vm, as_string(v)) if is_string(v) else to_number(vm, v) or_return
		(vm.error == .None) or_return
	case:
		p := #partial Parts{.Day = 1}
		parts_read(vm, args, .Year, 7, &p) or_return
		p[.Year] = year_full(p[.Year])
		t = utc_time(vm, time_of(p))
	}
	proto := proto_for(vm, new_target, .Date) or_return
	d := object_new(vm, Wrapper, .Date, proto)
	(d != nil) or_return
	d.primitive = number_value(time_clip(t))
	return object_value(d), true
}

@(private="file")
date_now :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return number_value(now(vm)), true
}

// https://262.ecma-international.org/11.0/#sec-date.utc
@(private="file")
date_utc :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := #partial Parts{.Year = math.NAN, .Day = 1}
	parts_read(vm, args, .Year, 7, &p) or_return
	p[.Year] = year_full(p[.Year])
	return number_value(time_clip(time_of(p))), true
}

@(private="file")
date_parse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	t := text_time(vm, s)
	return number_value(time_clip(t)), vm.error == .None
}

// -- Reading and changing --

// https://262.ecma-international.org/11.0/#sec-properties-of-the-date-prototype-object, thisTimeValue
@(private="file")
this_date :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Wrapper, t: f64, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Date {
		return nil, 0, throw_type(vm, "this is not a Date object")
	}
	d = (^Wrapper)(as_object(this))
	return d, as_number(d.primitive), true
}

@(private="file")
date_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_date(vm, this) or_return
	return d.primitive, true
}

// All of getFullYear, getUTCHours and so on
@(private="file")
date_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, t := this_date(vm, this) or_return
	if t != t {
		return number_value(t), true
	}
	how := as_int(vm.callee.data[0])
	p := parts_of(t if how & IS_UTC != 0 else local_time(vm, t))
	return number_value(p[Part(how &~ IS_UTC)]), true
}

// https://262.ecma-international.org/11.0/#sec-date.prototype.gettimezoneoffset
@(private="file")
date_get_timezone_offset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, t := this_date(vm, this) or_return
	return number_value(t if t != t else (t - local_time(vm, t)) / 60_000 + 0), true
}

// https://262.ecma-international.org/11.0/#sec-date.prototype.getyear
@(private="file")
date_get_year :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, t := this_date(vm, this) or_return
	return number_value(t if t != t else parts_of(local_time(vm, t))[.Year] - 1900), true
}

@(private="file")
time_set :: proc "contextless" (d: ^Wrapper, t: f64) -> Value {
	d.primitive = number_value(time_clip(t))
	return d.primitive
}

@(private="file")
date_set_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_date(vm, this) or_return
	t := to_number(vm, arg(args, 0)) or_return
	return time_set(d, t), true
}

/*
All of setFullYear, setUTCHours and so on: https://262.ecma-international.org/11.0/#sec-date.prototype.sethours

The time is read before the arguments are, which may be objects that change it. Only a year makes a date of what is none:
https://262.ecma-international.org/11.0/#sec-date.prototype.setfullyear
*/
@(private="file")
date_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	how := as_int(vm.callee.data[0])
	first, is_utc := Part(how &~ IS_UTC), how & IS_UTC != 0
	d, t := this_date(vm, this) or_return
	is_date := t == t
	p := parts_of(0 if !is_date else t if is_utc else local_time(vm, t))
	given := args if len(args) > 0 else {UNDEFINED}
	parts_read(vm, given, first, int(DATE_PARTS[first][2].arity), &p) or_return
	if !is_date && first != .Year {
		return number_value(math.NAN), true
	}
	return time_set(d, time_of(p) if is_utc else utc_time(vm, time_of(p))), true
}

// https://262.ecma-international.org/11.0/#sec-date.prototype.setyear
@(private="file")
date_set_year :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, t := this_date(vm, this) or_return
	year := to_number(vm, arg(args, 0)) or_return
	p := parts_of(local_time(vm, t) if t == t else 0)
	p[.Year] = year_full(year)
	return time_set(d, utc_time(vm, time_of(p))), true
}

// https://262.ecma-international.org/11.0/#sec-date.prototype-@@toprimitive
@(private="file")
date_to_primitive :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "Date.prototype[Symbol.toPrimitive] called on non-object")
	}
	hint := arg(args, 0)
	is_number := strict_equal(vm, hint, vm.names[.Number])
	if !is_number && !strict_equal(vm, hint, vm.names[.String]) && !strict_equal(vm, hint, vm.names[.Default]) {
		return UNDEFINED, throw_type(vm, "Invalid hint")
	}
	return ordinary_to_primitive(vm, this, .Number if is_number else .String)
}

// -- As text --

@(private="file")
Date_Form :: enum u8 {
	Full,
	Day,
	Time,
	Utc,
	Locale,
	Locale_Day,
	Locale_Time,
}

@(private="file", rodata)
DATE_FORMS := [Date_Form]Method {
	.Full        = {"toString", date_to_string, 0},
	.Day         = {"toDateString", date_to_string, 0},
	.Time        = {"toTimeString", date_to_string, 0},
	.Utc         = {"toUTCString", date_to_string, 0},
	.Locale      = {"toLocaleString", date_to_string, 0},
	.Locale_Day  = {"toLocaleDateString", date_to_string, 0},
	.Locale_Time = {"toLocaleTimeString", date_to_string, 0},
}

@(private="file")
put_digits :: proc "contextless" (b: ^Builder, number: f64, least: int) {
	buffer: [20]u8
	text := fmt.format_u64(&buffer, u64(abs(number)))
	for _ in len(text) ..< least {
		put_unit(b, '0')
	}
	put_text(b, text)
}

// https://262.ecma-international.org/11.0/#sec-datestring, with four digits for a year at least
@(private="file")
put_year :: proc "contextless" (b: ^Builder, year: f64) {
	if year < 0 {
		put_unit(b, '-')
	}
	put_digits(b, year, 4)
}

@(private="file")
put_clock :: proc "contextless" (b: ^Builder, p: Parts, hours: f64, hour_digits: int) {
	put_digits(b, hours, hour_digits)
	put_unit(b, ':')
	put_digits(b, p[.Minutes], 2)
	put_unit(b, ':')
	put_digits(b, p[.Seconds], 2)
}

// https://262.ecma-international.org/11.0/#sec-todatestring and toUTCString. There is no name for the time zone.
@(private="file")
date_text :: proc "contextless" (vm: ^VM, t: f64, form: Date_Form) -> (result: Value, ok: bool) {
	b := builder(vm)
	if t != t {
		put_text(&b, "Invalid Date")
		return builder_done(&b)
	}
	local := t if form == .Utc else local_time(vm, t)
	p := parts_of(local)
	weekday, month := WEEKDAYS[int(p[.Weekday])], MONTHS[int(p[.Month])]
	switch form {
	case .Full, .Day, .Time:
		if form != .Time {
			put_text(&b, weekday)
			put_unit(&b, ' ')
			put_text(&b, month)
			put_unit(&b, ' ')
			put_digits(&b, p[.Day], 2)
			put_unit(&b, ' ')
			put_year(&b, p[.Year])
		}
		if form == .Full {
			put_unit(&b, ' ')
		}
		if form != .Day {
			put_clock(&b, p, p[.Hours], 2)
			put_text(&b, " GMT-" if local < t else " GMT+")
			minutes := int(abs(local - t) / 60_000)
			put_digits(&b, f64(minutes / 60 * 100 + minutes % 60), 4)
		}
	case .Utc:
		put_text(&b, weekday)
		put_text(&b, ", ")
		put_digits(&b, p[.Day], 2)
		put_unit(&b, ' ')
		put_text(&b, month)
		put_unit(&b, ' ')
		put_year(&b, p[.Year])
		put_unit(&b, ' ')
		put_clock(&b, p, p[.Hours], 2)
		put_text(&b, " GMT")
	case .Locale, .Locale_Day, .Locale_Time:
		if form != .Locale_Time {
			put_digits(&b, p[.Month] + 1, 1)
			put_unit(&b, '/')
			put_digits(&b, p[.Day], 1)
			put_unit(&b, '/')
			if p[.Year] < 0 {
				put_unit(&b, '-')
			}
			put_digits(&b, p[.Year], 1)
		}
		if form == .Locale {
			put_text(&b, ", ")
		}
		if form != .Locale_Day {
			hours := int(p[.Hours])
			put_clock(&b, p, f64((hours + 11) % 12 + 1), 1)
			put_text(&b, " AM" if hours < 12 else " PM")
		}
	}
	return builder_done(&b)
}

@(private="file")
date_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	form := Date_Form(as_int(vm.callee.data[0]))
	_, t := this_date(vm, this) or_return
	return date_text(vm, t, form)
}

// https://262.ecma-international.org/11.0/#sec-date.prototype.toisostring
@(private="file")
date_to_iso_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, t := this_date(vm, this) or_return
	if t != t {
		return UNDEFINED, throw_range(vm, "Invalid time value")
	}
	p := parts_of(t)
	b := builder(vm)
	year := p[.Year]
	if year < 0 || year > 9999 {
		put_unit(&b, '-' if year < 0 else '+')
		put_digits(&b, year, 6)
	} else {
		put_digits(&b, year, 4)
	}
	put_unit(&b, '-')
	put_digits(&b, p[.Month] + 1, 2)
	put_unit(&b, '-')
	put_digits(&b, p[.Day], 2)
	put_unit(&b, 'T')
	put_clock(&b, p, p[.Hours], 2)
	put_unit(&b, '.')
	put_digits(&b, p[.Ms], 3)
	put_unit(&b, 'Z')
	return builder_done(&b)
}

// https://262.ecma-international.org/11.0/#sec-date.prototype.tojson
@(private="file")
date_to_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	v := to_primitive(vm, object_value(o), .Number) or_return
	if is_number(v) && !(abs(as_number(v)) < math.INF) {
		return NULL, true
	}
	key := key_of(vm, "toISOString") or_return
	method := get(vm, object_value(o), key) or_return
	return call(vm, method, object_value(o))
}

// -- From text --

@(private="file")
Reader :: struct {
	text: string,
	at:   int,
}

@(private="file")
peek :: proc "contextless" (r: ^Reader) -> u8 {
	return r.text[r.at] if r.at < len(r.text) else 0
}

@(private="file")
take :: proc "contextless" (r: ^Reader, c: u8) -> bool {
	if peek(r) != c {
		return false
	}
	r.at += 1
	return true
}

// All digits that follow. A number too large for any date is still too large when it is cut off.
@(private="file")
digits :: proc "contextless" (r: ^Reader) -> (number, count: int) {
	for c := peek(r); c >= '0' && c <= '9'; c = peek(r) {
		number = min(number * 10 + int(c - '0'), 1 << 32)
		count += 1
		r.at += 1
	}
	return
}

@(private="file")
digits_exact :: proc "contextless" (r: ^Reader, count: int) -> (number: int, ok: bool) {
	start := r.at
	found: int
	number, found = digits(r)
	if found < count {
		return
	}
	if found > count { // such as in +0530
		number = 0
		for c in r.text[start:start + count] {
			number = number * 10 + int(c - '0')
		}
		r.at = start + count
	}
	return number, true
}

// What follows the point of the seconds. Digits after the third are cut off.
@(private="file")
milliseconds :: proc "contextless" (r: ^Reader) -> (ms: f64, ok: bool) {
	start := r.at
	_, count := digits(r)
	unit := f64(100)
	for c in r.text[start:start + min(count, 3)] {
		ms += f64(c - '0') * unit
		unit /= 10
	}
	return ms, count > 0
}

// The time value of a text, or NaN: https://262.ecma-international.org/11.0/#sec-date.parse
@(private="file")
text_time :: proc "contextless" (vm: ^VM, s: ^String) -> f64 {
	vm.fuel -= i64(s.length >> 4)
	text: string
	bytes: [^]u8
	defer raw_free(vm, bytes)
	if .Wide in s.flags {
		bytes = raw_new(vm, u8, int(s.length))
		if bytes == nil {
			return math.NAN
		}
		for i in 0 ..< int(s.length) {
			unit := unit_at(s, i)
			bytes[i] = u8(unit) if unit < 0x80 else ' ' if is_space(unit) else 0x7F
		}
		text = string(bytes[:s.length])
	} else {
		text = string(narrow(s)[:s.length])
	}
	if t, is_local, ok := iso_time(text); ok {
		return utc_time(vm, t) if is_local else t
	}
	if t, is_local, ok := loose_time(text); ok {
		return utc_time(vm, t) if is_local else t
	}
	return math.NAN
}

/*
https://262.ecma-international.org/11.0/#sec-date-time-string-format

A date alone is one in UTC. As V8 and JavaScriptCore do, this takes any number of digits for the fraction of a second, an
offset without its colon, small letters, and the 30th of February for the 1st or 2nd of March.
*/
@(private="file")
iso_time :: proc "contextless" (text: string) -> (t: f64, is_local, ok: bool) {
	r := Reader{text = text}
	p := #partial Parts{.Day = 1}
	sign := peek(&r)
	if sign == '+' || sign == '-' {
		r.at += 1
		year := digits_exact(&r, 6) or_return
		if sign == '-' && year == 0 {
			return
		}
		p[.Year] = f64(-year if sign == '-' else year)
	} else {
		p[.Year] = f64(digits_exact(&r, 4) or_return)
	}
	if take(&r, '-') {
		month := digits_exact(&r, 2) or_return
		p[.Month] = f64(month - 1)
		if take(&r, '-') {
			day := digits_exact(&r, 2) or_return
			p[.Day] = f64(day)
		}
	}
	zone := 0
	if take(&r, 'T') || take(&r, 't') {
		p[.Hours] = f64(digits_exact(&r, 2) or_return)
		take(&r, ':') or_return
		p[.Minutes] = f64(digits_exact(&r, 2) or_return)
		if take(&r, ':') {
			p[.Seconds] = f64(digits_exact(&r, 2) or_return)
			if take(&r, '.') {
				p[.Ms] = milliseconds(&r) or_return
			}
		}
		is_local = true
		sign = peek(&r)
		if sign == '+' || sign == '-' {
			r.at += 1
			hours := digits_exact(&r, 2) or_return
			take(&r, ':')
			minutes := digits_exact(&r, 2) or_return
			if hours > 23 || minutes > 59 {
				return
			}
			zone = hours * 60 + minutes
			if sign == '-' {
				zone = -zone
			}
			is_local = false
		} else if take(&r, 'Z') || take(&r, 'z') {
			is_local = false
		}
	}
	if r.at != len(text) || !in_range(p) {
		return
	}
	return time_of(p) - f64(zone) * 60_000, is_local, true
}

@(private="file")
in_range :: proc "contextless" (p: Parts) -> bool {
	if p[.Month] < 0 || p[.Month] > 11 || p[.Day] < 1 || p[.Day] > 31 || p[.Minutes] > 59 || p[.Seconds] > 59 {
		return false
	}
	return p[.Hours] < 24 || p[.Hours] == 24 && p[.Minutes] == 0 && p[.Seconds] == 0 && p[.Ms] == 0
}

// Hours of the zones that have a name in mail: https://www.rfc-editor.org/rfc/rfc2822#section-4.3
@(private="file")
zone_named :: proc "contextless" (word: string) -> (hours: int, ok: bool) {
	ZONES := [?]struct {
		name:  string,
		hours: int,
	} {
		{"Z", 0}, {"UT", 0}, {"UTC", 0}, {"GMT", 0}, {"EST", -5}, {"EDT", -4}, {"CST", -6}, {"CDT", -5},
		{"MST", -7}, {"MDT", -6}, {"PST", -8}, {"PDT", -7},
	}
	for zone in ZONES {
		if fmt.equal_fold(zone.name, word) {
			return zone.hours, true
		}
	}
	return
}

/*
What is not in the form above. The specification leaves open what else is a date, but for what toString and toUTCString
write. Pages rely on what browsers take, which nobody has written down, so this was compared with V8, and with JavaScriptCore
where it was not the same, which then agreed with V8. For 380 texts, half of them odd or wrong, it now gives the same as V8,
but for years up to 99 as toString writes them, such as 0099 and -0001: V8 reads those as others or not at all. Of 25,000
texts put together at random that this or V8 takes for a date, 98 in 100 are the same.
A date is a month by its name and a day and a year around it, or 12/31/2020, or 2020/12/31, with nearly anything between. A
first number that cannot be a day is the year. A time can be before or behind it, with AM or PM and an offset. Words in front
of the first number do not count, nor does anything in parentheses. A year below 100 is one from 1950 to 2049.
*/
@(private="file")
loose_time :: proc "contextless" (text: string) -> (t: f64, is_local, ok: bool) {
	r := Reader{text = text}
	numbers: [3]int // of the date
	times: [4]int // hours, minutes, seconds, milliseconds
	count, time_count, month, half := 0, 0, -1, -1
	zone_sign, zone := 0, 0 // in minutes
	is_full: [3]bool // of four digits or more, so that a year is meant as it is
	has_number, wants_minutes: bool // The second is for those of the zone.
	for r.at < len(text) {
		c := peek(&r)
		// Whether a number would be the next part of a time that has begun
		limit := 60 if time_count == 1 || time_count == 2 else 1000 if time_count == 3 else 0
		switch {
		case c >= '0' && c <= '9':
			has_number = true
			number, size := digits(&r)
			switch {
			case take(&r, ':'):
				if time_count == len(times) {
					return
				}
				times[time_count] = number
				time_count += 1
			case peek(&r) == '.' && number < limit:
				r.at += 1
				ms, has_ms := milliseconds(&r)
				if time_count != 2 || !has_ms {
					return
				}
				times[2], times[3], time_count = number, int(ms), 4
			case wants_minutes: zone, wants_minutes = zone + number, false
			case number < limit:
				times[time_count], time_count = number, 4
				if next := peek(&r); !is_end(&r) && !is_blank(next) && next != '+' && next != '-' && next | 0x20 != 'z' {
					return
				}
			case count == len(numbers): return
			case:
				numbers[count] = number
				is_full[count] = size > 3
				count += 1
				take(&r, '-')
			}
		case c >= 'A': // so are signs like _, and all that is not ASCII
			start := r.at
			for peek(&r) >= 'A' {
				r.at += 1
			}
			word := text[start:r.at]
			is_month := false
			for name, i in MONTHS {
				if fmt.starts_fold(word, name) {
					month, is_month = i, true
				}
			}
			hours, is_zone := zone_named(word)
			switch {
			case is_month: take(&r, '-')
			case time_count > 0 && (fmt.equal_fold(word, "am") || fmt.equal_fold(word, "pm")): half = 12 if word[0] | 0x20 == 'p' else 0
			case is_zone && has_number: zone_sign, zone, wants_minutes = -1 if hours < 0 else 1, abs(hours) * 60, false
			case has_number || peek(&r) >= '0' && peek(&r) <= '9': return
			}
		case (c == '+' || c == '-') && (time_count > 0 || zone_sign != 0 && zone == 0):
			r.at += 1
			has_number = true
			zone_sign = -1 if c == '-' else 1
			hours, size := digits(&r)
			switch {
			case take(&r, ':'): zone, wants_minutes = hours * 60, true
			case size == 1 || size == 2: zone = hours * 60
			case size == 3 || size == 4: zone = hours / 100 * 60 + hours % 100
			case: return
			}
		case c == '-' && has_number:
			number, size: int
			if text[r.at - 1] == ' ' {
				r.at += 1
				number, size = digits(&r)
			}
			if size < 4 || count == len(numbers) {
				return
			}
			numbers[count] = -number
			count += 1
		case (c == '+' || c == ')') && has_number: return
		case c == '(':
			depth := 0
			for r.at < len(text) {
				depth += 1 if text[r.at] == '(' else -1 if text[r.at] == ')' else 0
				r.at += 1
				if depth == 0 {
					break
				}
			}
		case: r.at += 1
		}
	}
	if count == 0 {
		return
	}
	first, second, third := numbers[0], numbers[1] if count > 1 else 1, numbers[2] if count > 2 else 1
	is_year := first < 1 || first > 31
	day, year: int
	place := 0 if is_year || month >= 0 && count == 1 else 1 if month >= 0 else 2 // of the year
	switch {
	case month >= 0 && count == 1: day, year = 1 if is_year else first, first if is_year else 1
	case month >= 0:               day, year = second if is_year else first, first if is_year else second
	case is_year:                  year, month, day = first, second - 1, third
	case:                          month, day, year = first - 1, second, third
	}
	if year >= 0 && year < 100 && !is_full[place] {
		year += 2000 if year < 50 else 1900
	}
	if half >= 0 {
		if times[0] > 12 {
			return
		}
		times[0] = times[0] % 12 + half
	}
	p := Parts {
		.Year = f64(year), .Month = f64(month), .Day = f64(day), .Weekday = 0,
		.Hours = f64(times[0]), .Minutes = f64(times[1]), .Seconds = f64(times[2]), .Ms = f64(times[3]),
	}
	return time_of(p) - f64(zone_sign * zone) * 60_000, zone_sign == 0, in_range(p) && times[3] < 1000
}

@(private="file")
is_end :: proc "contextless" (r: ^Reader) -> bool {
	return r.at == len(r.text)
}

@(private="file")
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= 9 && c <= 13
}
