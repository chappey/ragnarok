#+vet !unused-procedures
/*
Dates and times. Times are Unix time everywhere, in whole seconds, and dates are in UTC unless a comment says otherwise.

  time.odin        conversion between Unix time and dates
  text.odin        dates and times as text
  zones.odin       the cities that the user can choose from
  zone_table.odin  the time zones of the tz database
*/
package lib_time // not `time`, as meta/ also imports core:time, and package names must be unique

DAY  :: 86400 // seconds
LAST :: 253402300799 // the last second of the year 9999

@(private="file") DAYS_WITHOUT_FEBRUARY :: 337 // of a year

// Converts Unix time to year, month, day, hour, minute and second. Clamps to 1970 through 9999: the time may be untrusted,
// and the loop below takes one step per year.
date :: proc "contextless" (seconds: i64) -> (d: [6]u32) {
	at := clamp(seconds, 0, LAST)
	days, rest := at / DAY, u32(at % DAY)
	year, month := u32(1970), u32(1)
	for days >= i64(DAYS_WITHOUT_FEBRUARY + days_in_month(year, 2)) {
		days -= i64(DAYS_WITHOUT_FEBRUARY + days_in_month(year, 2))
		year += 1
	}
	for days >= i64(days_in_month(year, month)) {
		days -= i64(days_in_month(year, month))
		month += 1
	}
	return {year, month, u32(days) + 1, rest / 3600, rest / 60 % 60, rest % 60}
}

// The inverse of date, but from year 1 on. Not ok if there is no such date.
from_date :: proc "contextless" (d: [6]u32) -> (seconds: i64, ok: bool) {
	year, month, day := d[0], d[1], d[2]
	if year < 1 || month < 1 || month > 12 || day < 1 || day > days_in_month(year, month) || d[3] > 23 || d[4] > 59 || d[5] > 59 {
		return
	}
	before := i64(year) - 1
	days := before * 365 + before / 4 - before / 100 + before / 400 - 719162 // the days from year 1 to 1970
	for m in 1 ..< month {
		days += i64(days_in_month(year, m))
	}
	return (days + i64(day) - 1) * DAY + i64(d[3] * 3600 + d[4] * 60 + d[5]), true
}

// Converts a FAT or exFAT timestamp, with the date in the upper half. 0 if it is invalid. It is in local time, and does not
// say in which zone, so this takes it for UTC.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
// Microsoft FAT 1.03, "Date and Time Formats"
from_packed :: proc "contextless" (t: u32) -> i64 {
	seconds, _ := from_date({1980 + t >> 25, t >> 21 & 15, t >> 16 & 31, t >> 11 & 31, t >> 5 & 63, (t & 31) * 2})
	return seconds
}

// As from_date, but 0 if there is no such date
unix_from_date :: proc "contextless" (year, month, day: u32, hour: u32 = 0, min: u32 = 0, sec: u32 = 0) -> i64 {
	seconds, _ := from_date({year, month, day, hour, min, sec})
	return seconds
}

// The local date and time at an offset from UTC, with the limits of date
date_with_offset :: proc "contextless" (unix: i64, offset_min: int) -> [6]u32 {
	return date(clamp(unix, 0, LAST) + i64(offset_min) * 60)
}

// 0 is Sunday, 6 is Saturday. Also 0 if there is no such date.
weekday :: proc "contextless" (year, month, day: u32) -> u32 {
	seconds, ok := from_date({year, month, day, 0, 0, 0})
	return u32((seconds / DAY % 7 + 7 + 4) % 7) if ok else 0 // 1970 began on a Thursday
}

// By the rules of the Gregorian calendar, also for years before its introduction
is_leap_year :: proc "contextless" (year: u32) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

// 0 if there is no such month. Up to July the odd months have 31 days, from August on the even ones.
days_in_month :: proc "contextless" (year, month: u32) -> u32 {
	switch month {
	case 2:        return 29 if is_leap_year(year) else 28
	case 1 ..= 12: return 30 + (month + month / 8) % 2
	}
	return 0
}
