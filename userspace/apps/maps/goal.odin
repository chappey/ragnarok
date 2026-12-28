package maps

import "lib:strconv"
import "lib:strings"

/*
Places as people write them. North or south comes first unless letters say otherwise:

  51.5074, -0.1278          51.5074 N 0.1278 W       N51.5074 W0.1278
  51 30 26 N, 0 7 40 W      51°30'26.6"N 0°7'40"W    51d 30.44' N 0d 7.67' W
  geo:51.5074,-0.1278?z=12  #map=12/51.5074/-0.1278  12/2046/1362 (a tile)
*/

Goal :: struct {
	point: Point,
	level: int, // -1: as it is
}

NUMBERS_MOST :: 3 // degrees, minutes and seconds

@(private = "file")
Half :: struct {
	numbers:  [NUMBERS_MOST]f64,
	count:    int,
	negative: bool,
	split:    bool, // the last one has a fraction, so nothing can follow
	letter:   u8,
	leads:    bool, // the letter comes before the numbers
	mark:     int, // the highest one so far: 1 degrees, 2 minutes, 3 seconds
}

goal_parse :: proc "contextless" (text: string) -> (goal: Goal, ok: bool) {
	rest := strings.trim(text)
	goal.level = -1
	if at := text_find(rest, "map="); at >= 0 { // the end of an address of openstreetmap.org
		rest = rest[at + len("map="):]
		for i in 0 ..< len(rest) {
			if rest[i] == '&' {
				rest = rest[:i]
				break
			}
		}
	}
	if len(rest) > 4 && rest[:4] == "geo:" {
		rest = rest[4:]
		for i in 0 ..< len(rest) {
			if rest[i] == ';' || rest[i] == '?' {
				if at := text_find(rest[i:], "z="); at >= 0 {
					if z, digits := strconv.read_u64(rest[i + at + 2:]); digits > 0 && z <= LEVEL_MOST {
						goal.level = int(z)
					}
				}
				rest = rest[:i]
				break
			}
		}
		for i in 0 ..< len(rest) { // a height behind a second comma counts for nothing here
			if rest[i] == ',' {
				if at := text_find(rest[i + 1:], ","); at >= 0 {
					rest = rest[:i + 1 + at]
				}
				break
			}
		}
	}
	if text_find(rest, "/") >= 0 {
		return level_parse(rest)
	}
	place := place_parse(rest) or_return
	goal.point = point_of(place)
	return goal, true
}

// Level, latitude and longitude, or a tile as in the bar if neither has a point or a sign
@(private = "file")
level_parse :: proc "contextless" (text: string) -> (goal: Goal, ok: bool) {
	parts: [3]string
	from, count := 0, 0
	for i in 0 ..= len(text) {
		if i == len(text) || text[i] == '/' {
			if count == len(parts) {
				return
			}
			parts[count] = strings.trim(text[from:i])
			count, from = count + 1, i + 1
		}
	}
	z, is_level := strconv.parse_u64(parts[0])
	if count != 3 || !is_level || z > LEVEL_MOST {
		return
	}
	goal.level = int(z)
	x, x_ok := strconv.parse_u64(parts[1])
	y, y_ok := strconv.parse_u64(parts[2])
	if x_ok && y_ok {
		side := u64(1) << uint(z)
		if x >= side || y >= side {
			return
		}
		goal.point = {(f64(x) + 0.5) / f64(side), (f64(y) + 0.5) / f64(side)}
		return goal, true
	}
	place: Place
	place.lat = degrees_parse(parts[1], 90) or_return
	place.lon = degrees_parse(parts[2], 180) or_return
	goal.point = point_of(place)
	return goal, true
}

