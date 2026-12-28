#+vet !unused-procedures
package lib_formulas

import "lib:fmt"
import "lib:math"
import "lib:time"

/*
What somebody has typed into a cell, or a file has there: a number, a date, a time, true or false, or else a text. Nothing
is guessed. 03/04/2026 could be either of two days, so it stays a text, and so does what would lose something as a number:
007, or a card number of 16 digits.
*/

DAY_ZERO :: -25569 // days from 1970 to the day 0 of spreadsheets, 1899-12-30, which makes 1900-03-01 the day 61 in all of them
DATE_LEAST :: -693593 // 0001-01-01
DATE_MOST  :: 2958465 // 9999-12-31
DAYS_400_YEARS :: 146097 // after which the calendar repeats

@(private)
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && text[first] == ' ' {
		first += 1
	}
	for end > first && text[end - 1] == ' ' {
		end -= 1
	}
	return text[first:end]
}

// `comma`: that is what stands in front of the decimals, and a point is between thousands.
input_read :: proc "contextless" (text: string, comma := false) -> Value {
	as_text := Value{sheet = {kind = .Text, text = text}}
	short := trim(text)
	if short == "" || len(short) > 64 {
		return as_text
	}
	switch c := short[0]; {
	case c | 0x20 == 't' || c | 0x20 == 'f':
		if fmt.equal_fold(short, "true") || fmt.equal_fold(short, "false") {
			return boolean_value(c | 0x20 == 't')
		}
		return as_text
	case is_digit(c):
		if value, ok := date_read(short); ok {
			return value
		}
		if value, count := time_read(short); count == len(short) {
			return value
		}
	case c == '-' || c == '+' || c == '.' || c == ',' || c == '$' || c >= 0x80:
	case: return as_text
	}
	number, ok := number_read(short, comma)
	return {number = number} if ok else as_text
}

// A sign, digits, maybe in groups of three, decimals, an exponent, and % or the sign of a currency. All of the text.
@(private)
number_read :: proc "contextless" (text: string, comma: bool) -> (number: f64, ok: bool) {
	rest := text
	minus := false
	sign_take :: proc "contextless" (rest: ^string, minus: ^bool) {
		if rest^ != "" && (rest[0] == '-' || rest[0] == '+') {
			minus^ = rest[0] == '-'
			rest^ = rest[1:]
		}
	}
	sign_take(&rest, &minus)
	has_money := money_take(&rest, false)
	if has_money && len(rest) == len(text) - (1 if text[0] == '$' else len("€")) {
		sign_take(&rest, &minus)
	}
	is_percent := false
	if !has_money && rest != "" && rest[len(rest) - 1] == '%' {
		is_percent = true
		rest = trim(rest[:len(rest) - 1])
	} else if !has_money {
		money_take(&rest, true)
	}
	point, group := u8(','), u8('.')
	if !comma {
		point, group = group, point
	}
	at, digits, dropped := 0, u64(0), 0
	whole, since, grouped := 0, 0, false
	for ; at < len(rest); at += 1 {
		if c := rest[at]; is_digit(c) {
			whole, since = whole + 1, since + 1
			digits = digits * 10 + u64(c - '0') if whole <= 15 else digits
		} else if c == group && whole > 0 && (whole <= 3 if !grouped else since == 3) {
			grouped, since = true, 0
		} else {
			break
		}
	}
	if grouped && since != 3 || whole > 15 || whole > 1 && rest[0] == '0' {
		return // or it would lose digits
	}
	decimals := 0
	if at < len(rest) && rest[at] == point {
		for at += 1; at < len(rest) && is_digit(rest[at]); at += 1 {
			decimals += 1
			if digits < 1e17 {
				digits = digits * 10 + u64(rest[at] - '0')
				dropped += 1
			}
		}
	}
	if whole + decimals == 0 {
		return
	}
	exponent := -dropped
	if at < len(rest) && rest[at] | 0x20 == 'e' && !grouped {
		below := false
		if at += 1; at < len(rest) && (rest[at] == '-' || rest[at] == '+') {
			below = rest[at] == '-'
			at += 1
		}
		size, count := fmt.read_u64(rest[at:])
		if count == 0 {
			return
		}
		at += count
		exponent += int(min(size, 9999)) * (-1 if below else 1)
	}
	if at != len(rest) {
		return
	}
	number = math.from_decimal(digits, exponent - (2 if is_percent else 0))
	return -number if minus else number, number <= max(f64)
}

