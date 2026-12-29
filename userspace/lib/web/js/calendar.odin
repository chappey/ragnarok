#+vet !unused-procedures
package js

import "lib:math"

/*
The calendars of Temporal: https://tc39.es/proposal-temporal/#sec-temporal-calendar-abstract-ops
and what is theirs alone: https://tc39.es/proposal-intl-era-monthcode/

A calendar is here what `year_make` says of each of its years: the day on which it begins, and how long its months are. All
others follow from that in the same way for each calendar. Only iso8601 has its own arithmetic, in temporal_math.odin.

A month has a number, which counts from the first one of its year, and a code, which stays the same from year to year. They
differ after a leap month, as that has the code of the one before it and an L. Nothing here runs a script.
*/

@(private)
Calendar :: enum u8 {
	Iso8601, // the zero value, which all have that ask for no other
	Buddhist,
	Chinese,
	Coptic,
	Dangi,
	Ethioaa,
	Ethiopic,
	Gregory,
	Hebrew,
	Indian,
	Islamic_Civil,
	Islamic_Tbla,
	Islamic_Umalqura,
	Japanese,
	Persian,
	Roc,
}

// https://tc39.es/proposal-intl-era-monthcode/#table-calendar-types
@(private, rodata)
CALENDAR_IDS := [Calendar]string {
	.Iso8601 = "iso8601", .Buddhist = "buddhist", .Chinese = "chinese", .Coptic = "coptic", .Dangi = "dangi", .Ethioaa = "ethioaa",
	.Ethiopic = "ethiopic", .Gregory = "gregory", .Hebrew = "hebrew", .Indian = "indian", .Islamic_Civil = "islamic-civil",
	.Islamic_Tbla = "islamic-tbla", .Islamic_Umalqura = "islamic-umalqura", .Japanese = "japanese", .Persian = "persian", .Roc = "roc",
}

@(private="file") Calendars :: bit_set[Calendar; u16]

@(private="file") LUNISOLAR :: Calendars{.Chinese, .Dangi, .Hebrew} // A leap year has a month more.
@(private="file") ISLAMIC   :: Calendars{.Islamic_Civil, .Islamic_Tbla, .Islamic_Umalqura}
@(private="file") THIRTEEN  :: Calendars{.Coptic, .Ethioaa, .Ethiopic} // 12 months of 30 days, and what is left of the year

// By its name in any case, or an older one that means the same.
// https://tc39.es/proposal-temporal/#sec-temporal-canonicalizecalendar
@(private)
calendar_find :: proc "contextless" (id: string) -> (calendar: Calendar, found: bool) {
	for name, each in CALENDAR_IDS {
		if is_same_word(id, name) {
			return each, true
		}
	}
	switch {
	case is_same_word(id, "islamicc"):            return .Islamic_Civil, true
	case is_same_word(id, "ethiopic-amete-alem"): return .Ethioaa, true
	}
	return
}

// -- Eras --

// https://tc39.es/proposal-intl-era-monthcode/#table-eras
@(private="file")
Era :: struct {
	calendar:    Calendar,
	name, alias: string,
	base:        int, // the year before its first one
	is_backward: bool, // and then the years are counted down from `base`
	least:       int, // the first year that is written with it
	from:        Iso_Date, // the first day, if that is not the first one of a year
}

@(private="file") ANY_YEAR :: min(int)

