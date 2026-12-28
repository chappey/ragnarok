#+vet !unused-procedures
package lib_formulas

import "lib:fmt"
import "lib:math"
import "lib:time"

// Numbers rounded in decimal, as people do it: 2.675 has a 5 there for them, though the f64 is a bit below.

PLACES_MOST :: 9 // decimals to show. Our choice

Rounding :: enum u8 {
	Near, // and a half away from 0
	Up, // away from 0
	Down, // toward 0
}

// `digits` / 10^places, of a number not below 0. False if it has more digits than anybody can see, or less.
@(private="file")
decimal_round :: proc "contextless" (number: f64, places: int, rounding: Rounding) -> (digits: u64, ok: bool) {
	if number == 0 {
		return 0, true
	}
	exponent: int
	digits, exponent = number_to_decimal(number)
	drop := DIGITS_MOST - 1 - exponent - places
	if drop < 0 {
		return digits, false
	}
	if drop > DIGITS_MOST {
		return 1 if rounding == .Up else 0, true
	}
	unit := u64(1)
	for _ in 0 ..< drop {
		unit *= 10
	}
	rest := digits % unit
	digits /= unit
	if rounding == .Near && rest >= unit - rest && rest > 0 || rounding == .Up && rest > 0 {
		digits += 1
	}
	return digits, true
}

number_round :: proc "contextless" (number: f64, places: int, rounding: Rounding) -> f64 {
	digits, ok := decimal_round(abs(number), places, rounding)
	if !ok {
		return number
	}
	rounded := number_from_decimal(digits, -places)
	return -rounded if number < 0 && rounded != 0 else rounded
}

// With so many decimals, such as 1,234.50. One too large for that comes as number_format has it.
number_fixed :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, number: f64, decimals: int, grouped := false) -> string {
	size := abs(number)
	places := clamp(decimals, 0, PLACES_MOST)
	if !(size < 1e18) {
		return number_format(buffer, number)
	}
	digits, ok := decimal_round(size, places, .Near)
	behind := 0 // zeroes after the digits
	if !ok {
		_, exponent := number_to_decimal(size)
		behind = places + exponent - (DIGITS_MOST - 1)
	}
	at := len(buffer)
	put :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, at: ^int, c: u8) {
		at^ -= 1
		buffer[at^] = c
	}
	left := digits
	for place := 0; place <= places || left > 0 || behind > 0; place += 1 {
		if place == places && places > 0 {
			put(buffer, &at, '.')
		}
		if whole := place - places; grouped && whole > 0 && whole % 3 == 0 {
			put(buffer, &at, ',')
		}
		if behind > 0 {
			behind -= 1
			put(buffer, &at, '0')
			continue
		}
		put(buffer, &at, u8('0' + left % 10))
		left /= 10
	}
	if number < 0 && digits > 0 {
		put(buffer, &at, '-')
	}
	return string(buffer[:copy(buffer[:], buffer[at:])])
}

// 2026-12-24
date_text :: proc "contextless" (buffer: []u8, number: f64) -> string {
	date, ok := number_date(int(clamp(math.floor(number), DATE_LEAST - 1, DATE_MOST + 1)))
	if !ok {
		return error_code(.Not_Date)
	}
	digits_put(buffer, 0, date[0], 4)
	digits_put(buffer, 5, date[1], 2)
	digits_put(buffer, 8, date[2], 2)
	buffer[4], buffer[7] = '-', '-'
	return string(buffer[:10])
}

