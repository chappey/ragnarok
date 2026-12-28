#+vet !unused-procedures
package song

import "lib:math"
import "lib:media/synth"

/*
MOD files, as the Amiga had them and many trackers after it. https://wiki.multimedia.cx/index.php/Protracker_Module
Numbers have their high byte first.
*/

@(private="file")
HEAD_BYTES :: 1084 // with 31 samples
@(private="file")
HEAD_BYTES_OLD :: 600 // with 15, and without a tag
@(private="file")
PATTERN_ROWS :: 64

@(private)
mod_read :: proc "contextless" (m: ^Module) -> Module_Error {
	b := m.bytes
	if len(b) < HEAD_BYTES_OLD {
		return .Unknown
	}
	samples, order_at, pattern_at := 31, 950, HEAD_BYTES
	if m.channels = channels_of(m); m.channels == 0 {
		// Nothing says what it is, so all that can be wrong is looked at.
		for i in 1080 ..< 1084 {
			if c := byte_at(m, i); c >= ' ' && c <= '~' && len(b) >= HEAD_BYTES {
				return .Unknown
			}
		}
		samples, order_at, pattern_at = 15, 470, HEAD_BYTES_OLD
		m.channels = 4
		for i in 0 ..< samples {
			if b[20 + i * 30 + 24] > 15 || b[20 + i * 30 + 25] > 64 {
				return .Unknown
			}
		}
	}
	m.order_count = int(b[order_at])
	if m.order_count < 1 || m.order_count > 128 {
		return .Unknown if samples == 15 else .Damaged
	}
	m.restart = int(b[order_at + 1])
	if m.restart >= m.order_count || m.restart == 0x78 || m.restart == 0x7F { // some trackers put these there
		m.restart = 0
	}
	last := 0 // all places count for it, also those that are not played
	for i in 0 ..< 128 {
		m.order[i] = b[order_at + 2 + i]
		last = max(last, int(m.order[i]))
	}
	if samples == 15 && last > 63 {
		return .Unknown
	}
	m.pattern_count = last + 1
	bytes := PATTERN_ROWS * m.channels * 4
	for i in 0 ..< m.pattern_count {
		at := pattern_at + i * bytes
		m.patterns[i] = {at = at, end = at + bytes, rows = PATTERN_ROWS}
	}

	sound_at := pattern_at + m.pattern_count * bytes
	m.sample_count = samples
	for i in 0 ..< samples {
		at := 20 + i * 30
		word :: proc "contextless" (m: ^Module, at: int) -> int {
			return int(byte_at(m, at)) << 8 | int(byte_at(m, at + 1))
		}
		s := &m.samples[i]
		s.at, s.bytes = sound_at, word(m, at + 22) * 2
		sound_at += s.bytes
		fine := int(b[at + 24] & 15)
		s.relative = f32(fine - 16 if fine > 7 else fine) / 8
		s.volume = min(int(b[at + 25]), VOLUME_MOST)
		if count := word(m, at + 28); count > 1 {
			s.loop_at, s.loop_count = word(m, at + 26) * 2, count * 2
		}
		s.instrument = u8(i)
		name_at(m, at, s.name[:])
		p := synth.patch_default()
		synth.patch_name_set(&p, "")
		synth.param_set(&p, .Attack, 1)
		synth.param_set(&p, .Sustain, 100)
		synth.param_set(&p, .Release, 5) // a new note ends the one before at once
		synth.param_set(&p, .Volume, 100)
		m.instruments[i] = {first = i, count = 1, patch = p}
	}
	return .None
}

// By the tag behind the order, or 0
@(private="file")
channels_of :: proc "contextless" (m: ^Module) -> int {
	if len(m.bytes) < HEAD_BYTES {
		return 0
	}
	tag := string(m.bytes[1080:1084])
	switch tag {
	case "M.K.", "M!K!", "M&K!", "FLT4": return 4
	case "CD81", "OKTA", "OCTA":         return 8
	}
	digit :: proc "contextless" (c: u8) -> int {
		return int(c - '0') if c >= '0' && c <= '9' else -1
	}
	a, b := digit(tag[0]), digit(tag[1])
	switch {
	case a > 0 && tag[1:] == "CHN": return a
	case a >= 0 && b >= 0 && (tag[2:] == "CH" || tag[2:] == "CN"):
		return a * 10 + b if a * 10 + b <= 32 else 0
	case tag[:3] == "TDZ" && digit(tag[3]) > 0: return digit(tag[3])
	}
	return 0
}

@(private)
mod_row :: proc "contextless" (m: ^Module, at: int, row: []Raw_Cell) -> (next: int) {
	next = at
	for &cell in row {
		a, b, c, d := byte_at(m, next), byte_at(m, next + 1), byte_at(m, next + 2), byte_at(m, next + 3)
		cell = {instrument = a & 0xF0 | c >> 4, effect = c & 15, value = d}
		if period := int(a & 15) << 8 | int(b); period > 0 {
			cell.note = u8(clamp(int(49.5 + 12 * math.log2(f32(428) / f32(period))), 1, NOTES))
		}
		next += 4
	}
	return
}
