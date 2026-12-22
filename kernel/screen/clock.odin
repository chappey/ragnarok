package screen

import "../arch"
import "../thread"

// The wall clock for the status bar: read from CMOS once, then carried on by the TSC.

@(private)
UPDATE_US :: u64(10_000) // our choice: an update takes about 2 ms

@(private)
g_clock_start: u64 // seconds from 2000 to the start of the TSC clock

@(private)
cmos_read :: proc "contextless" (register: u8) -> u8 {
	arch.outb(0x70, register)
	return arch.inb(0x71)
}

// Days from the start of 2000 to the first of a month. Holds until 2099.
@(private)
days_before :: proc "contextless" (year, month: u64) -> u64 {
	@(static, rodata) before := [12]u64{0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334}
	days := year * 365 + (year + 3) / 4 + before[month - 1]
	return days + 1 if year % 4 == 0 && month > 2 else days
}

@(private)
clock_init :: proc "contextless" () {
	end := arch.tsc_us() + UPDATE_US
	for cmos_read(0x0A) & 0x80 != 0 && arch.tsc_us() < end {
		arch.pause()
	}
	fields: [6]u64 // second, minute, hour, day, month, year
	@(static, rodata) registers := [6]u8{0x00, 0x02, 0x04, 0x07, 0x08, 0x09}
	mode := cmos_read(0x0B)
	afternoon := false
	for register, i in registers {
		value := cmos_read(register)
		if i == 2 && mode & 2 == 0 { // a 12 hour clock
			afternoon = value & 0x80 != 0
			value &= 0x7F
		}
		if mode & 4 == 0 { // binary coded decimal
			value = value & 0xF + (value >> 4) * 10
		}
		fields[i] = u64(value)
	}
	if mode & 2 == 0 {
		fields[2] = fields[2] % 12 + (12 if afternoon else 0)
	}
	if fields[3] < 1 || fields[3] > 31 || fields[4] < 1 || fields[4] > 12 || fields[5] > 99 {
		return // no clock worth showing: count from 2000
	}
	days := days_before(fields[5], fields[4]) + fields[3] - 1
	g_clock_start = ((days * 24 + fields[2]) * 60 + fields[1]) * 60 + fields[0] - arch.tsc_us() / 1_000_000
}

// Seconds from 1970 to the start of the TSC clock
clock_unix_start :: proc "contextless" () -> i64 {
	return i64(g_clock_start) + (30 * 365 + 7) * 24 * 60 * 60
}

// Shows each second as it begins.
@(private)
clock_run :: proc "contextless" () -> ! {
	for {
		thread.sleep_until((arch.tsc_us() / 1_000_000 + 1) * 1_000_000)
		con_flush()
	}
}

// Year, month, day, hour, minute and second, in UTC
clock_date :: proc "contextless" () -> [6]u32 {
	seconds := g_clock_start + arch.tsc_us() / 1_000_000
	days := seconds / 86400
	year := days / 366 // at most one too few
	for days_before(year + 1, 1) <= days {
		year += 1
	}
	month := u64(12)
	for days_before(year, month) > days {
		month -= 1
	}
	day := days - days_before(year, month) + 1
	return {2000 + u32(year), u32(month), u32(day), u32(seconds / 3600 % 24), u32(seconds / 60 % 60), u32(seconds % 60)}
}

// "YYYY-MM-DD HH:MM:SS"
@(private)
clock_format :: proc "contextless" (out: ^[19]u8) {
	copy(out[:], "2000-00-00 00:00:00")
	for value, i in clock_date() {
		out[2 + 3 * i] = '0' + u8(value / 10 % 10)
		out[3 + 3 * i] = '0' + u8(value % 10)
	}
}