// The sign of a currency at one end, and blanks beside it
@(private)
money_take :: proc "contextless" (rest: ^string, behind: bool) -> bool {
	for sign in ([3]string{"$", "€", "£"}) {
		if len(rest) <= len(sign) {
			continue
		}
		if !behind && rest[:len(sign)] == sign {
			rest^ = trim(rest[len(sign):])
			return true
		}
		if behind && rest[len(rest) - len(sign):] == sign {
			rest^ = trim(rest[:len(rest) - len(sign)])
			return true
		}
	}
	return false
}

// 2026-12-24 or 24.12.2026, and maybe a time behind it.
@(private)
date_read :: proc "contextless" (text: string) -> (value: Value, ok: bool) {
	parts: [3]u64
	counts: [3]int
	at := 0
	sign := u8(0)
	for &part, i in parts {
		if i > 0 {
			if at >= len(text) || text[at] != '-' && text[at] != '.' || sign != 0 && text[at] != sign {
				return
			}
			sign = text[at]
			at += 1
		}
		part, counts[i] = fmt.read_u64(text[at:])
		at += counts[i]
	}
	if sign == '.' {
		parts[0], parts[2] = parts[2], parts[0]
		counts[0], counts[2] = counts[2], counts[0]
	}
	if counts[0] != 4 || counts[1] < 1 || counts[1] > 2 || counts[2] < 1 || counts[2] > 2 || sign == '-' && counts[1] + counts[2] != 4 {
		return
	}
	day := date_number(int(parts[0]), int(parts[1]), int(parts[2])) or_return
	value = {number = f64(day), sheet = {look = .Date}}
	if at == len(text) {
		return value, true
	}
	if text[at] != ' ' && text[at] != 'T' {
		return
	}
	hour, count := time_read(text[at + 1:])
	if at + 1 + count != len(text) || count == 0 || hour.number >= 1 {
		return
	}
	value.number += hour.number
	value.look = .Moment
	return value, true
}

// 14:30, 14:30:05 or 2:30 PM, or 31:15 for how long something took. `count` is 0 if there is none.
@(private)
time_read :: proc "contextless" (text: string) -> (value: Value, count: int) {
	hours, digits := fmt.read_u64(text)
	at := digits
	if digits < 1 || digits > 4 {
		return
	}
	seconds := hours * 3600
	for unit, i in ([2]u64{60, 1}) {
		if at + 3 > len(text) || text[at] != ':' {
			if i == 0 {
				return
			}
			break
		}
		part, two := fmt.read_u64(text[at + 1:])
		if two != 2 || part > 59 {
			return
		}
		seconds += part * unit
		at += 3
	}
	rest := text[at:]
	blank := 1 if rest != "" && rest[0] == ' ' else 0
	if fmt.equal_fold(rest[blank:], "am") || fmt.equal_fold(rest[blank:], "pm") {
		if hours < 1 || hours > 12 {
			return
		}
		seconds = seconds - hours * 3600 + (hours % 12 + (12 if rest[blank] | 0x20 == 'p' else 0)) * 3600
		at = len(text)
	}
	return {number = f64(seconds) / time.DAY, sheet = {look = .Time}}, at
}

// The number of a day. False if there is no such date.
date_number :: proc "contextless" (year, month, day: int) -> (number: int, ok: bool) {
	if year < 1 || year > 9999 || month < 1 || month > 12 || day < 1 || day > 31 {
		return
	}
	seconds := time.from_date({u32(year), u32(month), u32(day), 0, 0, 0}) or_return
	return int(seconds / time.DAY) - DAY_ZERO, true
}

// Year, month and day of such a number. False before year 1 and after 9999. Not time.date, which begins at 1970.
number_date :: proc "contextless" (number: int) -> (date: [3]int, ok: bool) {
	if number < DATE_LEAST || number > DATE_MOST {
		return
	}
	year := clamp((number - DATE_LEAST) * 400 / DAYS_400_YEARS + 1, 1, 9999) // off by one at most
	first, _ := date_number(year, 1, 1)
	if number < first {
		year -= 1
		first, _ = date_number(year, 1, 1)
	} else if next_first, is_there := date_number(year + 1, 1, 1); is_there && number >= next_first {
		year, first = year + 1, next_first
	}
	month, left := 1, number - first
	for {
		days := int(time.days_in_month(u32(year), u32(month)))
		if left < days {
			return {year, month, left + 1}, true
		}
		left -= days
		month += 1
	}
}
