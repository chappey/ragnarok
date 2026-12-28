#+vet !unused-procedures
package js

import "lib:time"

// What Temporal reads and writes as text: https://tc39.es/proposal-temporal/#sec-temporal-iso8601grammar

// All of the grammar is ASCII, so any other text comes out empty, which nothing in it is.
@(private)
ascii_text :: proc "contextless" (vm: ^VM, s: ^String) -> (text: string, ok: bool) {
	if .Wide not_in s.flags {
		return string(narrow(s)[:s.length]), burn(vm, int(s.length) >> 4)
	}
	burn(vm, int(s.length) >> 3) or_return
	for unit in wide(s)[:s.length] {
		if unit >= 0x80 {
			return "", true
		}
	}
	plain := string_reserve(vm, int(s.length), false)
	(plain != nil) or_return
	for unit, i in wide(s)[:s.length] {
		narrow(plain)[i] = u8(unit)
	}
	return string(narrow(plain)[:plain.length]), true
}

// -- Reading --

@(private="file")
Iso_Reader :: struct {
	text: string,
	at:   int,
}

// What a text can be, in the order in which it is tried
@(private)
Iso_Goal :: enum u8 {
	Zoned, // a date with the name of a time zone
	Date_Time,
	Instant,
	Time,
	Month_Day,
	Year_Month,
}

@(private) ISO_ANY :: bit_set[Iso_Goal; u8]{.Zoned, .Date_Time, .Instant, .Time, .Month_Day, .Year_Month}

// https://tc39.es/proposal-temporal/#sec-temporal-iso-date-time-parse-records
@(private)
Iso_Text :: struct {
	date:               Iso_Date, // whose year is 1972 if the text has none, and whose day is 1
	time:               i64,
	offset:             i64,
	has_time:           bool,
	is_utc:             bool, // by a Z
	has_offset:         bool,
	offset_has_seconds: bool,
	zone, calendar:     string, // parts of the text, or ""
}

@(private="file")
next :: proc "contextless" (r: ^Iso_Reader) -> u8 {
	return r.text[r.at] if r.at < len(r.text) else 0
}

@(private="file")
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private="file")
is_alpha :: proc "contextless" (c: u8) -> bool {
	return c | 0x20 >= 'a' && c | 0x20 <= 'z'
}

@(private="file")
is_end :: proc "contextless" (r: ^Iso_Reader) -> bool {
	return r.at == len(r.text)
}

// One of the characters, if it is next
@(private="file")
skip :: proc "contextless" (r: ^Iso_Reader, any_of: string) -> bool {
	if is_end(r) {
		return false
	}
	for c in transmute([]u8)any_of {
		if r.text[r.at] == c {
			r.at += 1
			return true
		}
	}
	return false
}

// Exactly so many digits
@(private="file")
number_read :: proc "contextless" (r: ^Iso_Reader, count: int) -> (number: int, ok: bool) {
	for _ in 0 ..< count {
		c := next(r)
		if !is_digit(c) {
			return 0, false
		}
		number = number * 10 + int(c - '0')
		r.at += 1
	}
	return number, true
}

// Nanoseconds of what follows a point or a comma: one to nine digits. 0 if there is none.
@(private="file")
fraction_read :: proc "contextless" (r: ^Iso_Reader) -> (ns: i64, is_there: bool, ok: bool) {
	if !skip(r, ".,") {
		return 0, false, true
	}
	count: int
	for ; is_digit(next(r)); count += 1 {
		if count == 9 {
			return
		}
		ns = ns * 10 + i64(next(r) - '0')
		r.at += 1
	}
	for _ in count ..< 9 {
		ns *= 10
	}
	return ns, true, count > 0
}

@(private="file")
year_read :: proc "contextless" (r: ^Iso_Reader) -> (year: int, ok: bool) {
	first := next(r)
	if !skip(r, "+-") {
		return number_read(r, 4)
	}
	year = number_read(r, 6) or_return
	return -year if first == '-' else year, year != 0 || first == '+'
}

@(private="file")
month_read :: proc "contextless" (r: ^Iso_Reader) -> (month: int, ok: bool) {
	month = number_read(r, 2) or_return
	return month, month >= 1 && month <= 12
}