// Those of a calendar are together, the latest first.
@(private="file", rodata)
ERAS := [?]Era {
	{calendar = .Buddhist, name = "be", least = ANY_YEAR},
	{calendar = .Coptic, name = "am", least = ANY_YEAR},
	{calendar = .Ethioaa, name = "aa", least = ANY_YEAR},
	{calendar = .Ethiopic, name = "am", least = 1},
	{calendar = .Ethiopic, name = "aa", base = -5500, least = ANY_YEAR},
	{calendar = .Gregory, name = "ce", alias = "ad", least = 1},
	{calendar = .Gregory, name = "bce", alias = "bc", base = 1, is_backward = true, least = ANY_YEAR},
	{calendar = .Hebrew, name = "am", least = ANY_YEAR},
	{calendar = .Indian, name = "shaka", least = ANY_YEAR},
	{calendar = .Islamic_Civil, name = "ah", least = 1},
	{calendar = .Islamic_Civil, name = "bh", base = 1, is_backward = true, least = ANY_YEAR},
	{calendar = .Islamic_Tbla, name = "ah", least = 1},
	{calendar = .Islamic_Tbla, name = "bh", base = 1, is_backward = true, least = ANY_YEAR},
	{calendar = .Islamic_Umalqura, name = "ah", least = 1},
	{calendar = .Islamic_Umalqura, name = "bh", base = 1, is_backward = true, least = ANY_YEAR},
	{calendar = .Japanese, name = "reiwa", base = 2018, least = 2019, from = {2019, 5, 1}},
	{calendar = .Japanese, name = "heisei", base = 1988, least = 1989, from = {1989, 1, 8}},
	{calendar = .Japanese, name = "showa", base = 1925, least = 1926, from = {1926, 12, 25}},
	{calendar = .Japanese, name = "taisho", base = 1911, least = 1912, from = {1912, 7, 30}},
	{calendar = .Japanese, name = "meiji", base = 1867, least = 1873}, // Before 1873 Japan had another calendar.
	{calendar = .Japanese, name = "ce", alias = "ad", least = 1},
	{calendar = .Japanese, name = "bce", alias = "bc", base = 1, is_backward = true, least = ANY_YEAR},
	{calendar = .Persian, name = "ap", least = ANY_YEAR},
	{calendar = .Roc, name = "roc", least = 1},
	{calendar = .Roc, name = "broc", base = 1, is_backward = true, least = ANY_YEAR},
}

// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-calendarsupportsera
@(private)
calendar_has_eras :: proc "contextless" (calendar: Calendar) -> bool {
	return calendar not_in Calendars{.Iso8601, .Chinese, .Dangi}
}

// The place of an era in the table, or -1 if the calendar has none of that name.
// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-canonicalizeeraincalendar
@(private)
era_find :: proc "contextless" (calendar: Calendar, name: Value) -> int {
	for &era, i in ERAS {
		if era.calendar == calendar && (text_index(name, {era.name}) == 0 || era.alias != "" && text_index(name, {era.alias}) == 0) {
			return i
		}
	}
	return -1
}

// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-calendardatearithmeticyearforerayear
@(private)
era_year :: proc "contextless" (index, number: int) -> int {
	era := &ERAS[index]
	return era.base - number if era.is_backward else era.base + number
}

// The era of a date, and which of its years that is. Without a name if the calendar has none.
@(private)
era_of :: proc "contextless" (calendar: Calendar, d: Iso_Date, year: int) -> (name: string, number: int) {
	for &era in ERAS {
		if era.calendar == calendar && year >= era.least && (era.from == {} || date_order(d, era.from) >= 0) {
			return era.name, era.base - year if era.is_backward else year - era.base
		}
	}
	return
}

// -- Years --

@(private) YEAR_MOST :: 300_000 // our choice: no date that Temporal has is in a year as far from 0 in any calendar

@(private="file") MONTHS_MOST :: 13

@(private)
Calendar_Year :: struct {
	start:   int, // its first day, since 1970
	days:    int,
	months:  int,
	leap:    int, // the number of the month that other years do not have, or 0
	is_leap: bool,
	lengths: [MONTHS_MOST]int, // of its months
}

@(private="file") COPTIC_ONE   :: -615_558 // the first day of the year 1: the 29th of August 284 in the Julian calendar
@(private="file") ETHIOPIC_ONE :: -716_367 // 29 August 8
@(private="file") PERSIAN_ONE  :: -492_268 // 19 March 622
@(private="file") ISLAMIC_ONE  :: -492_148 // 16 July 622, a Friday
@(private="file") HEBREW_ONE   :: -2_092_590 // 7 October 3761 BC

@(private="file") INDIAN_AHEAD :: 78 // years that iso8601 is ahead

@(private="file") LUNAR_FIRST    :: 1900 // of the tables
@(private="file") UMALQURA_FIRST :: 1300

