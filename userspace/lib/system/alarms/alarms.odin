#+vet !unused-procedures
/*
The alarms and timers of the user, as `clock` keeps them and `remind` lets them ring. Services 91

  [alarms]
  1 = 07:00 weekdays Wake up
  2 = 09:30 2026-12-26 Train      once
  3 = off 20:00 mon,thu Bins
  [timers]
  1 = runs 1798266600 240 - Tea          when it ends, in seconds since 1970, and how long it is
  2 = rests 60 1500 work2 Pomodoro       what is left, and that it takes turns with breaks

`clock` writes the whole file, so lines of somebody else do not stay.
*/
// [doc:services/91#91]
package lib_alarms

import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/config"
import "lib:time"

ALARMS_MOST :: 16 // our choice, as is the next
TIMERS_MOST :: 8
NAME_BYTES  :: 32
ROUNDS_MOST :: 999

Name :: struct {
	bytes: [NAME_BYTES]u8,
	count: int,
}

name_text :: proc "contextless" (n: ^Name) -> string {
	return string(n.bytes[:n.count])
}

Days :: distinct bit_set[0 ..< 7; u8] // 0 is Sunday, as with time.weekday

DAILY    :: Days{0, 1, 2, 3, 4, 5, 6}
WEEKDAYS :: Days{1, 2, 3, 4, 5}
WEEKEND  :: Days{0, 6}

Alarm :: struct {
	minute: int, // of the day, by the clock of the user
	days:   Days, // none: only on `date`
	date:   i64, // days since 1970
	off:    bool,
	name:   Name,
}

Timer :: struct {
	state:    enum u8 {
		Ready,
		Runs,
		Rests,
	},
	end_unix: i64, // while it runs
	rest_s:   int, // while it rests
	total_s:  int,
	round:    int, // of work, from 1 on. 0: it does not take turns
	is_break: bool,
	name:     Name,
}

All :: struct {
	alarms:      [ALARMS_MOST]Alarm,
	alarm_count: int,
	timers:      [TIMERS_MOST]Timer,
	timer_count: int,
}

// -- Reading --

read :: proc "contextless" (text: string) -> (all: All) {
	r := ini.reader(text)
	for section, _, value in ini.next(&r) {
		switch section {
		case "alarms":
			if a, ok := alarm_parse(value); ok && (a.days != {} || a.date > 0) && all.alarm_count < ALARMS_MOST {
				all.alarms[all.alarm_count] = a
				all.alarm_count += 1
			}
		case "timers":
			if t, ok := timer_parse(value); ok && all.timer_count < TIMERS_MOST {
				all.timers[all.timer_count] = t
				all.timer_count += 1
			}
		}
	}
	return
}

// `[off] 7:00 [days] name`, as in the file and as somebody types it. Without days it is once, and `date` is 0 if none is named.
alarm_parse :: proc "contextless" (text: string) -> (a: Alarm, ok: bool) {
	rest := text
	word := word_take(&rest)
	if word == "off" {
		a.off = true
		word = word_take(&rest)
	}
	a.minute = clock_parse(word, &rest) or_return
	before := rest
	word = word_take(&rest)
	if days, is_days := days_parse(word); is_days {
		a.days = days
	} else if date, is_date := date_parse(word); is_date {
		a.date = date
	} else {
		rest = before
	}
	a.name = name_make(rest) or_return
	return a, true
}

// `7:00`, `7:00pm`, `7pm`, or the last two with a space before that
@(private)
clock_parse :: proc "contextless" (word: string, rest: ^string) -> (minute: int, ok: bool) {
	hour, digits := strconv.read_u64(word)
	if digits == 0 || digits > 2 {
		return
	}
	left, minutes := word[digits:], u64(0)
	has_minutes := left != "" && left[0] == ':'
	if has_minutes {
		minutes, digits = strconv.read_u64(left[1:])
		if digits != 2 || minutes > 59 {
			return
		}
		left = left[3:]
	}
	if left == "" {
		after := rest^
		if next := word_take(&after); strings.equal_fold(next, "am") || strings.equal_fold(next, "pm") {
			left, rest^ = next, after
		}
	}
	switch {
	case left == "": return int(hour * 60 + minutes), has_minutes && hour < 24
	case hour < 1 || hour > 12:
	case strings.equal_fold(left, "am"): return int(hour % 12 * 60 + minutes), true
	case strings.equal_fold(left, "pm"): return int((hour % 12 + 12) * 60 + minutes), true
	}
	return
}

@(private, rodata)
day_names := [7]string{"sun", "mon", "tue", "wed", "thu", "fri", "sat"}