@(private="file")
date_read :: proc "contextless" (r: ^Iso_Reader) -> (d: Iso_Date, ok: bool) {
	d.year = year_read(r) or_return
	is_extended := skip(r, "-")
	d.month = month_read(r) or_return
	(!is_extended || skip(r, "-")) or_return
	d.day = number_read(r, 2) or_return
	return d, d.day >= 1 && d.day <= month_days(d.year, d.month)
}

// Hours, and then minutes and seconds, with colons at both places or at none
@(private="file")
clock_read :: proc "contextless" (r: ^Iso_Reader, second_most: int) -> (time: i64, has_minutes, has_seconds: bool, ok: bool) {
	hour := number_read(r, 2) or_return
	(hour <= 23) or_return
	time = i64(hour) * UNIT_NS[.Hour]
	is_extended := skip(r, ":")
	if !is_extended && !is_digit(next(r)) {
		return time, false, false, true
	}
	minute := number_read(r, 2) or_return
	(minute <= 59) or_return
	time += i64(minute) * UNIT_NS[.Minute]
	if !(skip(r, ":") if is_extended else is_digit(next(r))) {
		return time, true, false, true
	}
	second := number_read(r, 2) or_return
	(second <= second_most) or_return
	fraction, _ := fraction_read(r) or_return
	return time + i64(min(second, 59)) * UNIT_NS[.Second] + fraction, true, true, true // a leap second is the one before it
}

@(private="file")
offset_read :: proc "contextless" (r: ^Iso_Reader) -> (offset: i64, has_seconds: bool, ok: bool) {
	is_negative := next(r) == '-'
	skip(r, "+-") or_return
	offset, _, has_seconds = clock_read(r, 59) or_return
	return -offset if is_negative else offset, has_seconds, true
}

// https://tc39.es/proposal-temporal/#sec-parsedatetimeutcoffset
@(private)
offset_parse :: proc "contextless" (text: string) -> (offset: i64, ok: bool) {
	r := Iso_Reader{text = text}
	offset, _ = offset_read(&r) or_return
	return offset, is_end(&r)
}

// The name of a time zone, or an offset without seconds
@(private="file")
zone_read :: proc "contextless" (r: ^Iso_Reader) -> bool {
	if c := next(r); c == '+' || c == '-' {
		_, has_seconds := offset_read(r) or_return
		return !has_seconds
	}
	for {
		for start := r.at; ; r.at += 1 {
			c := next(r)
			if !(is_alpha(c) || c == '.' || c == '_' || r.at > start && (is_digit(c) || c == '-' || c == '+')) {
				(r.at > start) or_return
				break
			}
		}
		if !skip(r, "/") {
			return true
		}
	}
}

// What follows in brackets: a time zone, and then others with a key, of which only the calendar means something here. Any
// that is marked as critical has to.
@(private="file")
notes_read :: proc "contextless" (r: ^Iso_Reader, p: ^Iso_Text) -> bool {
	if start := r.at; skip(r, "[") {
		skip(r, "!")
		from := r.at
		is_zone := zone_read(r)
		p.zone = r.text[from:r.at]
		if !is_zone || !skip(r, "]") {
			p.zone, r.at = "", start
		}
	}
	calendar_is_critical: bool
	for skip(r, "[") {
		is_critical := skip(r, "!")
		from := r.at
		for {
			c := next(r)
			if !(c >= 'a' && c <= 'z' || c == '_' || r.at > from && (is_digit(c) || c == '-')) {
				break
			}
			r.at += 1
		}
		key := r.text[from:r.at]
		(key != "" && skip(r, "=")) or_return
		from = r.at
		value_read(r) or_return
		value := r.text[from:r.at]
		skip(r, "]") or_return
		if key == "u-ca" && p.calendar == "" {
			p.calendar, calendar_is_critical = value, is_critical
		} else if is_critical || key == "u-ca" && calendar_is_critical {
			return false
		}
	}
	return true
}

// Letters and digits, in parts with a - between them
@(private="file")
value_read :: proc "contextless" (r: ^Iso_Reader) -> bool {
	for {
		start := r.at
		for is_alpha(next(r)) || is_digit(next(r)) {
			r.at += 1
		}
		(r.at > start) or_return
		if !skip(r, "-") {
			return true
		}
	}
}

