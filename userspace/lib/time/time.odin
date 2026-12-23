#+vet !unused-procedures
// Dates in UTC. All programs tell each other times as seconds since 1970.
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
	for days >= OTHERS + month_days(year, 2) {
		days -= OTHERS + month_days(year, 2)
		year += 1
	}
	for days >= month_days(year, month) {
		days -= month_days(year, month)
		month += 1
	}
	return {year, month, u32(days) + 1, rest / 3600, rest / 60 % 60, rest % 60}
}

// The other way, from year 1 on. False if there is no such date.
from_date :: proc "contextless" (d: [6]u32) -> (seconds: i64, ok: bool) {
	year, month, day := d[0], d[1], d[2]
	if year < 1 || month < 1 || month > 12 || day < 1 || i64(day) > month_days(year, month) || d[3] > 23 || d[4] > 59 || d[5] > 59 {
		return
	}
	before := i64(year) - 1
	days := before * 365 + before / 4 - before / 100 + before / 400 - 719162 // the days from year 1 to 1970
	for m in 1 ..< month {
		days += month_days(year, m)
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


// Those of 31 days are the odd ones up to July and the even ones from August.
@(private)
month_days :: proc "contextless" (year, month: u32) -> i64 {
	if month != 2 {
		return i64(30 + (month + month / 8) % 2)
	}
	return 29 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) else 28
}
