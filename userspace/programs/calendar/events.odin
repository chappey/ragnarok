package calendar

import "lib:dsa"
import "lib:fmt"
import "lib:time"

/*
The text with the events, a line for each. Services 41.3

  2026-12-24 14:30 45 Dentist      a time and how many minutes, which can be left out
  2026-12-25 Office closed         all day
  *-03-14 Birthday of Ann          every year

Whatever else is in it stays there: a change adds a line at the end or takes one out, and no other byte moves.
*/

TEXT_BYTES_MOST  :: 256 * 1024 // our choice
LINE_BYTES_MOST  :: 512 // our choice. A longer line is no event
LINE_BYTES_LEAST :: len("*-01-01 x\n")
EVENTS_MOST      :: TEXT_BYTES_MOST / LINE_BYTES_LEAST + 1 // no text has more: the last one may lack its LF
MINUTES_MOST     :: 24 * 60 // our choice, of one event
YEAR_MOST        :: 9999
ALL_DAY          :: -1

Error :: enum u8 {
	None,
	Date,
	Time,
	Minutes,
	Title, // there is none
	Characters, // control characters, or not UTF-8
}

Date :: struct {
	year, month, day: int,
}

Event :: struct {
	year:       i16, // 0: every one
	month, day: u8,
	begin:      i16, // minutes from midnight, or ALL_DAY
	minutes:    i16, // 0: nobody said how long
	line:       i32, // where it is in the text
	line_count: i16, // without its end
	title:      i16, // where that begins in the line
}

// What an event is, without its day.
What :: struct {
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

// What the user types for a day: the same, or with a `*` in front for every year.
input_parse :: proc "contextless" (text: string) -> (what: What, yearly: bool, error: Error) {
	rest := trim(text)
	if rest != "" && rest[0] == '*' {
		yearly = true
		rest = rest[1:]
	}
	what, error = what_parse(rest)
	return
}

// One line without its end. The date begins it.
line_parse :: proc "contextless" (line: string) -> (e: Event, error: Error) {
	word := word_first(line)
	rest := word
	year := 0
	if len(word) > 0 && word[0] == '*' {
		rest = word[1:]
	} else {
		year = digits_take(&rest, 4) or_return
		if year == 0 {
			return e, .Date
		}
	}
	dash_take(&rest) or_return
	month := digits_take(&rest, 2) or_return
	dash_take(&rest) or_return
	day := digits_take(&rest, 2) or_return
	// 29 February is a day of `every year`, as it is one of year 4
	if rest != "" || len(line) > LINE_BYTES_MOST || day < 1 || day > int(time.days_in_month(u32(year if year > 0 else 4), u32(month))) {
		return e, .Date
	}
	what := what_parse(line[len(word):]) or_return
	return {
		year       = i16(year),
		month      = u8(month),
		day        = u8(day),
		begin      = i16(what.begin),
		minutes    = i16(what.minutes),
		line_count = i16(len(line)),
		title      = i16(uintptr(raw_data(what.title)) - uintptr(raw_data(line))),
	}, .None
}

// Finds the events of a text, and how many lines are neither one, nor empty, nor a comment with `#`.
text_read :: proc "contextless" (text: string, events: []Event) -> (count, strange, strange_first: int) {
	number := 0
	for at := 0; at < len(text); {
		line, end := line_at(text, at)
		number += 1
		if e, error := line_parse(line); error == .None && count < len(events) {
			e.line = i32(at)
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
line_write :: proc "contextless" (into: ^[LINE_BYTES_MOST]u8, date: Date, yearly: bool, what: What) -> string {
	count := 0
	if yearly {
		into[0], count = '*', 1
	} else {
		digits_put(into[:], &count, date.year, 4)
	}
	count += copy(into[count:], "-")
	digits_put(into[:], &count, date.month, 2)
	count += copy(into[count:], "-")
	digits_put(into[:], &count, date.day, 2)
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

// One for 29 February is on 28 February in the years without it.
falls_on :: proc "contextless" (e: Event, date: Date) -> bool {
	if e.year != 0 && int(e.year) != date.year || int(e.month) != date.month {
		return false
	}
	return int(e.day) == date.day || e.year == 0 && e.month == 2 && e.day == 29 && date.day == 28 && days_in(date) == 28
}

// The events of a day, those for all of it first and then by their time, as places in `events`.
day_find :: proc "contextless" (events: []Event, date: Date, into: []Event) -> (count: int) {
	for e in events {
		if falls_on(e, date) && count < len(into) {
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