@(private="file")
offset_of_time :: proc "contextless" (r: ^Iso_Reader, p: ^Iso_Text, allows_z: bool) -> bool {
	if allows_z && skip(r, "Zz") {
		p.is_utc = true
	} else if c := next(r); c == '+' || c == '-' {
		p.has_offset = true
		p.offset, p.offset_has_seconds = offset_read(r) or_return
	}
	return true
}

@(private="file")
goal_read :: proc "contextless" (text: string, goal: Iso_Goal) -> (p: Iso_Text, ok: bool) {
	r := Iso_Reader{text = text}
	p.date = date_read(&r) or_return
	if skip(&r, "Tt ") {
		p.has_time = true
		p.time, _, _ = clock_read(&r, 60) or_return
		offset_of_time(&r, &p, goal == .Zoned || goal == .Instant) or_return
	}
	notes_read(&r, &p) or_return
	(goal != .Zoned || p.zone != "") or_return
	(goal != .Instant || p.is_utc || p.has_offset) or_return
	(goal != .Time || p.has_time) or_return
	return p, is_end(&r)
}

// The end of a text that is not a whole date, whose calendar can only be the one that is meant anyway
@(private="file")
short_end :: proc "contextless" (r: ^Iso_Reader, p: ^Iso_Text) -> bool {
	notes_read(r, p) or_return
	return is_end(r) && (p.calendar == "" || calendar_is_iso(p.calendar))
}

@(private="file")
month_day_read :: proc "contextless" (r: ^Iso_Reader) -> (d: Iso_Date, ok: bool) {
	if skip(r, "-") {
		skip(r, "-") or_return
	}
	d.year = 1972 // a leap year
	d.month = month_read(r) or_return
	skip(r, "-")
	d.day = number_read(r, 2) or_return
	return d, d.day >= 1 && d.day <= month_days(d.year, d.month)
}

@(private="file")
year_month_read :: proc "contextless" (r: ^Iso_Reader) -> (d: Iso_Date, ok: bool) {
	d.year = year_read(r) or_return
	skip(r, "-")
	d.month = month_read(r) or_return
	d.day = 1
	return d, true
}

// Without a T in front, what could be a month as well is not a time.
// https://tc39.es/proposal-temporal/#sec-temporal-iso8601grammar-static-semantics-early-errors
@(private="file")
time_read :: proc "contextless" (text: string) -> (p: Iso_Text, ok: bool) {
	r := Iso_Reader{text = text}
	has_letter := skip(&r, "Tt")
	p.has_time = true
	p.time, _, _ = clock_read(&r, 60) or_return
	offset_of_time(&r, &p, false) or_return
	if !has_letter {
		whole := Iso_Reader{text = text[:r.at]}
		if _, is_day := month_day_read(&whole); is_day && is_end(&whole) {
			return
		}
		whole.at = 0
		if _, is_month := year_month_read(&whole); is_month && is_end(&whole) {
			return
		}
	}
	notes_read(&r, &p) or_return
	return p, is_end(&r)
}

// https://tc39.es/proposal-temporal/#sec-temporal-parseisodatetime
@(private)
iso_parse :: proc "contextless" (text: string, goals: bit_set[Iso_Goal; u8]) -> (p: Iso_Text, ok: bool) {
	for goal in goals {
		r := Iso_Reader{text = text}
		#partial switch goal {
		case .Time:
			p, ok = time_read(text)
		case .Month_Day:
			p = {}
			p.date, ok = month_day_read(&r)
			ok = ok && short_end(&r, &p)
		case .Year_Month:
			p = {}
			p.date, ok = year_month_read(&r)
			ok = ok && short_end(&r, &p)
		}
		if !ok {
			p, ok = goal_read(text, goal)
		}
		if ok {
			return p, true
		}
	}
	return {}, false
}

@(private="file")
is_same_word :: proc "contextless" (text, lower: string) -> bool {
	if len(text) != len(lower) {
		return false
	}
	for i in 0 ..< len(text) {
		c := text[i]
		if (c | 0x20 if c >= 'A' && c <= 'Z' else c) != lower[i] {
			return false
		}
	}
	return true
}

@(private)
calendar_is_iso :: proc "contextless" (id: string) -> bool {
	return is_same_word(id, "iso8601")
}

