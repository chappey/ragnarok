#+vet !unused-procedures
package js

/*
Dates and times as American English writes them: https://402.ecma-international.org/12.0/#sec-formatdatetimepattern

CLDR has a list of patterns for the fields that a script can ask for together, and rules for all others. For English a few rules
give the same as the list, so there is none here: a pattern is put together each time, from the fields that it is to show.
"dateTimeFormats" of cldr-dates-full/main/en/ca-gregorian.json has the list.
*/

// What a date can show, in the order of the table that the options are read by.
// https://402.ecma-international.org/12.0/#table-datetimeformat-components
@(private)
Date_Field :: enum u8 {
	Weekday,
	Era,
	Year,
	Month,
	Day,
	Day_Period,
	Hour,
	Minute,
	Second,
	Fraction,
	Zone_Name,
}

@(private) DATE_SHOWN :: bit_set[Date_Field]{.Weekday, .Year, .Month, .Day}
@(private) TIME_SHOWN :: bit_set[Date_Field]{.Day_Period, .Hour, .Minute, .Second, .Fraction}

// How a field is written
@(private)
Look :: enum u8 {
	None, // not at all
	Two_Digit,
	Numeric,
	Narrow,
	Short,
	Long,
	Short_Offset,
	Long_Offset,
	Short_Generic,
	Long_Generic,
}

// For a fraction the number is how many digits it has.
@(private)
Shown :: [Date_Field]Look

@(private)
shows :: proc "contextless" (s: ^Shown, any_of: bit_set[Date_Field]) -> bool {
	for field in any_of {
		if s[field] != .None {
			return true
		}
	}
	return false
}

@(private)
Hour_Cycle :: enum u8 {
	None,
	H11,
	H12,
	H23,
	H24,
}

// A time as the clocks of a zone show it
@(private)
Moment :: struct {
	using t: Iso_Date_Time,
	ns:      i128, // since 1970, in UTC
}

// What a text is written by, besides the times
@(private)
Date_Look :: struct {
	shown:  Shown,
	zone:   Zone,
	zero:   rune, // the digit
	cycle:  Hour_Cycle,
	is_iso: bool, // the calendar of ISO 8601, which writes the year first
}

@(private="file")
Token :: struct {
	text:   string, // of a literal
	field:  Date_Field,
	look:   Look, // None for AM and PM
	source: Part_Source,
}

@(private="file") TOKENS_MOST :: 64 // Two times with all fields have 46.

@(private="file")
Pattern :: struct {
	tokens: [TOKENS_MOST]Token,
	count:  int,
	source: Part_Source, // of what is added
}

@(private="file")
token_add :: proc "contextless" (p: ^Pattern, token: Token) {
	if p.count < TOKENS_MOST {
		p.tokens[p.count] = token
		p.tokens[p.count].source = p.source
		p.count += 1
	}
}

@(private="file")
pattern_text :: proc "contextless" (p: ^Pattern, text: string) {
	token_add(p, {text = text})
}

// A field if it is shown, and what is before it if it is not the first of its group
@(private="file")
pattern_field :: proc "contextless" (p: ^Pattern, s: ^Shown, field: Date_Field, before := "", is_first: ^bool = nil) {
	if s[field] == .None {
		return
	}
	if before != "" && (is_first == nil || !is_first^) {
		pattern_text(p, before)
	}
	if is_first != nil {
		is_first^ = false
	}
	token_add(p, {field = field, look = s[field]})
}

// Sat, Dec 5, 2020 AD, or Sat, 12/5/2020 AD. The weekday is last if there is no day of a month.
@(private="file")
pattern_date :: proc "contextless" (p: ^Pattern, l: ^Date_Look, s: ^Shown) {
	is_first := true
	has_day := s[.Day] != .None && s[.Month] != .None
	if has_day {
		pattern_field(p, s, .Weekday, "", &is_first)
	}
	switch {
	case s[.Month] >= .Narrow:
		pattern_field(p, s, .Month, ", ", &is_first)
		pattern_field(p, s, .Day, " ", &is_first)
		pattern_field(p, s, .Year, ", " if has_day else " ", &is_first)
	case l.is_iso && s[.Month] != .None:
		if !is_first {
			pattern_text(p, ", ")
		}
		is_first = true
		padded := s^
		padded[.Month], padded[.Day] = .Two_Digit, .Two_Digit if s[.Day] != .None else .None
		for field in ([3]Date_Field{.Year, .Month, .Day}) {
			pattern_field(p, &padded, field, "-", &is_first)
		}
	case s[.Month] != .None:
		if !is_first {
			pattern_text(p, ", ")
		}
		is_first = true
		for field in ([3]Date_Field{.Month, .Day, .Year}) {
			pattern_field(p, s, field, "/", &is_first)
		}
	case s[.Day] != .None && s[.Year] != .None && s[.Weekday] == .None:
		pattern_field(p, s, .Year, "", &is_first)
		pattern_field(p, s, .Day, " (day: ")
		pattern_text(p, ")")
	case:
		pattern_field(p, s, .Day, "", &is_first)
		if s[.Day] != .None {
			pattern_field(p, s, .Weekday, " ", &is_first)
		}
		pattern_field(p, s, .Year, " ", &is_first)
	}
	pattern_field(p, s, .Era, " ", &is_first)
	if s[.Day] == .None {
		pattern_field(p, s, .Weekday, " ", &is_first)
	}
}