// 14:30, with the seconds if there are some, or 2:30 PM. From one day on, or below 0, it is how long something takes.
time_text :: proc "contextless" (buffer: []u8, number: f64, hour_24 := true) -> string {
	if abs(number) > 1e6 {
		return error_code(.Not_Date)
	}
	seconds := int(math.round(abs(number) * time.DAY))
	hour, minute, second := seconds / 3600, seconds / 60 % 60, seconds % 60
	is_clock := hour_24 || number < 0 || number >= 1
	count := 0
	if number < 0 {
		buffer[0], count = '-', 1
	}
	shown := hour if is_clock else (hour + 11) % 12 + 1
	width := 2 if is_clock || shown > 9 else 1
	for limit := 100; shown >= limit; limit *= 10 {
		width += 1
	}
	digits_put(buffer, count, shown, width)
	count += width
	buffer[count] = ':'
	digits_put(buffer, count + 1, minute, 2)
	count += 3
	if second != 0 {
		buffer[count] = ':'
		digits_put(buffer, count + 1, second, 2)
		count += 3
	}
	if !is_clock {
		count += copy(buffer[count:], " PM" if hour % 24 >= 12 else " AM")
	}
	return string(buffer[:count])
}

@(private="file")
digits_put :: proc "contextless" (buffer: []u8, at, value, width: int) {
	left := value
	for i := width - 1; i >= 0; i -= 1 {
		buffer[at + i] = u8('0' + left % 10)
		left /= 10
	}
}

// What a value is as a text, with all digits. input_read takes it for the same.
value_text :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, value: Value) -> string {
	switch value.kind {
	case .Text:           return value.text
	case .Blank, .Range:  return ""
	case .Boolean:        return "TRUE" if value.number != 0 else "FALSE"
	case .Error:          return error_code(value.error)
	case .Number:
	}
	switch value.look {
	case .Date: return date_text(buffer[:], value.number) if value.number == math.floor(value.number) else number_format(buffer, value.number)
	case .Time: return time_text(buffer[:], value.number)
	case .Moment:
		day := math.floor(value.number)
		seconds := math.round((value.number - day) * time.DAY)
		if seconds == time.DAY { // the last half second belongs to the next one
			day, seconds = day + 1, 0
		}
		count := len(date_text(buffer[:], day))
		if count < 10 {
			return string(buffer[:0])
		}
		buffer[count] = ' '
		return string(buffer[:count + 1 + len(time_text(buffer[count + 1:], seconds / time.DAY))])
	case .None:
	}
	return number_format(buffer, value.number)
}

// So many digits as there is room for: decimals are rounded away first, and then it gets an exponent. Nothing if that
// does not help either, as a number that has lost digits in front would be another one.
number_fit :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, number: f64, columns: int) -> string {
	text := number_format(buffer, number)
	if len(text) <= columns || number == 0 {
		return text
	}
	_, exponent := number_to_decimal(abs(number))
	if exponent >= -4 && exponent < DIGITS_MOST {
		places := columns - max(exponent, 0) - 2 - (1 if number < 0 else 0) // a digit in front, and the point
		if places >= max(-exponent, 0) || places == -1 && exponent >= 0 {
			if text = number_format(buffer, number_round(number, max(places, 0), .Near)); len(text) <= columns {
				return text
			}
		}
	}
	for digits := DIGITS_MOST - 1; digits >= 1; digits -= 1 {
		if text = exponent_format(buffer, number, digits); len(text) <= columns {
			return text
		}
	}
	return ""
}

// 1.5e7, whatever its size
exponent_format :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, number: f64, digits: int, fixed := false) -> string {
	if !is_finite(number) {
		return number_format(buffer, number)
	}
	places := clamp(digits, 1, DIGITS_MOST) - 1
	exponent := 0
	size := f64(0)
	if number != 0 {
		_, exponent = number_to_decimal(abs(number))
		exact, _ := number_to_decimal(abs(number))
		size = number_round(number_from_decimal(exact, -(DIGITS_MOST - 1)), places, .Near)
		if size >= 10 {
			size, exponent = size / 10, exponent + 1
		}
	}
	part: [FORMAT_BYTES]u8
	front := number_fixed(&part, size, min(places, PLACES_MOST)) if fixed else number_format(&part, size)
	count := 0
	if number < 0 {
		buffer[0], count = '-', 1
	}
	count += copy(buffer[count:], front)
	count += copy(buffer[count:], "e-" if exponent < 0 else "e")
	digits_buffer: [20]u8
	count += copy(buffer[count:], fmt.format_u64(&digits_buffer, u64(abs(exponent))))
	return string(buffer[:count])
}