// A time zone by its name or offset.
// https://tc39.es/proposal-temporal/#sec-parsetimezoneidentifier
@(private)
zone_named :: proc "contextless" (vm: ^VM, name: string) -> (zone: Zone, ok: bool) {
	if is_same_word(name, "utc") {
		return .Utc, true
	}
	if index, is_name := time.zone_find(name); is_name {
		return .Named + Zone(index), true
	}
	r := Iso_Reader{text = name}
	offset, has_seconds, is_offset := offset_read(&r)
	if !is_offset || has_seconds || !is_end(&r) {
		return .None, throw_range(vm, "There is no such time zone")
	}
	return zone_from_minutes(int(offset / UNIT_NS[.Minute])), true
}

// https://tc39.es/proposal-temporal/#sec-temporal-totemporaltimezoneidentifier
@(private)
to_zone :: proc "contextless" (vm: ^VM, v: Value) -> (zone: Zone, ok: bool) {
	if is_object(v) && as_object(v).kind == .Zoned_Date_Time {
		return (^Zoned)(as_object(v)).zone, true
	}
	if !is_string(v) {
		return .None, throw_type(vm, "The time zone is not a string")
	}
	text := ascii_text(vm, as_string(v)) or_return
	// https://tc39.es/proposal-temporal/#sec-temporal-parsetemporaltimezonestring
	if r := (Iso_Reader{text = text}); !zone_read(&r) || !is_end(&r) {
		p, is_date := iso_parse(text, ISO_ANY)
		if is_date && p.zone == "" {
			if p.is_utc {
				return .Utc, true
			}
			if p.has_offset && !p.offset_has_seconds {
				return zone_from_minutes(int(p.offset / UNIT_NS[.Minute])), true
			}
		}
		text = p.zone // An empty one is refused.
	}
	return zone_named(vm, text)
}

// https://tc39.es/proposal-temporal/#sec-temporal-parsetemporaldurationstring
@(private)
duration_parse :: proc "contextless" (text: string) -> (parts: Duration_Parts, ok: bool) {
	MOST :: 1e37 // larger than any that a duration can have, and ten times this still fits
	r := Iso_Reader{text = text}
	is_negative := next(&r) == '-'
	skip(&r, "+-")
	skip(&r, "Pp") or_return
	has_time, has_part: bool
	least := 0 // Each unit comes only once, and in this order.
	for !is_end(&r) {
		if !has_time && skip(&r, "Tt") {
			has_time, has_part, least = true, false, int(Unit.Hour)
		}
		start := r.at
		number: i128
		for ; is_digit(next(&r)); r.at += 1 {
			number = number * 10 + i128(next(&r) - '0') if number < MOST else MOST
		}
		(r.at > start) or_return
		fraction, has_fraction := fraction_read(&r) or_return
		unit: Unit
		switch next(&r) {
		case 'Y', 'y': unit = .Year
		case 'M', 'm': unit = .Minute if has_time else .Month
		case 'W', 'w': unit = .Week
		case 'D', 'd': unit = .Day
		case 'H', 'h': unit = .Hour
		case 'S', 's': unit = .Second
		case:          return
		}
		r.at += 1
		(int(unit) >= least && (unit >= .Hour) == has_time) or_return
		least, has_part = int(unit) + 1, true
		parts[unit] = f64(number)
		if has_fraction { // only the last one can have it, and it makes the units below that
			(has_time && is_end(&r)) or_return
			rest := fraction * (UNIT_NS[unit] / UNIT_NS[.Second])
			for u in Unit(int(unit) + 1) ..= Unit.Nanosecond {
				parts[u] = f64(rest / UNIT_NS[u])
				rest %= UNIT_NS[u]
			}
		}
	}
	has_part or_return
	return parts_negate(parts) if is_negative else parts, true
}

// -- Writing --

@(private)
put_whole :: proc "contextless" (b: ^Builder, number: u64, least := 1) {
	digits: [20]u8
	at := len(digits)
	for rest := number; rest > 0 || at > len(digits) - least; rest /= 10 {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
	}
	put_text(b, string(digits[at:]))
}

// https://tc39.es/proposal-temporal/#sec-temporal-formatfractionalseconds
@(private="file")
put_fraction :: proc "contextless" (b: ^Builder, ns: u64, shown: int) {
	rest, count := ns, shown
	if shown == DIGITS_AUTO {
		if ns == 0 {
			return
		}
		count = 9
		for ; rest % 10 == 0; rest /= 10 {
			count -= 1
		}
	} else {
		for _ in shown ..< 9 {
			rest /= 10
		}
	}
	if count > 0 {
		put_unit(b, '.')
		put_whole(b, rest, count)
	}
}