// 1:04:05.678
@(private="file")
pattern_clock :: proc "contextless" (p: ^Pattern, s: ^Shown) {
	is_first := true
	pattern_field(p, s, .Hour, "", &is_first)
	pattern_field(p, s, .Minute, ":", &is_first)
	if s[.Hour] == .None || s[.Minute] != .None {
		pattern_field(p, s, .Second, ":", &is_first)
		pattern_field(p, s, .Fraction, "." if s[.Second] != .None else ":", &is_first)
	}
}

// What follows that: AM or PM, or the part of the day
@(private="file")
pattern_clock_end :: proc "contextless" (p: ^Pattern, l: ^Date_Look, s: ^Shown) {
	is_first := !shows(s, {.Hour, .Minute, .Second, .Fraction})
	if s[.Day_Period] != .None {
		pattern_field(p, s, .Day_Period, " ", &is_first)
	} else if s[.Hour] != .None && l.cycle <= .H12 {
		pattern_text(p, " ")
		token_add(p, {field = .Day_Period})
	}
	if s[.Hour] != .None && s[.Minute] == .None && shows(s, {.Second, .Fraction}) {
		pattern_text(p, " (second: ")
		is_first = true
		pattern_field(p, s, .Second, "", &is_first)
		pattern_field(p, s, .Fraction, ".", &is_first)
		pattern_text(p, ")")
	}
}

@(private="file")
pattern_all :: proc "contextless" (p: ^Pattern, l: ^Date_Look, s: ^Shown) {
	has_date, has_time := shows(s, DATE_SHOWN + {.Era}), shows(s, TIME_SHOWN)
	if has_date {
		pattern_date(p, l, s)
		if has_time || s[.Zone_Name] != .None {
			pattern_text(p, date_time_between(s))
		}
	}
	if has_time {
		pattern_clock(p, s)
		pattern_clock_end(p, l, s)
	}
	pattern_field(p, s, .Zone_Name, " " if has_time else "")
}

// "dateTimeFormats-atTime-type-standard" has " at " for long and full dates.
@(private="file")
date_time_between :: proc "contextless" (s: ^Shown, is_range := false) -> string {
	if !shows(s, {.Era, .Year, .Month, .Day}) {
		return " "
	}
	return " at " if s[.Month] == .Long && !is_range else ", "
}

// -- Ranges --

// The largest field in which two times differ, of those that are shown or that decide which day it is
// https://402.ecma-international.org/12.0/#sec-partitiondatetimerangepattern
@(private="file")
field_differing :: proc "contextless" (l: ^Date_Look, a, b: ^Moment) -> (field: Date_Field, found: bool) {
	s := &l.shown
	has_time := shows(s, TIME_SHOWN)
	depends_on_day := has_time || shows(s, {.Weekday, .Day})
	switch {
	case (a.date.year > 0) != (b.date.year > 0) && (depends_on_day || shows(s, {.Month, .Year, .Era})): return .Era, true
	case a.date.year != b.date.year && (depends_on_day || shows(s, {.Month, .Year})):                   return .Year, true
	case a.date.month != b.date.month && (depends_on_day || s[.Month] != .None):                        return .Month, true
	case a.date.day != b.date.day && depends_on_day:                                                    return .Day, true
	}
	if !has_time {
		return
	}
	if s[.Day_Period] != .None && day_period(s, a) != day_period(s, b) {
		return .Day_Period, true
	}
	if s[.Hour] != .None {
		one, two := a.time / UNIT_NS[.Hour], b.time / UNIT_NS[.Hour]
		if l.cycle <= .H12 && one / 12 != two / 12 {
			return .Day_Period, true
		}
		if one != two {
			return .Hour, true
		}
	}
	if s[.Minute] != .None && a.time / UNIT_NS[.Minute] % 60 != b.time / UNIT_NS[.Minute] % 60 {
		return .Minute, true
	}
	if s[.Second] != .None && a.time / UNIT_NS[.Second] % 60 != b.time / UNIT_NS[.Second] % 60 {
		return .Second, true
	}
	if s[.Fraction] != .None && fraction_of(s, a) != fraction_of(s, b) {
		return .Fraction, true
	}
	return
}

