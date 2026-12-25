package tests

import "core:strings"
import "core:testing"
import "../userspace/lib/alarms"
import "../userspace/lib/ini"
import "../userspace/lib/time"

// 2026-12-25, a Friday
@(private="file")
FRIDAY :: 20812

@(test)
alarms_typed :: proc(t: ^testing.T) {
	Case :: struct {
		text:   string,
		minute: int, // -1: refused
		days:   alarms.Days,
		date:   i64,
		name:   string,
	}
	for c in ([]Case {
		{"7:00 Wake up", 420, {}, 0, "Wake up"},
		{"07:00", 420, {}, 0, ""},
		{"7pm mon,thu Gym", 19 * 60, {1, 4}, 0, "Gym"},
		{"12:05 AM daily", 5, alarms.DAILY, 0, ""},
		{"12 pm weekdays Lunch", 720, alarms.WEEKDAYS, 0, "Lunch"},
		{"9:30 2026-12-25 Train", 570, {}, FRIDAY, "Train"},
		{"9:30 mon,xyz", 570, {}, 0, "mon,xyz"},
		{"7", -1, {}, 0, ""},
		{"24:00", -1, {}, 0, ""},
		{"13pm", -1, {}, 0, ""},
		{"7:5", -1, {}, 0, ""},
		{"Wake up", -1, {}, 0, ""},
		{"", -1, {}, 0, ""},
	}) {
		a, ok := alarms.alarm_parse(c.text)
		testing.expect_value(t, ok, c.minute >= 0)
		if ok {
			testing.expect_value(t, a.minute, c.minute)
			testing.expect_value(t, a.days, c.days)
			testing.expect_value(t, a.date, c.date)
			testing.expect_value(t, alarms.name_text(&a.name), c.name)
		}
	}
}

@(test)
alarms_file :: proc(t: ^testing.T) {
	TEXT :: `# Written by clock, which keeps no other lines. Services 91

[alarms]
1 = 07:00 weekdays Wake up
2 = off 09:30 2026-12-25 Train
3 = 20:00 mon,sat,sun

[timers]
1 = runs 1798266600 240 - Tea
2 = rests 60 1500 work2 Pomodoro
3 = ready 300 -
`
	all := alarms.read(TEXT)
	testing.expect_value(t, all.alarm_count, 3)
	testing.expect_value(t, all.timer_count, 3)
	into: [1024]u8
	w := ini.Writer{into = into[:]}
	testing.expect_value(t, alarms.write(&w, &all), ini.Error.None)
	testing.expect_value(t, string(into[:w.count]), TEXT)
	broken := alarms.read("[alarms]\n1 = 07:00 no days\n2 = 25:00 daily\n[timers]\n1 = runs 5 0 - x\n2 = runs x 5 -\n3 = 5\n")
	testing.expect_value(t, broken.alarm_count, 0)
	testing.expect_value(t, broken.timer_count, 0)
}

@(test)
alarms_next :: proc(t: ^testing.T) {
	next :: proc(text: string, minute: int) -> int {
		a, _ := alarms.alarm_parse(text)
		minutes, ok := alarms.alarm_next(&a, FRIDAY, minute)
		return minutes if ok else -1
	}
	testing.expect_value(t, next("7:00 weekdays", 419), 1)
	testing.expect_value(t, next("7:00 weekdays", 420), 3 * 1440) // on Monday
	testing.expect_value(t, next("7:00 fri", 420), 7 * 1440)
	testing.expect_value(t, next("7:00 2026-12-26", 420), 1440)
	testing.expect_value(t, next("7:00 2026-12-25", 420), -1)
	testing.expect_value(t, next("off 7:00 daily", 0), -1)
}

