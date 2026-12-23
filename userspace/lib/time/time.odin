#+vet !unused-procedures
// Dates in UTC, but for date_with_offset. All programs tell each other times as seconds since 1970.
package lib_time // core:time is in meta/ too, and no two packages can have one name

DAY    :: 86400
OTHERS :: 337 // days of all months but February
LAST   :: 253402300799 // the end of 9999

// Year, month, day, hour, minute and second. Before 1970 it is the first second of that, and after 9999 its last:
// a time may come from outside, and the years are counted one by one.
date :: proc "contextless" (seconds: i64) -> (d: [6]u32) {
	at := clamp(seconds, 0, LAST)
	days, rest := at / DAY, u32(at % DAY)
	year, month := u32(1970), u32(1)
	for days >= i64(OTHERS + days_in_month(year, 2)) {
		days -= i64(OTHERS + days_in_month(year, 2))
		year += 1
	}
	for days >= i64(days_in_month(year, month)) {
		days -= i64(days_in_month(year, month))
		month += 1
	}
	return {year, month, u32(days) + 1, rest / 3600, rest / 60 % 60, rest % 60}
}

// The other way, from year 1 on. False if there is no such date.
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

// From a time as FAT and exFAT have it on the disk, the date in the upper half; 0 if there is no such time.
// It does not know its zone.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#748-timestamp-fields
// Microsoft FAT 1.03, "Date and Time Formats"
from_packed :: proc "contextless" (t: u32) -> i64 {
	seconds, _ := from_date({1980 + t >> 25, t >> 21 & 15, t >> 16 & 31, t >> 11 & 31, t >> 5 & 63, (t & 31) * 2})
	return seconds
}

// The same, or 0 if there is no such date.
unix_from_date :: proc "contextless" (year, month, day: u32, hour: u32 = 0, min: u32 = 0, sec: u32 = 0) -> i64 {
	seconds, _ := from_date({year, month, day, hour, min, sec})
	return seconds
}

// The date where clocks show so many minutes more than UTC, or less. See date for its limits.
date_with_offset :: proc "contextless" (unix: i64, offset_min: int) -> [6]u32 {
	return date(clamp(unix, 0, LAST) + i64(offset_min) * 60)
}

// From 0, a Sunday, to 6. For dates from year 1 on; 0 if there is no such date.
weekday :: proc "contextless" (year, month, day: u32) -> u32 {
	seconds, ok := from_date({year, month, day, 0, 0, 0})
	return u32((seconds / DAY % 7 + 7 + 4) % 7) if ok else 0 // 1970 began on a Thursday
}

// In the Gregorian calendar, also before anybody used it
is_leap_year :: proc "contextless" (year: u32) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

// Those of 31 days are the odd ones up to July and the even ones from August. 0 if there is no such month.
days_in_month :: proc "contextless" (year, month: u32) -> u32 {
	switch month {
	case 2:        return 29 if is_leap_year(year) else 28
	case 1 ..= 12: return 30 + (month + month / 8) % 2
	}
	return 0
}
