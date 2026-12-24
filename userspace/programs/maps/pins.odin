package maps

import "lib:fmt"

/*
The text with the pins, a line for each: latitude, longitude and a name. Services 51.7

  # a comment
  51.50740 -0.12780 London

Whatever else is in it stays there: a new pin is one more line at the end, one that is
deleted is a line less, and no other byte changes.
*/

TEXT_BYTES_MOST :: 256 * 1024 // our choice
LINE_BYTES_MOST :: 512 // our choice. A longer line is no pin
PINS_MOST       :: 4096 // our choice. More stay in the file, but are not shown
DECIMALS        :: 5 // of a degree, which is some 1 m
DECIMALS_ONE    :: 100_000
DIGITS_MOST     :: 15 // our choice, before the point and behind it: exact in f64

Pin :: struct {
	place:      Place,
	name:       i32, // where that is in the text
	name_count: i32,
	line:       i32, // and the whole line, without its end
	line_count: i32,
}

// Finds the pins of a text.
pins_read :: proc "contextless" (text: string, pins: []Pin) -> (count: int) {
	for at := 0; at < len(text) && count < len(pins); {
		line, end := line_at(text, at)
		if place, name, ok := pin_parse(line); ok {
			from := end if name == "" else at + int(uintptr(raw_data(name)) - uintptr(raw_data(line)))
			pins[count] = {place, i32(from), i32(len(name)), i32(at), i32(len(line))}
			count += 1
		}
		at = end
	}
	return
}

// One line without its end. The name can be missing.
pin_parse :: proc "contextless" (line: string) -> (place: Place, name: string, ok: bool) {
	if len(line) > LINE_BYTES_MOST {
		return
	}
	rest := trim(line)
	lat, lon := word_take(&rest), word_take(&rest)
	place.lat = degrees_parse(lat, 90) or_return
	place.lon = degrees_parse(lon, 180) or_return
	return place, rest, true
}

// A sign, digits, and a point with more digits.
degrees_parse :: proc "contextless" (word: string, most: f64) -> (value: f64, ok: bool) {
	digits := word
	below := digits != "" && digits[0] == '-'
	if below || digits != "" && digits[0] == '+' {
		digits = digits[1:]
	}
	whole, count := fmt.read_u64(digits)
	if count == 0 || count > DIGITS_MOST {
		return
	}
	value = f64(whole)
	if count < len(digits) {
		rest := digits[count + 1:]
		part, more := fmt.read_u64(rest)
		if digits[count] != '.' || more == 0 || more != len(rest) || more > DIGITS_MOST {
			return
		}
		one := 1.0
		for _ in 0 ..< more {
			one *= 10
		}
		value += f64(part) / one
	}
	return -value if below else value, value <= most
}

// Five digits behind the point.
degrees_write :: proc "contextless" (into: []u8, value: f64) -> int {
	parts := u64(abs(value) * DECIMALS_ONE + 0.5)
	count := 0
	if value < 0 && parts > 0 {
		count += copy(into, "-")
	}
	buffer: [20]u8
	count += copy(into[count:], fmt.format_u64(&buffer, parts / DECIMALS_ONE))
	count += copy(into[count:], ".")
	digits := fmt.format_u64(&buffer, parts % DECIMALS_ONE)
	for _ in len(digits) ..< DECIMALS {
		count += copy(into[count:], "0")
	}
	return count + copy(into[count:], digits)
}

// The line of a pin, without its end.
pin_write :: proc "contextless" (into: ^[LINE_BYTES_MOST]u8, place: Place, name: string) -> string {
	count := degrees_write(into[:], place.lat)
	count += copy(into[count:], " ")
	count += degrees_write(into[count:], place.lon)
	count += copy(into[count:], " ")
	count += copy(into[count:], name)
	return string(into[:count])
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

@(private)
word_take :: proc "contextless" (text: ^string) -> string {
	end := 0
	for end < len(text^) && text[end] != ' ' && text[end] != '\t' {
		end += 1
	}
	word := text[:end]
	text^ = trim(text[end:])
	return word
}

trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[first:end]
}

// The first bytes of a text, up to `most`, but only whole characters.
text_cut :: proc "contextless" (text: string, most: int) -> string {
	end := min(len(text), most)
	for end > 0 && end < len(text) && text[end] & 0xC0 == 0x80 {
		end -= 1
	}
	return text[:end]
}