// How far the years of these are ahead of those of iso8601, which they share all else with
@(private="file")
year_ahead :: proc "contextless" (calendar: Calendar) -> (years: int, is_alike: bool) {
	#partial switch calendar {
	case .Iso8601, .Gregory, .Japanese: return 0, true
	case .Buddhist:                     return 543, true
	case .Roc:                          return -1911, true
	}
	return
}

@(private)
year_make :: proc "contextless" (calendar: Calendar, year: int) -> (y: Calendar_Year) {
	y.months = 12
	switch calendar {
	case .Iso8601, .Gregory, .Japanese, .Buddhist, .Roc:
		ahead, _ := year_ahead(calendar)
		y.start = date_days({year - ahead, 1, 1})
		for &length, i in y.lengths[:12] {
			length = month_days(year - ahead, i + 1)
		}
	case .Coptic, .Ethiopic, .Ethioaa:
		y.months = 13
		since := year - 5500 if calendar == .Ethioaa else year
		y.start = (COPTIC_ONE if calendar == .Coptic else ETHIOPIC_ONE) + (since - 1) * 365 + math.floor_div(since, 4)
		for &length in y.lengths[:12] {
			length = 30
		}
		y.lengths[12] = 6 if since & 3 == 3 else 5
	case .Indian:
		has_more := is_leap_year(year + INDIAN_AHEAD)
		y.start = date_days({year + INDIAN_AHEAD, 3, 21 if has_more else 22})
		for &length, i in y.lengths[:12] {
			length = 31 if i > 0 && i < 6 || i == 0 && has_more else 30
		}
	case .Persian:
		y.start = persian_start(year)
		for &length, i in y.lengths[:11] {
			length = 31 if i < 6 else 30
		}
		y.lengths[11] = persian_start(year + 1) - y.start - 336
	case .Islamic_Civil, .Islamic_Tbla:
		islamic_make(&y, year)
		if calendar == .Islamic_Tbla {
			y.start -= 1 // It counts from the Thursday.
		}
	case .Islamic_Umalqura:
		islamic_make(&y, year)
		if at := year - UMALQURA_FIRST; at >= 0 && at < len(UMALQURA_YEARS) {
			bits := int(UMALQURA_YEARS[at])
			y.start += bits >> 12 - 1
			lengths_unpack(&y, bits)
		}
	case .Hebrew: hebrew_make(&y, year)
	case .Chinese, .Dangi:
		table := CHINESE_YEARS[:] if calendar == .Chinese else DANGI_YEARS[:]
		if at := year - LUNAR_FIRST; at >= 0 && at < len(table) {
			bits := int(table[at])
			y.start = date_days({year, 1, 1}) + bits >> 17
			y.leap = bits >> 13 & 0xF
			y.months = 13 if y.leap != 0 else 12
			lengths_unpack(&y, bits)
		} else {
			// Until 1900 Korea had the calendar of China too, where the sun over Beijing said what time it was.
			chinese_make(&y, year, 27_940 if year < LUNAR_FIRST else 8 * 3600 if calendar == .Chinese else 9 * 3600)
		}
	}
	for length in y.lengths {
		y.days += length
	}
	y.is_leap = y.leap != 0 if calendar in LUNISOLAR else y.days == 355 || y.days == 366
	return y
}

// A bit for each month, which is set if that has 30 days and not 29
@(private="file")
lengths_unpack :: proc "contextless" (y: ^Calendar_Year, bits: int) {
	for &length, i in y.lengths[:y.months] {
		length = 29 + bits >> uint(i) & 1
	}
}

// Eight years of 33 are longer, but for a while the sky, by which the calendar goes, does not quite agree with that.
@(private="file")
persian_start :: proc "contextless" (year: int) -> int {
	start := PERSIAN_ONE + (year - 1) * 365 + math.floor_div(year * 8 + 21, 33)
	if year >= int(PERSIAN_EARLY_YEARS[0]) && year <= int(PERSIAN_EARLY_YEARS[len(PERSIAN_EARLY_YEARS) - 1]) {
		for early in PERSIAN_EARLY_YEARS {
			if int(early) == year {
				return start - 1
			}
		}
	}
	return start
}

