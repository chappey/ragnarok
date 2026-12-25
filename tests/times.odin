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

// One second before and at each change of the clock. Worked out by hand from the rules.
@(test)
summer_time :: proc(t: ^testing.T) {
	Case :: struct {
		city:          string,
		at:            [6]u32, // UTC
		before, after: int, // minutes
	}
	for c in ([]Case {
		{"Berlin", {2026, 3, 29, 1, 0, 0}, 60, 120},
		{"berlin", {2026, 10, 25, 1, 0, 0}, 120, 60},
		{"New York", {2026, 3, 8, 7, 0, 0}, -300, -240},
		{"New York", {2026, 11, 1, 6, 0, 0}, -240, -300},
		{"Sydney", {2026, 4, 4, 16, 0, 0}, 660, 600},
		{"Auckland", {2026, 9, 26, 14, 0, 0}, 720, 780},
		{"Kolkata", {2026, 3, 29, 1, 0, 0}, 330, 330},
	}) {
		at, found := time.city_find(c.city)
		testing.expect(t, found)
		unix, _ := time.from_date(c.at)
		testing.expect_value(t, time.city_offset(time.CITIES[at], unix - 1), c.before)
		testing.expect_value(t, time.city_offset(time.CITIES[at], unix), c.after)
	}
	_, found := time.city_find("Atlantis")
	testing.expect(t, !found)
	for city in time.CITIES {
		_, has_zone := time.zone_find(city.zone)
		testing.expectf(t, has_zone, "%s has the zone %s, which is none", city.name, city.zone)
	}
}

// `odin run meta -- zones` checks every change of every zone, so this is about names and what a table cannot say.
@(test)
time_zones :: proc(t: ^testing.T) {
	zone :: proc(t: ^testing.T, name: string) -> int {
		index, found := time.zone_find(name)
		testing.expectf(t, found, "there is no %s", name)
		return index
	}
	at :: proc(d: [6]u32) -> i64 {
		seconds, _ := time.from_date(d)
		return seconds
	}
	HOUR :: 3600

	// Any case is right, and a link keeps its name. Two countries are two places, though the clocks are the same.
	testing.expect_value(t, time.zone_name(zone(t, "EUROPE/kiev")), "Europe/Kiev")
	testing.expect_value(t, time.zone_primary(zone(t, "Europe/Kiev")), zone(t, "Europe/Kyiv"))
	testing.expect_value(t, time.zone_primary(zone(t, "Europe/Amsterdam")), zone(t, "Europe/Amsterdam"))
	testing.expect_value(t, time.zone_primary(zone(t, "Atlantic/Jan_Mayen")), zone(t, "Arctic/Longyearbyen"))
	testing.expect_value(t, time.zone_primary(zone(t, "Etc/Greenwich")), zone(t, "UTC"))
	for name in ([]string{"", "Europe", "Europe/Kyivx", "Europe/Kyi", "Mars/Olympus_Mons", "+01:00"}) {
		_, found := time.zone_find(name)
		testing.expectf(t, !found, "%s is a time zone", name)
	}

	// The sign of these is the other way around: https://data.iana.org/time-zones/tzdb/etcetera
	testing.expect_value(t, time.zone_offset(zone(t, "Etc/GMT+5"), 0), -5 * HOUR)
	testing.expect_value(t, time.zone_offset(zone(t, "Etc/GMT-14"), 0), 14 * HOUR)
	testing.expect_value(t, time.zone_offset(zone(t, "Asia/Kathmandu"), at({2026, 1, 1, 0, 0, 0})), 5 * HOUR + 45 * 60)
	testing.expect_value(t, time.zone_offset(zone(t, "Africa/Monrovia"), 0), -(44 * 60 + 30))
	// Before 1970 it is as then, in the year 2500 as by the last rule, and no time is too far away.
	berlin := zone(t, "Europe/Berlin")
	testing.expect_value(t, time.zone_offset(berlin, -1e9), HOUR)
	testing.expect_value(t, time.zone_offset(berlin, at({2500, 7, 1, 0, 0, 0})), 2 * HOUR)
	testing.expect_value(t, time.zone_offset(berlin, min(i64)), HOUR)
	_ = time.zone_offset(berlin, max(i64))
	_, more := time.zone_next(berlin, max(i64))
	testing.expect(t, !more)
	_, less := time.zone_previous(berlin, 0)
	testing.expect(t, !less)

	// A time that is left out, one that is there twice, and a day that Samoa never had
	spring, autumn := time.zone_when(berlin, at({2026, 3, 29, 2, 30, 0})), time.zone_when(berlin, at({2026, 10, 25, 2, 30, 0}))
	testing.expect_value(t, spring, time.Zone_Times{0, at({2026, 3, 29, 0, 30, 0}), at({2026, 3, 29, 1, 30, 0}), at({2026, 3, 29, 1, 0, 0})})
	testing.expect_value(t, autumn, time.Zone_Times{2, at({2026, 10, 25, 0, 30, 0}), at({2026, 10, 25, 1, 30, 0}), 0})
	testing.expect_value(t, time.zone_when(zone(t, "Pacific/Apia"), at({2011, 12, 30, 12, 0, 0})).count, 0)
	testing.expect_value(t, time.zone_when(zone(t, "Pacific/Apia"), at({2011, 12, 31, 0, 0, 0})).first, at({2011, 12, 30, 10, 0, 0}))
}
