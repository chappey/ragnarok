#+vet !unused-procedures
package song

import "lib:encoding/ini"
import "lib:fmt"
import "lib:media/synth"

/*
A song as text (Services 38), so that two versions of one can be compared line by line. A row is a line with its number, and has
only the tracks with something on them:

  [pattern 1]
  00 = 1 C-4 i5 v64, 2 OFF, 7 E-3 i11 F06

A song that an older tracker would lose something of says that it is of version 2.
*/

HEAD    :: "tracker" // the first section, which other files do not have (83.5)
VERSION :: "1"
VERSION_2 :: "2" // with recordings, or more sounds than lib:media/synth has

@(private="file")
CELL_BYTES :: len("16 C#4 i14 v64 FFF, ") // of the longest one
@(private="file")
ROW_BYTES :: len("00 = \n") + TRACKS * CELL_BYTES
@(private="file")
PATCH_BYTES :: 640 // more than an instrument takes
@(private="file")
HEAD_BYTES :: 1024 // the same for [tracker], where the order has up to 4 bytes for each place

// Of a file. Every song fits, so one that could be written can be saved.
BYTES_MOST :: HEAD_BYTES + INSTRUMENTS * PATCH_BYTES + PATTERNS_MOST * (len("\n[pattern 64]\n") + ROWS * ROW_BYTES)
#assert(HEAD_BYTES > ORDER_MOST * 4 + TITLE_BYTES + 100)

@(private="file", rodata)
g_names := [12]string{"C-", "C#", "D-", "D#", "E-", "F-", "F#", "G-", "G#", "A-", "A#", "B-"}

// "C-4", or "OFF"
key_text :: proc "contextless" (key: u8, into: ^[3]u8) -> string {
	if key < KEY_LEAST {
		copy(into[:], "OFF")
	} else {
		copy(into[:], g_names[key % 12])
		into[2] = '0' + key / 12 - 1
	}
	return string(into[:])
}

key_read :: proc "contextless" (text: string) -> (key: u8, ok: bool) {
	if text == "OFF" {
		return KEY_OFF, true
	}
	if len(text) != 3 || text[2] < '0' || text[2] > '9' {
		return
	}
	for name, i in g_names {
		if name == text[:2] {
			number := (int(text[2] - '0') + 1) * 12 + i
			return u8(number), number <= KEY_MOST
		}
	}
	return
}

hex_digit :: proc "contextless" (value: u8) -> u8 {
	digits := "0123456789ABCDEF"
	return digits[value & 15]
}

hex_read :: proc "contextless" (c: u8) -> (value: u8, ok: bool) {
	switch c {
	case '0' ..= '9': return c - '0', true
	case 'A' ..= 'F': return c - 'A' + 10, true
	case 'a' ..= 'f': return c - 'a' + 10, true
	}
	return
}

@(private="file")
add :: proc "contextless" (into: []u8, count: ^int, parts: ..string) {
	for part in parts {
		count^ += copy(into[count^:], part)
	}
}

@(private="file")
version_of :: proc "contextless" (s: ^Song) -> string {
	for i in synth.PRESETS ..< INSTRUMENTS {
		if s.patches[i] != patch_start(i) {
			return VERSION_2
		}
	}
	for &pattern in s.patterns {
		for &row in pattern {
			for cell in row {
				if cell.instrument > synth.PRESETS {
					return VERSION_2
				}
			}
		}
	}
	return VERSION_2 if has_recordings(s) else VERSION
}

// All but the patterns and recordings. `w` needs room for BYTES_MOST, and that as its `most`.
head_write :: proc "contextless" (s: ^Song, w: ^ini.Writer) -> ini.Error {
	digits: [20]u8
	ini.put(w, HEAD, "version", version_of(s)) or_return
	if s.title_count > 0 {
		ini.put(w, HEAD, "title", title_text(s)) or_return
	}
	ini.put(w, HEAD, "tempo", fmt.format_u64(&digits, u64(s.tempo))) or_return
	ini.put(w, HEAD, "speed", fmt.format_u64(&digits, u64(s.speed))) or_return
	line: [ORDER_MOST * 4]u8
	count := 0
	for number in s.order[:s.order_count] {
		add(line[:], &count, " " if count > 0 else "", fmt.format_u64(&digits, u64(number) + 1))
	}
	ini.put(w, HEAD, "order", string(line[:count])) or_return
	recordings := 0
	for &sample in s.samples {
		recordings += 1 if len(sample.frames) > 0 else 0
	}
	if recordings > 0 { // so that it is seen if the file was cut off
		ini.put(w, HEAD, "recordings", fmt.format_u64(&digits, u64(recordings))) or_return
	}
	section: [24]u8
	for &p, i in s.patches {
		if p != patch_start(i) {
			synth.patch_write(w, fmt.bprintf(section[:], "instrument %i", i + 1), &p) or_return
		}
	}
	return .None
}

