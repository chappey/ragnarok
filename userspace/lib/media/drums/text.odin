#+vet !unused-procedures
package drums

import "lib:encoding/ini"
import "lib:fmt"
import "lib:strings"

/*
As a part of a file with text (Services 38). A pattern is a section, and a drum in it a line, with a sign for each step:

  [drums 1]
  bass = X..x..x...x.....
*/
// [doc:services/38#38]

SECTION :: "drums"

@(private)
steps_read :: proc "contextless" (p: ^Pattern, drum: int, text: string) {
	for i in 0 ..< min(len(text), STEPS_MOST) {
		p.hits[drum][i] = .Loud if text[i] == 'X' else .Plain if text[i] == 'x' else .None
	}
}

write :: proc "contextless" (b: ^Beat, w: ^ini.Writer) -> ini.Error {
	text: [8]u8
	ini.put(w, SECTION, "swing", fmt.bprintf(text[:], "%i", b.swing)) or_return
	line: [CHAIN_MOST * 2]u8
	for number, i in b.chain[:b.chain_count] {
		line[i * 2], line[i * 2 + 1] = '1' + number, ' '
	}
	ini.put(w, SECTION, "chain", string(line[:b.chain_count * 2 - 1])) or_return
	for drum, i in g_drums {
		value := fmt.bprintf(text[:], "%i", b.levels[i])
		ini.put(w, SECTION, drum.key, fmt.bprintf(line[:], "%s off", value) if i in b.muted else value) or_return
	}
	for &p, number in b.patterns {
		if is_empty(&p) && p.steps == 16 {
			continue
		}
		title := fmt.bprintf(text[:], "drums %i", number + 1)
		ini.put(w, title, "steps", "32" if p.steps == 32 else "16") or_return
		for drum, i in g_drums {
			steps: [STEPS_MOST]u8
			any := false
			for hit, step in p.hits[i] {
				steps[step] = 'X' if hit == .Loud else 'x' if hit == .Plain else '.'
				any |= hit != .None
			}
			if any { // also what is behind 16 steps, which comes back with them
				ini.put(w, title, drum.key, string(steps[:])) or_return
			}
		}
	}
	return .None
}

// Before the first line of a file is read: what it does not say is not there.
read_begin :: proc "contextless" (b: ^Beat) {
	start(b)
	b.patterns[0].hits = {}
}

// One line. False if it is about something else. Nothing in it is trusted.
read :: proc "contextless" (b: ^Beat, section, key, value: string) -> bool {
	if section == SECTION {
		switch key {
		case "swing":
			if n, ok := ini.parse_i64(value); ok {
				b.swing = int(clamp(n, SWING_LEAST, SWING_MOST))
			}
		case "chain":
			count := 0
			for i in 0 ..< len(value) {
				if value[i] >= '1' && value[i] < '1' + PATTERNS && count < CHAIN_MOST {
					b.chain[count] = value[i] - '1'
					count += 1
				}
			}
			b.chain_count = max(count, 1)
		case:
			for drum, i in g_drums {
				if key != drum.key {
					continue
				}
				number := value
				if strings.ends_fold(value, " off") {
					number = value[:len(value) - 4]
					b.muted += {i}
				}
				if n, ok := ini.parse_i64(number); ok {
					b.levels[i] = int(clamp(n, 0, LEVEL_MOST))
				}
			}
		}
		return true
	}
	if len(section) != len(SECTION) + 2 || section[:len(SECTION) + 1] != SECTION + " " {
		return false
	}
	number := int(section[len(SECTION) + 1]) - '1'
	if number < 0 || number >= PATTERNS {
		return true
	}
	p := &b.patterns[number]
	if key == "steps" {
		p.steps = 32 if value == "32" else 16
	}
	for drum, i in g_drums {
		if key == drum.key {
			steps_read(p, i, value)
		}
	}
	return true
}
