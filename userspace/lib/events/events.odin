#+vet !unused-procedures
package lib_events

import "lib:dsa"
import "lib:fmt"
import "lib:time"

/*
The text with the events, a line for each. Services 41.3

  2026-12-24 14:30 45 Dentist      a time and how many minutes, which can be left out
  2026-12-25 Office closed         all day
  *-03-14 Birthday of Ann          every year, also before the user knew Ann
  2026-01-31/month Rent #home      from that day on, and its category
  2026-01-05/2week/2026-06-30 9:15 15 Stand-up     every other week, until the last date

Whatever else is in it stays there: a change adds a line at the end, takes one out, or writes one anew, and no other
byte changes.
*/

FILE             :: "events.txt" // in the folder that `calendar` has
TEXT_BYTES_MOST  :: 256 * 1024 // our choice
LINE_BYTES_MOST  :: 512 // our choice. A longer line is no event
LINE_BYTES_LEAST :: len("*-01-01 x\n")
EVENTS_MOST      :: TEXT_BYTES_MOST / LINE_BYTES_LEAST + 1 // no text has more: the last one may lack its LF
MINUTES_MOST     :: 24 * 60 // our choice, of one event
YEAR_MOST        :: 9999
EVERY_MOST       :: 999 // our choice: of days, weeks, months or years between two
ALL_DAY          :: -1

Error :: enum u8 {
	None,
	Date,
	Time,
	Minutes,
	Title, // there is none
	Characters, // control characters, or not UTF-8
	Repeat, // how often is not understood
	Last, // it ends before it begins
}

Unit :: enum u8 {
	None, // once
	Day,
	Week,
	Month,
	Year,
	Always, // every year, without a first one
}

@(private, rodata)
unit_names := [Unit]string{.None = "", .Day = "day", .Week = "week", .Month = "month", .Year = "year", .Always = ""}

// How often an event is.
Repeat :: struct {
	unit:  Unit,
	every: int, // so many of these
	last:  Date, // year 0: it does not end
}

Date :: struct {
	year, month, day: int,
}

Event :: struct {
	year:       i16, // 0: every one. Else this is the first day
	month, day: u8,
	unit:       Unit,
	category:   u8, // 0: none
	every:      i16,
	begin:      i16, // minutes from midnight, or ALL_DAY
	minutes:    i16, // 0: nobody said how long
	line:       i32, // where it is in the text
	line_count: i16, // without its end
	title:      i16, // where that begins in the line
	first, last: i32, // as day_number has them
}

// What an event is, without its day.
What :: struct {
	repeat:         Repeat,
	begin, minutes: int,
	title:          string,
}

// -- Reading --

// `[HH:MM [minutes]] title`
what_parse :: proc "contextless" (text: string) -> (what: What, error: Error) {
	what.begin = ALL_DAY
	rest := trim(text)
	word := word_first(rest)
	if hour, digits := fmt.read_u64(word); digits > 0 && digits < len(word) && word[digits] == ':' {
		minute, more := fmt.read_u64(word[digits + 1:])
		if digits > 2 || more != 2 || digits + 1 + more != len(word) || hour > 23 || minute > 59 {
			return what, .Time
		}
		what.begin = int(hour * 60 + minute)
		rest = trim(rest[len(word):])
		word = word_first(rest)
		if minutes, ok := fmt.parse_u64(word); ok {
			if minutes > MINUTES_MOST {
				return what, .Minutes
			}
			what.minutes = int(minutes)
			rest = trim(rest[len(word):])
		}
	}
	if rest == "" {
		return what, .Title
	}
	for at := 0; at < len(rest); {
		c, count := fmt.utf8_read(transmute([]u8)rest[at:])
		if count == 0 || c < ' ' || c == 0x7F {
			return what, .Characters
		}
		at += count
	}
	what.title = rest
	return
}

// What the user types for a day: the same, with a `*` in front for every year, or with a word like `/2week`.
input_parse :: proc "contextless" (text: string) -> (what: What, error: Error) {
	rest := trim(text)
	repeat: Repeat
	if rest != "" && rest[0] == '*' {
		repeat.unit = .Always
		rest = rest[1:]
	} else if word := word_first(rest); is_repeat(word) {
		repeat = repeat_parse(word) or_return
		rest = rest[len(word):]
	}
	what, error = what_parse(rest)
	what.repeat = repeat
	return
}