// `daily`, `weekdays`, `weekend`, or days such as `mon,thu`
@(private)
days_parse :: proc "contextless" (word: string) -> (days: Days, ok: bool) {
	switch {
	case strings.equal_fold(word, "daily"):    return DAILY, true
	case strings.equal_fold(word, "weekdays"): return WEEKDAYS, true
	case strings.equal_fold(word, "weekend"):  return WEEKEND, true
	}
	for rest := word; rest != ""; {
		end := 0
		for end < len(rest) && rest[end] != ',' {
			end += 1
		}
		found := false
		for name, i in day_names {
			if strings.equal_fold(rest[:end], name) {
				days += {i}
				found = true
			}
		}
		if !found {
			return {}, false
		}
		rest = rest[min(end + 1, len(rest)):]
	}
	return days, days != {}
}

@(private)
date_parse :: proc "contextless" (word: string) -> (date: i64, ok: bool) {
	if len(word) != len("2026-12-26") || word[4] != '-' || word[7] != '-' {
		return
	}
	year := strconv.parse_u64(word[:4]) or_return
	month := strconv.parse_u64(word[5:7]) or_return
	day := strconv.parse_u64(word[8:]) or_return
	if year < 1970 || month < 1 || month > 12 || day < 1 || day > u64(time.days_in_month(u32(year), u32(month))) {
		return
	}
	return time.unix_from_date(u32(year), u32(month), u32(day)) / time.DAY, true
}

@(private)
timer_parse :: proc "contextless" (text: string) -> (t: Timer, ok: bool) {
	DAY :: 24 * 60 * 60
	rest := text
	switch word_take(&rest) {
	case "ready":
	case "runs":
		t.state = .Runs
		t.end_unix = ini.parse_i64(word_take(&rest)) or_return
	case "rests":
		t.state = .Rests
		left := strconv.parse_u64(word_take(&rest)) or_return
		t.rest_s = int(min(left, DAY))
	case: return
	}
	total := strconv.parse_u64(word_take(&rest)) or_return
	turn := word_take(&rest)
	for name, is_break in ([2]string{"work", "break"}) {
		if len(turn) > len(name) && turn[:len(name)] == name {
			round := strconv.parse_u64(turn[len(name):]) or_return
			t.round, t.is_break = int(clamp(round, 1, ROUNDS_MOST)), is_break == 1
		}
	}
	if turn != "-" && t.round == 0 || total < 1 || total > DAY || t.end_unix < 0 {
		return
	}
	t.total_s = int(total)
	t.name = name_make(rest) or_return
	return t, true
}

// The next word, without the spaces before it
@(private)
word_take :: proc "contextless" (text: ^string) -> string {
	rest := text^
	for rest != "" && rest[0] == ' ' {
		rest = rest[1:]
	}
	end := 0
	for end < len(rest) && rest[end] != ' ' {
		end += 1
	}
	text^ = rest[end:]
	return rest[:end]
}

@(private)
name_make :: proc "contextless" (text: string) -> (n: Name, ok: bool) {
	whole := text
	for whole != "" && whole[0] == ' ' {
		whole = whole[1:]
	}
	for whole != "" && whole[len(whole) - 1] == ' ' {
		whole = whole[:len(whole) - 1]
	}
	if len(whole) > NAME_BYTES {
		return
	}
	n.count = copy(n.bytes[:], whole)
	return n, true
}

// -- Writing --

@(private)
name_add :: proc "contextless" (into: []u8, n: ^Name) -> int {
	return len(fmt.bprintf(into, " %s", name_text(n))) if n.count > 0 else 0
}

// As in the file, or, for somebody who is to change it, as they would type it.
alarm_text :: proc "contextless" (into: []u8, a: ^Alarm) -> string {
	count := len(fmt.bprintf(into, "off " if a.off else ""))
	digits := [6]u8{u8(a.minute / 600), u8(a.minute / 60 % 10), 0, u8(a.minute % 60 / 10), u8(a.minute % 10), 0}
	for digit, i in digits {
		digits[i] = '0' + digit if i % 3 != 2 else ':' if i == 2 else ' '
	}
	count += copy(into[count:], digits[:])
	count += len(days_text(into[count:], a))
	count += name_add(into[count:], &a.name)
	return string(into[:count])
}

// `weekdays`, `mon,thu`, or a date
days_text :: proc "contextless" (into: []u8, a: ^Alarm) -> string {
	switch a.days {
	case {}:       return time.date_text(into, time.date(a.date * time.DAY))
	case DAILY:    return fmt.bprintf(into, "daily")
	case WEEKDAYS: return fmt.bprintf(into, "weekdays")
	case WEEKEND:  return fmt.bprintf(into, "weekend")
	}
	count := 0
	for i in 1 ..= 7 { // from Monday on
		if i % 7 in a.days {
			count += copy(into[count:], "," if count > 0 else "")
			count += copy(into[count:], day_names[i % 7])
		}
	}
	return string(into[:count])
}