// The clock of a user, second by second or in steps, and how often an alarm rings meanwhile.
@(test)
alarms_due :: proc(t: ^testing.T) {
	Clock :: struct {
		told:              alarms.Told,
		unix, up:          i64,
		offset_min, city:  int,
		alarms:            [2]alarms.Alarm,
		rang:              [2]int,
	}
	look :: proc(c: ^Clock) {
		from, to, _ := alarms.told_next(&c.told, c.unix, c.up, c.offset_min, c.city)
		for &a, i in c.alarms {
			c.rang[i] += int(alarms.alarm_is_due(&a, from, to))
		}
	}
	begin :: proc(date: string, minute_utc, offset_min, city: int, texts: [2]string) -> (c: Clock) {
		day, _ := alarms.alarm_parse(strings.concatenate({"0:00 ", date}, context.temp_allocator))
		c = {unix = day.date * 86400 + i64(minute_utc) * 60, up = 1000, offset_min = offset_min, city = city}
		for text, i in texts {
			c.alarms[i], _ = alarms.alarm_parse(text)
		}
		look(&c)
		return
	}
	run :: proc(c: ^Clock, minutes: int, step: i64 = 7) { // in a city, whose offset changes by itself
		for left := i64(minutes) * 60; left > 0; left -= step {
			c.unix, c.up = c.unix + step, c.up + step
			if c.city > 0 {
				c.offset_min = time.city_offset(time.CITIES[c.city - 1], c.unix)
			}
			look(c)
		}
	}
	berlin, _ := time.city_find("Berlin")
	berlin += 1

	// To the west, 14:00 becomes 6:00: what comes still rings, and what was before 14:00 is not held back
	c := begin("2026-12-25", 14 * 60, 0, 0, {"7:00 daily", "14:30 daily"})
	c.offset_min = -8 * 60
	run(&c, 9 * 60)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	// To the east, 6:00 becomes 14:00: nothing of what is in between, also in small steps as of a slider
	for steps in ([?]int{1, 8, 32}) {
		c = begin("2026-12-25", 6 * 60, 0, 0, {"7:00 daily", "14:30 daily"})
		for i in 1 ..= steps {
			c.offset_min = 8 * 60 * i / steps
			look(&c)
		}
		testing.expect_value(t, c.rang, [2]int{0, 0})
		run(&c, 60)
		testing.expect_value(t, c.rang, [2]int{0, 1})
	}
	// To another city, and over midnight to the day before and the day after
	c = begin("2026-12-25", 60, 0, 0, {"23:00 thu", "1:30 fri"})
	c.offset_min = -5 * 60
	run(&c, 5 * 60 + 31)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	c = begin("2026-12-25", 20 * 60, 0, 0, {"23:00 fri", "7:00 sat"})
	c.city, c.offset_min = berlin, 60
	run(&c, 11 * 60)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	// Summer time begins on 2026-03-29 at 1:00 UTC: 2:30 is left out and rings at 3:00
	c = begin("2026-03-29", 50, 60, berlin, {"2:30 daily", "3:00 daily"})
	run(&c, 9)
	testing.expect_value(t, c.rang, [2]int{0, 0})
	run(&c, 2)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	run(&c, 120)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	// It ends on 2026-10-25 at 1:00 UTC: 2:30 comes twice, 3:00 once. One that is set in between rings
	c = begin("2026-10-25", 20, 120, berlin, {"2:30 daily", "3:00 daily"})
	run(&c, 41)
	testing.expect_value(t, c.rang, [2]int{1, 0})
	c.alarms[1], _ = alarms.alarm_parse("2:15 2026-10-25")
	run(&c, 40)
	testing.expect_value(t, c.rang, [2]int{2, 1})
	c = begin("2026-10-25", 20, 120, berlin, {"3:00 daily", "4:00 daily"})
	run(&c, 180)
	testing.expect_value(t, c.rang, [2]int{1, 1})
	// Midnight, also if two looks are a minute apart
	for step in ([?]i64{1, 7, 60}) {
		c = begin("2026-12-25", 23 * 60 + 58, 0, 0, {"23:59 fri", "0:00 sat"})
		run(&c, 4, step)
		testing.expect_value(t, c.rang, [2]int{1, 1})
	}
	// The clock itself is set: far ahead passes nothing, a little back tells nothing twice
	c = begin("2026-12-25", 6 * 60, 0, 0, {"7:00 daily", "10:01 daily"})
	c.unix += 4 * 3600
	run(&c, 2)
	testing.expect_value(t, c.rang, [2]int{0, 1})
	c.unix -= 120
	run(&c, 5)
	testing.expect_value(t, c.rang, [2]int{0, 1})
}