// The one that counts, from the Friday: 11 of 30 years are longer.
@(private="file")
islamic_make :: proc "contextless" (y: ^Calendar_Year, year: int) {
	start :: proc "contextless" (year: int) -> int {
		return ISLAMIC_ONE + (year - 1) * 354 + math.floor_div(year * 11 + 3, 30)
	}
	y.start = start(year)
	for &length, i in y.lengths[:12] {
		length = 30 - i & 1
	}
	y.lengths[11] = start(year + 1) - y.start - 325
}

// Time is counted in parts here, of which an hour has 1080.
@(private="file") HEBREW_DAY   :: 24 * 1080
@(private="file") HEBREW_MONTH :: 29 * HEBREW_DAY + 13_753

@(private="file")
hebrew_make :: proc "contextless" (y: ^Calendar_Year, year: int) {
	// The day of the new moon that a year begins with, or the one after it if that would be a Sunday, a Wednesday or a Friday
	new_moon :: proc "contextless" (year: int) -> int {
		FIRST :: 12_084 // when the first new moon was, and six hours more, as one after noon counts for the next day
		months := math.floor_div(year * 235 - 234, 19)
		day := math.floor_div(months * HEBREW_MONTH + FIRST, HEBREW_DAY)
		return day + 1 if (day + 1) * 3 - math.floor_div((day + 1) * 3, 7) * 7 < 3 else day
	}
	// Later by a day or two if the year or the one before it had a length that there is not
	start :: proc "contextless" (year: int) -> int {
		before, this, after := new_moon(year - 1), new_moon(year), new_moon(year + 1)
		return HEBREW_ONE + this + (2 if after - this == 356 else 1 if this - before == 382 else 0)
	}
	y.start = start(year)
	days := start(year + 1) - y.start
	if days > 355 {
		y.months, y.leap = 13, 6
	}
	month: int
	for number in 1 ..= 12 {
		length := 30 if number & 1 != 0 else 29
		switch number {
		case 2: length = 30 if days % 10 == 5 else 29
		case 3: length = 29 if days % 10 == 3 else 30
		case 6:
			if y.leap != 0 {
				y.lengths[month] = 30
				month += 1
			}
		}
		y.lengths[month] = length
		month += 1
	}
}

@(private="file") MS_PER_DAY :: 86_400_000

@(private="file") SYNODIC :: 295_305_888_531 // from one new moon to the next, in 10^-10 days

/*
A year that is in no table, as nobody has announced it, or as the calendar had other rules then. The sun and the moon move
evenly here, which the calendar took for granted until 1645: a month begins on the day of a new moon, and one without any of
the 12 points of the sun that are the middle of a month is a leap month. Points and years are as long as those of iso8601, so that
the two calendars stay together in any year. `seconds_ahead` is how far the clocks are ahead of UTC.
https://en.wikipedia.org/wiki/Chinese_calendar#Solar_terms
*/
@(private="file")
chinese_make :: proc "contextless" (y: ^Calendar_Year, year, seconds_ahead: int) {
	YEAR     :: 146_097 * MS_PER_DAY / 400
	POINT    :: YEAR / 12
	MONTH    :: SYNODIC * (MS_PER_DAY / 10_000) / 1_000_000
	SOLSTICE :: 10_947 * MS_PER_DAY + (7 * 60 + 44) * 60_000 // 22 December 1999, 7:44 in UTC
	NEW_MOON :: 10_962 * MS_PER_DAY + (18 * 60 + 14) * 60_000 // 6 January 2000, 18:14

	// The last one of what repeats that is not after a day
	last_until :: proc "contextless" (day, one, length: int) -> int {
		return one + math.floor_div((day + 1) * MS_PER_DAY - 1 - one, length) * length
	}
	day_of :: proc "contextless" (ms: int) -> int {
		return math.floor_div(ms, MS_PER_DAY)
	}

	ahead := seconds_ahead * 1000
	point := last_until(date_days({year, 1, 1}) - 1, SOLSTICE + ahead, YEAR)
	moon := last_until(day_of(point), NEW_MOON + ahead, MONTH)
	has_leap: bool // since the last solstice
	y.months = 0
	// The month with the solstice is the 11th of the year before.
	number := -2
	for {
		next := moon + MONTH
		is_leap := !has_leap && day_of(next) <= day_of(point)
		if number >= 12 && !is_leap {
			return
		}
		if number > 0 || number == 0 && !is_leap { // A leap month before the first one is still of the year before.
			if y.months == 0 {
				y.start = day_of(moon)
			}
			y.lengths[y.months] = day_of(next) - day_of(moon)
			y.months += 1
			if is_leap {
				y.leap = y.months
			}
		}
		if is_leap {
			has_leap = true
		} else {
			number += 1
			point += POINT
		}
		moon = next
	}
}