// Whether a word is meant to say how often, and is not just a title that begins with a slash.
is_repeat :: proc "contextless" (word: string) -> bool {
	if word == "" || word[0] != '/' {
		return false
	}
	rest := word[1:]
	_, digits := fmt.read_u64(rest)
	_, count := unit_read(rest[digits:])
	return count > 0
}

@(private)
unit_read :: proc "contextless" (text: string) -> (unit: Unit, count: int) {
	end := 0
	for end < len(text) && text[end] != '/' {
		end += 1
	}
	for name, u in unit_names {
		if name != "" && (text[:end] == name || end == len(name) + 1 && text[:len(name)] == name && text[len(name)] == 's') {
			return u, end
		}
	}
	return
}

// `/[N]day`, `week`, `month` or `year`, and then `/YYYY-MM-DD` if there is a last day
@(private)
repeat_parse :: proc "contextless" (word: string) -> (repeat: Repeat, error: Error) {
	rest := word[1:]
	repeat.every = 1
	if every, digits := fmt.read_u64(rest); digits > 0 {
		if every < 1 || every > EVERY_MOST {
			return repeat, .Repeat
		}
		repeat.every = int(every)
		rest = rest[digits:]
	}
	count: int
	repeat.unit, count = unit_read(rest)
	rest = rest[count:]
	if count == 0 || rest == "/" {
		return repeat, .Repeat
	}
	if rest != "" {
		rest = rest[1:]
		last, failed := date_take(&rest)
		if failed != .None || rest != "" || last.year == 0 {
			return repeat, .Repeat
		}
		repeat.last = last
	}
	return
}

// One line without its end. The date begins it.
line_parse :: proc "contextless" (line: string) -> (e: Event, error: Error) {
	word := word_first(line)
	rest := word
	date := date_take(&rest) or_return
	if len(line) > LINE_BYTES_MOST {
		return e, .Date
	}
	repeat: Repeat
	if date.year == 0 {
		repeat.unit = .Always
	}
	if rest != "" {
		if date.year == 0 || rest[0] != '/' {
			return e, .Date
		}
		repeat = repeat_parse(rest) or_return
	}
	first := day_number(date)
	last := first if repeat.unit == .None else max(i32)
	if repeat.last.year > 0 {
		if last = day_number(repeat.last); last < first {
			return e, .Last
		}
	}
	what := what_parse(line[len(word):]) or_return
	return {
		year       = i16(date.year),
		month      = u8(date.month),
		day        = u8(date.day),
		unit       = repeat.unit,
		every      = i16(repeat.every),
		first      = first,
		last       = last,
		begin      = i16(what.begin),
		minutes    = i16(what.minutes),
		line_count = i16(len(line)),
		title      = i16(uintptr(raw_data(what.title)) - uintptr(raw_data(line))),
	}, .None
}

// `YYYY-MM-DD` and nothing else
date_parse :: proc "contextless" (text: string) -> (date: Date, ok: bool) {
	rest := text
	error: Error
	date, error = date_take(&rest)
	return date, error == .None && rest == "" && date.year > 0
}

is_date :: proc "contextless" (date: Date) -> bool {
	return date.year >= 1 && date.year <= YEAR_MOST && date.month >= 1 && date.month <= 12 && date.day >= 1 && date.day <= days_in(date)
}

// `YYYY-MM-DD`, or `*-MM-DD` with a year of 0
@(private)
date_take :: proc "contextless" (text: ^string) -> (date: Date, error: Error) {
	if text^ != "" && text[0] == '*' {
		text^ = text[1:]
	} else if date.year = digits_take(text, 4) or_return; date.year == 0 {
		return date, .Date
	}
	dash_take(text) or_return
	date.month = digits_take(text, 2) or_return
	dash_take(text) or_return
	date.day = digits_take(text, 2) or_return
	// 29 February is a day of `every year`, as it is one of year 4
	if date.day < 1 || date.day > int(time.days_in_month(u32(date.year if date.year > 0 else 4), u32(date.month))) {
		return date, .Date
	}
	return
}

// Finds the events of a text, and how many lines are neither one, nor empty, nor a comment with `#`.
// The categories are counted anew, for who wants them.
text_read :: proc "contextless" (text: string, events: []Event, categories: ^Categories = nil) -> (count, strange, strange_first: int) {
	number := 0
	if categories != nil {
		categories.count = 0
	}
	for at := 0; at < len(text); {
		line, end := line_at(text, at)
		number += 1
		if e, error := line_parse(line); error == .None && count < len(events) {
			e.line = i32(at)
			if categories != nil {
				e.category = category_of(categories, category_find(line[e.title:]))
			}
			events[count] = e
			count += 1
		} else if word := trim(line); word != "" && word[0] != '#' {
			if strange == 0 {
				strange_first = number
			}
			strange += 1
		}
		at = end
	}
	return
}