place_parse :: proc "contextless" (text: string) -> (place: Place, ok: bool) {
	numbers, letters, commas, degrees := 0, 0, 0, 0
	for at := 0; at < len(text); { // to know where the second half begins
		kind, _, size := piece_next(text[at:])
		#partial switch kind {
		case .Bad:     return
		case .Number:  numbers += 1
		case .Letter:  letters += 1
		case .Comma:   commas += 1
		case .Degrees: degrees += 1
		}
		at += size
	}
	if letters != 0 && letters != 2 || commas > 1 || numbers < 2 || numbers > 2 * NUMBERS_MOST {
		return
	}
	if commas == 0 && letters == 0 && degrees != 2 && numbers % 2 != 0 {
		return
	}
	halves: [2]Half
	n := 0
	for at, seen, marks := 0, 0, 0; at < len(text); {
		kind, value, size := piece_next(text[at:])
		h := &halves[n]
		#partial switch kind {
		case .Comma:
			if n == 1 {
				return
			}
			n = 1
		case .Letter:
			if commas == 0 && n == 0 && h.letter != 0 { // N51 W0
				n = 1
				h = &halves[1]
			}
			if h.letter != 0 {
				return
			}
			h.letter, h.leads = text[at] & 0xDF, h.count == 0
			if commas == 0 && n == 0 && !h.leads { // 51N 0W
				n = 1
			}
		case .Number:
			if commas == 0 && letters == 0 && n == 0 && (seen == numbers / 2 if degrees != 2 else marks == 1 && number_marked(text[at:])) {
				n = 1
				h = &halves[1]
			}
			sign := text[at] == '-' || text[at] == '+'
			if h.count == NUMBERS_MOST || h.split || h.letter != 0 && !h.leads || sign && h.count > 0 {
				return
			}
			h.negative |= text[at] == '-'
			h.numbers[h.count] = abs(value)
			h.count += 1
			h.split = text_find(text[at:][:size], ".") >= 0
			seen += 1
		case .Degrees, .Minutes, .Seconds:
			mark := int(kind) - int(Piece.Degrees) + 1
			if h.count == 0 || mark <= h.mark || mark != h.count {
				return
			}
			h.mark = mark
			marks += 1 if mark == 1 else 0
		}
		at += size
	}
	a := half_value(&halves[0]) or_return
	b := half_value(&halves[1]) or_return
	is_north :: proc "contextless" (letter: u8) -> bool {
		return letter == 'N' || letter == 'S'
	}
	if letters > 0 {
		if halves[0].letter == 0 || halves[1].letter == 0 || is_north(halves[0].letter) == is_north(halves[1].letter) {
			return
		}
		if !is_north(halves[0].letter) {
			a, b = b, a
		}
	}
	return {a, b}, abs(a) <= 90 && abs(b) <= 180
}

@(private = "file")
Piece :: enum {
	Bad,
	Space,
	Number,
	Letter,
	Comma,
	Degrees,
	Minutes,
	Seconds,
}

@(private = "file")
piece_next :: proc "contextless" (text: string) -> (kind: Piece, value: f64, size: int) {
	switch text[0] {
	case ' ', '\t':                              return .Space, 0, 1
	case ',', ';':                               return .Comma, 0, 1
	case 'N', 'S', 'E', 'W', 'n', 's', 'e', 'w': return .Letter, 0, 1
	case 'd', 'D':                               return .Degrees, 0, 1
	case '"':                                    return .Seconds, 0, 1
	case '\'':
		if len(text) > 1 && text[1] == '\'' {
			return .Seconds, 0, 2
		}
		return .Minutes, 0, 1
	case '0' ..= '9', '-', '+', '.':
		for size < len(text) && (text[size] >= '0' && text[size] <= '9' || text[size] == '.' || size == 0) {
			size += 1
		}
		number, ok := degrees_parse(text[:size], 360)
		return .Number if ok else .Bad, number, size
	}
	for mark in ([?]struct {
		text: string,
		kind: Piece,
	}{{"°", .Degrees}, {"º", .Degrees}, {"′", .Minutes}, {"’", .Minutes}, {"″", .Seconds}, {"”", .Seconds}}) {
		if len(text) >= len(mark.text) && text[:len(mark.text)] == mark.text {
			return mark.kind, 0, len(mark.text)
		}
	}
	return
}

// Whether the sign for degrees follows the number.
@(private = "file")
number_marked :: proc "contextless" (text: string) -> bool {
	_, _, size := piece_next(text)
	for at := size; at < len(text); {
		kind, _, more := piece_next(text[at:])
		if kind != .Space {
			return kind == .Degrees
		}
		at += more
	}
	return false
}

@(private = "file")
half_value :: proc "contextless" (h: ^Half) -> (value: f64, ok: bool) {
	if h.count == 0 || h.negative && h.letter != 0 || h.numbers[1] >= 60 || h.numbers[2] >= 60 {
		return
	}
	value = h.numbers[0] + h.numbers[1] / 60 + h.numbers[2] / 3600
	if h.negative || h.letter == 'S' || h.letter == 'W' {
		value = -value
	}
	return value, true
}

// Where `part` is in a text first, whatever the case of its letters, or -1.
text_find :: proc "contextless" (text, part: string) -> int {
	small :: proc "contextless" (c: u8) -> u8 {
		return c + 32 if c >= 'A' && c <= 'Z' else c
	}
	for at in 0 ..= len(text) - len(part) {
		same := 0
		for same < len(part) && small(text[at + same]) == small(part[same]) {
			same += 1
		}
		if same == len(part) {
			return at
		}
	}
	return -1
}