/*
What two times share is only written once, where English does so: Jan 5 – 8, 2020, and 9:30 – 10:45 AM. That is what
"intervalFormats" has.
*/
@(private="file")
pattern_range :: proc "contextless" (p: ^Pattern, l: ^Date_Look, differs: Date_Field) {
	s := l.shown
	has_time := shows(&s, TIME_SHOWN)
	if differs <= .Day {
		// Fields that a reader needs, as the two would look the same without them
		if has_time && !shows(&s, DATE_SHOWN) {
			s[.Year], s[.Month], s[.Day] = .Numeric, .Numeric, .Numeric
		}
		if s[.Day] != .None && differs <= .Month && s[.Month] == .None {
			s[.Month] = .Numeric
		}
		if s[.Day] != .None && differs <= .Year && s[.Year] == .None {
			s[.Year] = .Numeric
		}
		if differs == .Era && s[.Year] != .None && s[.Era] == .None {
			s[.Era] = .Short
		}
	}

	if differs > .Day && s[.Second] == .None && s[.Fraction] == .None && s[.Hour] != .None {
		p.source = .Shared
		if shows(&s, DATE_SHOWN + {.Era}) {
			pattern_date(p, l, &s)
			pattern_text(p, date_time_between(&s, true))
		}
		p.source = .Start
		pattern_clock(p, &s)
		if differs == .Day_Period {
			pattern_clock_end(p, l, &s)
		}
		p.source = .Shared
		pattern_text(p, " – ")
		p.source = .End
		pattern_clock(p, &s)
		if differs != .Day_Period {
			p.source = .Shared
		}
		pattern_clock_end(p, l, &s)
		p.source = .Shared
		pattern_field(p, &s, .Zone_Name, " ")
		return
	}

	shared := s // in front, or at the end
	same: bit_set[Date_Field]
	switch {
	case differs > .Day:
		p.source = .Shared
		if shows(&s, DATE_SHOWN + {.Era}) {
			pattern_date(p, l, &s)
			pattern_text(p, date_time_between(&s, true))
		}
		same = DATE_SHOWN + {.Era}
	case has_time || s[.Zone_Name] != .None:
	case s[.Month] >= .Narrow && differs >= .Month:
		same = {.Year, .Era}
		if differs == .Day && s[.Weekday] == .None {
			p.source = .Shared
			pattern_field(p, &s, .Month)
			pattern_text(p, " ")
			same += {.Month}
		}
	case differs >= .Year && s[.Year] != .None:
		same = {.Era}
	}
	for field in Date_Field {
		if field in same {
			s[field] = .None
		} else {
			shared[field] = .None
		}
	}
	p.source = .Start
	pattern_all(p, l, &s)
	p.source = .Shared
	pattern_text(p, " – ")
	p.source = .End
	pattern_all(p, l, &s)
	if differs > .Day {
		return
	}
	p.source = .Shared
	if s[.Day] != .None {
		pattern_field(p, &shared, .Year, ", ")
	} else {
		pattern_field(p, &shared, .Year, " ")
	}
	pattern_field(p, &shared, .Era, " ")
}

// -- Writing --

@(private="file", rodata)
MONTH_NAMES := [12]string {
	"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
}

@(private="file", rodata)
WEEKDAY_NAMES := [7]string{"Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"}

@(private="file", rodata)
ERA_NAMES := [2][Look]string {
	#partial {.Narrow = "B", .Short = "BC", .Long = "Before Christ"},
	#partial {.Narrow = "A", .Short = "AD", .Long = "Anno Domini"},
}

// By "dayPeriodRules" of cldr-core/supplemental/dayPeriods.json
@(private="file")
day_period :: proc "contextless" (s: ^Shown, m: ^Moment) -> string {
	hour := m.time / UNIT_NS[.Hour]
	is_even := s[.Minute] == .None || m.time % UNIT_NS[.Hour] / UNIT_NS[.Minute if s[.Second] == .None else .Second] == 0
	switch {
	case hour < 12:             return "in the morning"
	case hour == 12 && is_even: return "n" if s[.Day_Period] == .Narrow else "noon"
	case hour < 18:             return "in the afternoon"
	case hour < 21:             return "in the evening"
	}
	return "at night"
}