// https://tc39.es/proposal-temporal/#sec-temporal-formattimestring
@(private)
put_time :: proc "contextless" (b: ^Builder, time: i64, shown: int) {
	put_whole(b, u64(time / UNIT_NS[.Hour]), 2)
	put_unit(b, ':')
	put_whole(b, u64(time / UNIT_NS[.Minute] % 60), 2)
	if shown != DIGITS_MINUTE {
		put_unit(b, ':')
		put_whole(b, u64(time / UNIT_NS[.Second] % 60), 2)
		put_fraction(b, u64(time % UNIT_NS[.Second]), shown)
	}
}

// https://tc39.es/proposal-temporal/#sec-temporal-padisoyear
@(private)
put_iso_year :: proc "contextless" (b: ^Builder, year: int) {
	is_long := year < 0 || year > 9999
	if is_long {
		put_unit(b, '-' if year < 0 else '+')
	}
	put_whole(b, u64(abs(year)), 6 if is_long else 4)
}

@(private)
put_date :: proc "contextless" (b: ^Builder, d: Iso_Date) {
	put_iso_year(b, d.year)
	put_unit(b, '-')
	put_whole(b, u64(d.month), 2)
	put_unit(b, '-')
	put_whole(b, u64(d.day), 2)
}

// https://tc39.es/proposal-temporal/#sec-temporal-isodatetimetostring
@(private)
put_date_time :: proc "contextless" (b: ^Builder, t: Iso_Date_Time, shown: int) {
	put_date(b, t.date)
	put_unit(b, 'T')
	put_time(b, t.time, shown)
}

// https://tc39.es/proposal-temporal/#sec-temporal-formatcalendarannotation
@(private)
put_calendar :: proc "contextless" (b: ^Builder, shown: Calendar_Shown) {
	#partial switch shown {
	case .Always:   put_text(b, "[u-ca=iso8601]")
	case .Critical: put_text(b, "[!u-ca=iso8601]")
	}
}

// https://tc39.es/proposal-temporal/#sec-temporal-formatdatetimeutcoffsetrounded
@(private)
put_offset :: proc "contextless" (b: ^Builder, offset: i64) {
	minutes := i64(ns_round(i128(offset), i128(UNIT_NS[.Minute]), .Half_Expand))
	put_unit(b, '-' if minutes < 0 else '+')
	put_time(b, abs(minutes), DIGITS_MINUTE)
}

// UTC, an offset, or the name as the table has it, which is not replaced by the primary one
@(private)
put_zone :: proc "contextless" (b: ^Builder, zone: Zone) {
	switch {
	case zone == .Utc:   put_text(b, "UTC")
	case zone >= .Named: put_text(b, time.zone_name(int(zone - .Named)))
	case:                put_offset(b, zone_offset(zone, 0))
	}
}

@(private)
zone_text :: proc "contextless" (vm: ^VM, zone: Zone) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_zone(&b, zone)
	return builder_done(&b)
}

// https://tc39.es/proposal-temporal/#sec-temporal-temporaldurationtostring
@(private)
duration_text :: proc "contextless" (vm: ^VM, parts: Duration_Parts, shown: int) -> (text: Value, ok: bool) {
	LETTERS :: [?]u8{'Y', 'M', 'W', 'D', 'H', 'M'}
	b := builder(vm)
	if parts_sign(parts) < 0 {
		put_unit(&b, '-')
	}
	put_unit(&b, 'P')
	seconds := parts
	has_time, only_seconds := false, true
	for letter, i in LETTERS {
		u := Unit(i)
		seconds[u] = 0
		if parts[u] == 0 {
			continue
		}
		only_seconds = false
		if u >= .Hour && !has_time {
			has_time = true
			put_unit(&b, 'T')
		}
		put_whole(&b, u64(abs(parts[u])))
		put_unit(&b, u16(letter))
	}
	ns := abs(parts_time(seconds))
	if ns != 0 || only_seconds || shown != DIGITS_AUTO {
		if !has_time {
			put_unit(&b, 'T')
		}
		whole, rest := ns_split(ns, 1_000_000_000)
		put_whole(&b, u64(whole))
		put_fraction(&b, u64(rest), shown)
		put_unit(&b, 'S')
	}
	return builder_done(&b)
}