// What follows the first word
line_rest :: proc "contextless" (line: string) -> string {
	return line[len(word_first(line)):]
}

// The line that begins there, without its LF or CRLF, and where the next one begins.
line_at :: proc "contextless" (text: string, at: int) -> (line: string, end: int) {
	end = at
	for end < len(text) && text[end] != '\n' {
		end += 1
	}
	line = text[at:end]
	if end < len(text) {
		end += 1
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
	}
	return
}

line_text :: proc "contextless" (text: string, e: Event) -> string {
	return text[e.line:][:e.line_count]
}

title_text :: proc "contextless" (text: string, e: Event) -> string {
	return trim(line_text(text, e)[e.title:])
}

@(private)
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}

// Without the spaces around it
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && is_space(text[first]) {
		first += 1
	}
	for end > first && is_space(text[end - 1]) {
		end -= 1
	}
	return text[first:end]
}

@(private)
word_first :: proc "contextless" (text: string) -> string {
	for i in 0 ..< len(text) {
		if is_space(text[i]) {
			return text[:i]
		}
	}
	return text
}

@(private)
digits_take :: proc "contextless" (text: ^string, count: int) -> (value: int, error: Error) {
	if len(text) < count {
		return 0, .Date
	}
	number, ok := fmt.parse_u64(text[:count])
	text^ = text[count:]
	return int(number), .None if ok else .Date
}

@(private)
dash_take :: proc "contextless" (text: ^string) -> Error {
	if text^ == "" || text[0] != '-' {
		return .Date
	}
	text^ = text[1:]
	return .None
}

// -- Writing --

// The line of an event, without its end.
line_write :: proc "contextless" (into: ^[LINE_BYTES_MOST]u8, date: Date, what: What) -> string {
	count := 0
	date := date
	if what.repeat.unit == .Always {
		date.year = 0
	}
	date_put(into[:], &count, date)
	repeat_put(into[:], &count, what.repeat)
	if what.begin != ALL_DAY {
		count += copy(into[count:], " ")
		digits_put(into[:], &count, what.begin / 60, 2)
		count += copy(into[count:], ":")
		digits_put(into[:], &count, what.begin % 60, 2)
		count += copy(into[count:], " ")
		digits_put(into[:], &count, what.minutes, 1)
	}
	count += copy(into[count:], " ")
	count += copy(into[count:], what.title)
	return string(into[:count])
}

@(private)
date_put :: proc "contextless" (into: []u8, at: ^int, date: Date) {
	if date.year == 0 {
		at^ += copy(into[at^:], "*")
	} else {
		digits_put(into, at, date.year, 4)
	}
	at^ += copy(into[at^:], "-")
	digits_put(into, at, date.month, 2)
	at^ += copy(into[at^:], "-")
	digits_put(into, at, date.day, 2)
}

// Nothing for once and for `*`, which is in the date.
repeat_put :: proc "contextless" (into: []u8, at: ^int, repeat: Repeat) {
	name := unit_names[repeat.unit]
	if name == "" {
		return
	}
	at^ += copy(into[at^:], "/")
	if repeat.every > 1 {
		digits_put(into, at, repeat.every, 1)
	}
	at^ += copy(into[at^:], name)
	if repeat.last.year > 0 {
		at^ += copy(into[at^:], "/")
		date_put(into, at, repeat.last)
	}
}

@(private)
digits_put :: proc "contextless" (into: []u8, at: ^int, value, least: int) {
	buffer: [20]u8
	digits := fmt.format_u64(&buffer, u64(max(value, 0)))
	for _ in len(digits) ..< least {
		at^ += copy(into[at^:], "0")
	}
	at^ += copy(into[at^:], digits)
}

// The text with one more line at its end, which ends as its first one does. False if there is no room.
text_add :: proc "contextless" (text, line: string, into: []u8) -> (count: int, ok: bool) {
	first, end := line_at(text, 0)
	newline := "\r\n" if end - len(first) == 2 else "\n"
	open := text != "" && text[len(text) - 1] != '\n'
	if len(text) + len(line) + len(newline) * (2 if open else 1) > len(into) {
		return
	}
	count = copy(into, text)
	if open {
		count += copy(into[count:], newline)
	}
	count += copy(into[count:], line)
	count += copy(into[count:], newline)
	return count, true
}