// -- Months --

@(private)
Month_Code :: struct {
	number:  int,
	is_leap: bool,
}

// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-isvalidmonthcodeforcalendar
@(private)
month_code_check :: proc "contextless" (vm: ^VM, calendar: Calendar, code: Month_Code) -> bool {
	is_right: bool
	if code.is_leap {
		is_right = code.number == 5 if calendar == .Hebrew else calendar in LUNISOLAR && code.number >= 1 && code.number <= 12
	} else {
		is_right = code.number >= 1 && code.number <= (13 if calendar in THIRTEEN else 12)
	}
	return is_right || throw_range(vm, "There is no such month in the calendar %s", CALENDAR_IDS[calendar])
}

@(private)
month_code :: proc "contextless" (y: ^Calendar_Year, month: int) -> Month_Code {
	return {month - 1, month == y.leap} if y.leap != 0 && month >= y.leap else {month, false}
}

// The number of the month with a code. If the year does not have it, that is the one that people then take for it: in the Hebrew
// calendar Adar for the first Adar, and else the one before it.
// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-constrainmonthcode
// https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-monthcodetoordinal
@(private)
month_find :: proc "contextless" (calendar: Calendar, y: ^Calendar_Year, code: Month_Code) -> (month: int, found: bool) {
	if code.is_leap {
		if y.leap == code.number + 1 {
			return y.leap, true
		}
		common, _ := month_find(calendar, y, {code.number + 1 if calendar == .Hebrew else code.number, false})
		return common, false
	}
	return code.number + 1 if y.leap != 0 && code.number >= y.leap else code.number, true
}

@(private)
month_find_checked :: proc "contextless" (vm: ^VM, calendar: Calendar, y: ^Calendar_Year, code: Month_Code, rejects: bool) -> (month: int, ok: bool) {
	found: bool
	month, found = month_find(calendar, y, code)
	return month, found || !rejects || throw_range(vm, "The year has no such month")
}

// Months from the start of the year 0 to that of another. A new year is never more than a few days away from a new moon, so the
// months of a lunisolar calendar can be told from the days.
@(private="file")
months_until :: proc "contextless" (calendar: Calendar, year: int) -> int {
	if calendar not_in LUNISOLAR {
		return year * (13 if calendar in THIRTEEN else 12)
	}
	zero, y := year_make(calendar, 0), year_make(calendar, year)
	days := y.start - zero.start
	if calendar == .Hebrew {
		return math.floor_div(days * HEBREW_DAY + HEBREW_MONTH / 2, HEBREW_MONTH)
	}
	return math.floor_div(days * 10_000_000_000 + SYNODIC / 2, SYNODIC)
}

// The way back
@(private="file")
months_split :: proc "contextless" (calendar: Calendar, months: int) -> (year, month: int) {
	if calendar not_in LUNISOLAR {
		size := 13 if calendar in THIRTEEN else 12
		year = math.floor_div(months, size)
		return year, months - year * size + 1
	}
	year = math.floor_div(months * 19, 235) // Seven years of 19 have a month more. Far from 0 this is off by a few years.
	first := months_until(calendar, year)
	for first > months {
		year -= 1
		first = months_until(calendar, year)
	}
	for {
		next := months_until(calendar, year + 1)
		if next > months {
			return year, months - first + 1
		}
		year, first = year + 1, next
	}
}

// -- Dates --

@(private)
Calendar_Date :: struct {
	using of:         Calendar_Year,
	year, month, day: int,
	code:             Month_Code,
}

