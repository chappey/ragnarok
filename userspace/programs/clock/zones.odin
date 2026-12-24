package clock

import "lib:math"
import "lib:time"

/*
Cities and what their clocks show. Knows nothing of a window. The offsets are the last line of each zone in the tz
database 2026f, https://www.iana.org/time-zones, and the rules are those that go on there ("max"): US and Canada since
2007 (file northamerica), EU since 1996 (europe), AN, AV, and AS since 2008 and NZ since 2007 (australasia). A city
without one has no daylight saving time now. This table does not learn: when a country changes its rules, its clock is
wrong by an hour until somebody changes the line here, and so is any older time.
*/

Daylight :: enum u8 {
	None,
	America, // second Sunday of March to first of November, at 2:00 as the clocks there show it
	Europe, // last Sunday of March to last of October, everywhere at 1:00 UTC
	Australia, // first Sunday of October to first of April, at 2:00 without daylight saving time
	New_Zealand, // last Sunday of September to first of April, the same
}

City :: struct {
	name:       string,
	offset_min: int, // to UTC, without daylight saving time
	daylight:   Daylight,
	shown:      bool, // until the user chooses others
}

@(rodata)
cities := [?]City { // from west to east, our choice
	{"Honolulu", -10 * 60, .None, false}, // Pacific/Honolulu
	{"Anchorage", -9 * 60, .America, false}, // America/Anchorage
	{"Los Angeles", -8 * 60, .America, true}, // America/Los_Angeles
	{"Denver", -7 * 60, .America, false}, // America/Denver
	{"Phoenix", -7 * 60, .None, false}, // America/Phoenix
	{"Mexico City", -6 * 60, .None, false}, // America/Mexico_City
	{"Chicago", -6 * 60, .America, true}, // America/Chicago
	{"Bogota", -5 * 60, .None, false}, // America/Bogota
	{"Lima", -5 * 60, .None, false}, // America/Lima
	{"Toronto", -5 * 60, .America, false}, // America/Toronto
	{"New York", -5 * 60, .America, true}, // America/New_York
	{"Halifax", -4 * 60, .America, false}, // America/Halifax
	{"St. John's", -3 * 60 - 30, .America, false}, // America/St_Johns
	{"Buenos Aires", -3 * 60, .None, false}, // America/Argentina/Buenos_Aires
	{"Sao Paulo", -3 * 60, .None, true}, // America/Sao_Paulo
	{"Reykjavik", 0, .None, false}, // Atlantic/Reykjavik
	{"UTC", 0, .None, true}, // Etc/UTC
	{"Lisbon", 0, .Europe, false}, // Europe/Lisbon
	{"Dublin", 0, .Europe, false}, // Europe/Dublin
	{"London", 0, .Europe, true}, // Europe/London
	{"Lagos", 1 * 60, .None, false}, // Africa/Lagos
	{"Madrid", 1 * 60, .Europe, false}, // Europe/Madrid
	{"Paris", 1 * 60, .Europe, false}, // Europe/Paris
	{"Amsterdam", 1 * 60, .Europe, false}, // Europe/Amsterdam
	{"Zurich", 1 * 60, .Europe, false}, // Europe/Zurich
	{"Rome", 1 * 60, .Europe, false}, // Europe/Rome
	{"Berlin", 1 * 60, .Europe, true}, // Europe/Berlin
	{"Vienna", 1 * 60, .Europe, false}, // Europe/Vienna
	{"Stockholm", 1 * 60, .Europe, false}, // Europe/Stockholm
	{"Warsaw", 1 * 60, .Europe, false}, // Europe/Warsaw
	{"Johannesburg", 2 * 60, .None, false}, // Africa/Johannesburg
	{"Athens", 2 * 60, .Europe, false}, // Europe/Athens
	{"Helsinki", 2 * 60, .Europe, false}, // Europe/Helsinki
	{"Kyiv", 2 * 60, .Europe, false}, // Europe/Kyiv
	{"Istanbul", 3 * 60, .None, false}, // Europe/Istanbul
	{"Nairobi", 3 * 60, .None, false}, // Africa/Nairobi
	{"Moscow", 3 * 60, .None, false}, // Europe/Moscow
	{"Riyadh", 3 * 60, .None, false}, // Asia/Riyadh
	{"Dubai", 4 * 60, .None, true}, // Asia/Dubai
	{"Karachi", 5 * 60, .None, false}, // Asia/Karachi
	{"Kolkata", 5 * 60 + 30, .None, true}, // Asia/Kolkata
	{"Kathmandu", 5 * 60 + 45, .None, false}, // Asia/Kathmandu
	{"Dhaka", 6 * 60, .None, false}, // Asia/Dhaka
	{"Bangkok", 7 * 60, .None, false}, // Asia/Bangkok
	{"Jakarta", 7 * 60, .None, false}, // Asia/Jakarta
	{"Singapore", 8 * 60, .None, false}, // Asia/Singapore
	{"Hong Kong", 8 * 60, .None, false}, // Asia/Hong_Kong
	{"Shanghai", 8 * 60, .None, true}, // Asia/Shanghai
	{"Perth", 8 * 60, .None, false}, // Australia/Perth
	{"Manila", 8 * 60, .None, false}, // Asia/Manila
	{"Seoul", 9 * 60, .None, false}, // Asia/Seoul
	{"Tokyo", 9 * 60, .None, true}, // Asia/Tokyo
	{"Adelaide", 9 * 60 + 30, .Australia, false}, // Australia/Adelaide
	{"Brisbane", 10 * 60, .None, false}, // Australia/Brisbane
	{"Melbourne", 10 * 60, .Australia, false}, // Australia/Melbourne
	{"Sydney", 10 * 60, .Australia, true}, // Australia/Sydney
	{"Auckland", 12 * 60, .New_Zealand, false}, // Pacific/Auckland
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
	case .New_Zealand:
		from = sunday_from(year, 9, 24) + 2 * HOUR - standard
		until = sunday_from(year, 4, 1) + 2 * HOUR - standard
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