@(private)
timer_text :: proc "contextless" (into: []u8, t: ^Timer) -> string {
	count := 0
	switch t.state {
	case .Ready: count = len(fmt.bprintf(into, "ready"))
	case .Runs:  count = len(fmt.bprintf(into, "runs %i", t.end_unix))
	case .Rests: count = len(fmt.bprintf(into, "rests %i", t.rest_s))
	}
	count += len(fmt.bprintf(into[count:], " %i ", t.total_s))
	if t.round > 0 {
		count += len(fmt.bprintf(into[count:], "break%i" if t.is_break else "work%i", t.round))
	} else {
		count += len(fmt.bprintf(into[count:], "-"))
	}
	count += name_add(into[count:], &t.name)
	return string(into[:count])
}

write :: proc "contextless" (w: ^ini.Writer, all: ^All) -> ini.Error {
	ini.put_comment(w, "Written by clock, which keeps no other lines. Services 91") or_return
	number: [20]u8
	line: [160]u8
	for &a, i in all.alarms[:all.alarm_count] {
		ini.put(w, "alarms", strconv.format_u64(&number, u64(i + 1)), alarm_text(line[:], &a)) or_return
	}
	for &t, i in all.timers[:all.timer_count] {
		ini.put(w, "timers", strconv.format_u64(&number, u64(i + 1)), timer_text(line[:], &t)) or_return
	}
	return .None
}

// -- The file --

load :: proc "contextless" (file: ^ipc.Files) -> (all: All, error: ipc.Fs_Error) {
	text: string
	text, error = config.load(file)
	return read(text if error == .None else ""), error
}

// Two windows of `clock` may be open, so `edit` gets what is there by now.
change :: proc "contextless" (file: ^ipc.Files, edit: proc "contextless" (all: ^All, data: rawptr), data: rawptr) -> (all: All, error: ipc.Fs_Error) {
	Work :: struct {
		all:  ^All,
		edit: proc "contextless" (all: ^All, data: rawptr),
		data: rawptr,
	}
	work := Work{&all, edit, data}
	error = config.change(file, "", proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
		work := (^Work)(data)
		work.all^ = read(text)
		work.edit(work.all, work.data)
		return write(w, work.all)
	}, &work)
	return
}

// -- When --

// Whether it rings on that day, which is one since 1970.
alarm_is_on :: proc "contextless" (a: ^Alarm, day: i64) -> bool {
	if a.off {
		return false
	}
	return int((day + 4) % 7) in a.days if a.days != {} else a.date == day // 1970-01-01 was a Thursday
}

// In how many minutes it rings next, seen from a minute of a day. False if it never does.
alarm_next :: proc "contextless" (a: ^Alarm, day: i64, minute: int) -> (minutes: int, ok: bool) {
	if a.off {
		return
	}
	if a.days == {} {
		minutes = int(clamp(a.date - day, -1, 1 << 24)) * 24 * 60 + a.minute - minute
		return minutes, minutes > 0
	}
	for ahead in 0 ..= 7 {
		if left := ahead * 24 * 60 + a.minute - minute; left > 0 && alarm_is_on(a, day + i64(ahead)) {
			return left, true
		}
	}
	return
}

// -- What is due --

JUMP_S :: 5 * 60 // our choice: a clock that was set by more than that has not passed what is in between

// Until when all was told
Told :: struct {
	unix:       i64, // 0: nothing yet
	ahead:      i64, // of the time since the machine was started, in seconds
	offset_min: int,
	city:       int, // 1 more than its place in time.CITIES. 0: none
}

// What has come since the last call, as minutes since 1970 by the clock of the user: all after `from`, up to `to`.
//
// It goes by UTC, so that another offset, which the user can choose any time, passes nothing and holds nothing back.
// Only where summer time begins the hour that is left out counts as passed, so what is in it comes then. What is in the
// hour that comes twice in autumn is due both times. `since` is the same for what goes by UTC itself.
told_next :: proc "contextless" (t: ^Told, unix, up_s: i64, offset_min, city: int) -> (from, to, since: i64) {
	ahead := unix - up_s
	jumped := t.unix == 0 || abs(ahead - t.ahead) > JUMP_S
	since = unix if jumped else t.unix
	before := t.offset_min if !jumped && city != 0 && city == t.city && offset_min > t.offset_min else offset_min
	until := max(unix, since) // a clock that was set back a little tells nothing twice
	from, to = minute_at(since, before), minute_at(until, offset_min)
	t^ = {until, ahead, offset_min, city}
	return
}

@(private = "file")
minute_at :: proc "contextless" (unix: i64, offset_min: int) -> i64 {
	return max(unix / 60 + i64(offset_min), 0)
}

// Whether it is due after `from`, and at `to` at the latest.
alarm_is_due :: proc "contextless" (a: ^Alarm, from, to: i64) -> bool {
	for day := from / DAY_MIN; day <= to / DAY_MIN; day += 1 {
		if at := day * DAY_MIN + i64(a.minute); at > from && at <= to && alarm_is_on(a, day) {
			return true
		}
	}
	return false
}

DAY_MIN :: 24 * 60