// https://tc39.es/proposal-temporal/#sec-temporal-calendarisotodate
@(private)
calendar_date :: proc "contextless" (calendar: Calendar, d: Iso_Date) -> (c: Calendar_Date) {
	if ahead, is_alike := year_ahead(calendar); is_alike {
		return {year_make(calendar, d.year + ahead), d.year + ahead, d.month, d.day, {d.month, false}}
	}
	days := date_days(d)
	c.year = d.year
	if calendar not_in (Calendars{.Chinese, .Dangi}) {
		zero := year_make(calendar, 0)
		// So many years have so many days, or almost.
		c.year = math.floor_div((days - zero.start) * 30, 10_631) if calendar in ISLAMIC else math.floor_div((days - zero.start) * 400, 146_097)
	}
	c.of = year_make(calendar, c.year)
	for days < c.start {
		c.year -= 1
		c.of = year_make(calendar, c.year)
	}
	for days >= c.start + c.days {
		c.year += 1
		c.of = year_make(calendar, c.year)
	}
	c.month, c.day = 1, days - c.start + 1
	for c.day > c.lengths[c.month - 1] {
		c.day -= c.lengths[c.month - 1]
		c.month += 1
	}
	c.code = month_code(&c.of, c.month)
	return c
}

// The day of a date that exists, since 1970
@(private)
year_day_at :: proc "contextless" (y: ^Calendar_Year, month, day: int) -> int {
	days := y.start + day - 1
	for length in y.lengths[:month - 1] {
		days += length
	}
	return days
}

// The first day of the month that a date is in
@(private)
month_first :: proc "contextless" (calendar: Calendar, d: Iso_Date) -> Iso_Date {
	return days_date(date_days(d) + 1 - calendar_date(calendar, d).day)
}

@(private)
calendar_year_check :: proc "contextless" (vm: ^VM, year: int) -> bool {
	return abs(year) <= YEAR_MOST || throw_range(vm, "The date is out of range")
}

// A day of a month, or the last one if it is after that
@(private)
calendar_regulate :: proc "contextless" (vm: ^VM, y: ^Calendar_Year, month, day: int, rejects: bool) -> (m, d: int, ok: bool) {
	m = min(month, y.months)
	d = min(day, y.lengths[m - 1])
	return m, d, !rejects || m == month && d == day || throw_range(vm, "There is no such date")
}

// The sum may be out of range, but not far.
// https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisodateadd
@(private)
calendar_add :: proc "contextless" (vm: ^VM, calendar: Calendar, d: Iso_Date, s: Date_Span, rejects: bool) -> (days: int, ok: bool) {
	from := calendar_date(calendar, d)
	year := from.year + s.years
	calendar_year_check(vm, year) or_return
	y := year_make(calendar, year)
	month := month_find_checked(vm, calendar, &y, from.code, rejects) or_return
	if s.months != 0 {
		calendar_year_check(vm, s.months / MONTHS_MOST) or_return
		year, month = months_split(calendar, months_until(calendar, year) + month - 1 + s.months)
		calendar_year_check(vm, year) or_return
		y = year_make(calendar, year)
	}
	_, day := calendar_regulate(vm, &y, month, from.day, rejects) or_return
	return year_day_at(&y, month, day) + s.weeks * 7 + s.days, true
}