// The text without the line that begins there. `into` has to be as large as the text.
text_remove :: proc "contextless" (text: string, at: int, into: []u8) -> (count: int) {
	_, end := line_at(text, at)
	count = copy(into, text[:at])
	return count + copy(into[count:], text[end:])
}

// The text with another line in place of the one that begins there, which keeps its end. False if there is no room.
text_replace :: proc "contextless" (text: string, at: int, line: string, into: []u8) -> (count: int, ok: bool) {
	old, _ := line_at(text, at)
	if len(text) - len(old) + len(line) > len(into) {
		return
	}
	count = copy(into, text[:at])
	count += copy(into[count:], line)
	return count + copy(into[count:], text[at + len(old):]), true
}

// Where such a line begins: at `near` if it is still there, else the first one. -1 if there is none.
line_find :: proc "contextless" (text, line: string, near: int) -> int {
	found := -1
	for at := 0; at < len(text); {
		other, end := line_at(text, at)
		if other == line {
			if at == near {
				return at
			}
			if found < 0 {
				found = at
			}
		}
		at = end
	}
	return found
}

// -- Days --

// Days since 1970, or before it. The year 0 stands for every one and comes before all.
day_number :: proc "contextless" (date: Date) -> i32 {
	if date.year == 0 {
		return min(i32)
	}
	seconds, _ := time.from_date({u32(date.year), u32(date.month), u32(date.day), 0, 0, 0})
	return i32(seconds / time.DAY)
}

// Months and years are counted from the first day, and never from one that was moved: if a month has no such day, as
// with the 31st or 29 February, it is on the last one that it has, so none is left out. `days` are those of the month.
falls_on :: proc "contextless" (e: Event, date: Date, number: i32, days: int) -> bool {
	if number < e.first || number > e.last {
		return false
	}
	every := max(int(e.every), 1)
	switch e.unit {
	case .None: return true
	case .Day:  return int(number - e.first) % every == 0
	case .Week: return int(number - e.first) % (7 * every) == 0
	case .Month:
		if (date.year * 12 + date.month - int(e.year) * 12 - int(e.month)) % every != 0 {
			return false
		}
	case .Year:
		if int(e.month) != date.month || (date.year - int(e.year)) % every != 0 {
			return false
		}
	case .Always:
		if int(e.month) != date.month {
			return false
		}
	}
	return date.day == min(int(e.day), days)
}

// The events of a day, those for all of it first and then by their time. `category` 0 is for all of them.
day_find :: proc "contextless" (events: []Event, date: Date, into: []Event, category: u8 = 0) -> (count: int) {
	number, days := day_number(date), days_in(date)
	for e in events {
		if (category == 0 || e.category == category) && falls_on(e, date, number, days) && count < len(into) {
			into[count] = e
			count += 1
		}
	}
	dsa.sort(into[:count], proc "contextless" (a, b: ^Event) -> bool {
		return a.begin < b.begin || a.begin == b.begin && a.line < b.line
	})
	return
}

days_in :: proc "contextless" (date: Date) -> int {
	return int(time.days_in_month(u32(date.year), u32(date.month)))
}

weekday_of :: proc "contextless" (date: Date) -> int {
	return int(time.weekday(u32(date.year), u32(date.month), u32(date.day)))
}

// By some months, to the last day if that one is shorter. False if it would leave the years 1 to 9999.
month_move :: proc "contextless" (date: Date, by: int) -> (moved: Date, ok: bool) {
	months := date.year * 12 + date.month - 1 + by
	if months < 12 || months >= (YEAR_MOST + 1) * 12 {
		return date, false
	}
	moved = {months / 12, months % 12 + 1, 1}
	moved.day = min(date.day, days_in(moved))
	return moved, true
}

// By some days, a month at a time. The same limits.
day_move :: proc "contextless" (date: Date, by: int) -> (moved: Date, ok: bool) {
	moved = {date.year, date.month, 1}
	day := date.day + by
	for day < 1 {
		moved = month_move(moved, -1) or_return
		day += days_in(moved)
	}
	for day > days_in(moved) {
		day -= days_in(moved)
		moved = month_move(moved, 1) or_return
	}
	moved.day = day
	return moved, true
}