@(private="file")
fraction_of :: proc "contextless" (s: ^Shown, m: ^Moment) -> i64 {
	ms := m.time / UNIT_NS[.Millisecond] % 1000
	switch int(s[.Fraction]) {
	case 1: return ms / 100
	case 2: return ms / 10
	}
	return ms
}

// The names all begin with what is short for them, and that with what is narrow.
@(private="file")
name_put :: proc "contextless" (t: ^Part_Text, name: string, look: Look) {
	put_text(t, name[:1] if look == .Narrow else name[:3] if look == .Short else name)
}

@(private="file")
digits_put :: proc "contextless" (t: ^Part_Text, zero: rune, number: i64, least := 1, most := 20) {
	digits: [20]u8
	at := len(digits)
	for rest := u64(number); (rest > 0 || at > len(digits) - least) && at > len(digits) - most; rest /= 10 {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
	}
	for digit in digits[at:] {
		put_digit(t, zero, digit)
	}
}

@(private="file")
number_field_put :: proc "contextless" (t: ^Part_Text, l: ^Date_Look, number: int, look: Look) {
	if look == .Two_Digit {
		digits_put(t, l.zero, i64(number), 2, 2)
	} else {
		digits_put(t, l.zero, i64(number))
	}
}

@(private="file")
field_put :: proc "contextless" (t: ^Part_Text, l: ^Date_Look, field: Date_Field, look: Look, m: ^Moment) -> bool {
	kind: Part_Kind
	switch field {
	case .Weekday:
		kind = .Weekday
		name_put(t, WEEKDAY_NAMES[week_day(m.date) - 1], look)
	case .Era:
		kind = .Era
		put_text(t, ERA_NAMES[int(m.date.year > 0)][look])
	case .Year:
		kind = .Year
		number_field_put(t, l, m.date.year if m.date.year > 0 else 1 - m.date.year, look)
	case .Month:
		kind = .Month
		if look >= .Narrow {
			name_put(t, MONTH_NAMES[m.date.month - 1], look)
		} else {
			number_field_put(t, l, m.date.month, look)
		}
	case .Day:
		kind = .Day
		number_field_put(t, l, m.date.day, look)
	case .Day_Period:
		kind = .Day_Period
		if look == .None {
			put_text(t, "AM" if m.time < 12 * UNIT_NS[.Hour] else "PM")
		} else {
			put_text(t, day_period(&l.shown, m))
		}
	case .Hour:
		kind = .Hour
		hour := int(m.time / UNIT_NS[.Hour])
		switch l.cycle {
		case .None, .H23:
		case .H11: hour %= 12
		case .H12: hour = (hour + 11) % 12 + 1
		case .H24: hour = 24 if hour == 0 else hour
		}
		number_field_put(t, l, hour, look)
	case .Minute:
		kind = .Minute
		number_field_put(t, l, int(m.time / UNIT_NS[.Minute] % 60), look)
	case .Second:
		kind = .Second
		number_field_put(t, l, int(m.time / UNIT_NS[.Second] % 60), look)
	case .Fraction:
		kind = .Fractional_Second
		digits_put(t, l.zero, fraction_of(&l.shown, m), int(look))
	case .Zone_Name:
		kind = .Zone_Name
		burn(t.vm, 100) or_return // for going through the names
		zone_name_put(t, l.zone, m.ns, look)
	}
	return part_end(t, kind)
}

@(private)
moment_at :: proc "contextless" (l: ^Date_Look, ns: i128) -> Moment {
	return {zone_date_time(l.zone, ns), ns}
}

// One time, or a range if there are two
@(private)
date_write :: proc "contextless" (vm: ^VM, l: ^Date_Look, first: i128, last: Maybe(i128), wants_parts: bool) -> (result: Value, ok: bool) {
	a := moment_at(l, first)
	b := a
	p: Pattern
	if end, is_range := last.?; is_range {
		b = moment_at(l, end)
		if differs, found := field_differing(l, &a, &b); found {
			pattern_range(&p, l, differs)
		} else {
			p.source = .Shared
		}
	}
	if p.count == 0 {
		pattern_all(&p, l, &l.shown)
	}
	t := parts_begin(vm, wants_parts) or_return
	for &token, i in p.tokens[:p.count] {
		t.source = token.source
		if token.text == "." && (l.zero == '\u0660' || l.zero == '\u06f0') && p.tokens[i + 1].field == .Fraction {
			part_add(&t, .Literal, "\u066b") or_return
		} else if token.text != "" {
			part_add(&t, .Literal, token.text) or_return
		} else {
			field_put(&t, l, token.field, token.look, &b if token.source == .End else &a) or_return
		}
	}
	return parts_done(&t)
}
