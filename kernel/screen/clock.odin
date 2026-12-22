package screen

import "../arch"

// The wall clock in CMOS memory, for the status bar.

@(private)
UPDATE_US :: u64(10_000) // our choice: an update takes about 2 ms

@(private)
cmos_read_reg :: proc "contextless" (reg: u8) -> u8 {
	arch.outb(0x70, reg)
	return arch.inb(0x71)
}

@(private)
bcd_to_bin :: proc "contextless" (v: u8) -> u8 {
	return (v & 0x0F) + ((v >> 4) * 10)
}

@(private)
fmt_2d :: proc "contextless" (buf: []u8, off: int, v: u8) {
	buf[off]     = u8('0' + (v / 10) % 10)
	buf[off + 1] = u8('0' + v % 10)
}

// Format CMOS hardware clock as "YYYY-MM-DD HH:MM:SS" (19 bytes)
@(private)
rtc_format_utc :: proc "contextless" (buf: []u8) -> int {
	end := arch.tsc_us() + UPDATE_US
	for (cmos_read_reg(0x0A) & 0x80) != 0 && arch.tsc_us() < end {
		arch.pause()
	}
	sec   := cmos_read_reg(0x00)
	min   := cmos_read_reg(0x02)
	hour  := cmos_read_reg(0x04)
	day   := cmos_read_reg(0x07)
	month := cmos_read_reg(0x08)
	year  := cmos_read_reg(0x09)
	reg_b := cmos_read_reg(0x0B)

	if (reg_b & 0x04) == 0 {
		sec   = bcd_to_bin(sec)
		min   = bcd_to_bin(min)
		hour  = bcd_to_bin(hour & 0x7F) | (hour & 0x80)
		day   = bcd_to_bin(day)
		month = bcd_to_bin(month)
		year  = bcd_to_bin(year)
	}
	if (reg_b & 0x02) == 0 && (hour & 0x80) != 0 {
		hour = ((hour & 0x7F) + 12) % 24
	}

	buf[0] = '2'
	buf[1] = '0'
	fmt_2d(buf, 2, year)
	buf[4] = '-'
	fmt_2d(buf, 5, month)
	buf[7] = '-'
	fmt_2d(buf, 8, day)
	buf[10] = ' '
	fmt_2d(buf, 11, hour)
	buf[13] = ':'
	fmt_2d(buf, 14, min)
	buf[16] = ':'
	fmt_2d(buf, 17, sec)
	return 19
}