// One of them, so that a program can do something else in between.
pattern_write :: proc "contextless" (s: ^Song, w: ^ini.Writer, number: int) -> ini.Error {
	digits: [20]u8
	section: [24]u8
	line: [TRACKS * CELL_BYTES]u8
	title := fmt.bprintf(section[:], "pattern %i", number + 1)
	for &row, i in s.patterns[number] {
		count := 0
		for cell, track in row {
			if cell == {} {
				continue
			}
			add(line[:], &count, ", " if count > 0 else "", fmt.format_u64(&digits, u64(track) + 1))
			if cell.key != 0 {
				name: [3]u8
				add(line[:], &count, " ", key_text(cell.key, &name))
			}
			if cell.instrument != 0 {
				add(line[:], &count, " i", fmt.format_u64(&digits, u64(cell.instrument)))
			}
			if cell.volume != 0 {
				add(line[:], &count, " v", fmt.format_u64(&digits, u64(cell.volume) - 1))
			}
			if cell.effect != 0 || cell.value != 0 {
				hex := [3]u8{hex_digit(cell.effect), hex_digit(cell.value >> 4), hex_digit(cell.value)}
				add(line[:], &count, " ", string(hex[:]))
			}
		}
		if count > 0 {
			key := [2]u8{'0' + u8(i / 10), '0' + u8(i % 10)}
			ini.put(w, title, string(key[:]), string(line[:count])) or_return
		}
	}
	return .None
}

/*
Nothing in it is trusted: what is out of bounds is left out. The caller has looked at the version. Recordings need memory, and
are added to what is there. True if something of them is missing.
*/
read :: proc "contextless" (s: ^Song, text: string, recordings: ^Recordings = nil, unpacker: ^Unpacker = nil) -> (damaged: bool) {
	reset(s)
	recorded := Recordings_Reader{to = recordings, u = unpacker}
	if recordings != nil && unpacker != nil {
		recordings_begin(&recorded)
	}
	promised := 0
	r := ini.reader(text, RECORDED_BYTES_MOST)
	for section, key, value in ini.next(&r) {
		if section == HEAD {
			number, is_number := ini.parse_i64(value)
			switch key {
			case "title": title_set(s, value)
			case "recordings": promised = int(clamp(number, 0, INSTRUMENTS)) if is_number else 0
			case "tempo": s.tempo = int(clamp(number, TEMPO_LEAST, TEMPO_MOST)) if is_number else s.tempo
			case "speed": s.speed = int(clamp(number, 1, SPEED_MOST)) if is_number else s.speed
			case "order":
				rest, count := value, 0
				for word in word_next(&rest, ' ') {
					if n, ok := ini.parse_i64(word); ok && n >= 1 && n <= PATTERNS_MOST && count < ORDER_MOST {
						s.order[count] = u8(n - 1)
						count += 1
					}
				}
				s.order_count = max(count, 1)
			}
		} else if i, ok := number_behind(section, "instrument ", INSTRUMENTS); ok {
			synth.patch_read(&s.patches[i], key, value)
		} else if i, ok = number_behind(section, "pattern ", PATTERNS_MOST); ok {
			if row, good := ini.parse_i64(key); good && row >= 0 && row < ROWS {
				rest := value
				for part in word_next(&rest, ',') {
					cell_read(&s.patterns[i][row], part)
				}
			}
		} else if i, ok = number_behind(section, "recording ", INSTRUMENTS); ok {
			recording_read(&recorded, s, i, key, value)
		}
	}
	recordings_end(&recorded, s, promised)
	return recorded.damaged
}

@(private="file")
cell_read :: proc "contextless" (row: ^[TRACKS]Cell, text: string) {
	rest := text
	first := word_next(&rest, ' ') or_else ""
	track, ok := ini.parse_i64(first)
	if !ok || track < 1 || track > TRACKS {
		return
	}
	cell := &row[track - 1]
	for word in word_next(&rest, ' ') {
		if key, is_key := key_read(word); is_key {
			cell.key = key
		} else if word[0] == 'i' {
			if n, good := ini.parse_i64(word[1:]); good && n >= 1 && n <= INSTRUMENTS {
				cell.instrument = u8(n)
			}
		} else if word[0] == 'v' {
			if n, good := ini.parse_i64(word[1:]); good && n >= 0 && n <= VOLUME_MOST {
				cell.volume = u8(n) + 1
			}
		} else if len(word) == 3 {
			effect, a := hex_read(word[0])
			high, b := hex_read(word[1])
			low, c := hex_read(word[2])
			if a && b && c {
				cell.effect, cell.value = effect, high << 4 | low
			}
		}
	}
}

// What is in front of the next `end`, without blanks around it. Nothing between two of them is passed over.
@(private)
word_next :: proc "contextless" (rest: ^string, end: u8) -> (word: string, ok: bool) {
	for len(rest) > 0 {
		at := 0
		for at < len(rest) && rest[at] != end {
			at += 1
		}
		word = rest[:at]
		rest^ = rest[min(at + 1, len(rest)):]
		for len(word) > 0 && word[0] == ' ' {
			word = word[1:]
		}
		if word != "" {
			return word, true
		}
	}
	return "", false
}

// "pattern 3" is 2.
@(private="file")
number_behind :: proc "contextless" (section, name: string, most: int) -> (number: int, ok: bool) {
	if len(section) <= len(name) || section[:len(name)] != name {
		return
	}
	n := ini.parse_i64(section[len(name):]) or_return
	return int(n) - 1, n >= 1 && n <= i64(most)
}
