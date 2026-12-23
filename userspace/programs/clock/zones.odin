package clock

import "lib:math"
import "lib:time"

/*
Cities and what their clocks show. Knows nothing of a window. The rules are those of today, which are the lines "max"
of the tz database, https://www.iana.org/time-zones: US since 2007 (file northamerica), EU since 1996 (europe),
AN since 2008 (australasia). An older or a later time can be wrong by an hour.
*/

Daylight :: enum u8 {
	None,
	America, // second Sunday of March to first of November, at 2:00 as the clocks there show it
	Europe, // last Sunday of March to last of October, everywhere at 1:00 UTC
	Australia, // first Sunday of October to first of April, at 2:00 without daylight saving time
}

City :: struct {
	name:       string,
	offset_min: int, // to UTC, without daylight saving time
	daylight:   Daylight,
}

@(rodata)
cities := [?]City { // from west to east, our choice
	{"Los Angeles", -8 * 60, .America}, // America/Los_Angeles
	{"Chicago", -6 * 60, .America}, // America/Chicago
	{"New York", -5 * 60, .America}, // America/New_York
	{"Sao Paulo", -3 * 60, .None}, // America/Sao_Paulo
	{"UTC", 0, .None},
	{"London", 0, .Europe}, // Europe/London
	{"Berlin", 1 * 60, .Europe}, // Europe/Berlin
	{"Dubai", 4 * 60, .None}, // Asia/Dubai
	{"Kolkata", 5 * 60 + 30, .None}, // Asia/Kolkata
	{"Shanghai", 8 * 60, .None}, // Asia/Shanghai
	{"Tokyo", 9 * 60, .None}, // Asia/Tokyo
	{"Sydney", 10 * 60, .Australia}, // Australia/Sydney
}

// How many minutes the clocks there show more than UTC, or less.
city_offset :: proc "contextless" (city: City, unix: i64) -> int {
	HOUR :: 3600
	year := time.date_with_offset(unix, city.offset_min)[0]
	standard := i64(city.offset_min) * 60
	from, until: i64
	switch city.daylight {
	case .None: return city.offset_min
	case .America:
		from = sunday_from(year, 3, 8) + 2 * HOUR - standard
		until = sunday_from(year, 11, 1) + 1 * HOUR - standard
	case .Europe:
		from = sunday_from(year, 3, 25) + 1 * HOUR
		until = sunday_from(year, 10, 25) + 1 * HOUR
	case .Australia:
		from = sunday_from(year, 10, 1) + 2 * HOUR - standard
		until = sunday_from(year, 4, 1) + 2 * HOUR - standard
	}
	// In the south it goes over the end of the year.
	saves := unix >= from && unix < until if from < until else unix >= from || unix < until
	return city.offset_min + (60 if saves else 0)
}

// The beginning of the first Sunday that is not before that day, as if it were in UTC.
@(private="file")
sunday_from :: proc "contextless" (year, month, day: u32) -> i64 {
	return time.unix_from_date(year, month, day + (7 - time.weekday(year, month, day)) % 7)
}

// How many days later the date is at one offset than at another: -1, 0 or 1.
day_difference :: proc "contextless" (unix: i64, there_min, here_min: int) -> int {
	there := math.floor_div(unix + i64(there_min) * 60, time.DAY)
	return int(there - math.floor_div(unix + i64(here_min) * 60, time.DAY))
}