/*
Years and months between two dates that differ, and the days that are left. As with `date_until` the counts are known but for
one, which the day of the month may take away.
https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisodateuntil
https://tc39.es/proposal-intl-era-monthcode/#sec-temporal-nonisodatesurpasses
*/
@(private)
calendar_until :: proc "contextless" (calendar: Calendar, one, two: Iso_Date, largest: Unit) -> (s: Date_Span) {
	sign := date_order(two, one)
	from, to := calendar_date(calendar, one), calendar_date(calendar, two)
	year, month, y := from.year, from.month, from.of
	if largest == .Year {
		for s.years = to.year - from.year; s.years != 0; s.years -= sign {
			year = from.year + s.years
			y = year_make(calendar, year)
			month, _ = month_find(calendar, &y, from.code)
			if year != to.year {
				break
			}
			// A leap month that the year does not have is after the month before it, even if both have the same number then.
			code := (from.code.number - to.code.number) * 2 + int(from.code.is_leap) - int(to.code.is_leap)
			is_day_later := (from.day - to.day) * sign > 0
			if code * sign < 0 || code == 0 && !is_day_later {
				if (month - to.month) * sign < 0 || month == to.month && !is_day_later {
					break
				}
			}
		}
		if s.years == 0 {
			year, month, y = from.year, from.month, from.of
		}
	}
	first := months_until(calendar, year) + month - 1
	s.months = months_until(calendar, to.year) + to.month - 1 - first
	if s.months != 0 {
		if (from.day - to.day) * sign > 0 {
			s.months -= sign
		}
		year, month = months_split(calendar, first + s.months)
		y = year_make(calendar, year)
	}
	s.days = date_days(two) - year_day_at(&y, month, min(from.day, y.lengths[month - 1]))
	return s
}

// -- Months and days without a year --

// The years of iso8601 that a month and a day of the Chinese and the Korean calendar are kept in: up to the 29th, and for the
// 30th. All months have both but for leap months, which have 0 where none is known.
// https://tc39.es/proposal-intl-era-monthcode/#chinese-dangi-iso-reference-years
@(private="file", rodata)
REFERENCE_30 := [12]int{1970, 1972, 1966, 1970, 1972, 1971, 1972, 1971, 1972, 1972, 1970, 1972}
@(private="file", rodata)
REFERENCE_LEAP := [12]int{0, 1947, 1966, 1963, 1971, 1960, 1968, 1957, 2014, 1984, 2033, 0}
@(private="file", rodata)
REFERENCE_LEAP_30 := [12]int{0, 0, 1955, 1944, 1952, 1941, 1938, 0, 0, 0, 0, 0}

@(private="file")
lunar_reference :: proc "contextless" (calendar: Calendar, code: Month_Code, day: int) -> int {
	at := code.number - 1
	switch {
	case code == {11, true} && day > 10 && day < 30:            return 2034 // where the month goes on
	case code == {3, false} && day == 30 && calendar == .Dangi: return 1968
	case code.is_leap:                                          return REFERENCE_LEAP[at] if day < 30 else REFERENCE_LEAP_30[at]
	}
	return REFERENCE_YEAR if day < 30 else REFERENCE_30[at]
}

// The date that stands for a month and a day: the last one until the end of 1972, but for some of the two calendars above.
// `day` may be more than any month has.
// https://tc39.es/proposal-intl-era-monthcode/#sup-temporal-nonisomonthdaytoisoreferencedate
@(private)
calendar_reference :: proc "contextless" (vm: ^VM, calendar: Calendar, code: Month_Code, day: int, rejects: bool) -> (d: Iso_Date, ok: bool) {
	YEARS :: 50 // our choice: in so many years each month was there with all the days that it can have
	code, day := code, day
	is_lunar := calendar == .Chinese || calendar == .Dangi
	last := Iso_Date{REFERENCE_YEAR, 12, 31}
	most := 30
	if !is_lunar {
		most = 0
		newest := calendar_date(calendar, last).year
		for year in newest - YEARS ..= newest {
			y := year_make(calendar, year)
			if month, found := month_find(calendar, &y, code); found {
				most = max(most, y.lengths[month - 1])
			}
		}
	}
	if day > most && rejects {
		return d, throw_range(vm, "There is no such date")
	}
	day = min(day, most)
	if is_lunar {
		last.year = lunar_reference(calendar, code, day)
		if last.year == 0 {
			if rejects {
				return d, throw_range(vm, "There is no such date")
			}
			code.is_leap = false
			last.year = lunar_reference(calendar, code, day)
		}
	}
	newest := calendar_date(calendar, last).year
	for year := newest; year >= newest - YEARS; year -= 1 {
		y := year_make(calendar, year)
		month := month_find(calendar, &y, code) or_continue
		if day > y.lengths[month - 1] {
			continue
		}
		if days := year_day_at(&y, month, day); days <= date_days(last) {
			return days_date(days), true
		}
	}
	return d, throw_range(vm, "There is no such date")
}
