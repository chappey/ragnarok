package tests

import "core:testing"
import "../userspace/lib/time"

@(test)
times_in_words :: proc(t: ^testing.T) {
	buffer: [time.TEXT_BYTES]u8
	night, noon := [6]u32{2026, 1, 4, 0, 5, 9}, [6]u32{2026, 12, 25, 12, 30, 0}
	testing.expect_value(t, time.clock_text(buffer[:], night, true), "00:05")
	testing.expect_value(t, time.clock_text(buffer[:], night, false), "12:05 AM")
	testing.expect_value(t, time.clock_text(buffer[:], noon, false, seconds = true), "12:30:00 PM")
	testing.expect_value(t, time.digits_text(buffer[:], {2026, 1, 4, 23, 5, 9}, false), "11:05")
	testing.expect_value(t, time.date_text(buffer[:], night), "2026-01-04")
	testing.expect_value(t, time.moment_text(buffer[:], noon, true), "2026-12-25 12:30")
	testing.expect_value(t, time.moment_text(buffer[:], {2026, 12, 25, 13, 0, 0}, false, aligned = true), "2026-12-25  1:00 PM")
	testing.expect_value(t, time.clock_text(buffer[:], night, false, aligned = true), "12:05 AM")
	testing.expect_value(t, time.day_text(buffer[:], noon), "Friday, 25 December")
	testing.expect_value(t, time.day_text(buffer[:], night, short = true), "Sun 4 Jan")
	testing.expect_value(t, len(time.day_text(buffer[:], {2026, 9, 30, 0, 0, 0})), len("Wednesday, 30 September"))
	testing.expect_value(t, time.offset_text(buffer[:], -570), "-09:30")
	testing.expect_value(t, time.offset_text(buffer[:], 0), "+00:00")
}
